from __future__ import annotations

import json
import os
import subprocess
import tempfile
import threading
import urllib.error
import urllib.parse
import urllib.request
import webbrowser
from pathlib import Path
from typing import Any, Callable, Dict, Iterable, List, Optional, Sequence

import tkinter as tk
from tkinter import filedialog, messagebox, simpledialog, ttk

from . import tag_io
from .core import (
    APP_NAME,
    COMMON_FIELDS,
    DEFAULT_COLUMNS,
    KEEP_VALUE,
    AudioFile,
    apply_field_updates,
    auto_number,
    case_convert,
    display_field_name,
    export_csv,
    export_html,
    export_json,
    format_to_filename,
    import_csv_updates,
    parse_key_value_text,
    read_playlist,
    replace_text,
    render_format,
    scan_audio_files,
    selected_common_value,
    tags_from_filename,
    tags_to_key_value_text,
    write_m3u,
)


CONFIG_DIR = Path.home() / "Library" / "Application Support" / APP_NAME
SETTINGS_FILE = CONFIG_DIR / "settings.json"
ACTIONS_FILE = CONFIG_DIR / "actions.json"
USER_AGENT = "Tagwave-legacy/1.0 (+https://github.com/Omaaarkhan/Tagwave)"


DEFAULT_ACTION_GROUPS = [
    {
        "name": "Cleanup#Title Case Essentials",
        "enabled": True,
        "actions": [
            {"type": "case", "fields": ["title", "artist", "album"], "mode": "title"},
            {"type": "replace", "fields": ["title", "artist", "album"], "find": "_", "replace": " "},
        ],
    },
    {
        "name": "Filesystem#Rename Artist Album Track Title",
        "enabled": False,
        "actions": [{"type": "tag_to_filename", "format": "%artist%/%album%/$num(%track%,2) - %title%"}],
    },
]


class Settings:
    def __init__(self) -> None:
        self.data: Dict[str, Any] = {
            "recursive": True,
            "columns": DEFAULT_COLUMNS,
            "discogs_token": "",
            "last_folder": str(Path.home() / "Music"),
        }
        self.load()

    def load(self) -> None:
        if SETTINGS_FILE.exists():
            try:
                self.data.update(json.loads(SETTINGS_FILE.read_text(encoding="utf-8")))
            except Exception:
                pass

    def save(self) -> None:
        CONFIG_DIR.mkdir(parents=True, exist_ok=True)
        SETTINGS_FILE.write_text(json.dumps(self.data, indent=2), encoding="utf-8")

    def get(self, key: str, default: Any = None) -> Any:
        return self.data.get(key, default)

    def set(self, key: str, value: Any) -> None:
        self.data[key] = value
        self.save()


def load_action_groups() -> List[Dict[str, Any]]:
    if ACTIONS_FILE.exists():
        try:
            loaded = json.loads(ACTIONS_FILE.read_text(encoding="utf-8"))
            if isinstance(loaded, list):
                return loaded
        except Exception:
            pass
    return DEFAULT_ACTION_GROUPS.copy()


def save_action_groups(groups: List[Dict[str, Any]]) -> None:
    CONFIG_DIR.mkdir(parents=True, exist_ok=True)
    ACTIONS_FILE.write_text(json.dumps(groups, indent=2), encoding="utf-8")


class Busy:
    def __init__(self, app: "TagForgeApp", text: str) -> None:
        self.app = app
        self.text = text

    def __enter__(self) -> None:
        self.app.set_status(self.text)
        self.app.root.config(cursor="watch")
        self.app.root.update_idletasks()

    def __exit__(self, *_: object) -> None:
        self.app.root.config(cursor="")
        self.app.set_status("Ready")


