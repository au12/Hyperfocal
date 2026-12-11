// The main window: which card, where everything on it would go, the import as it runs,
// and how it came out.

import AppKit
import SwiftUI

struct MainView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            SourceBar(model: model)
            Divider()
            if let problem = model.problem {
                ProblemBanner(text: problem) { model.problem = nil }
                Divider()
            }
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            StatusBar(model: model)
        }
        .frame(minWidth: 780, minHeight: 540)
    }

    @ViewBuilder private var content: some View {
        switch model.phase {
        case .empty: EmptyState(model: model)
        case .reading: ReadingView(model: model)
        case .ready: PreviewView(model: model)
        case .importing: ImportingView(model: model)
        case .finished: FinishedView(model: model)
        }
    }
}

// MARK: Top and bottom bars

private struct SourceChoice: Identifiable {
    let id: String
    let label: String
}

struct SourceBar: View {
    @ObservedObject var model: AppModel

    private var choices: [SourceChoice] {
        var out = model.volumes.map { v in
            SourceChoice(id: v.path, label: "\(v.name)  ·  \(formatBytes(v.capacity))" + (v.isCard ? "" : "  ·  not a camera card"))
        }
        if let s = model.source, !model.volumes.contains(where: { $0.path == s }) {
            out.append(SourceChoice(id: s, label: (s as NSString).abbreviatingWithTildeInPath))
        }
        return out
    }

    private var selection: Binding<String> {
        Binding(
            get: { model.source ?? "" },
            set: { new in
                if new != (model.source ?? "") { model.select(new.isEmpty ? nil : new) }
            })
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "sdcard").foregroundStyle(.secondary)
            Picker("Card", selection: selection) {
                Text(model.volumes.isEmpty ? "No card inserted" : "Choose a card").tag("")
                ForEach(choices) { choice in
                    Text(choice.label).tag(choice.id)
                }
            }
            .labelsHidden()
            .frame(maxWidth: 380)
            .disabled(model.phase == .importing)
            Button("Choose Folder…") { model.chooseFolder() }
                .disabled(model.phase == .importing)
            Spacer()
            Button {
                model.readAgain()
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .help("Read the card again")
            .disabled(model.source == nil || model.phase == .importing || model.phase == .reading)
            Button {
                model.showSettings?()
            } label: {
                Image(systemName: "gearshape")
            }
            .help("Settings")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}

struct ProblemBanner: View {
    let text: String
    let dismiss: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            Text(text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button("Dismiss") { dismiss() }.buttonStyle(.link)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color.orange.opacity(0.12))
    }
}

struct StatusBar: View {
    @ObservedObject var model: AppModel

    var body: some View {
        HStack(spacing: 14) {
            library
            if model.heldCount > 0 || model.deliveryNote != nil {
                Divider().frame(height: 14)
                held
            }
            Spacer()
            Text(appVersion).foregroundStyle(.tertiary)
        }
        .font(.callout)
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
    }

    @ViewBuilder private var library: some View {
        if !model.settings.hasLibrary {
            Label("The library isn't set up", systemImage: "exclamationmark.circle").foregroundStyle(.orange)
        } else if let path = model.libraryPath {
            Label("Library: \(path)", systemImage: "checkmark.circle").foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
        } else {
            Label("Library: \(model.settings.expectedLibraryPath) (connected when needed)", systemImage: "circle.dashed").foregroundStyle(.secondary).lineLimit(1)
                .truncationMode(.middle)
        }
    }

    @ViewBuilder private var held: some View {
        HStack(spacing: 8) {
            if model.heldCount > 0 {
                Label("\(model.heldCount) held on this Mac", systemImage: "tray.full")
                if model.delivering {
                    ProgressView().controlSize(.small)
                } else {
                    Button("Deliver Now") { model.deliver(manual: true) }.controlSize(.small).disabled(model.phase == .importing || model.phase == .reading)
                    Button("Show") { model.revealHeld() }.controlSize(.small)
                }
            }
            if let note = model.deliveryNote {
                Text(note).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail).help(note)
            }
        }
    }
}

// MARK: Nothing chosen, and reading

