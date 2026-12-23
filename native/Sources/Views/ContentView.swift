import QuickLook
import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @Environment(LibraryModel.self) private var model
    @Environment(\.undoManager) private var undoManager

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            SidebarView()
                .navigationSplitViewColumnWidth(min: 180, ideal: 210, max: 300)
        } detail: {
            detail
                .inspector(isPresented: $model.showInspector) {
                    InspectorView()
                        .inspectorColumnWidth(min: 270, ideal: 310, max: 440)
                }
        }
        .toolbar { MainToolbar() }
        .searchable(text: $model.search, placement: .toolbar, prompt: model.viewMode == .albums ? "Search albums" : "Search")
        .navigationTitle(model.windowTitle)
        .navigationSubtitle(model.windowSubtitle)
        .modifier(PresentationModifier())
        .modifier(DropModifier())
        .frame(minWidth: 960, minHeight: 560)
        .onAppear {
            model.undoManager = undoManager
            AppDelegate.model = model
            AppDelegate.openHandler = { model.openDropped($0) }
            if !AppDelegate.pendingURLs.isEmpty {
                model.openDropped(AppDelegate.pendingURLs)
                AppDelegate.pendingURLs = []
            }
            openLaunchArguments()
        }
        .onDisappear { AppDelegate.openHandler = nil }
        .onChange(of: undoManager) { _, manager in model.undoManager = manager }
        .onChange(of: model.selection) { _, _ in
            if model.quickLookURL != nil { model.quickLookURL = model.selectedItems.first?.url }
        }
    }

    @ViewBuilder
    private var detail: some View {
        if model.items.isEmpty && !model.isBusy {
            EmptyLibraryView()
        } else {
            switch model.viewMode {
            case .files:
                FileTableView()
            case .albums:
                AlbumsView()
            }
        }
    }

    /// Scripted testing: `[--albums] [--sheet find-artwork|batch-artwork] --open <paths…>` opens files at launch,
    /// optionally switches to Albums and opens a sheet once loading finishes.
    private func openLaunchArguments() {
        let args = CommandLine.arguments
        guard let flag = args.firstIndex(of: "--open"), flag + 1 < args.count else { return }
        model.openDropped(args[(flag + 1)...].map { URL(fileURLWithPath: $0) })
        if args.contains("--albums") { model.viewMode = .albums }
        guard let sheetFlag = args.firstIndex(of: "--sheet"), sheetFlag + 1 < flag else { return }
        let sheet = args[sheetFlag + 1]
        Task {
            try? await Task.sleep(nanoseconds: 300_000_000)
            while model.isBusy { try? await Task.sleep(nanoseconds: 100_000_000) }
            switch sheet {
            case "find-artwork": model.findArtwork(for: model.selectedAlbum?.itemIDs ?? model.items.map(\.id))
            case "batch-artwork": model.activeSheet = .batchArtwork
            default: break
            }
        }
    }
}

/// Sheets, alerts, confirmations and Quick Look.
private struct PresentationModifier: ViewModifier {
    @Environment(LibraryModel.self) private var model

    func body(content: Content) -> some View {
        @Bindable var model = model
        let alertShown = Binding(get: { model.alert != nil }, set: { if !$0 { model.alert = nil } })
        let confirmShown = Binding(get: { model.confirmation != nil }, set: { if !$0 { model.confirmation = nil } })
        content
            .sheet(item: $model.activeSheet) { sheet in
                SheetHost(sheet: sheet)
                    .environment(model)
            }
            .alert(model.alert?.title ?? "", isPresented: alertShown, presenting: model.alert) { _ in
                Button("OK") { model.alert = nil }
            } message: { info in
                Text(info.message)
            }
            .confirmationDialog(model.confirmation?.title ?? "", isPresented: confirmShown, presenting: model.confirmation) { pending in
                Button(pending.actionTitle, role: pending.isDestructive ? .destructive : nil) {
                    model.confirmation = nil
                    pending.action()
                }
                Button("Cancel", role: .cancel) { model.confirmation = nil }
            } message: { pending in
                Text(pending.message)
            }
            .quickLookPreview($model.quickLookURL, in: model.selectedItems.map(\.url))
    }
}

/// Accepts folders, playlists and audio files dropped anywhere on the window.
private struct DropModifier: ViewModifier {
    @Environment(LibraryModel.self) private var model
    @State private var isTargeted = false

    func body(content: Content) -> some View {
        content
            .dropDestination(for: URL.self) { urls, _ in
                model.openDropped(urls)
                return !urls.isEmpty
            } isTargeted: { isTargeted = $0 }
            .overlay {
                if isTargeted {
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(Color.accentColor, lineWidth: 3)
                        .padding(4)
                        .allowsHitTesting(false)
                }
            }
    }
}

struct EmptyLibraryView: View {
    @Environment(LibraryModel.self) private var model

