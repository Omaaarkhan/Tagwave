import SwiftUI

struct ActivityView: View {
    @Environment(LibraryModel.self) private var model
    @State private var errorsOnly = false

    var body: some View {
        let entries = (errorsOnly ? model.log.filter(\.isError) : model.log).reversed()
        Group {
            if entries.isEmpty {
                ContentUnavailableView(errorsOnly ? "No Errors" : "No Activity Yet", systemImage: "clock",
                                       description: Text("Opening, saving, renaming and other file operations are listed here."))
            } else {
                List(Array(entries)) { entry in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: entry.isError ? "exclamationmark.triangle.fill" : "checkmark.circle")
                            .foregroundStyle(entry.isError ? .orange : .secondary)
                        Text(entry.date, format: .dateTime.hour().minute().second())
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                        Text(entry.message)
                            .textSelection(.enabled)
                    }
                    .font(.callout)
                }
            }
        }
        .toolbar {
            Toggle(isOn: $errorsOnly) {
                Label("Errors Only", systemImage: "exclamationmark.triangle")
            }
            Button {
                let text = model.log.map { "\($0.date.formatted(date: .omitted, time: .standard))  \($0.isError ? "ERROR " : "")\($0.message)" }.joined(separator: "\n")
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
            } label: {
                Label("Copy All", systemImage: "doc.on.doc")
            }
            Button {
                model.log.removeAll()
            } label: {
                Label("Clear", systemImage: "trash")
            }
        }
        .navigationTitle("Activity")
        .frame(minWidth: 480, minHeight: 260)
    }
}