class TagForgeApp:
    def __init__(self, root: tk.Tk) -> None:
        self.root = root
        self.settings = Settings()
        self.action_groups = load_action_groups()
        self.files: List[AudioFile] = []
        self.filtered_files: List[AudioFile] = []
        self.sort_column = "filename"
        self.sort_reverse = False
        self.columns: List[str] = list(self.settings.get("columns", DEFAULT_COLUMNS))
        self.recursive_var = tk.BooleanVar(value=bool(self.settings.get("recursive", True)))
        self.filter_var = tk.StringVar()
        self.status_var = tk.StringVar(value="Ready")
        self.cover_image: Optional[tk.PhotoImage] = None
        self.tag_entries: Dict[str, ttk.Entry] = {}
        self._edit_entry: Optional[ttk.Entry] = None

        root.title(APP_NAME)
        root.geometry("1240x760")
        root.minsize(980, 620)
        root.protocol("WM_DELETE_WINDOW", self.quit)
        self.build_menu()
        self.build_layout()
        self.bind_shortcuts()
        self.check_tools()

    def check_tools(self) -> None:
        try:
            ffmpeg = tag_io.ffmpeg_path()
            ffprobe = tag_io.ffprobe_path()
            self.log(f"Using ffmpeg: {ffmpeg}")
            self.log(f"Using ffprobe: {ffprobe}")
        except Exception as exc:
            messagebox.showwarning(
                "ffmpeg not found",
                f"{APP_NAME} needs ffmpeg and ffprobe for audio metadata operations.\n\n{exc}",
            )

    def build_menu(self) -> None:
        menubar = tk.Menu(self.root)
        file_menu = tk.Menu(menubar, tearoff=False)
        file_menu.add_command(label="Open Folder...", accelerator="Cmd+O", command=self.open_folder)
        file_menu.add_command(label="Open Files...", accelerator="Cmd+Shift+O", command=self.open_files)
        file_menu.add_command(label="Open Playlist...", command=self.open_playlist)
        file_menu.add_checkbutton(label="Include Subfolders", variable=self.recursive_var, command=self.save_recursive_setting)
        file_menu.add_separator()
        file_menu.add_command(label="Reload", accelerator="Cmd+R", command=self.reload_files)
        file_menu.add_command(label="Save Selected Tags", accelerator="Cmd+S", command=self.save_selected_tags)
        file_menu.add_separator()
        file_menu.add_command(label="Import CSV Updates...", command=self.import_csv)
        file_menu.add_command(label="Export CSV...", command=lambda: self.export_selected("csv"))
        file_menu.add_command(label="Export JSON...", command=lambda: self.export_selected("json"))
        file_menu.add_command(label="Export HTML...", command=lambda: self.export_selected("html"))
        file_menu.add_command(label="Generate M3U Playlist...", command=self.generate_playlist)
        file_menu.add_separator()
        file_menu.add_command(label="Quit", accelerator="Cmd+Q", command=self.quit)
        menubar.add_cascade(label="File", menu=file_menu)

        edit_menu = tk.Menu(menubar, tearoff=False)
        edit_menu.add_command(label="Select All", accelerator="Cmd+A", command=self.select_all)
        edit_menu.add_command(label="Invert Selection", command=self.invert_selection)
        edit_menu.add_separator()
        edit_menu.add_command(label="Extended Tags...", command=self.edit_extended_tags)
        edit_menu.add_command(label="Custom Columns...", command=self.customize_columns)
        menubar.add_cascade(label="Edit", menu=edit_menu)

        convert_menu = tk.Menu(menubar, tearoff=False)
        convert_menu.add_command(label="Tag -> Filename...", command=self.tag_to_filename_dialog)
        convert_menu.add_command(label="Filename -> Tag...", command=self.filename_to_tag_dialog)
        convert_menu.add_command(label="Tag -> Tag...", command=self.tag_to_tag_dialog)
        convert_menu.add_command(label="Auto Numbering...", command=self.auto_number_dialog)
        convert_menu.add_separator()
        convert_menu.add_command(label="Replace Text...", command=self.replace_text_dialog)
        convert_menu.add_command(label="Case Conversion...", command=self.case_conversion_dialog)
        menubar.add_cascade(label="Convert", menu=convert_menu)

        actions_menu = tk.Menu(menubar, tearoff=False)
        actions_menu.add_command(label="Actions...", command=self.manage_actions)
        actions_menu.add_command(label="Actions (Quick)...", command=self.quick_action_dialog)
        actions_menu.add_separator()
        for group in self.action_groups:
            actions_menu.add_command(label=group.get("name", "Unnamed"), command=lambda g=group: self.run_action_group(g))
        menubar.add_cascade(label="Actions", menu=actions_menu)

        cover_menu = tk.Menu(menubar, tearoff=False)
        cover_menu.add_command(label="Manage Covers...", command=self.manage_covers_dialog)
        cover_menu.add_command(label="Add/Replace Cover...", command=self.add_cover)
        cover_menu.add_command(label="Extract Cover...", command=self.extract_cover)
        cover_menu.add_command(label="Remove Cover", command=self.remove_cover)
        menubar.add_cascade(label="Covers", menu=cover_menu)

        sources_menu = tk.Menu(menubar, tearoff=False)
        sources_menu.add_command(label="MusicBrainz...", command=self.musicbrainz_dialog)
        sources_menu.add_command(label="Discogs...", command=self.discogs_dialog)
        sources_menu.add_command(label="Set Discogs Token...", command=self.set_discogs_token)
        menubar.add_cascade(label="Tag Sources", menu=sources_menu)

        view_menu = tk.Menu(menubar, tearoff=False)
        view_menu.add_command(label="Quick Look", accelerator="Cmd+Y", command=self.quick_look)
        view_menu.add_command(label="Reveal in Finder", command=self.reveal_in_finder)
        view_menu.add_command(label="Open File", command=self.open_selected_file)
        view_menu.add_separator()
        view_menu.add_command(label="Clear Filter", command=lambda: self.filter_var.set(""))
        menubar.add_cascade(label="View", menu=view_menu)

        help_menu = tk.Menu(menubar, tearoff=False)
        help_menu.add_command(label="About TagForge", command=self.about)
        help_menu.add_command(label="Open Feature Coverage", command=self.open_feature_coverage)
        menubar.add_cascade(label="Help", menu=help_menu)

        self.root.config(menu=menubar)

    def rebuild_actions_menu(self) -> None:
        self.build_menu()

    def build_layout(self) -> None:
        outer = ttk.Frame(self.root, padding=8)
        outer.pack(fill=tk.BOTH, expand=True)

        toolbar = ttk.Frame(outer)
        toolbar.pack(fill=tk.X, pady=(0, 8))
        ttk.Button(toolbar, text="Open Folder", command=self.open_folder).pack(side=tk.LEFT)
        ttk.Button(toolbar, text="Save", command=self.save_selected_tags).pack(side=tk.LEFT, padx=(6, 0))
        ttk.Button(toolbar, text="Tag -> Filename", command=self.tag_to_filename_dialog).pack(side=tk.LEFT, padx=(6, 0))
        ttk.Button(toolbar, text="Actions", command=self.manage_actions).pack(side=tk.LEFT, padx=(6, 0))
        ttk.Label(toolbar, text="Filter").pack(side=tk.LEFT, padx=(18, 6))
        filter_entry = ttk.Entry(toolbar, textvariable=self.filter_var, width=36)
        filter_entry.pack(side=tk.LEFT)
        self.filter_var.trace_add("write", lambda *_: self.apply_filter())
        ttk.Checkbutton(toolbar, text="Subfolders", variable=self.recursive_var, command=self.save_recursive_setting).pack(side=tk.LEFT, padx=8)

        paned = ttk.PanedWindow(outer, orient=tk.HORIZONTAL)
        paned.pack(fill=tk.BOTH, expand=True)

        left = ttk.Frame(paned, width=300)
        paned.add(left, weight=0)
        right = ttk.Frame(paned)
        paned.add(right, weight=1)

        tag_frame = ttk.LabelFrame(left, text="Tag Panel", padding=8)
        tag_frame.pack(fill=tk.X)
        for row, field_name in enumerate(COMMON_FIELDS):
            label = ttk.Label(tag_frame, text=display_field_name(field_name).title())
            label.grid(row=row, column=0, sticky=tk.W, pady=2)
            entry = ttk.Entry(tag_frame, width=28)
            entry.grid(row=row, column=1, sticky=tk.EW, pady=2, padx=(8, 0))
            self.tag_entries[field_name] = entry
        tag_frame.columnconfigure(1, weight=1)
        ttk.Button(tag_frame, text="Apply to Selection", command=self.apply_panel_to_selection).grid(
            row=len(COMMON_FIELDS), column=0, columnspan=2, sticky=tk.EW, pady=(8, 0)
        )

        cover_frame = ttk.LabelFrame(left, text="Cover Art", padding=8)
        cover_frame.pack(fill=tk.X, pady=(8, 0))
        self.cover_label = ttk.Label(cover_frame, text="No cover", anchor=tk.CENTER)
        self.cover_label.pack(fill=tk.X)
        cover_buttons = ttk.Frame(cover_frame)
        cover_buttons.pack(fill=tk.X, pady=(8, 0))
        ttk.Button(cover_buttons, text="Add/Replace", command=self.add_cover).pack(side=tk.LEFT, fill=tk.X, expand=True)
        ttk.Button(cover_buttons, text="Extract", command=self.extract_cover).pack(side=tk.LEFT, fill=tk.X, expand=True, padx=4)
        ttk.Button(cover_buttons, text="Remove", command=self.remove_cover).pack(side=tk.LEFT, fill=tk.X, expand=True)

        log_frame = ttk.LabelFrame(left, text="Log", padding=6)
        log_frame.pack(fill=tk.BOTH, expand=True, pady=(8, 0))
        self.log_text = tk.Text(log_frame, height=8, wrap=tk.WORD, relief=tk.FLAT)
        self.log_text.pack(fill=tk.BOTH, expand=True)

        self.tree = ttk.Treeview(right, columns=self.columns, show="headings", selectmode="extended")
        self.tree.pack(side=tk.LEFT, fill=tk.BOTH, expand=True)
        scroll_y = ttk.Scrollbar(right, orient=tk.VERTICAL, command=self.tree.yview)
        scroll_y.pack(side=tk.RIGHT, fill=tk.Y)
        scroll_x = ttk.Scrollbar(outer, orient=tk.HORIZONTAL, command=self.tree.xview)
        scroll_x.pack(fill=tk.X)
        self.tree.configure(yscrollcommand=scroll_y.set, xscrollcommand=scroll_x.set)
        self.configure_tree_columns()
        self.tree.bind("<<TreeviewSelect>>", lambda _event: self.update_selection_panel())
        self.tree.bind("<Double-1>", self.begin_cell_edit)

        status = ttk.Label(outer, textvariable=self.status_var, anchor=tk.W)
        status.pack(fill=tk.X, pady=(6, 0))

    def bind_shortcuts(self) -> None:
        self.root.bind("<Command-o>", lambda _event: self.open_folder())
        self.root.bind("<Command-O>", lambda _event: self.open_files())
        self.root.bind("<Command-s>", lambda _event: self.save_selected_tags())
        self.root.bind("<Command-r>", lambda _event: self.reload_files())
        self.root.bind("<Command-a>", lambda _event: self.select_all())
        self.root.bind("<Command-y>", lambda _event: self.quick_look())
        self.root.bind("<Delete>", lambda _event: self.remove_selected_from_list())

    def configure_tree_columns(self) -> None:
        for column in self.columns:
            self.tree.heading(column, text=display_field_name(column).title(), command=lambda c=column: self.sort_by(c))
            width = 240 if column == "path" else 130
            if column in {"filename", "title", "artist", "album"}:
                width = 180
            self.tree.column(column, width=width, minwidth=70, stretch=column in {"path", "title", "album"})

    def save_recursive_setting(self) -> None:
        self.settings.set("recursive", bool(self.recursive_var.get()))

    def set_status(self, text: str) -> None:
        self.status_var.set(text)
        self.root.update_idletasks()

    def log(self, text: str) -> None:
        self.log_text.insert(tk.END, text + "\n")
        self.log_text.see(tk.END)

    def target_files(self, allow_all: bool = False) -> List[AudioFile]:
        selected = self.get_selected_files()
        if selected:
            return selected
        return list(self.filtered_files if allow_all else [])

    def get_selected_files(self) -> List[AudioFile]:
        selected_iids = set(self.tree.selection())
        by_path = {str(audio.path): audio for audio in self.files}
        return [by_path[iid] for iid in selected_iids if iid in by_path]

    def open_folder(self) -> None:
        initial = self.settings.get("last_folder", str(Path.home() / "Music"))
        folder = filedialog.askdirectory(initialdir=initial, title="Open music folder")
        if not folder:
            return
        self.settings.set("last_folder", folder)
        paths = scan_audio_files([folder], recursive=self.recursive_var.get())
        self.load_paths(paths)

    def open_files(self) -> None:
        paths = filedialog.askopenfilenames(title="Open audio files")
        if paths:
            self.load_paths([Path(path) for path in paths])

    def open_playlist(self) -> None:
        playlist = filedialog.askopenfilename(
            title="Open playlist",
            filetypes=[("Playlists", "*.m3u *.m3u8"), ("All files", "*.*")],
        )
        if playlist:
            self.load_paths(read_playlist(Path(playlist)))

    def load_paths(self, paths: Sequence[Path]) -> None:
        if not paths:
            messagebox.showinfo(APP_NAME, "No supported audio files found.")
            return
        self.set_status(f"Loading {len(paths)} files...")
        self.files = []
        self.filtered_files = []
        self.refresh_tree()

        def worker() -> None:
            loaded = tag_io.read_many(paths)
            self.root.after(0, lambda: self.finish_load(loaded))

        threading.Thread(target=worker, daemon=True).start()

    def finish_load(self, loaded: List[AudioFile]) -> None:
        self.files = loaded
        errors = [audio for audio in loaded if audio.error]
        self.apply_filter()
        self.log(f"Loaded {len(loaded)} files")
        for audio in errors[:8]:
            self.log(f"Read warning: {audio.path.name}: {audio.error}")
        if len(errors) > 8:
            self.log(f"...and {len(errors) - 8} more read warnings")
        self.set_status(f"{len(loaded)} files loaded")

    def reload_files(self) -> None:
        paths = [audio.path for audio in self.files if audio.path.exists()]
        if paths:
            self.load_paths(paths)

    def refresh_tree(self) -> None:
        for item in self.tree.get_children():
            self.tree.delete(item)
        for audio in self.filtered_files:
            values = [audio.value(column) for column in self.columns]
            tags = ("dirty",) if audio.dirty else ()
            self.tree.insert("", tk.END, iid=str(audio.path), values=values, tags=tags)
        self.tree.tag_configure("dirty", background="#fff5d1")

    def apply_filter(self) -> None:
        needle = self.filter_var.get().casefold().strip()
        if not needle:
            self.filtered_files = list(self.files)
        else:
            self.filtered_files = [
                audio
                for audio in self.files
                if needle in " ".join(audio.value(column) for column in self.columns).casefold()
            ]
        self.sort_current()
        self.refresh_tree()
        self.set_status(f"{len(self.filtered_files)} of {len(self.files)} files")

    def sort_by(self, column: str) -> None:
        if self.sort_column == column:
            self.sort_reverse = not self.sort_reverse
        else:
            self.sort_column = column
            self.sort_reverse = False
        self.sort_current()
        self.refresh_tree()

    def sort_current(self) -> None:
        self.filtered_files.sort(key=lambda audio: audio.value(self.sort_column).casefold(), reverse=self.sort_reverse)

    def update_tree_item(self, audio: AudioFile) -> None:
        iid = str(audio.path)
        if self.tree.exists(iid):
            self.tree.item(iid, values=[audio.value(column) for column in self.columns], tags=("dirty",) if audio.dirty else ())

    def update_selection_panel(self) -> None:
        selected = self.get_selected_files()
        for field_name, entry in self.tag_entries.items():
            entry.delete(0, tk.END)
            entry.insert(0, selected_common_value(selected, field_name) if selected else "")
        self.update_cover_preview(selected[0] if len(selected) == 1 else None)

    def update_cover_preview(self, audio: Optional[AudioFile]) -> None:
        self.cover_image = None
        if audio is None:
            self.cover_label.configure(text="Select one file", image="")
            return
        if not audio.has_cover:
            self.cover_label.configure(text="No cover", image="")
            return
        try:
            destination = Path(tempfile.gettempdir()) / f"tagforge-cover-{abs(hash(str(audio.path)))}.png"
            tag_io.extract_cover(audio.path, destination)
            self.cover_image = tk.PhotoImage(file=str(destination))
            width = self.cover_image.width()
            height = self.cover_image.height()
            if width > 220 or height > 220:
                factor = max(1, int(max(width / 220, height / 220)))
                self.cover_image = self.cover_image.subsample(factor, factor)
            self.cover_label.configure(image=self.cover_image, text="")
        except Exception:
            self.cover_label.configure(text="Cover present", image="")

    def begin_cell_edit(self, event: tk.Event[tk.Misc]) -> None:
        region = self.tree.identify_region(event.x, event.y)
        if region != "cell":
            return
        row_id = self.tree.identify_row(event.y)
        column_token = self.tree.identify_column(event.x)
        if not row_id or not column_token:
            return
        column_index = int(column_token.replace("#", "")) - 1
        if column_index < 0 or column_index >= len(self.columns):
            return
        column = self.columns[column_index]
        if column not in COMMON_FIELDS:
            return
        bbox = self.tree.bbox(row_id, column_token)
        if not bbox:
            return
        x, y, width, height = bbox
        value = self.tree.set(row_id, column)
        if self._edit_entry is not None:
            self._edit_entry.destroy()
        entry = ttk.Entry(self.tree)
        entry.insert(0, value)
        entry.select_range(0, tk.END)
        entry.place(x=x, y=y, width=width, height=height)
        entry.focus_set()
        self._edit_entry = entry

        def commit(_event: Optional[tk.Event[tk.Misc]] = None) -> None:
            audio = next((item for item in self.files if str(item.path) == row_id), None)
            if audio:
                audio.tags[column] = entry.get()
                audio.dirty = True
                self.update_tree_item(audio)
                self.update_selection_panel()
            entry.destroy()
            self._edit_entry = None

        entry.bind("<Return>", commit)
        entry.bind("<FocusOut>", commit)
        entry.bind("<Escape>", lambda _event: entry.destroy())

    def apply_panel_to_selection(self) -> None:
        selected = self.get_selected_files()
        if not selected:
            messagebox.showinfo(APP_NAME, "Select one or more files first.")
            return
        updates = {field: entry.get() for field, entry in self.tag_entries.items()}
        apply_field_updates(selected, updates)
        for audio in selected:
            self.update_tree_item(audio)
        self.log(f"Applied tag panel updates to {len(selected)} files")

    def save_selected_tags(self) -> None:
        selected = self.get_selected_files()
        if not selected:
            selected = [audio for audio in self.files if audio.dirty]
        if not selected:
            messagebox.showinfo(APP_NAME, "No selected or dirty files to save.")
            return
        self.apply_panel_to_selection() if self.get_selected_files() else None
        dirty = [audio for audio in selected if audio.dirty]
        if not dirty:
            messagebox.showinfo(APP_NAME, "No changes to save.")
            return
        failures: List[str] = []
        with Busy(self, f"Saving {len(dirty)} files..."):
            for audio in dirty:
                try:
                    tag_io.save_audio(audio)
                    self.update_tree_item(audio)
                except Exception as exc:
                    audio.error = str(exc)
                    failures.append(f"{audio.path.name}: {exc}")
        self.log(f"Saved {len(dirty) - len(failures)} files")
        if failures:
            messagebox.showwarning("Save warnings", "\n".join(failures[:8]))

    def select_all(self) -> None:
        self.tree.selection_set(self.tree.get_children())
        self.update_selection_panel()

    def invert_selection(self) -> None:
        current = set(self.tree.selection())
        all_items = set(self.tree.get_children())
        self.tree.selection_set(list(all_items - current))
        self.update_selection_panel()

    def remove_selected_from_list(self) -> None:
        selected = set(self.tree.selection())
        if not selected:
            return
        self.files = [audio for audio in self.files if str(audio.path) not in selected]
        self.apply_filter()

    def run_on_targets(self, title: str, callback: Callable[[List[AudioFile]], None], allow_all: bool = False) -> None:
        targets = self.target_files(allow_all=allow_all)
        if not targets:
            messagebox.showinfo(APP_NAME, "Select one or more files first.")
            return
        try:
            with Busy(self, title):
                callback(targets)
            for audio in targets:
                self.update_tree_item(audio)
            self.update_selection_panel()
        except Exception as exc:
            messagebox.showerror(APP_NAME, str(exc))

    def tag_to_filename_dialog(self) -> None:
        format_string = simpledialog.askstring(
            "Tag -> Filename",
            "Format string",
            initialvalue="%artist%/%album%/$num(%track%,2) - %title%",
        )
        if not format_string:
            return

        def convert(files: List[AudioFile]) -> None:
            renamed = 0
            for audio in files:
                destination = format_to_filename(audio, format_string)
                old = tag_io.rename_audio_file(audio, destination)
                renamed += 1
                self.log(f"Renamed {old.name} -> {audio.path}")
            self.apply_filter()
            self.log(f"Renamed {renamed} files")

        self.run_on_targets("Renaming files...", convert)

    def filename_to_tag_dialog(self) -> None:
        pattern = simpledialog.askstring(
            "Filename -> Tag",
            "Filename pattern",
            initialvalue="%artist% - %album% - %track% - %title%",
        )
        if not pattern:
            return

        def convert(files: List[AudioFile]) -> None:
            changed = 0
            for audio in files:
                tags = tags_from_filename(audio.path, pattern)
                if tags:
                    audio.tags.update(tags)
                    audio.dirty = True
                    changed += 1
            self.log(f"Imported tags from filenames for {changed} files")

        self.run_on_targets("Importing from filenames...", convert)

    def tag_to_tag_dialog(self) -> None:
        dialog = FieldFormatDialog(self.root, "Tag -> Tag", "Field", "Format", "comment", "%artist% - %album%")
        if not dialog.result:
            return
        field_name, format_string = dialog.result

        def convert(files: List[AudioFile]) -> None:
            for audio in files:
                audio.tags[field_name] = render_format(format_string, audio.tags, audio.path)
                audio.dirty = True
            self.log(f"Formatted {field_name} for {len(files)} files")

        self.run_on_targets("Formatting tag field...", convert)

    def auto_number_dialog(self) -> None:
        dialog = AutoNumberDialog(self.root)
        if not dialog.result:
            return
        start, width, disc = dialog.result

        def convert(files: List[AudioFile]) -> None:
            auto_number(files, start=start, width=width, disc=disc or None)
            self.log(f"Assigned track numbers to {len(files)} files")

        self.run_on_targets("Auto numbering...", convert)

    def replace_text_dialog(self) -> None:
        dialog = ReplaceDialog(self.root)
        if not dialog.result:
            return
        fields, find, replacement, regex = dialog.result

        def convert(files: List[AudioFile]) -> None:
            changed = replace_text(files, fields, find, replacement, regex=regex)
            self.log(f"Changed {changed} field values")

        self.run_on_targets("Replacing text...", convert)

    def case_conversion_dialog(self) -> None:
        dialog = CaseDialog(self.root)
        if not dialog.result:
            return
        fields, mode = dialog.result

        def convert(files: List[AudioFile]) -> None:
            changed = case_convert(files, fields, mode)
            self.log(f"Changed {changed} field values")

        self.run_on_targets("Converting case...", convert)

    def edit_extended_tags(self) -> None:
        selected = self.get_selected_files()
        if len(selected) != 1:
            messagebox.showinfo(APP_NAME, "Select exactly one file for Extended Tags.")
            return
        audio = selected[0]
        dialog = TextDialog(self.root, "Extended Tags", tags_to_key_value_text(audio.tags))
        if dialog.result is None:
            return
        audio.tags = parse_key_value_text(dialog.result)
        audio.dirty = True
        self.update_tree_item(audio)
        self.update_selection_panel()

    def customize_columns(self) -> None:
        available = ["filename", *COMMON_FIELDS, "duration", "codec", "bitrate", "sample_rate", "format", "cover", "path"]
        dialog = ColumnsDialog(self.root, available, self.columns)
        if not dialog.result:
            return
        self.columns = dialog.result
        self.settings.set("columns", self.columns)
        self.tree["columns"] = self.columns
        self.configure_tree_columns()
        self.refresh_tree()

    def manage_covers_dialog(self) -> None:
        selected = self.get_selected_files()
        if not selected:
            messagebox.showinfo(APP_NAME, "Select one or more files first.")
            return
        dialog = CoverDialog(self.root)
        if not dialog.result:
            return
        action = dialog.result
        if action == "add":
            self.add_cover()
        elif action == "extract":
            self.extract_cover()
        elif action == "remove":
            self.remove_cover()

    def add_cover(self) -> None:
        image = filedialog.askopenfilename(
            title="Choose cover image",
            filetypes=[("Images", "*.jpg *.jpeg *.png *.webp"), ("All files", "*.*")],
        )
        if not image:
            return

        def run(files: List[AudioFile]) -> None:
            for audio in files:
                tag_io.replace_cover(audio.path, Path(image))
                refreshed = tag_io.read_audio_file(audio.path)
                audio.has_cover = refreshed.has_cover
                audio.technical = refreshed.technical
            self.log(f"Added/replaced cover on {len(files)} files")

        self.run_on_targets("Adding cover...", run)

    def extract_cover(self) -> None:
        selected = self.get_selected_files()
        if not selected:
            messagebox.showinfo(APP_NAME, "Select one or more files first.")
            return
        if len(selected) == 1:
            destination = filedialog.asksaveasfilename(
                title="Save cover",
                defaultextension=".png",
                initialfile=f"{selected[0].path.stem}-cover.png",
                filetypes=[("PNG image", "*.png"), ("JPEG image", "*.jpg"), ("All files", "*.*")],
            )
            if not destination:
                return
            try:
                tag_io.extract_cover(selected[0].path, Path(destination))
                self.log(f"Extracted cover to {destination}")
            except Exception as exc:
                messagebox.showerror(APP_NAME, str(exc))
            return
        folder = filedialog.askdirectory(title="Choose cover export folder")
        if not folder:
            return
        failures = []
        for audio in selected:
            try:
                tag_io.extract_cover(audio.path, Path(folder) / f"{audio.path.stem}-cover.png")
            except Exception as exc:
                failures.append(f"{audio.path.name}: {exc}")
        self.log(f"Extracted {len(selected) - len(failures)} covers")
        if failures:
            messagebox.showwarning("Cover export warnings", "\n".join(failures[:8]))

    def remove_cover(self) -> None:
        def run(files: List[AudioFile]) -> None:
            for audio in files:
                tag_io.remove_cover(audio.path)
                refreshed = tag_io.read_audio_file(audio.path)
                audio.has_cover = refreshed.has_cover
                audio.technical = refreshed.technical
            self.log(f"Removed cover streams from {len(files)} files")

        self.run_on_targets("Removing covers...", run)

    def import_csv(self) -> None:
        path = filedialog.askopenfilename(title="Import CSV", filetypes=[("CSV", "*.csv"), ("All files", "*.*")])
        if not path:
            return
        audio_by_path = {str(audio.path): audio for audio in self.files}
        changed = import_csv_updates(Path(path), audio_by_path)
        self.refresh_tree()
        self.log(f"Imported CSV updates for {changed} files")

    def export_selected(self, kind: str) -> None:
        files = self.target_files(allow_all=True)
        if not files:
            messagebox.showinfo(APP_NAME, "No files to export.")
            return
        extension = {"csv": ".csv", "json": ".json", "html": ".html"}[kind]
        destination = filedialog.asksaveasfilename(
            title=f"Export {kind.upper()}",
            defaultextension=extension,
            filetypes=[(kind.upper(), f"*{extension}"), ("All files", "*.*")],
        )
        if not destination:
            return
        path = Path(destination)
        if kind == "csv":
            export_csv(files, self.columns, path)
        elif kind == "json":
            export_json(files, self.columns, path)
        else:
            export_html(files, self.columns, path)
        self.log(f"Exported {len(files)} rows to {path}")

    def generate_playlist(self) -> None:
        files = self.target_files(allow_all=True)
        if not files:
            messagebox.showinfo(APP_NAME, "No files to export.")
            return
        destination = filedialog.asksaveasfilename(
            title="Generate M3U Playlist",
            defaultextension=".m3u",
            filetypes=[("M3U playlist", "*.m3u"), ("All files", "*.*")],
        )
        if not destination:
            return
        write_m3u(files, Path(destination))
        self.log(f"Generated playlist with {len(files)} entries")

    def manage_actions(self) -> None:
        dialog = ActionsDialog(self.root, self.action_groups)
        if dialog.result is None:
            return
        self.action_groups = dialog.result
        save_action_groups(self.action_groups)
        self.rebuild_actions_menu()

    def quick_action_dialog(self) -> None:
        dialog = QuickActionDialog(self.root)
        if not dialog.result:
            return
        action = dialog.result
        self.run_action_group({"name": "Quick Action", "actions": [action]})

    def run_action_group(self, group: Dict[str, Any]) -> None:
        targets = self.target_files(allow_all=False)
        if not targets:
            messagebox.showinfo(APP_NAME, "Select one or more files first.")
            return
        try:
            for action in group.get("actions", []):
                self.run_action(targets, action)
            for audio in targets:
                self.update_tree_item(audio)
            self.update_selection_panel()
            self.log(f"Ran action group: {group.get('name', 'Unnamed')}")
        except Exception as exc:
            messagebox.showerror(APP_NAME, str(exc))

    def run_action(self, files: List[AudioFile], action: Dict[str, Any]) -> None:
        action_type = action.get("type")
        if action_type == "case":
            case_convert(files, action.get("fields", ["title"]), action.get("mode", "title"))
        elif action_type in {"replace", "regex_replace"}:
            replace_text(
                files,
                action.get("fields", ["title"]),
                action.get("find", ""),
                action.get("replace", ""),
                regex=action_type == "regex_replace" or bool(action.get("regex")),
            )
        elif action_type == "format":
            field_name = action.get("field", "comment")
            format_string = action.get("format", "")
            for audio in files:
                audio.tags[field_name] = render_format(format_string, audio.tags, audio.path)
                audio.dirty = True
        elif action_type == "remove_fields":
            for audio in files:
                for field_name in action.get("fields", []):
                    audio.tags.pop(field_name, None)
                audio.dirty = True
        elif action_type == "remove_fields_except":
            keep = set(action.get("fields", []))
            for audio in files:
                audio.tags = {key: value for key, value in audio.tags.items() if key in keep}
                audio.dirty = True
        elif action_type == "filename_to_tag":
            pattern = action.get("pattern", "%artist% - %title%")
            for audio in files:
                audio.tags.update(tags_from_filename(audio.path, pattern))
                audio.dirty = True
        elif action_type == "tag_to_filename":
            for audio in files:
                tag_io.rename_audio_file(audio, format_to_filename(audio, action.get("format", "%artist% - %title%")))
            self.apply_filter()
        elif action_type == "auto_number":
            auto_number(files, int(action.get("start", 1)), int(action.get("width", 2)), action.get("disc"))
        elif action_type == "import_cover":
            image = Path(action.get("path", ""))
            if not image.exists():
                raise FileNotFoundError(image)
            for audio in files:
                tag_io.replace_cover(audio.path, image)
                audio.has_cover = True
        elif action_type == "export_cover":
            folder = Path(action.get("folder", ""))
            folder.mkdir(parents=True, exist_ok=True)
            for audio in files:
                tag_io.extract_cover(audio.path, folder / f"{audio.path.stem}-cover.png")
        elif action_type == "export":
            destination = Path(action.get("path", "tagforge-export.csv"))
            export_csv(files, self.columns, destination)
        elif action_type == "playlist":
            destination = Path(action.get("path", "tagforge-playlist.m3u"))
            write_m3u(files, destination)
        else:
            raise ValueError(f"Unknown action type: {action_type}")

    def musicbrainz_dialog(self) -> None:
        dialog = TagSourceSearchDialog(self.root, "MusicBrainz")
        if not dialog.result:
            return
        artist, album = dialog.result
        self.set_status("Searching MusicBrainz...")

        def worker() -> None:
            try:
                results = self.search_musicbrainz(artist, album)
                self.root.after(0, lambda: self.choose_musicbrainz_result(results))
            except Exception as exc:
                self.root.after(0, lambda: messagebox.showerror("MusicBrainz", str(exc)))

        threading.Thread(target=worker, daemon=True).start()

    def search_musicbrainz(self, artist: str, album: str) -> List[Dict[str, Any]]:
        terms = []
        if artist:
            terms.append(f'artist:"{artist}"')
        if album:
            terms.append(f'release:"{album}"')
        query = " AND ".join(terms) or artist or album
        url = "https://musicbrainz.org/ws/2/release/?" + urllib.parse.urlencode(
            {"query": query, "fmt": "json", "limit": "20"}
        )
        data = self.fetch_json(url)
        return data.get("releases", [])

    def choose_musicbrainz_result(self, results: List[Dict[str, Any]]) -> None:
        self.set_status("Ready")
        if not results:
            messagebox.showinfo("MusicBrainz", "No releases found.")
            return
        dialog = ResultsDialog(
            self.root,
            "MusicBrainz Results",
            [
                f"{item.get('score', ''):>3}  {item.get('artist-credit-phrase', '')} - {item.get('title', '')} ({item.get('date', '')})"
                for item in results
            ],
        )
        if dialog.result is None:
            return
        release_id = results[dialog.result].get("id")
        if not release_id:
            return
        self.import_musicbrainz_release(release_id)

    def import_musicbrainz_release(self, release_id: str) -> None:
        selected = self.get_selected_files()
        if not selected:
            messagebox.showinfo(APP_NAME, "Select files to receive the release tags.")
            return
        url = f"https://musicbrainz.org/ws/2/release/{release_id}?" + urllib.parse.urlencode(
            {"inc": "recordings+artist-credits+labels", "fmt": "json"}
        )
        try:
            release = self.fetch_json(url)
        except Exception as exc:
            messagebox.showerror("MusicBrainz", str(exc))
            return
        album = release.get("title", "")
        album_artist = release.get("artist-credit-phrase", "")
        date = release.get("date", "")
        tracks: List[Dict[str, Any]] = []
        for disc_index, medium in enumerate(release.get("media", []), start=1):
            for track in medium.get("tracks", []):
                tracks.append({"disc": str(disc_index), **track})
        for index, audio in enumerate(selected):
            audio.tags["album"] = album
            audio.tags["album_artist"] = album_artist
            audio.tags["date"] = date
            if index < len(tracks):
                track = tracks[index]
                audio.tags["track"] = str(track.get("number") or index + 1)
                audio.tags["disc"] = str(track.get("disc") or "")
                audio.tags["title"] = track.get("title", "")
                audio.tags["artist"] = track.get("artist-credit-phrase") or album_artist
            audio.dirty = True
            self.update_tree_item(audio)
        if messagebox.askyesno("MusicBrainz", "Download and apply front cover art if available?"):
            self.download_cover_art(release_id, selected)
        self.log(f"Imported MusicBrainz release tags for {len(selected)} files")
        self.update_selection_panel()

    def download_cover_art(self, release_id: str, files: Sequence[AudioFile]) -> None:
        url = f"https://coverartarchive.org/release/{release_id}/front-500"
        destination = Path(tempfile.gettempdir()) / f"tagforge-{release_id}-front.jpg"
        request = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})
        try:
            with urllib.request.urlopen(request, timeout=30) as response:
                destination.write_bytes(response.read())
            for audio in files:
                tag_io.replace_cover(audio.path, destination)
                audio.has_cover = True
            self.log("Applied cover art from Cover Art Archive")
        except Exception as exc:
            self.log(f"Cover download failed: {exc}")

    def discogs_dialog(self) -> None:
        token = self.settings.get("discogs_token", "")
        dialog = TagSourceSearchDialog(self.root, "Discogs")
        if not dialog.result:
            return
        artist, album = dialog.result
        if not token:
            query = urllib.parse.quote_plus(f"{artist} {album}".strip())
            webbrowser.open(f"https://www.discogs.com/search/?q={query}&type=all")
            messagebox.showinfo(
                "Discogs",
                "Discogs API search requires a personal token. A browser search was opened; set a token from Tag Sources -> Set Discogs Token to import directly.",
            )
            return
        self.set_status("Searching Discogs...")

        def worker() -> None:
            try:
                results = self.search_discogs(artist, album, token)
                self.root.after(0, lambda: self.choose_discogs_result(results, token))
            except Exception as exc:
                self.root.after(0, lambda: messagebox.showerror("Discogs", str(exc)))

        threading.Thread(target=worker, daemon=True).start()

    def search_discogs(self, artist: str, album: str, token: str) -> List[Dict[str, Any]]:
        query = f"{artist} {album}".strip()
        url = "https://api.discogs.com/database/search?" + urllib.parse.urlencode(
            {"q": query, "type": "release", "per_page": "20", "token": token}
        )
        data = self.fetch_json(url)
        return data.get("results", [])

    def choose_discogs_result(self, results: List[Dict[str, Any]], token: str) -> None:
        self.set_status("Ready")
        if not results:
            messagebox.showinfo("Discogs", "No releases found.")
            return
        dialog = ResultsDialog(
            self.root,
            "Discogs Results",
            [f"{item.get('title', '')} ({item.get('year', '')})" for item in results],
        )
        if dialog.result is None:
            return
        resource = results[dialog.result].get("resource_url")
        if not resource:
            return
        release = self.fetch_json(resource + ("&" if "?" in resource else "?") + urllib.parse.urlencode({"token": token}))
        selected = self.get_selected_files()
        if not selected:
            messagebox.showinfo(APP_NAME, "Select files to receive the release tags.")
            return
        title = release.get("title", "")
        artists = ", ".join(artist.get("name", "") for artist in release.get("artists", []))
        year = str(release.get("year") or "")
        tracks = release.get("tracklist", [])
        for index, audio in enumerate(selected):
            audio.tags["album"] = title
            audio.tags["album_artist"] = artists
            audio.tags["artist"] = artists
            audio.tags["date"] = year
            if index < len(tracks):
                audio.tags["track"] = tracks[index].get("position", str(index + 1))
                audio.tags["title"] = tracks[index].get("title", "")
            audio.dirty = True
            self.update_tree_item(audio)
        images = release.get("images") or []
        if images and messagebox.askyesno("Discogs", "Download and apply release image?"):
            image_url = images[0].get("uri") or images[0].get("resource_url")
            if image_url:
                destination = Path(tempfile.gettempdir()) / "tagforge-discogs-cover.jpg"
                request = urllib.request.Request(image_url, headers={"User-Agent": USER_AGENT, "Authorization": f"Discogs token={token}"})
                with urllib.request.urlopen(request, timeout=30) as response:
                    destination.write_bytes(response.read())
                for audio in selected:
                    tag_io.replace_cover(audio.path, destination)
                    audio.has_cover = True
        self.log(f"Imported Discogs release tags for {len(selected)} files")
        self.update_selection_panel()

    def set_discogs_token(self) -> None:
        token = simpledialog.askstring(
            "Discogs Token",
            "Personal access token",
            initialvalue=self.settings.get("discogs_token", ""),
            show="*",
        )
        if token is not None:
            self.settings.set("discogs_token", token.strip())

    def fetch_json(self, url: str) -> Dict[str, Any]:
        request = urllib.request.Request(url, headers={"User-Agent": USER_AGENT, "Accept": "application/json"})
        with urllib.request.urlopen(request, timeout=30) as response:
            return json.loads(response.read().decode("utf-8"))

    def quick_look(self) -> None:
        selected = self.get_selected_files()
        if selected:
            subprocess.Popen(["qlmanage", "-p", *[str(audio.path) for audio in selected[:8]]], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)

    def reveal_in_finder(self) -> None:
        selected = self.get_selected_files()
        if selected:
            subprocess.Popen(["open", "-R", str(selected[0].path)])

    def open_selected_file(self) -> None:
        selected = self.get_selected_files()
        if selected:
            subprocess.Popen(["open", str(selected[0].path)])

    def open_feature_coverage(self) -> None:
        path = Path(__file__).resolve().parent.parent / "FEATURE_COVERAGE.md"
        if path.exists():
            webbrowser.open(path.as_uri())

    def about(self) -> None:
        messagebox.showinfo(
            f"About {APP_NAME}",
            f"{APP_NAME} is a local macOS audio metadata editor inspired by MP3Tag workflows.\n\n"
            "It uses ffmpeg/ffprobe for metadata and cover-art operations and stores settings in "
            f"{CONFIG_DIR}.",
        )

    def quit(self) -> None:
        dirty = [audio for audio in self.files if audio.dirty]
        if dirty and not messagebox.askyesno(APP_NAME, f"{len(dirty)} files have unsaved tag edits. Quit anyway?"):
            return
        self.settings.save()
        save_action_groups(self.action_groups)
        self.root.destroy()


