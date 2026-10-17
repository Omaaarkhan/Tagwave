from __future__ import annotations

import json
import shutil
import subprocess
import tempfile
from pathlib import Path
import sys

ROOT_DIR = Path(__file__).resolve().parents[1]
if str(ROOT_DIR) not in sys.path:
    sys.path.insert(0, str(ROOT_DIR))

from tagforge import tag_io
from tagforge.core import AudioFile, export_csv, format_to_filename, tags_from_filename


def run(args: list[str]) -> None:
    completed = subprocess.run(args, text=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    if completed.returncode != 0:
        raise RuntimeError(completed.stderr.strip() or completed.stdout.strip())


def audio_stream_bitrate(path: Path) -> str:
    completed = tag_io.run_command(
        [
            tag_io.ffprobe_path(),
            "-v",
            "quiet",
            "-print_format",
            "json",
            "-show_streams",
            str(path),
        ]
    )
    data = json.loads(completed.stdout or "{}")
    audio = next(stream for stream in data.get("streams", []) if stream.get("codec_type") == "audio")
    return str(audio.get("bit_rate", ""))


def main() -> None:
    ffmpeg = tag_io.ffmpeg_path()
    tmp = Path(tempfile.mkdtemp(prefix="tagforge-smoke-"))
    try:
        sample = tmp / "Artist - Album - 01 - Old Title.mp3"
        run(
            [
                ffmpeg,
                "-v",
                "error",
                "-y",
                "-f",
                "lavfi",
                "-i",
                "sine=frequency=440:duration=1",
                "-q:a",
                "9",
                str(sample),
            ]
        )

        parsed = tags_from_filename(sample, "%artist% - %album% - %track% - %title%")
        assert parsed["artist"] == "Artist"
        assert parsed["album"] == "Album"
        assert parsed["track"] == "01"
        assert parsed["title"] == "Old Title"

        tag_io.rewrite_metadata(
            sample,
            {
                "title": "Smoke Title",
                "artist": "Smoke Artist",
                "album": "Smoke Album",
                "track": "01",
                "date": "2026",
                "genre": "Test",
            },
        )
        audio = tag_io.read_audio_file(sample)
        assert audio.tags["title"] == "Smoke Title"
        assert audio.tags["artist"] == "Smoke Artist"
        assert audio.tags["album"] == "Smoke Album"

        converted = tag_io.convert_audio_file(sample, "wav")
        converted_audio = tag_io.read_audio_file(converted)
        assert converted.exists()
        assert converted.suffix == ".wav"
        assert converted_audio.technical["codec"] == "pcm_s16le"

        converted_mp3 = tag_io.convert_audio_file(converted, "mp3")
        converted_mp3_audio = tag_io.read_audio_file(converted_mp3)
        assert converted_mp3.exists()
        assert converted_mp3.suffix == ".mp3"
        assert converted_mp3_audio.technical["codec"] == "mp3"
        assert audio_stream_bitrate(converted_mp3) == "320000"

        renamed_target = format_to_filename(AudioFile(path=sample, tags=audio.tags), "%artist%/%album%/$num(%track%,2) - %title%")
        assert renamed_target.name == "01 - Smoke Title.mp3"
        assert renamed_target.parent.name == "Smoke Album"

        export_path = tmp / "export.csv"
        export_csv([audio], ["filename", "title", "artist", "album"], export_path)
        assert "Smoke Title" in export_path.read_text(encoding="utf-8")

        print(f"Smoke test passed in {tmp}")
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


if __name__ == "__main__":
    main()
