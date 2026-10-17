from __future__ import annotations

import json
import os
import shutil
import subprocess
import tempfile
from pathlib import Path
from typing import Dict, Iterable, List, Mapping, Optional, Sequence

from .core import AudioFile, COMMON_FIELDS, normalize_tags


FFMPEG_NAMES = ("ffmpeg", "/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg")
FFPROBE_NAMES = ("ffprobe", "/opt/homebrew/bin/ffprobe", "/usr/local/bin/ffprobe")

WRITE_METADATA_FIELDS = {
    "title",
    "artist",
    "album",
    "album_artist",
    "date",
    "genre",
    "track",
    "disc",
    "composer",
    "comment",
    "bpm",
    "grouping",
    "copyright",
    "publisher",
    "encoded_by",
}

CONVERSION_FORMATS = {
    "mp3": ["-codec:a", "libmp3lame", "-b:a", "320k"],
    "wav": ["-codec:a", "pcm_s16le"],
    "m4a": ["-codec:a", "aac", "-b:a", "256k"],
    "flac": ["-codec:a", "flac"],
    "aiff": ["-codec:a", "pcm_s16be"],
    "ogg": ["-codec:a", "libvorbis", "-q:a", "5"],
    "opus": ["-codec:a", "libopus", "-b:a", "160k"],
}


class MediaToolError(RuntimeError):
    pass


def find_executable(candidates: Sequence[str]) -> str:
    for candidate in candidates:
        if "/" in candidate:
            path = Path(candidate)
            if path.exists() and os.access(path, os.X_OK):
                return str(path)
        found = shutil.which(candidate)
        if found:
            return found
    raise MediaToolError(f"Could not find one of: {', '.join(candidates)}")


def ffprobe_path() -> str:
    return find_executable(FFPROBE_NAMES)


def ffmpeg_path() -> str:
    return find_executable(FFMPEG_NAMES)


def run_command(args: Sequence[str], timeout: int = 180) -> subprocess.CompletedProcess[str]:
    completed = subprocess.run(
        list(args),
        text=True,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        timeout=timeout,
    )
    if completed.returncode != 0:
        detail = completed.stderr.strip() or completed.stdout.strip() or "command failed"
        raise MediaToolError(detail)
    return completed


def read_audio_file(path: Path) -> AudioFile:
    try:
        completed = run_command(
            [
                ffprobe_path(),
                "-v",
                "quiet",
                "-print_format",
                "json",
                "-show_format",
                "-show_streams",
                str(path),
            ],
            timeout=60,
        )
        data = json.loads(completed.stdout or "{}")
        fmt = data.get("format", {})
        streams = data.get("streams", [])
        tags = normalize_tags(fmt.get("tags", {}))
        audio_stream = next((stream for stream in streams if stream.get("codec_type") == "audio"), {})
        duration_seconds = float(fmt.get("duration") or audio_stream.get("duration") or 0)
        bitrate = fmt.get("bit_rate") or audio_stream.get("bit_rate") or ""
        sample_rate = audio_stream.get("sample_rate") or ""
        codec = audio_stream.get("codec_name") or fmt.get("format_name") or ""
        has_cover = any(stream.get("disposition", {}).get("attached_pic") == 1 for stream in streams)
        technical = {
            "duration_seconds": duration_seconds,
            "duration": format_duration(duration_seconds),
            "bitrate": format_bitrate(bitrate),
            "sample_rate": sample_rate,
            "codec": codec,
            "format": fmt.get("format_name", ""),
            "size": fmt.get("size", ""),
            "cover": "yes" if has_cover else "",
        }
        for field_name in COMMON_FIELDS:
            tags.setdefault(field_name, "")
        return AudioFile(path=path, tags=tags, technical=technical, has_cover=has_cover)
    except Exception as exc:
        return AudioFile(path=path, error=str(exc))


def read_many(paths: Iterable[Path]) -> List[AudioFile]:
    return [read_audio_file(path) for path in paths]


def format_duration(value: float) -> str:
    if not value:
        return ""
    seconds = int(round(value))
    hours, remainder = divmod(seconds, 3600)
    minutes, seconds = divmod(remainder, 60)
    if hours:
        return f"{hours:d}:{minutes:02d}:{seconds:02d}"
    return f"{minutes:d}:{seconds:02d}"


def format_bitrate(value: object) -> str:
    try:
        number = int(str(value))
    except (TypeError, ValueError):
        return ""
    return f"{number // 1000} kbps" if number else ""


def _temp_output_for(path: Path) -> Path:
    handle = tempfile.NamedTemporaryFile(
        prefix=f".{path.stem}.tagforge.",
        suffix=path.suffix,
        dir=str(path.parent),
        delete=False,
    )
    handle.close()
    return Path(handle.name)


def _streams_for(path: Path) -> List[Dict[str, object]]:
    completed = run_command(
        [
            ffprobe_path(),
            "-v",
            "quiet",
            "-print_format",
            "json",
            "-show_streams",
            str(path),
        ],
        timeout=60,
    )
    data = json.loads(completed.stdout or "{}")
    return list(data.get("streams", []))


def _ensure_cover_operation_safe(path: Path) -> None:
    for stream in _streams_for(path):
        if stream.get("codec_type") == "video" and stream.get("disposition", {}).get("attached_pic") != 1:
            raise MediaToolError(
                f"Refusing cover operation on {path.name} because it contains a normal video stream. "
                "This app only rewrites attached-picture cover streams."
            )