class FieldFormatDialog(simpledialog.Dialog):
    def __init__(self, parent: tk.Tk, title: str, field_label: str, format_label: str, field: str, format_string: str) -> None:
        self.field_label = field_label
        self.format_label = format_label
        self.initial_field = field
        self.initial_format = format_string
        self.result: Optional[tuple[str, str]] = None
        super().__init__(parent, title)

    def body(self, master: tk.Frame) -> ttk.Entry:
        ttk.Label(master, text=self.field_label).grid(row=0, column=0, sticky=tk.W, padx=4, pady=4)
        self.field_var = tk.StringVar(value=self.initial_field)
        field = ttk.Combobox(master, textvariable=self.field_var, values=COMMON_FIELDS, width=28)
        field.grid(row=0, column=1, sticky=tk.EW, padx=4, pady=4)
        ttk.Label(master, text=self.format_label).grid(row=1, column=0, sticky=tk.W, padx=4, pady=4)
        self.format_var = tk.StringVar(value=self.initial_format)
        entry = ttk.Entry(master, textvariable=self.format_var, width=48)
        entry.grid(row=1, column=1, sticky=tk.EW, padx=4, pady=4)
        master.columnconfigure(1, weight=1)
        return entry

    def apply(self) -> None:
        self.result = (self.field_var.get().strip(), self.format_var.get().strip())


