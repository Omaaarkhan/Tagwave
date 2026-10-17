from __future__ import annotations

import csv
import html
import json
import os
import re
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any, Dict, Iterable, List, Mapping, MutableMapping, Optional, Sequence


APP_NAME = "TagForge"
KEEP_VALUE = "<keep>"

SUPPORTED_EXTENSIONS = {
    ".mp3",
    ".mp4",
    ".m4a",
    ".m4b",
    ".m4v",
    ".mka",
    ".mkv",
    ".flac",
    ".ogg",
    ".oga",
    ".opus",
    ".aif",
    ".aiff",
    ".dsf",
    ".mpc",
    ".wv",
    ".wav",
    ".webm",
    ".wma",
}

COMMON_FIELDS = [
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
]

DEFAULT_COLUMNS = [
    "filename",
    "title",
    "artist",
    "album",
    "album_artist",
    "track",
    "disc",
    "date",
    "genre",
    "duration",
    "codec",
    "bitrate",
    "sample_rate",
    "path",
]

TAG_SYNONYMS = {
    "albumartist": "album_artist",
    "album artist": "album_artist",
    "album_artist": "album_artist",
    "date": "date",
    "year": "date",
    "tracknumber": "track",
    "track": "track",
    "discnumber": "disc",
    "disk": "disc",
    "disc": "disc",
    "description": "comment",
    "comments": "comment",
    "comment": "comment",
    "encodedby": "encoded_by",
    "encoded_by": "encoded_by",
    "tbpm": "bpm",
    "bpm": "bpm",
}

FIELD_LABELS = {
    "album_artist": "album artist",
    "encoded_by": "encoded by",
}

INVALID_FILENAME_CHARS = re.compile(r'[/:\\*\?"<>\|\x00-\x1f]')
PLACEHOLDER_RE = re.compile(r"%([A-Za-z0-9_ .-]+)%")


def normalize_tag_key(key: str) -> str:
    collapsed = key.strip().lower().replace("-", "_")
    collapsed = re.sub(r"\s+", "_", collapsed)
    return TAG_SYNONYMS.get(collapsed, collapsed)


def display_field_name(field: str) -> str:
    return FIELD_LABELS.get(field, field.replace("_", " "))


def is_supported_audio(path: os.PathLike[str] | str) -> bool:
    return Path(path).suffix.lower() in SUPPORTED_EXTENSIONS


def scan_audio_files(paths: Iterable[os.PathLike[str] | str], recursive: bool = True) -> List[Path]:
    found: List[Path] = []
    for raw in paths:
        path = Path(raw).expanduser()
        if path.is_file():
            if is_supported_audio(path):
                found.append(path)
            continue
        if path.is_dir():
            iterator = path.rglob("*") if recursive else path.iterdir()
            for child in iterator:
                if child.is_file() and is_supported_audio(child):
                    found.append(child)
    return sorted(dict.fromkeys(found), key=lambda p: str(p).casefold())


def safe_filename(value: str, replacement: str = "_") -> str:
    cleaned = INVALID_FILENAME_CHARS.sub(replacement, value)
    cleaned = re.sub(r"\s+", " ", cleaned).strip()
    cleaned = cleaned.strip(".")
    return cleaned or "untitled"


def coerce_text(value: Any) -> str:
    if value is None:
        return ""
    if isinstance(value, list):
        return "; ".join(str(item) for item in value if item is not None)
    return str(value)


def normalize_tags(tags: Mapping[str, Any]) -> Dict[str, str]:
    normalized: Dict[str, str] = {}
    for raw_key, raw_value in tags.items():
        key = normalize_tag_key(str(raw_key))
        value = coerce_text(raw_value)
        if value:
            normalized[key] = value
    return normalized


@dataclass
class AudioFile:
    path: Path
    tags: Dict[str, str] = field(default_factory=dict)
    technical: Dict[str, Any] = field(default_factory=dict)
    has_cover: bool = False
    dirty: bool = False
    error: str = ""

    @property
    def filename(self) -> str:
        return self.path.name

    def value(self, column: str) -> str:
        if column == "filename":
            return self.filename
        if column == "path":
            return str(self.path)
        if column in self.tags:
            return self.tags.get(column, "")
        value = self.technical.get(column, "")
        return coerce_text(value)

    def common_tag_dict(self) -> Dict[str, str]:
        return {field_name: self.tags.get(field_name, "") for field_name in COMMON_FIELDS}


def selected_common_value(files: Sequence[AudioFile], field_name: str) -> str:
    values = {file.tags.get(field_name, "") for file in files}
    if not values:
        return ""
    if len(values) == 1:
        return next(iter(values))
    return KEEP_VALUE


def apply_field_updates(files: Sequence[AudioFile], updates: Mapping[str, str]) -> None:
    for audio in files:
        for key, value in updates.items():
            normalized_key = normalize_tag_key(key)
            if value == KEEP_VALUE:
                continue
            if value == "":
                audio.tags.pop(normalized_key, None)
            else:
                audio.tags[normalized_key] = value
            audio.dirty = True