struct EmptyState: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "sdcard").font(.system(size: 56, weight: .light)).foregroundStyle(.secondary)
            Text("Insert a card").font(.title2.weight(.semibold))
            Text("Its RAW photos are filed in your library by the date they were taken, and its JPEGs go to Immich.")
                .foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 420)
            HStack(spacing: 10) {
                Button("Choose Folder…") { model.chooseFolder() }
                if !model.settings.hasLibrary {
                    Button("Set Up the Library…") { model.showSettings?() }.keyboardShortcut(.defaultAction)
                }
            }
            .padding(.top, 4)
        }
        .padding(30)
    }
}

struct ReadingView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(spacing: 12) {
            if let note = model.readNote {
                ProgressView()
                Text(note).foregroundStyle(.secondary)
            } else if model.readTotal > 0 {
                ProgressView(value: Double(model.readDone), total: Double(max(model.readTotal, 1))).frame(width: 320)
                Text("Reading photo \(model.readDone) of \(model.readTotal) on \(model.sourceName)…").foregroundStyle(.secondary).monospacedDigit()
            } else {
                ProgressView()
                Text("Reading \(model.sourceName)…").foregroundStyle(.secondary)
            }
        }
        .padding(30)
    }
}

// MARK: The file list

struct FileList: View {
    let destinations: [Destination]
    let rows: [FileRow]
    var reveal: ((String) -> Void)? = nil

    var body: some View {
        List {
            if !destinations.isEmpty {
                Section("Where it goes") {
                    ForEach(destinations) { d in
                        DestinationRow(destination: d, reveal: reveal)
                    }
                }
            }
            Section("Files") {
                ForEach(rows) { row in
                    FileRowView(row: row)
                }
            }
        }
        .listStyle(.inset)
    }
}

struct DestinationRow: View {
    let destination: Destination
    var reveal: ((String) -> Void)? = nil

    private var symbol: String {
        switch destination.kind {
        case .folder: return "folder"
        case .immich: return "photo.on.rectangle.angled"
        case .holding: return "tray.full"
        case .card: return "sdcard"
        }
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).foregroundStyle(destination.fresh > 0 ? Color.accentColor : Color.secondary).frame(width: 20)
            Text(destination.title).fontWeight(destination.fresh > 0 ? .medium : .regular).lineLimit(1).truncationMode(.middle)
            Spacer()
            Text(destination.note).foregroundStyle(.secondary).monospacedDigit()
            if destination.bytes > 0 {
                Text(formatBytes(destination.bytes)).foregroundStyle(.secondary).monospacedDigit().frame(width: 70, alignment: .trailing)
            } else {
                Text("").frame(width: 70)
            }
        }
        .contextMenu {
            if destination.kind == .folder, let reveal = reveal {
                Button("Show in Finder") { reveal(destination.title) }
            }
        }
    }
}

/// What to show for one file: where it goes and how it stands, before and after the import.
struct FileStatus {
    var symbol: String
    var color: Color
    var text: String
    var place: String
    var help: String = ""

    private static let goneBefore = "It was imported and verified before, and is no longer where it was put. It is left alone."