class AutoNumberDialog(simpledialog.Dialog):
    def __init__(self, parent: tk.Tk) -> None:
        self.result: Optional[tuple[int, int, str]] = None
        super().__init__(parent, "Auto Numbering")

    def body(self, master: tk.Frame) -> ttk.Entry:
        self.start_var = tk.StringVar(value="1")
        self.width_var = tk.StringVar(value="2")
        self.disc_var = tk.StringVar(value="")
        for row, (label, var) in enumerate([("Start", self.start_var), ("Width", self.width_var), ("Disc", self.disc_var)]):
            ttk.Label(master, text=label).grid(row=row, column=0, sticky=tk.W, padx=4, pady=4)
            entry = ttk.Entry(master, textvariable=var, width=12)
            entry.grid(row=row, column=1, sticky=tk.W, padx=4, pady=4)
        return master.winfo_children()[1]

    def apply(self) -> None:
        self.result = (int(self.start_var.get() or "1"), int(self.width_var.get() or "2"), self.disc_var.get().strip())


class ReplaceDialog(simpledialog.Dialog):
    def __init__(self, parent: tk.Tk) -> None:
        self.result: Optional[tuple[List[str], str, str, bool]] = None
        super().__init__(parent, "Replace Text")

    def body(self, master: tk.Frame) -> ttk.Entry:
        self.fields_var = tk.StringVar(value="title,artist,album")
        self.find_var = tk.StringVar()
        self.replace_var = tk.StringVar()
        self.regex_var = tk.BooleanVar(value=False)
        rows = [("Fields", self.fields_var), ("Find", self.find_var), ("Replace With", self.replace_var)]
        for row, (label, var) in enumerate(rows):
            ttk.Label(master, text=label).grid(row=row, column=0, sticky=tk.W, padx=4, pady=4)
            entry = ttk.Entry(master, textvariable=var, width=44)
            entry.grid(row=row, column=1, sticky=tk.EW, padx=4, pady=4)
        ttk.Checkbutton(master, text="Regular expression", variable=self.regex_var).grid(row=3, column=1, sticky=tk.W, padx=4, pady=4)
        master.columnconfigure(1, weight=1)
        return master.winfo_children()[1]

    def apply(self) -> None:
        fields = [field.strip() for field in self.fields_var.get().split(",") if field.strip()]
        self.result = (fields, self.find_var.get(), self.replace_var.get(), self.regex_var.get())