    var body: some View {
        ContentUnavailableView {
            Label("No Music Open", systemImage: "music.note.list")
        } description: {
            Text("Drop a folder or audio files here, or open them from the File menu.")
        } actions: {
            HStack {
                Button("Open Folder…") { model.openFolderPanel() }
                    .buttonStyle(.borderedProminent)
                Button("Open Files…") { model.openFilesPanel() }
            }
        }
    }
}

struct MainToolbar: ToolbarContent {
    @Environment(LibraryModel.self) private var model

    var body: some ToolbarContent {
        @Bindable var model = model
        ToolbarItem(placement: .navigation) {
            Picker("View", selection: $model.viewMode) {
                ForEach(ViewMode.allCases) { mode in
                    Label(mode.rawValue, systemImage: mode.symbol).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .help("Show files as a list or grouped into albums (⌘1, ⌘2)")
        }

        ToolbarItemGroup(placement: .primaryAction) {
            Button {
                model.undo()
            } label: {
                Label("Undo", systemImage: "arrow.uturn.backward")
            }
            .help(model.undoManager?.undoMenuItemTitle ?? "Undo")
            .disabled(!model.canUndo)

            Menu {
                ToolsMenuItems()
            } label: {
                Label("Tools", systemImage: "wand.and.stars")
            }
            .help("Rename, number, replace and other batch tools")
            .disabled(model.items.isEmpty)

            Menu {
                Button("MusicBrainz…") { model.activeSheet = .lookup(.musicBrainz, ids: model.toolTargets().map(\.id)) }
                Button("Discogs…") { model.activeSheet = .lookup(.discogs, ids: model.toolTargets().map(\.id)) }
            } label: {
                Label("Look Up Online", systemImage: "globe")
            } primaryAction: {
                model.activeSheet = .lookup(.musicBrainz, ids: model.toolTargets().map(\.id))
            }
            .help("Match the selection against a MusicBrainz or Discogs release")
            .disabled(model.items.isEmpty)
        }

        ToolbarItem(placement: .primaryAction) {
            SaveButton()
        }

        ToolbarItem(placement: .primaryAction) {
            Button {
                model.showInspector.toggle()
            } label: {
                Label("Inspector", systemImage: "sidebar.trailing")
            }
            .help(model.showInspector ? "Hide inspector (⌥⌘I)" : "Show inspector (⌥⌘I)")
        }
    }
}

struct SaveButton: View {
    @Environment(LibraryModel.self) private var model

    var body: some View {
        let count = model.dirtyCount
        Button {
            model.saveAll()
        } label: {
            HStack(spacing: 6) {
                if model.isBusy {
                    ProgressView().controlSize(.small)
                }
                Text("Save")
                if count > 0 {
                    Text("\(count)")
                        .font(.caption.weight(.bold).monospacedDigit())
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(.white.opacity(0.9), in: Capsule())
                        .foregroundStyle(Color.accentColor)
                }
            }
            .padding(.horizontal, 4)
        }
        .buttonStyle(.borderedProminent)
        .disabled(!model.hasUnsavedChanges || model.isWriting)
        .help(count == 0 ? "Save changes (⌘S)" : "Write \(count) changed \(count == 1 ? "file" : "files") (⌘S)")
    }
}

struct ToolsMenuItems: View {
    @Environment(LibraryModel.self) private var model

    var body: some View {
        Button("Rename from Tags…") { model.activeSheet = .renameFromTags }
        Button("Tags from Filename…") { model.activeSheet = .tagsFromFilename }
        Button("Copy Between Fields…") { model.activeSheet = .tagToTag }
        Button("Number Tracks…") { model.activeSheet = .autoNumber }
        Divider()
        Button("Replace…") { model.activeSheet = .replace(regex: false) }
        Button("Replace with Regular Expression…") { model.activeSheet = .replace(regex: true) }
        Button("Change Case…") { model.activeSheet = .caseConversion }
        Divider()
        Menu("Convert To") {
            ForEach(AudioConversionFormat.allCases) { format in
                Button(format.rawValue) { model.confirmConvert(model.toolTargets().map(\.id), to: format) }
            }
        }
        Menu("Export List") {
            Button("CSV…") { model.export(kind: "csv") }
            Button("JSON…") { model.export(kind: "json") }
            Button("HTML…") { model.export(kind: "html") }
        }
        Button("Create Playlist…") { model.generatePlaylist() }
    }
}

/// Status line under the table or album page.
struct StatusBar: View {
    @Environment(LibraryModel.self) private var model

    var body: some View {
        HStack(spacing: 12) {
            if let progress = model.progress, progress.total > 0 {
                ProgressView(value: Double(progress.done), total: Double(max(progress.total, 1)))
                    .frame(width: 120)
                Text("Reading \(progress.done) of \(progress.total)…")
            } else {
                Text(model.statusMessage)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer()
            if !model.selection.isEmpty {
                Text("\(model.selection.count) of \(model.visibleItems.count) selected")
            } else if !model.items.isEmpty {
                Text(fileCount(model.visibleItems.count))
            }
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }
}