    static func of(_ row: FileRow) -> FileStatus {
        if let r = row.result {
            switch r.outcome {
            case .imported:
                return FileStatus(symbol: "checkmark.circle.fill", color: Color.green, text: "Imported", place: r.detail)
            case .uploaded:
                if r.verified {
                    return FileStatus(symbol: "checkmark.circle.fill", color: Color.green, text: "Uploaded", place: "Immich")
                }
                return FileStatus(symbol: "checkmark.circle", color: Color.orange, text: "Uploaded, not confirmed", place: "Immich", help: r.detail)
            case .present:
                return FileStatus(symbol: "checkmark.circle", color: Color.secondary, text: "Already there", place: r.detail)
            case .rejected:
                return FileStatus(symbol: "xmark.bin", color: Color.secondary, text: "Rejected in Hyperfocal", place: r.detail)
            case .gone:
                return FileStatus(symbol: "arrow.uturn.backward.circle", color: Color.secondary, text: "Imported before", place: r.detail, help: goneBefore)
            case .held:
                return FileStatus(symbol: "tray.full", color: Color.blue, text: "Held on this Mac", place: r.detail)
            case .ignored:
                return FileStatus(symbol: "minus.circle", color: Color.secondary, text: "Stays on the card", place: row.item.file.kind == .picture ? "Immich isn't set up" : "")
            case .failed:
                return FileStatus(symbol: "exclamationmark.triangle.fill", color: Color.red, text: "Failed", place: r.detail, help: r.detail)
            case .skipped:
                return FileStatus(symbol: "pause.circle", color: Color.secondary, text: "Not reached", place: "")
            }
        }
        switch row.planned {
        case .copy(let dest):
            return FileStatus(symbol: "circle", color: Color.accentColor, text: "New", place: dest)
        case .unchecked(let dest):
            return FileStatus(symbol: "circle.dashed", color: Color.accentColor, text: "New (library not checked)", place: dest)
        case .upload:
            return FileStatus(symbol: "circle", color: Color.accentColor, text: "New", place: "Immich")
        case .present(let path):
            return FileStatus(symbol: "checkmark.circle", color: Color.secondary, text: "Already there", place: path)
        case .rejected(let path):
            return FileStatus(symbol: "xmark.bin", color: Color.secondary, text: "Rejected in Hyperfocal", place: path)
        case .gone(let path):
            return FileStatus(symbol: "arrow.uturn.backward.circle", color: Color.secondary, text: "Imported before", place: path, help: goneBefore)
        case .held(let path):
            return FileStatus(symbol: "tray.full", color: Color.blue, text: "Held on this Mac", place: path)
        case .ignored:
            let why = row.item.file.kind == .picture ? "Immich isn't set up" : ""
            return FileStatus(symbol: "minus.circle", color: Color.secondary, text: "Stays on the card", place: why)
        }
    }
}

struct FileRowView: View {
    let row: FileRow

    private var taken: String {
        guard row.item.file.kind == .raw || row.item.file.kind == .picture else { return "" }
        let mark: String
        switch row.item.filed.source {
        case .exifOriginal, .exifDigitized, .exifModified: mark = ""
        case .fileCreated, .fileModified: mark = " (file date)"
        case .importTime: mark = " (today)"
        }
        return row.item.filed.time.display + mark
    }

    var body: some View {
        let status = FileStatus.of(row)
        HStack(spacing: 8) {
            Image(systemName: status.symbol).foregroundStyle(status.color).frame(width: 18)
            Text(row.item.file.name).lineLimit(1).truncationMode(.middle).frame(width: 170, alignment: .leading)
            Text(taken).foregroundStyle(.secondary).monospacedDigit().lineLimit(1).frame(width: 150, alignment: .leading)
            Text(row.item.meta.camera ?? "").foregroundStyle(.secondary).lineLimit(1).frame(width: 130, alignment: .leading)
            Text(status.place).lineLimit(1).truncationMode(.head).frame(maxWidth: .infinity, alignment: .leading)
            Text(status.text).foregroundStyle(status.color == .accentColor ? Color.primary : status.color).lineLimit(1).frame(width: 170, alignment: .trailing)
        }
        .font(.callout)
        .help(status.help.isEmpty ? row.item.file.rel : status.help)
    }
}

// MARK: Preview

struct PreviewView: View {
    @ObservedObject var model: AppModel

    private var headline: String {
        let o = model.overview
        if o.work == 0 {
            return model.rows.isEmpty ? "No photos on \(model.sourceName)" : "Nothing new on \(model.sourceName)"
        }
        return "\(plural(o.work, "photo")) to import from \(model.sourceName)"
    }

    private var detail: String {
        let o = model.overview
        var parts: [String] = []
        if o.toLibrary > 0 { parts.append("\(o.toLibrary) RAW to the library") }
        if o.toImmich > 0 { parts.append("\(plural(o.toImmich, "picture")) to Immich") }
        if o.bytes > 0 { parts.append(formatBytes(o.bytes)) }
        if o.already > 0 { parts.append("\(o.already) already imported") }
        if o.rejected > 0 { parts.append("\(o.rejected) rejected in Hyperfocal") }
        if o.held > 0 { parts.append("\(o.held) held on this Mac") }
        if o.videos > 0 { parts.append("\(plural(o.videos, "video")) left alone") }
        return parts.joined(separator: "  ·  ")
    }