class CaseDialog(simpledialog.Dialog):
    def __init__(self, parent: tk.Tk) -> None:
        self.result: Optional[tuple[List[str], str]] = None
        super().__init__(parent, "Case Conversion")

    def body(self, master: tk.Frame) -> ttk.Entry:
        self.fields_var = tk.StringVar(value="title,artist,album")
        self.mode_var = tk.StringVar(value="title")
        ttk.Label(master, text="Fields").grid(row=0, column=0, sticky=tk.W, padx=4, pady=4)
        entry = ttk.Entry(master, textvariable=self.fields_var, width=44)
        entry.grid(row=0, column=1, sticky=tk.EW, padx=4, pady=4)
        ttk.Label(master, text="Mode").grid(row=1, column=0, sticky=tk.W, padx=4, pady=4)
        ttk.Combobox(master, textvariable=self.mode_var, values=["title", "upper", "lower", "sentence"], state="readonly").grid(
            row=1, column=1, sticky=tk.W, padx=4, pady=4
        )
        master.columnconfigure(1, weight=1)
        return entry

    def apply(self) -> None:
        fields = [field.strip() for field in self.fields_var.get().split(",") if field.strip()]
        self.result = (fields, self.mode_var.get())


class TextDialog(simpledialog.Dialog):
    def __init__(self, parent: tk.Tk, title: str, text: str) -> None:
        self.initial_text = text
        self.result: Optional[str] = None
        super().__init__(parent, title)

    def body(self, master: tk.Frame) -> tk.Text:
        self.text = tk.Text(master, width=72, height=24)
        self.text.insert("1.0", self.initial_text)
        self.text.pack(fill=tk.BOTH, expand=True)
        return self.text

    def apply(self) -> None:
        self.result = self.text.get("1.0", tk.END).strip()


