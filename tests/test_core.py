from pathlib import Path
import tempfile
import unittest

from tagforge.core import (
    AudioFile,
    case_convert,
    compile_filename_pattern,
    format_to_filename,
    parse_key_value_text,
    render_format,
    replace_text,
    safe_filename,
    tags_from_filename,
)
from tagforge.tag_io import conversion_output_path


class CoreTests(unittest.TestCase):
    def test_render_format_supports_placeholders_and_basic_functions(self) -> None:
        tags = {"artist": "Miles Davis", "album": "kind of blue", "track": "7"}
        self.assertEqual(
            render_format("%artist%/$title(%album%)/$num(%track%,3)", tags),
            "Miles Davis/Kind Of Blue/007",
        )

    def test_filename_pattern_imports_tags(self) -> None:
        path = Path("Miles Davis - Kind of Blue - 01 - So What.flac")
        tags = tags_from_filename(path, "%artist% - %album% - %track% - %title%")
        self.assertEqual(tags["artist"], "Miles Davis")
        self.assertEqual(tags["album"], "Kind of Blue")
        self.assertEqual(tags["track"], "01")
        self.assertEqual(tags["title"], "So What")

    def test_format_to_filename_sanitizes_parts(self) -> None:
        audio = AudioFile(Path("/tmp/source.mp3"), tags={"artist": "AC/DC", "album": "A:B", "track": "1", "title": "T/1"})
        target = format_to_filename(audio, "%artist%/%album%/$num(%track%,2) - %title%")
        self.assertEqual(target, Path("/tmp/AC_DC/A_B/01 - T_1.mp3"))

    def test_replace_and_case_conversion_mark_dirty(self) -> None:
        audio = AudioFile(Path("x.mp3"), tags={"title": "hello_world"})
        changed = replace_text([audio], ["title"], "_", " ")
        self.assertEqual(changed, 1)
        changed = case_convert([audio], ["title"], "title")
        self.assertEqual(changed, 1)
        self.assertEqual(audio.tags["title"], "Hello World")
        self.assertTrue(audio.dirty)

    def test_key_value_parse(self) -> None:
        self.assertEqual(parse_key_value_text("Title=Blue\nAlbum Artist: Someone"), {"title": "Blue", "album_artist": "Someone"})

    def test_conversion_output_path_avoids_overwriting(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            source = Path(directory) / "track.wav"
            source.write_text("source", encoding="utf-8")
            self.assertEqual(conversion_output_path(source, "mp3"), Path(directory) / "track.mp3")
            (Path(directory) / "track.mp3").write_text("existing", encoding="utf-8")
            self.assertEqual(conversion_output_path(source, "mp3"), Path(directory) / "track (converted).mp3")
            self.assertEqual(conversion_output_path(source, "wav"), Path(directory) / "track (converted).wav")


if __name__ == "__main__":
    unittest.main()