    /// Showing a folder in Finder needs the library to be connected.
    private var reveal: ((String) -> Void)? {
        guard model.libraryPath != nil else { return nil }
        return { folder in model.revealLibrary(folder) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text(headline).font(.title2.weight(.semibold))
                if !detail.isEmpty {
                    Text(detail).foregroundStyle(.secondary).monospacedDigit()
                }
                if model.overview.gone > 0 || model.includeGone {
                    Toggle(isOn: Binding(get: { model.includeGone }, set: { on in
                        model.includeGone = on
                        model.readAgain()
                    })) {
                        Text(
                            model.includeGone
                                ? "Importing again what was imported before and is no longer in the library"
                                : "\(plural(model.overview.gone, "photo")) imported before \(model.overview.gone == 1 ? "is" : "are") no longer in the library. Import again")
                    }
                    .padding(.top, 4)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            Divider()
            FileList(destinations: model.overview.destinations, rows: model.rows, reveal: reveal)
            Divider()
            VStack(alignment: .leading, spacing: 6) {
                ForEach(model.cautions, id: \.self) { text in
                    Label(text, systemImage: "info.circle").font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    if let blocker = model.blocker, !blocker.isEmpty {
                        Text(blocker).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(model.overview.work > 0 ? "Import \(plural(model.overview.work, "Photo"))" : "Import") { model.startImport() }
                        .keyboardShortcut(.defaultAction)
                        .controlSize(.large)
                        .disabled(!model.canImport)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
    }
}

// MARK: Importing

struct ProgressPanel: View {
    @ObservedObject var state: ProgressState
    let stop: () -> Void

    private var title: String {
        if state.stopping { return "Stopping…" }
        guard let p = state.value else { return "Getting ready…" }
        return p.name.isEmpty ? p.activity + "…" : "\(p.activity) \(p.name)"
    }

    private var detail: String {
        guard let p = state.value else { return " " }
        var parts: [String] = p.count > 0 ? ["\(p.index) of \(p.count)"] : []
        if let rate = p.bytesPerSecond, rate > 0 { parts.append(String(format: "%.1f MB/s", rate / 1e6)) }
        if let left = p.secondsLeft { parts.append(formatDuration(left) + " left") }
        if p.holding { parts.append("holding on this Mac") }
        return parts.isEmpty ? " " : parts.joined(separator: "  ·  ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title).font(.headline).lineLimit(1).truncationMode(.middle)
                Spacer()
                Button("Stop") { stop() }.disabled(state.stopping)
            }
            ProgressView(value: min(max(state.value?.fraction ?? 0, 0), 1))
            Text(detail).font(.callout).foregroundStyle(.secondary).monospacedDigit()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }
}

struct ImportingView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            ProgressPanel(state: model.progress) { model.stopImport() }
            Divider()
            FileList(destinations: [], rows: model.rows)
        }
    }
}

// MARK: Finished

struct SummaryLine: Identifiable {
    let id = UUID()
    var symbol: String
    var color: Color
    var text: String
}

struct FinishedView: View {
    @ObservedObject var model: AppModel

    private func lines(_ s: ImportSummary) -> [SummaryLine] {
        var out: [SummaryLine] = []
        let imported = s.count(.imported)
        if imported > 0 {
            let folders = s.folders.map { "\($0.folder) (\($0.count))" }.joined(separator: ", ")
            out.append(SummaryLine(symbol: "checkmark.circle.fill", color: .green, text: "\(plural(imported, "photo")) copied to the library and checked: \(folders)"))
        }
        if s.count(.uploaded) > 0 {
            out.append(SummaryLine(symbol: "checkmark.circle.fill", color: .green, text: "\(plural(s.count(.uploaded), "picture")) uploaded to Immich"))
        }
        if s.count(.held) > 0 {
            out.append(SummaryLine(symbol: "tray.full", color: .blue, text: "\(plural(s.count(.held), "photo")) held on this Mac, to be sent when the server can be reached"))
        }
        if s.count(.present) > 0 {
            out.append(SummaryLine(symbol: "checkmark.circle", color: .secondary, text: "\(s.count(.present)) already there"))
        }
        if s.count(.rejected) > 0 {
            out.append(SummaryLine(symbol: "xmark.bin", color: .secondary, text: "\(s.count(.rejected)) rejected in Hyperfocal earlier, and left rejected"))
        }
        if s.count(.gone) > 0 {
            out.append(SummaryLine(symbol: "arrow.uturn.backward.circle", color: .secondary, text: "\(s.count(.gone)) imported before and since moved or removed, and left alone"))
        }
        if s.count(.ignored) > 0 {
            out.append(SummaryLine(symbol: "minus.circle", color: .secondary, text: "\(plural(s.count(.ignored), "video or other file", "videos and other files")) left on the card"))
        }
        if s.count(.skipped) > 0 {
            out.append(SummaryLine(symbol: "pause.circle", color: .orange, text: "\(s.count(.skipped)) not reached"))
        }
        if s.rescanAsked {
            out.append(SummaryLine(symbol: "arrow.triangle.2.circlepath", color: .secondary, text: "Hyperfocal is looking for the new photos"))
        } else if let why = s.rescanProblem {
            out.append(SummaryLine(symbol: "exclamationmark.triangle", color: .orange, text: "Hyperfocal wasn't told about the new photos: \(why)"))
        }
        if let deleted = model.deleted {
            let kept = model.notDeleted > 0 ? "; \(model.notDeleted) couldn't be deleted" : ""
            out.append(SummaryLine(symbol: "trash", color: .secondary, text: "\(plural(deleted, "imported photo")) deleted from the card\(kept)"))
        }
        if model.ejected {
            out.append(SummaryLine(symbol: "eject", color: .secondary, text: "The card was ejected and can be removed"))
        }
        return out
    }

    private func headline(_ s: ImportSummary) -> (String, String, Color) {
        if s.stopped { return ("Stopped", "stop.circle.fill", .orange) }
        if s.count(.failed) > 0 { return ("Finished with \(plural(s.count(.failed), "problem"))", "exclamationmark.triangle.fill", .orange) }
        let did = s.count(.imported) + s.count(.uploaded) + s.count(.held)
        if did == 0 { return ("Nothing new to import", "checkmark.circle.fill", .secondary) }
        if s.count(.held) > 0 && s.count(.imported) + s.count(.uploaded) == 0 { return ("Held on this Mac", "tray.full.fill", .blue) }
        return ("Import complete", "checkmark.circle.fill", .green)
    }

    var body: some View {
        if let s = model.summary {
            let head = headline(s)
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 12) {
                        Image(systemName: head.1).font(.system(size: 32)).foregroundStyle(head.2)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(head.0).font(.title2.weight(.semibold))
                            if let problem = s.problem {
                                Text(problem).foregroundStyle(.secondary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    ForEach(lines(s)) { line in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Image(systemName: line.symbol).foregroundStyle(line.color).frame(width: 18)
                            Text(line.text).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                        }
                    }
                    if !s.failures.isEmpty {
                        VStack(alignment: .leading, spacing: 3) {
                            ForEach(Array(s.failures.prefix(6).enumerated()), id: \.offset) { _, f in
                                HStack(alignment: .firstTextBaseline, spacing: 8) {
                                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red).frame(width: 18)
                                    Text("\(f.name): \(f.why)").fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                                }
                            }
                            if s.failures.count > 6 {
                                Text("…and \(s.failures.count - 6) more, marked in the list below.").foregroundStyle(.secondary).padding(.leading, 26)
                            }
                        }
                    }
                    HStack(spacing: 10) {
                        Button("Done") { model.done() }.keyboardShortcut(.defaultAction)
                        if model.deleted == nil && !s.deletable.isEmpty && !model.ejected {
                            Button("Delete from Card…") { model.offerDelete() }
                        }
                        if model.sourceVolume != nil && !model.ejected {
                            Button("Eject") { model.eject() }
                        }
                        if model.libraryPath != nil && s.count(.imported) > 0 {
                            Button("Show in Finder") { model.revealLibrary(s.folders.first?.folder) }
                        }
                        Spacer()
                        Button("Show Log") { model.openLog() }.buttonStyle(.link)
                    }
                    .padding(.top, 4)
                }
                .padding(16)
                Divider()
                FileList(destinations: [], rows: model.rows)
            }
        } else {
            EmptyState(model: model)
        }
    }
}