def _split_args(text: str) -> List[str]:
    args: List[str] = []
    current: List[str] = []
    depth = 0
    quote: Optional[str] = None
    escape = False
    for char in text:
        if escape:
            current.append(char)
            escape = False
            continue
        if char == "\\":
            escape = True
            current.append(char)
            continue
        if quote:
            current.append(char)
            if char == quote:
                quote = None
            continue
        if char in {"'", '"'}:
            quote = char
            current.append(char)
            continue
        if char == "(":
            depth += 1
            current.append(char)
            continue
        if char == ")":
            depth = max(0, depth - 1)
            current.append(char)
            continue
        if char == "," and depth == 0:
            args.append("".join(current).strip())
            current = []
            continue
        current.append(char)
    args.append("".join(current).strip())
    return args


def _strip_quotes(value: str) -> str:
    if len(value) >= 2 and value[0] == value[-1] and value[0] in {"'", '"'}:
        return value[1:-1]
    return value


def render_format(format_string: str, tags: Mapping[str, Any], path: Optional[Path] = None) -> str:
    context: Dict[str, str] = {normalize_tag_key(k): coerce_text(v) for k, v in tags.items()}
    if path is not None:
        context.update(
            {
                "filename": path.name,
                "_filename": path.stem,
                "_extension": path.suffix.lstrip("."),
                "_path": str(path),
                "_directory": str(path.parent),
            }
        )

    def replace_placeholders(value: str) -> str:
        return PLACEHOLDER_RE.sub(lambda m: context.get(normalize_tag_key(m.group(1)), ""), value)

    def eval_functions(value: str) -> str:
        pattern = re.compile(r"\$(upper|lower|title|num|replace)\(([^()]*)\)")
        previous = None
        result = value
        guard = 0
        while previous != result and guard < 20:
            previous = result
            guard += 1

            def repl(match: re.Match[str]) -> str:
                func = match.group(1)
                args = [_strip_quotes(replace_placeholders(arg.strip())) for arg in _split_args(match.group(2))]
                if func == "upper" and args:
                    return args[0].upper()
                if func == "lower" and args:
                    return args[0].lower()
                if func == "title" and args:
                    return args[0].title()
                if func == "num" and args:
                    width = int(args[1]) if len(args) > 1 and args[1].isdigit() else 2
                    first_number = re.search(r"\d+", args[0])
                    return first_number.group(0).zfill(width) if first_number else ""
                if func == "replace" and len(args) >= 3:
                    return args[0].replace(args[1], args[2])
                return match.group(0)

            result = pattern.sub(repl, result)
        return result

    return eval_functions(replace_placeholders(format_string))


def format_to_filename(audio: AudioFile, format_string: str) -> Path:
    # Treat slashes in the format string as intentional directory separators,
    # while slashes produced by tag values are sanitized inside each segment.
    rendered_parts = [
        safe_filename(render_format(part, audio.tags, audio.path))
        for part in format_string.split("/")
        if part not in {"", "."}
    ]
    relative = Path(*rendered_parts) if rendered_parts else Path(safe_filename(audio.path.stem))
    if relative.suffix:
        return audio.path.parent / relative
    return audio.path.parent / relative.with_suffix(audio.path.suffix)


def compile_filename_pattern(pattern: str) -> re.Pattern[str]:
    regex_parts: List[str] = []
    position = 0
    used: Dict[str, int] = {}
    for match in PLACEHOLDER_RE.finditer(pattern):
        regex_parts.append(re.escape(pattern[position : match.start()]))
        field_name = normalize_tag_key(match.group(1))
        used[field_name] = used.get(field_name, 0) + 1
        group_name = field_name if used[field_name] == 1 else f"{field_name}_{used[field_name]}"
        regex_parts.append(f"(?P<{group_name}>.*?)")
        position = match.end()
    regex_parts.append(re.escape(pattern[position:]))
    return re.compile("^" + "".join(regex_parts) + "$")


def tags_from_filename(path: Path, pattern: str) -> Dict[str, str]:
    source = path.stem
    compiled = compile_filename_pattern(pattern)
    match = compiled.match(source)
    if not match:
        return {}
    result: Dict[str, str] = {}
    for key, value in match.groupdict().items():
        base_key = re.sub(r"_\d+$", "", key)
        if value:
            result[normalize_tag_key(base_key)] = value.strip()
    return result


def replace_text(files: Sequence[AudioFile], fields: Sequence[str], find: str, replacement: str, regex: bool = False) -> int:
    changed = 0
    for audio in files:
        for field_name in fields:
            field_name = normalize_tag_key(field_name)
            old = audio.tags.get(field_name, "")
            if not old:
                continue
            new = re.sub(find, replacement, old) if regex else old.replace(find, replacement)
            if new != old:
                audio.tags[field_name] = new
                audio.dirty = True
                changed += 1
    return changed