class ColumnsDialog(simpledialog.Dialog):
    def __init__(self, parent: tk.Tk, available: Sequence[str], selected: Sequence[str]) -> None:
        self.available = list(dict.fromkeys(available))
        self.selected = set(selected)
        self.result: Optional[List[str]] = None
        super().__init__(parent, "Custom Columns")

    def body(self, master: tk.Frame) -> tk.Listbox:
        self.vars: Dict[str, tk.BooleanVar] = {}
        for row, column in enumerate(self.available):
            var = tk.BooleanVar(value=column in self.selected)
            self.vars[column] = var
            ttk.Checkbutton(master, text=display_field_name(column).title(), variable=var).grid(row=row // 2, column=row % 2, sticky=tk.W, padx=8, pady=2)
        return master

    def apply(self) -> None:
        selected = [column for column in self.available if self.vars[column].get()]
        self.result = selected or DEFAULT_COLUMNS


class CoverDialog(simpledialog.Dialog):
    def __init__(self, parent: tk.Tk) -> None:
        self.result: Optional[str] = None
        super().__init__(parent, "Manage Covers")

    def body(self, master: tk.Frame) -> ttk.Combobox:
        self.action_var = tk.StringVar(value="add")
        ttk.Label(master, text="Action").grid(row=0, column=0, sticky=tk.W, padx=4, pady=4)
        combo = ttk.Combobox(master, textvariable=self.action_var, values=["add", "extract", "remove"], state="readonly")
        combo.grid(row=0, column=1, sticky=tk.W, padx=4, pady=4)
        return combo

    def apply(self) -> None:
        self.result = self.action_var.get()


class ActionsDialog(simpledialog.Dialog):
    def __init__(self, parent: tk.Tk, groups: List[Dict[str, Any]]) -> None:
        self.groups = json.loads(json.dumps(groups))
        self.result: Optional[List[Dict[str, Any]]] = None
        super().__init__(parent, "Action Groups")

    def body(self, master: tk.Frame) -> tk.Listbox:
        container = ttk.Frame(master)
        container.pack(fill=tk.BOTH, expand=True)
        self.listbox = tk.Listbox(container, width=32, height=18)
        self.listbox.pack(side=tk.LEFT, fill=tk.Y)
        self.text = tk.Text(container, width=70, height=18)
        self.text.pack(side=tk.LEFT, fill=tk.BOTH, expand=True, padx=(8, 0))
        buttons = ttk.Frame(master)
        buttons.pack(fill=tk.X, pady=(8, 0))
        ttk.Button(buttons, text="New", command=self.new_group).pack(side=tk.LEFT)
        ttk.Button(buttons, text="Delete", command=self.delete_group).pack(side=tk.LEFT, padx=4)
        ttk.Button(buttons, text="Load JSON", command=self.load_selected).pack(side=tk.LEFT, padx=4)
        ttk.Button(buttons, text="Save JSON", command=self.save_selected).pack(side=tk.LEFT, padx=4)
        self.refresh_list()
        self.listbox.bind("<<ListboxSelect>>", lambda _event: self.load_selected())
        if self.groups:
            self.listbox.selection_set(0)
            self.load_selected()
        return self.listbox

    def refresh_list(self) -> None:
        self.listbox.delete(0, tk.END)
        for group in self.groups:
            prefix = "[x] " if group.get("enabled", True) else "[ ] "
            self.listbox.insert(tk.END, prefix + group.get("name", "Unnamed"))

    def selected_index(self) -> Optional[int]:
        selection = self.listbox.curselection()
        return int(selection[0]) if selection else None

    def load_selected(self) -> None:
        index = self.selected_index()
        if index is None:
            return
        self.text.delete("1.0", tk.END)
        self.text.insert("1.0", json.dumps(self.groups[index], indent=2))

    def save_selected(self) -> None:
        index = self.selected_index()
        if index is None:
            return
        try:
            value = json.loads(self.text.get("1.0", tk.END))
            if not isinstance(value, dict):
                raise ValueError("Action group JSON must be an object")
            self.groups[index] = value
            self.refresh_list()
            self.listbox.selection_set(index)
        except Exception as exc:
            messagebox.showerror("Action Groups", str(exc))

    def new_group(self) -> None:
        self.groups.append({"name": "New Action Group", "enabled": True, "actions": []})
        self.refresh_list()
        self.listbox.selection_clear(0, tk.END)
        self.listbox.selection_set(tk.END)
        self.load_selected()

    def delete_group(self) -> None:
        index = self.selected_index()
        if index is not None:
            del self.groups[index]
            self.refresh_list()
            self.text.delete("1.0", tk.END)

    def apply(self) -> None:
        self.save_selected()
        self.result = self.groups


class QuickActionDialog(simpledialog.Dialog):
    def __init__(self, parent: tk.Tk) -> None:
        self.result: Optional[Dict[str, Any]] = None
        super().__init__(parent, "Quick Action")

    def body(self, master: tk.Frame) -> ttk.Combobox:
        self.type_var = tk.StringVar(value="case")
        self.fields_var = tk.StringVar(value="title,artist,album")
        self.find_var = tk.StringVar()
        self.replace_var = tk.StringVar()
        self.format_var = tk.StringVar(value="%artist% - %album%")
        self.mode_var = tk.StringVar(value="title")
        rows = [
            ("Type", self.type_var),
            ("Fields", self.fields_var),
            ("Find", self.find_var),
            ("Replace/Field", self.replace_var),
            ("Format", self.format_var),
            ("Mode", self.mode_var),
        ]
        for row, (label, var) in enumerate(rows):
            ttk.Label(master, text=label).grid(row=row, column=0, sticky=tk.W, padx=4, pady=4)
            if label == "Type":
                widget = ttk.Combobox(
                    master,
                    textvariable=var,
                    values=["case", "replace", "regex_replace", "format", "remove_fields", "filename_to_tag", "auto_number"],
                    state="readonly",
                    width=28,
                )
            else:
                widget = ttk.Entry(master, textvariable=var, width=44)
            widget.grid(row=row, column=1, sticky=tk.EW, padx=4, pady=4)
        master.columnconfigure(1, weight=1)
        return master.winfo_children()[1]

    def apply(self) -> None:
        fields = [field.strip() for field in self.fields_var.get().split(",") if field.strip()]
        action_type = self.type_var.get()
        if action_type == "case":
            self.result = {"type": "case", "fields": fields, "mode": self.mode_var.get()}
        elif action_type in {"replace", "regex_replace"}:
            self.result = {"type": action_type, "fields": fields, "find": self.find_var.get(), "replace": self.replace_var.get()}
        elif action_type == "format":
            self.result = {"type": "format", "field": self.replace_var.get() or "comment", "format": self.format_var.get()}
        elif action_type == "remove_fields":
            self.result = {"type": "remove_fields", "fields": fields}
        elif action_type == "filename_to_tag":
            self.result = {"type": "filename_to_tag", "pattern": self.format_var.get()}
        else:
            self.result = {"type": "auto_number", "start": 1, "width": 2}


class TagSourceSearchDialog(simpledialog.Dialog):
    def __init__(self, parent: tk.Tk, source: str) -> None:
        self.source = source
        self.result: Optional[tuple[str, str]] = None
        super().__init__(parent, source)

    def body(self, master: tk.Frame) -> ttk.Entry:
        self.artist_var = tk.StringVar()
        self.album_var = tk.StringVar()
        ttk.Label(master, text="Artist").grid(row=0, column=0, sticky=tk.W, padx=4, pady=4)
        artist_entry = ttk.Entry(master, textvariable=self.artist_var, width=44)
        artist_entry.grid(row=0, column=1, sticky=tk.EW, padx=4, pady=4)
        ttk.Label(master, text="Album").grid(row=1, column=0, sticky=tk.W, padx=4, pady=4)
        ttk.Entry(master, textvariable=self.album_var, width=44).grid(row=1, column=1, sticky=tk.EW, padx=4, pady=4)
        master.columnconfigure(1, weight=1)
        return artist_entry

    def apply(self) -> None:
        self.result = (self.artist_var.get().strip(), self.album_var.get().strip())


class ResultsDialog(simpledialog.Dialog):
    def __init__(self, parent: tk.Tk, title: str, rows: Sequence[str]) -> None:
        self.rows = list(rows)
        self.result: Optional[int] = None
        super().__init__(parent, title)

    def body(self, master: tk.Frame) -> tk.Listbox:
        self.listbox = tk.Listbox(master, width=96, height=18)
        self.listbox.pack(fill=tk.BOTH, expand=True)
        for row in self.rows:
            self.listbox.insert(tk.END, row)
        if self.rows:
            self.listbox.selection_set(0)
        return self.listbox

    def apply(self) -> None:
        selection = self.listbox.curselection()
        self.result = int(selection[0]) if selection else None


def main() -> None:
    root = tk.Tk()
    try:
        style = ttk.Style(root)
        if "aqua" in style.theme_names():
            style.theme_use("aqua")
    except Exception:
        pass
    TagForgeApp(root)
    root.mainloop()


if __name__ == "__main__":
    main()