def rewrite_metadata(path: Path, tags: Mapping[str, str], remove_missing_common: bool = False) -> None:
    output = _temp_output_for(path)
    metadata_args: List[str] = []
    keys = set(tags.keys())
    if remove_missing_common:
        keys |= WRITE_METADATA_FIELDS
    for key in sorted(keys):
        if key not in WRITE_METADATA_FIELDS and not key:
            continue
        value = tags.get(key, "")
        metadata_args.extend(["-metadata", f"{key}={value}"])
    args = [
        ffmpeg_path(),
        "-v",
        "error",
        "-y",
        "-i",
        str(path),
        "-map",
        "0",
        "-map_metadata",
        "0",
        "-c",
        "copy",
        *metadata_args,
    ]
    if path.suffix.lower() == ".mp3":
        args.extend(["-id3v2_version", "3"])
    args.append(str(output))
    try:
        run_command(args)
        shutil.copystat(path, output, follow_symlinks=True)
        os.replace(output, path)
    except Exception:
        output.unlink(missing_ok=True)
        raise


def save_audio(audio: AudioFile, remove_missing_common: bool = False) -> None:
    rewrite_metadata(audio.path, audio.tags, remove_missing_common=remove_missing_common)
    refreshed = read_audio_file(audio.path)
    audio.tags = refreshed.tags
    audio.technical = refreshed.technical
    audio.has_cover = refreshed.has_cover
    audio.error = refreshed.error
    audio.dirty = False


def save_many(files: Iterable[AudioFile], remove_missing_common: bool = False) -> int:
    count = 0
    for audio in files:
        if audio.dirty:
            save_audio(audio, remove_missing_common=remove_missing_common)
            count += 1
    return count


def rename_audio_file(audio: AudioFile, destination: Path) -> Path:
    destination.parent.mkdir(parents=True, exist_ok=True)
    if destination.exists() and destination.resolve() != audio.path.resolve():
        raise MediaToolError(f"Destination already exists: {destination}")
    old = audio.path
    old.rename(destination)
    audio.path = destination
    return old


def conversion_output_path(path: Path, target_format: str) -> Path:
    extension = target_format.lower().lstrip(".")
    direct = path.with_suffix(f".{extension}")
    if path.suffix.lower().lstrip(".") != extension and not direct.exists():
        return direct
    counter = 1
    while True:
        suffix = "converted" if counter == 1 else f"converted {counter}"
        candidate = path.with_name(f"{path.stem} ({suffix}).{extension}")
        if not candidate.exists():
            return candidate
        counter += 1


def convert_audio_file(path: Path, target_format: str) -> Path:
    extension = target_format.lower().lstrip(".")
    codec_args = CONVERSION_FORMATS.get(extension)
    if codec_args is None:
        raise MediaToolError(f"Unsupported conversion format: {target_format}")
    output = conversion_output_path(path, extension)
    args = [
        ffmpeg_path(),
        "-v",
        "error",
        "-y",
        "-i",
        str(path),
        "-map",
        "0:a:0",
        "-map_metadata",
        "0",
        "-vn",
        *codec_args,
    ]
    if extension == "mp3":
        args.extend(["-id3v2_version", "3"])
    elif extension == "m4a":
        args.extend(["-movflags", "use_metadata_tags"])
    args.append(str(output))
    try:
        run_command(args, timeout=600)
    except Exception:
        output.unlink(missing_ok=True)
        raise
    return output


def extract_cover(path: Path, destination: Path) -> None:
    args = [
        ffmpeg_path(),
        "-v",
        "error",
        "-y",
        "-i",
        str(path),
        "-map",
        "0:v:0",
        "-frames:v",
        "1",
        str(destination),
    ]
    run_command(args, timeout=60)


def remove_cover(path: Path) -> None:
    _ensure_cover_operation_safe(path)
    output = _temp_output_for(path)
    args = [
        ffmpeg_path(),
        "-v",
        "error",
        "-y",
        "-i",
        str(path),
        "-map",
        "0",
        "-map",
        "-0:v",
        "-map_metadata",
        "0",
        "-c",
        "copy",
        str(output),
    ]
    try:
        run_command(args)
        shutil.copystat(path, output, follow_symlinks=True)
        os.replace(output, path)
    except Exception:
        output.unlink(missing_ok=True)
        raise


def replace_cover(path: Path, image_path: Path) -> None:
    _ensure_cover_operation_safe(path)
    without_cover = _temp_output_for(path)
    output = _temp_output_for(path)
    try:
        run_command(
            [
                ffmpeg_path(),
                "-v",
                "error",
                "-y",
                "-i",
                str(path),
                "-map",
                "0",
                "-map",
                "-0:v",
                "-map_metadata",
                "0",
                "-c",
                "copy",
                str(without_cover),
            ]
        )
        run_command(
            [
                ffmpeg_path(),
                "-v",
                "error",
                "-y",
                "-i",
                str(without_cover),
                "-i",
                str(image_path),
                "-map",
                "0",
                "-map",
                "1:v:0",
                "-map_metadata",
                "0",
                "-c",
                "copy",
                "-disposition:v:0",
                "attached_pic",
                "-metadata:s:v",
                "title=Album cover",
                "-metadata:s:v",
                "comment=Cover (front)",
                str(output),
            ]
        )
        shutil.copystat(path, output, follow_symlinks=True)
        os.replace(output, path)
    except Exception:
        output.unlink(missing_ok=True)
        raise
    finally:
        without_cover.unlink(missing_ok=True)
