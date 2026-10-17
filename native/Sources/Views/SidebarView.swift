import SwiftUI

struct SidebarView: View {
    @Environment(LibraryModel.self) private var model

    var body: some View {
        @Bindable var model = model
        let stats = model.stats
        List(selection: $model.sidebarSelection) {
            Section("Library") {
                Label("All Files", systemImage: "music.note.list")
                    .badge(model.items.count)
                    .tag(SidebarItem.all)
            }

            if !model.sources.isEmpty {
                Section("Folders") {
                    ForEach(model.sources) { source in
                        Label(source.name, systemImage: source.symbol)
                            .badge(stats.sourceCounts[source.id] ?? 0)
                            .tag(SidebarItem.source(source.id))
                            .help(source.urls.first?.path ?? source.name)
                            .contextMenu {
                                Button("Reveal in Finder") {
                                    NSWorkspace.shared.activateFileViewerSelecting(source.urls)
                                }
                                Button("Remove from List") { model.removeSource(source.id) }
                            }
                    }
                }
            }

            Section("Smart Filters") {
                ForEach(SmartFilter.allCases) { filter in
                    Label {
                        Text(filter.title)
                    } icon: {
                        Image(systemName: filter.symbol)
                            .foregroundStyle(filter == .unreadable && (stats.filterCounts[filter] ?? 0) > 0 ? .orange : Color.accentColor)
                    }
                    .badge(stats.filterCounts[filter] ?? 0)
                    .tag(SidebarItem.filter(filter))
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) {
            HStack {
                Menu {
                    Button("Open Folder…") { model.openFolderPanel() }
                    Button("Open Files…") { model.openFilesPanel() }
                    Button("Open Playlist…") { model.openPlaylistPanel() }
                } label: {
                    Image(systemName: "plus")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Open a folder, files or a playlist")
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
    }
}