def case_convert(files: Sequence[AudioFile], fields: Sequence[str], mode: str) -> int:
    changed = 0
    for audio in files:
        for field_name in fields:
            field_name = normalize_tag_key(field_name)
            old = audio.tags.get(field_name, "")
            if mode == "upper":
                new = old.upper()
            elif mode == "lower":
                new = old.lower()
            elif mode == "sentence":
                new = old[:1].upper() + old[1:].lower() if old else old
            else:
                new = old.title()
            if new != old:
                audio.tags[field_name] = new
                audio.dirty = True
                changed += 1
    return changed


def auto_number(files: Sequence[AudioFile], start: int = 1, width: int = 2, disc: Optional[str] = None) -> None:
    for offset, audio in enumerate(files):
        audio.tags["track"] = str(start + offset).zfill(width)
        if disc is not None:
            audio.tags["disc"] = disc
        audio.dirty = True


def export_rows(files: Sequence[AudioFile], columns: Sequence[str]) -> List[Dict[str, str]]:
    rows: List[Dict[str, str]] = []
    for audio in files:
        rows.append({column: audio.value(column) for column in columns})
    return rows


def export_csv(files: Sequence[AudioFile], columns: Sequence[str], destination: Path) -> None:
    rows = export_rows(files, columns)
    with destination.open("w", encoding="utf-8", newline="") as handle:
        writer = csv.DictWriter(handle, fieldnames=list(columns))
        writer.writeheader()
        writer.writerows(rows)


def export_json(files: Sequence[AudioFile], columns: Sequence[str], destination: Path) -> None:
    with destination.open("w", encoding="utf-8") as handle:
        json.dump(export_rows(files, columns), handle, ensure_ascii=False, indent=2)


def export_html(files: Sequence[AudioFile], columns: Sequence[str], destination: Path) -> None:
    rows = export_rows(files, columns)
    lines = [
        "<!doctype html>",
        "<meta charset='utf-8'>",
        "<title>TagForge Export</title>",
        "<style>body{font:14px -apple-system,BlinkMacSystemFont,sans-serif;margin:24px}table{border-collapse:collapse;width:100%}th,td{border:1px solid #ddd;padding:6px 8px;text-align:left}th{background:#f4f4f4}</style>",
        "<table>",
        "<thead><tr>" + "".join(f"<th>{html.escape(display_field_name(col))}</th>" for col in columns) + "</tr></thead>",
        "<tbody>",
    ]
    for row in rows:
        lines.append("<tr>" + "".join(f"<td>{html.escape(row.get(col, ''))}</td>" for col in columns) + "</tr>")
    lines.extend(["</tbody>", "</table>"])
    destination.write_text("\n".join(lines), encoding="utf-8")


def write_m3u(files: Sequence[AudioFile], destination: Path, relative: bool = True) -> None:
    base = destination.parent
    lines = ["#EXTM3U"]
    for audio in files:
        title = audio.tags.get("title") or audio.path.stem
        artist = audio.tags.get("artist")
        duration = int(float(audio.technical.get("duration_seconds", 0) or 0))
        ext_title = f"{artist} - {title}" if artist else title
        lines.append(f"#EXTINF:{duration},{ext_title}")
        if relative:
            try:
                lines.append(os.path.relpath(audio.path, base))
            except ValueError:
                lines.append(str(audio.path))
        else:
            lines.append(str(audio.path))
    destination.write_text("\n".join(lines) + "\n", encoding="utf-8")


def read_playlist(path: Path) -> List[Path]:
    base = path.parent
    result: List[Path] = []
    for raw_line in path.read_text(encoding="utf-8", errors="ignore").splitlines():
        line = raw_line.strip()
        if not line or line.startswith("#"):
            continue
        item = Path(line)
        if not item.is_absolute():
            item = base / item
        if item.exists() and is_supported_audio(item):
            result.append(item)
    return result


def parse_key_value_text(text: str) -> Dict[str, str]:
    updates: Dict[str, str] = {}
    for raw_line in text.splitlines():
        line = raw_line.strip()
        if not line or line.startswith("#"):
            continue
        if "=" in line:
            key, value = line.split("=", 1)
        elif ":" in line:
            key, value = line.split(":", 1)
        else:
            continue
        updates[normalize_tag_key(key)] = value.strip()
    return updates


def tags_to_key_value_text(tags: Mapping[str, str]) -> str:
    return "\n".join(f"{key}={value}" for key, value in sorted(tags.items()))


def import_csv_updates(path: Path, audio_by_path: Mapping[str, AudioFile]) -> int:
    changed = 0
    with path.open("r", encoding="utf-8-sig", newline="") as handle:
        reader = csv.DictReader(handle)
        for row in reader:
            raw_path = row.get("path") or row.get("filename") or row.get("file")
            if not raw_path:
                continue
            audio = audio_by_path.get(str(Path(raw_path).expanduser())) or audio_by_path.get(raw_path)
            if audio is None:
                continue
            for key, value in row.items():
                if key in {"path", "filename", "file"} or value is None:
                    continue
                normalized_key = normalize_tag_key(key)
                if value == "":
                    audio.tags.pop(normalized_key, None)
                else:
                    audio.tags[normalized_key] = value
                audio.dirty = True
            changed += 1
    return changed
