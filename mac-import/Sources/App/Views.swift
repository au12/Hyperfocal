// The main window: which card, where everything on it would go, the import as it runs,
// and how it came out. The look is Hyperfocal's (Theme.swift).

import AppKit
import SwiftUI

struct MainView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            if model.delivering {
                TopLine(active: true, progress: model.delivery)
            } else {
                TopLine(active: model.phase == .importing, progress: model.progress)
            }
            SourceBar(model: model)
            Hairline()
            if !model.showingHeld {
                HeldBar(model: model, progress: model.delivery)
            }
            if let problem = model.problem {
                ProblemBanner(text: problem) { model.problem = nil }
            }
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
            Hairline()
            StatusBar(model: model)
        }
        .background(Theme.bg)
        .foregroundColor(Theme.text)
        .tint(Theme.accent)
        .frame(minWidth: 860, minHeight: 580)
    }

    @ViewBuilder private var content: some View {
        if model.showingHeld {
            HeldView(model: model)
        } else {
            switch model.phase {
            case .empty: EmptyState(model: model)
            case .reading: ReadingView(model: model)
            case .ready: PreviewView(model: model)
            case .importing: ImportingView(model: model)
            case .finished: FinishedView(model: model)
            }
        }
    }
}

// MARK: Top and bottom bars

/// Under the title bar: a hairline, or while importing the progress in the lens's colours.
struct TopLine: View {
    let active: Bool
    @ObservedObject var progress: ProgressState

    private var fraction: CGFloat { CGFloat(min(max(progress.value?.fraction ?? 0, 0), 1)) }

    var body: some View {
        if active {
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Rectangle().fill(Theme.border)
                    Rectangle().fill(Theme.spectrum).frame(width: proxy.size.width * fraction)
                }
            }
            .frame(height: 2)
        } else {
            Hairline()
        }
    }
}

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

    private var busy: Bool { model.phase == .importing }

    var body: some View {
        HStack(spacing: 10) {
            IconTile(symbol: "sdcard", tint: model.source == nil ? Theme.text3 : Theme.accent)
            Picker("Card", selection: selection) {
                Text(model.volumes.contains(where: { $0.isCard }) ? "Choose a card" : "No card inserted").tag("")
                ForEach(choices) { choice in
                    Text(choice.label).tag(choice.id)
                }
            }
            .labelsHidden()
            .frame(maxWidth: 360)
            .disabled(busy)
            IconButton(symbol: "arrow.clockwise", help: "Read the card again") { model.readAgain() }
                .disabled(model.source == nil || busy || model.phase == .reading)
            Button("Choose Folder…") { model.chooseFolder() }
                .hf(.secondary, .small)
                .disabled(busy)
            Spacer(minLength: 8)
            if let volume = model.sourceVolume, volume.readOnly {
                Chip(text: "Read-only", symbol: "lock")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Theme.shell)
    }
}

struct ProblemBanner: View {
    let text: String
    let dismiss: () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.radius, style: .continuous)
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundColor(Theme.critical).padding(.top, 2)
            Text(text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true).padding(.top, 1)
            Spacer(minLength: 12)
            Button("Dismiss") { dismiss() }.hf(.ghost, .small)
        }
        .padding(.leading, 12)
        .padding(.trailing, 8)
        .padding(.vertical, 8)
        .background(Theme.critical.opacity(0.10))
        .clipShape(shape)
        .overlay { shape.strokeBorder(Theme.critical.opacity(0.28), lineWidth: 1) }
        .padding(.horizontal, 16)
        .padding(.top, 12)
    }
}

private struct StatusItem: View {
    let color: Color
    let title: String
    let text: String

    var body: some View {
        HStack(spacing: 7) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(title).foregroundColor(Theme.text3)
            Text(text).foregroundColor(Theme.text2).lineLimit(1).truncationMode(.middle)
        }
    }
}

struct StatusBar: View {
    @ObservedObject var model: AppModel

    var body: some View {
        HStack(spacing: 12) {
            library
            Spacer(minLength: 8)
            UpdateButton(updater: .shared, model: model)
            Text("Version \(appVersion)").font(.system(size: 11)).foregroundColor(Theme.text3)
        }
        .font(.system(size: 12))
        .padding(.horizontal, 16)
        .frame(height: 36)
        .background(Theme.shell)
    }

    @ViewBuilder private var library: some View {
        if !model.settings.hasLibrary {
            StatusItem(color: Theme.critical, title: "Library", text: "Not set up yet")
        } else if let path = model.libraryPath {
            StatusItem(color: Theme.positive, title: "Library", text: path)
        } else {
            StatusItem(color: Theme.text3, title: "Library", text: "\(model.settings.expectedLibraryPath)  ·  connected when needed")
        }
    }
}

/// Left of the version: Check for Updates, and what it is doing (Updater.swift).
private struct UpdateButton: View {
    @ObservedObject var updater: Updater
    @ObservedObject var model: AppModel

    /// The package's preinstall quits this copy; not while photos are moving.
    private var blocked: Bool { model.phase == .importing || model.delivering }

    var body: some View {
        switch updater.state {
        case .idle:
            Button("Check for Updates") { updater.checkAndInstall() }
                .hf(.ghost, .small)
                .disabled(blocked)
                .help(blocked ? "Not while photos are being imported or delivered" : "Looks for a newer Hyperfocal Import and, if there is one, installs it and opens it again")
        case .checking:
            working("Checking for updates…")
        case .upToDate(let v):
            HStack(spacing: 5) {
                Image(systemName: "checkmark.circle.fill").foregroundColor(Theme.positive)
                Text("Up to date").foregroundColor(Theme.text2)
            }
            .font(.system(size: 11))
            .help("\(v) is the newest build")
        case .downloading(let v):
            working("Downloading \(v)…")
        case .verifying(let v):
            working("Checking \(v)’s signature…")
        case .installing(let v):
            working("Installing \(v)…")
        case .failed(let why):
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundColor(Theme.critical)
                Text("Update failed").foregroundColor(Theme.text2)
                Button("Try Again") { updater.checkAndInstall() }.hf(.ghost, .small).disabled(blocked)
            }
            .font(.system(size: 11))
            .help(why)
        }
    }

    private func working(_ text: String) -> some View {
        HStack(spacing: 6) {
            ProgressView().controlSize(.small).scaleEffect(0.7).frame(width: 14, height: 14)
            Text(text).foregroundColor(Theme.text2)
        }
        .font(.system(size: 11))
    }
}

// MARK: Nothing chosen, and reading

struct EmptyState: View {
    @ObservedObject var model: AppModel

    private var glowColors: [Color] { Theme.spectrumColors + [Theme.spectrumColors[0]] }

    /// A camera card is in, and none is chosen (two cards, or its import is done).
    private var hasCard: Bool { model.volumes.contains(where: { $0.isCard }) }

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                // The lens's light, spilling a little onto the window.
                Ellipse()
                    .fill(AngularGradient(gradient: Gradient(colors: glowColors), center: .center))
                    .frame(width: 240, height: 150)
                    .blur(radius: 48)
                    .opacity(0.28)
                LensIcon(size: 104)
                    .shadow(color: Color.black.opacity(0.55), radius: 18, x: 0, y: 10)
            }
            .frame(height: 170)
            Text(hasCard ? "Choose a card" : "Insert a card")
                .font(.system(size: 22, weight: .semibold))
                .padding(.top, 14)
            Text("Its RAW photos are filed in your library by the date they were taken, and its JPEGs go to Immich.")
                .foregroundColor(Theme.text2)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 440)
                .padding(.top, 8)
            HStack(spacing: 10) {
                if !model.settings.hasLibrary {
                    Button("Set Up the Library…") { model.showSettings?() }
                        .hf(.primary)
                        .keyboardShortcut(.defaultAction)
                }
                Button("Choose Folder…") { model.chooseFolder() }.hf()
            }
            .padding(.top, 22)
        }
        .padding(30)
    }
}

struct ReadingView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(spacing: 14) {
            if let note = model.readNote {
                ProgressView().controlSize(.small)
                Text(note).foregroundColor(Theme.text2)
            } else if model.readTotal > 0 {
                SpectrumBar(fraction: Double(model.readDone) / Double(max(model.readTotal, 1))).frame(width: 320)
                Text("Reading photo \(model.readDone) of \(model.readTotal) on \(model.sourceName)…")
                    .monospacedDigit()
                    .foregroundColor(Theme.text2)
            } else {
                ProgressView().controlSize(.small)
                Text("Reading \(model.sourceName)…").foregroundColor(Theme.text2)
            }
        }
        .padding(30)
    }
}

// MARK: The file list

private enum FileColumns {
    static let name: CGFloat = 180
    static let taken: CGFloat = 150
    static let camera: CGFloat = 140
    static let status: CGFloat = 170
}

/// Where everything goes, and every file: one scrolling list under the summary.
struct FileTable: View {
    let destinations: [Destination]
    let rows: [FileRow]
    /// What makes a picture a favorite in Immich.
    let favorites: FavoriteRule
    var reveal: ((String) -> Void)? = nil

    /// (Held photos don't say which camera took them.)
    private var cameras: Bool { rows.contains { $0.item.meta.camera != nil } }

    var body: some View {
        let cameras = self.cameras
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                if !destinations.isEmpty {
                    SectionLabel("Where it goes")
                        .padding(.horizontal, 20)
                        .padding(.top, 18)
                        .padding(.bottom, 8)
                    DestinationsCard(destinations: destinations, reveal: reveal)
                        .padding(.horizontal, 16)
                }
                Section {
                    ForEach(rows) { row in
                        FileRowView(row: row, favorites: favorites, showsCamera: cameras)
                    }
                } header: {
                    FileTableHeader(count: rows.count, showsCamera: cameras)
                }
            }
            .padding(.bottom, 12)
        }
    }
}

private struct FileTableHeader: View {
    let count: Int
    let showsCamera: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Color.clear.frame(width: 18, height: 1)
                SectionLabel(plural(count, "file")).frame(width: FileColumns.name, alignment: .leading)
                SectionLabel("Taken").frame(width: FileColumns.taken, alignment: .leading)
                if showsCamera {
                    SectionLabel("Camera").frame(width: FileColumns.camera, alignment: .leading)
                }
                SectionLabel("Goes to").frame(maxWidth: .infinity, alignment: .leading)
                SectionLabel("Status").frame(width: FileColumns.status, alignment: .trailing)
            }
            .padding(.horizontal, 20)
            .padding(.top, 18)
            .padding(.bottom, 8)
            Hairline()
        }
        .background(Theme.bg)
        .padding(.bottom, 4)
    }
}

struct DestinationsCard: View {
    let destinations: [Destination]
    var reveal: ((String) -> Void)? = nil

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(destinations.enumerated()), id: \.element.id) { index, destination in
                if index > 0 {
                    Hairline().padding(.leading, 46)
                }
                DestinationRow(destination: destination, reveal: reveal)
            }
        }
        .card()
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

    private var fresh: Bool { destination.fresh > 0 }

    var body: some View {
        HStack(spacing: 10) {
            IconTile(symbol: symbol, tint: fresh ? Theme.accent : Theme.text3, size: 26)
            Text(destination.title)
                .font(.system(size: 13, weight: fresh ? .medium : .regular))
                .monospacedDigit()
                .foregroundColor(fresh ? Theme.text : Theme.text2)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 8)
            Text(destination.note)
                .font(.system(size: 12))
                .monospacedDigit()
                .foregroundColor(Theme.text2)
                .lineLimit(1)
            Text(destination.bytes > 0 ? formatBytes(destination.bytes) : "")
                .font(.system(size: 12))
                .monospacedDigit()
                .foregroundColor(Theme.text3)
                .frame(width: 64, alignment: .trailing)
        }
        .padding(.horizontal, 10)
        .frame(height: 40)
        .contentShape(Rectangle())
        .contextMenu {
            if destination.kind == .folder, let reveal = reveal {
                Button("Show in Finder") { reveal(destination.title) }
            }
        }
    }
}

/// What to show for one file: where it goes and how it stands, before and after the import.
struct FileStatus {
    enum Tone {
        /// New: about to be imported.
        case fresh
        case good
        case warn
        case bad
        case held
        /// Nothing to do, or nothing done.
        case quiet
    }

    var symbol: String
    var tone: Tone
    var text: String
    var place: String
    var help: String = ""

    var color: Color {
        switch tone {
        case .fresh: return Theme.accent
        case .good: return Theme.positive
        case .warn: return Theme.critical
        case .bad: return Theme.negative
        case .held: return Theme.info
        case .quiet: return Theme.text3
        }
    }

    /// The status in words: plain for a new file, in the tone's colour otherwise.
    var textColor: Color { tone == .fresh ? Theme.text : color }

    /// Where it goes: dimmed when nothing happens to the file.
    var placeColor: Color { tone == .quiet ? Theme.text3 : Theme.text2 }

    private static let goneBefore = "It was imported and verified before, and is no longer where it was put. It is left alone."

    /// `favorites`: what makes a picture a favorite in Immich.
    static func of(_ row: FileRow, favorites: FavoriteRule) -> FileStatus {
        if let r = row.result {
            switch r.outcome {
            case .imported:
                return FileStatus(symbol: "checkmark.circle.fill", tone: .good, text: "Imported", place: r.detail + sidecarNote(row.item))
            case .uploaded:
                let place = r.favorite ? favoritePlace(row.item, favorites) : "Immich"
                if r.verified {
                    return FileStatus(symbol: "checkmark.circle.fill", tone: .good, text: "Uploaded", place: place)
                }
                return FileStatus(symbol: "checkmark.circle", tone: .warn, text: "Uploaded, not confirmed", place: place, help: r.detail)
            case .present:
                return FileStatus(symbol: "checkmark.circle", tone: .quiet, text: "Already there", place: r.detail)
            case .rejected:
                return FileStatus(symbol: "xmark.bin", tone: .quiet, text: "Rejected in Hyperfocal", place: r.detail)
            case .gone:
                return FileStatus(symbol: "arrow.uturn.backward.circle", tone: .quiet, text: "Imported before", place: r.detail, help: goneBefore)
            case .held:
                return FileStatus(symbol: "tray.full", tone: .held, text: "Held on this Mac", place: r.detail)
            case .ignored:
                return FileStatus(symbol: "minus.circle", tone: .quiet, text: "Stays on the card", place: row.item.file.kind == .picture ? "Immich isn't set up" : "")
            case .failed:
                return FileStatus(symbol: "exclamationmark.triangle.fill", tone: .bad, text: "Failed", place: r.detail, help: r.detail)
            case .skipped:
                return row.item.held != nil
                    ? FileStatus(symbol: "tray.full", tone: .held, text: "Still held", place: placeOfHeld(row, favorites))
                    : FileStatus(symbol: "pause.circle", tone: .quiet, text: "Not sent", place: r.detail)
            }
        }
        if row.item.held != nil {
            let library = row.item.file.kind == .raw
            return FileStatus(symbol: "tray.full", tone: .held, text: library ? "RAW, held here" : "JPEG, held here", place: placeOfHeld(row, favorites))
        }
        switch row.planned {
        case .copy(let dest):
            return FileStatus(symbol: "circle", tone: .fresh, text: "New", place: dest + sidecarNote(row.item))
        case .unchecked(let dest):
            return FileStatus(symbol: "circle.dashed", tone: .fresh, text: "New (library not checked)", place: dest)
        case .upload:
            return FileStatus(symbol: "circle", tone: .fresh, text: "New", place: row.item.isFavorite(by: favorites) ? favoritePlace(row.item, favorites) : "Immich")
        case .present(let path):
            return FileStatus(symbol: "checkmark.circle", tone: .quiet, text: "Already there", place: path)
        case .rejected(let path):
            return FileStatus(symbol: "xmark.bin", tone: .quiet, text: "Rejected in Hyperfocal", place: path)
        case .gone(let path):
            return FileStatus(symbol: "arrow.uturn.backward.circle", tone: .quiet, text: "Imported before", place: path, help: goneBefore)
        case .held(let path):
            return FileStatus(symbol: "tray.full", tone: .held, text: "Held on this Mac", place: path)
        case .ignored:
            let why = row.item.file.kind == .picture ? "Immich isn't set up" : ""
            return FileStatus(symbol: "minus.circle", tone: .quiet, text: "Stays on the card", place: why)
        }
    }
}

/// Where a held photo will go when it is sent.
private func placeOfHeld(_ row: FileRow, _ favorites: FavoriteRule) -> String {
    if case .copy(let dest) = row.planned { return dest + sidecarNote(row.item) }
    return row.item.isFavorite(by: favorites) ? favoritePlace(row.item, favorites) : "Immich"
}

/// " + .dop, .xmp" after a photo's place: the sidecars that go with it.
private func sidecarNote(_ item: Item) -> String {
    guard !item.sidecars.isEmpty else { return "" }
    return " + " + item.sidecars.map { "." + splitName($0.name).ext.lowercased() }.joined(separator: ", ")
}

/// "Immich, favorite ★★★": a picture that is a favorite there for its stars; or
/// "Immich, favorite (protected)".
private func favoritePlace(_ item: Item, _ rule: FavoriteRule) -> String {
    if item.protected && !item.isFavorite(by: FavoriteRule(stars: rule.stars)) { return "Immich, favorite (protected)" }
    return "Immich, favorite " + String(repeating: "★", count: min(max(item.stars ?? 0, 0), 5))
}

struct FileRowView: View {
    let row: FileRow
    let favorites: FavoriteRule
    let showsCamera: Bool
    @State private var hovering = false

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
        let status = FileStatus.of(row, favorites: favorites)
        HStack(spacing: 10) {
            Image(systemName: status.symbol)
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(status.color)
                .frame(width: 18)
            Text(row.item.file.name)
                .foregroundColor(status.tone == .quiet ? Theme.text2 : Theme.text)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(width: FileColumns.name, alignment: .leading)
            Text(taken)
                .monospacedDigit()
                .foregroundColor(Theme.text2)
                .lineLimit(1)
                .frame(width: FileColumns.taken, alignment: .leading)
            if showsCamera {
                Text(row.item.meta.camera ?? "")
                    .foregroundColor(Theme.text2)
                    .lineLimit(1)
                    .frame(width: FileColumns.camera, alignment: .leading)
            }
            Text(status.place)
                .monospacedDigit()
                .foregroundColor(status.placeColor)
                .lineLimit(1)
                .truncationMode(.head)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(status.text)
                .foregroundColor(status.textColor)
                .lineLimit(1)
                .frame(width: FileColumns.status, alignment: .trailing)
        }
        .font(.system(size: 12.5))
        .padding(.horizontal, 12)
        .frame(height: 28)
        .background(hovering ? Theme.surface2 : Color.clear)
        .clipShape(RoundedRectangle(cornerRadius: Theme.radiusSmall, style: .continuous))
        .padding(.horizontal, 8)
        .onHover { hovering = $0 }
        .help(status.help.isEmpty ? row.item.file.rel : status.help)
    }
}

// MARK: Preview

private struct ChipInfo: Identifiable {
    let id: String
    var text: String
    var symbol: String? = nil
    var tint: Color = Theme.text2
}

/// A line of chips that scrolls sideways when the window is too narrow for them.
private struct ChipRow: View {
    let chips: [ChipInfo]

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(chips) { chip in
                    Chip(text: chip.text, symbol: chip.symbol, tint: chip.tint)
                }
            }
        }
    }
}

/// Something worth knowing before pressing Import.
private struct Notice: View {
    let text: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Image(systemName: "info.circle").foregroundColor(Theme.text3)
            Text(text).foregroundColor(Theme.text2).fixedSize(horizontal: false, vertical: true)
        }
        .font(.system(size: 12))
    }
}

struct PreviewView: View {
    @ObservedObject var model: AppModel

    private var headline: String {
        let o = model.overview
        if o.work == 0 {
            return model.rows.isEmpty ? "No photos on \(model.sourceName)" : "Nothing new on \(model.sourceName)"
        }
        return "\(plural(o.work, "photo")) to import from \(model.sourceName)"
    }

    /// Pictures that will be favorites in Immich. (Counted here, so a change in Settings shows at once.)
    private var favorites: Int {
        let rule = model.settings.favorites
        guard rule.isOn, model.overview.toImmich > 0 else { return 0 }
        return model.rows.filter { $0.planned == .upload && $0.item.isFavorite(by: rule) }.count
    }

    private var chips: [ChipInfo] {
        let o = model.overview
        let favorites = self.favorites
        var out: [ChipInfo] = []
        if o.toImmich > 0 { out.append(ChipInfo(id: "immich", text: "\(plural(o.toImmich, "JPEG")) for Immich", symbol: "photo", tint: Theme.text)) }
        if o.toLibrary > 0 { out.append(ChipInfo(id: "library", text: "\(o.toLibrary) RAW for the library", symbol: "folder", tint: Theme.text)) }
        if favorites > 0 { out.append(ChipInfo(id: "favorites", text: plural(favorites, "favorite"), symbol: "heart", tint: Theme.text)) }
        if o.bytes > 0 { out.append(ChipInfo(id: "bytes", text: formatBytes(o.bytes))) }
        if o.already > 0 { out.append(ChipInfo(id: "already", text: "\(o.already) already imported", symbol: "checkmark")) }
        if o.rejected > 0 { out.append(ChipInfo(id: "rejected", text: "\(o.rejected) rejected in Hyperfocal", symbol: "xmark")) }
        if o.held > 0 { out.append(ChipInfo(id: "held", text: "\(o.held) held on this Mac", symbol: "tray.full", tint: Theme.info)) }
        if o.videos > 0 { out.append(ChipInfo(id: "videos", text: "\(plural(o.videos, "video")) left alone", symbol: "video")) }
        return out
    }

    private var goneText: String {
        if model.includeGone { return "Importing again what was imported before and is no longer in the library" }
        let n = model.overview.gone
        return "\(plural(n, "photo")) imported before \(n == 1 ? "is" : "are") no longer in the library. Import again"
    }

    /// Showing a folder in Finder needs the library to be connected.
    private var reveal: ((String) -> Void)? {
        guard model.libraryPath != nil else { return nil }
        return { folder in model.revealLibrary(folder) }
    }

    @ViewBuilder private var summary: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 16) {
                Text(headline).font(.system(size: 20, weight: .semibold)).lineLimit(2)
                Spacer(minLength: 12)
                actions
            }
            if !chips.isEmpty {
                ChipRow(chips: chips)
            }
            if model.overview.work > 0 {
                Notice(text: explanation)
            }
            if model.overview.gone > 0 || model.includeGone {
                Toggle(
                    isOn: Binding(
                        get: { model.includeGone },
                        set: { on in
                            model.includeGone = on
                            model.readAgain()
                        })
                ) {
                    Text(goneText).foregroundColor(Theme.text2)
                }
                .toggleStyle(.checkbox)
            }
            ForEach(model.cautions, id: \.self) { text in
                Notice(text: text)
            }
        }
    }

    /// One button: always does what it says, whatever the setting for new cards. The one
    /// that setting names is highlighted, and is what Return presses.
    @ViewBuilder private func button(_ mode: HoldMode, _ title: String, _ help: String) -> some View {
        let chosen = model.settings.holdByDefault == mode
        let base = Button(title) { model.startImport(mode) }
            .hf(chosen ? .primary : .secondary, .large)
            .disabled(!model.canImport(mode))
            .help(help)
        if chosen {
            base.keyboardShortcut(.defaultAction)
        } else {
            base
        }
    }

    @ViewBuilder private var actions: some View {
        HStack(spacing: 8) {
            button(.raw, "Hold RAW", "Uploads the JPEGs to Immich now, and keeps the RAW photos on this Mac to send later")
            button(.all, "Hold All", "Keeps everything on this Mac, to send to the server later")
            button(
                .none, model.overview.work > 0 ? "Import \(plural(model.overview.work, "Photo"))" : "Import",
                "Uploads the JPEGs to Immich, then copies the RAW photos to the library")
        }
        .fixedSize()
    }

    /// What the three buttons do, in a line; or why importing can't start.
    private var explanation: String {
        if let blocker = model.blocker(.none), !blocker.isEmpty, model.overview.work > 0 { return blocker }
        let o = model.overview
        if o.toLibrary > 0 && o.toImmich > 0 {
            return "Import sends the JPEGs first, then the RAW photos. Hold RAW sends only the JPEGs now and keeps the RAW photos on this Mac for later. Hold All keeps everything for later."
        }
        return "Hold keeps the photos on this Mac, checked, to send to the server later."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            summary
            .padding(.horizontal, 20)
            .padding(.top, 18)
            .padding(.bottom, 16)
            Hairline()
            FileTable(destinations: model.overview.destinations, rows: model.rows, favorites: model.settings.favorites, reveal: reveal)
        }
    }
}

// MARK: Importing

/// One kind of file, and how far it is: "JPEGs to Immich, 34 of 120".
private struct StageTile: View {
    enum State {
        case waiting
        case active
        case done
    }

    let symbol: String
    let title: String
    let count: StageCount
    let state: State

    private var note: String {
        switch state {
        case .waiting: return "Next"
        case .active: return count.held ? "Holding" : "Now"
        case .done: return "Done"
        }
    }

    private var tint: Color {
        switch state {
        case .waiting: return Theme.text3
        case .active: return count.held ? Theme.info : Theme.accent
        case .done: return Theme.positive
        }
    }

    var body: some View {
        HStack(spacing: 12) {
            IconTile(symbol: state == .done ? "checkmark" : symbol, tint: tint, size: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .medium)).foregroundColor(state == .waiting ? Theme.text2 : Theme.text)
                Text("\(count.done) of \(count.total)").font(.system(size: 12)).monospacedDigit().foregroundColor(Theme.text2)
            }
            Spacer(minLength: 8)
            Text(note).font(.system(size: 12, weight: .semibold)).foregroundColor(tint)
        }
        .lineLimit(1)
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity)
        .frame(height: 56)
        .background(state == .active ? Theme.surface2 : Color.clear)
        .card(radius: Theme.radius)
    }
}

/// The progress of an import, or of sending held photos: what is happening, how far it
/// is, and what comes next.
struct ProgressPanel: View {
    @ObservedObject var state: ProgressState
    let stop: () -> Void

    private var title: String {
        if state.stopping { return "Stopping…" }
        guard let p = state.value else { return "Getting ready…" }
        if p.name.isEmpty { return p.activity + "…" }
        switch p.stage {
        case .pictures: return p.pictures.held ? "Holding the JPEGs on this Mac" : "Uploading the JPEGs to Immich"
        case .raws: return p.raws.held ? "Holding the RAW photos on this Mac" : "Copying the RAW photos to the library"
        case .finishing: return "Finishing…"
        }
    }

    private var detail: String {
        guard let p = state.value else { return " " }
        var parts: [String] = []
        if let left = p.secondsLeft { parts.append(formatDuration(left) + " left") }
        if let rate = p.bytesPerSecond, rate > 0 { parts.append(String(format: "%.1f MB/s", rate / 1e6)) }
        if p.atOnce > 1 { parts.append("\(p.atOnce) at a time") }
        if !p.name.isEmpty { parts.append(p.activity == "Checking the copy of" ? "checking \(p.name)" : p.name) }
        return parts.isEmpty ? " " : parts.joined(separator: "  ·  ")
    }

    private func tileState(_ stage: ImportStage, _ now: ImportStage) -> StageTile.State {
        if now == stage { return .active }
        return stage == .raws && now == .pictures ? .waiting : .done
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.system(size: 20, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                    Text(detail).font(.system(size: 12)).monospacedDigit().foregroundColor(Theme.text2).lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 12)
                Button("Stop") { stop() }
                    .hf()
                    .disabled(state.stopping)
            }
            SpectrumBar(fraction: state.value?.fraction ?? 0)
            if let p = state.value, p.pictures.total + p.raws.total > 0 {
                HStack(spacing: 10) {
                    if p.pictures.total > 0 {
                        StageTile(
                            symbol: "photo", title: p.pictures.held ? "JPEGs, held on this Mac" : "JPEGs to Immich", count: p.pictures,
                            state: tileState(.pictures, p.stage))
                    }
                    if p.raws.total > 0 {
                        StageTile(
                            symbol: "folder", title: p.raws.held ? "RAW, held on this Mac" : "RAW to the library", count: p.raws,
                            state: tileState(.raws, p.stage))
                    }
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 18)
    }
}

struct ImportingView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            ProgressPanel(state: model.progress) { model.stopImport() }
            Hairline()
            FileTable(destinations: [], rows: model.rows, favorites: model.settings.favorites)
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

private struct SummaryRow: View {
    let line: SummaryLine

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: line.symbol).font(.system(size: 12, weight: .medium)).foregroundColor(line.color).frame(width: 18)
            Text(line.text).foregroundColor(Theme.text2).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        }
    }
}

private struct Headline {
    var title: String
    var symbol: String
    var color: Color
}

struct FinishedView: View {
    @ObservedObject var model: AppModel

    /// "12 JPEGs and 40 RAW photos": what is held.
    private func heldWords(_ s: ImportSummary) -> String {
        var pictures = 0
        var raws = 0
        for (row, r) in zip(model.rows, s.results) where r.outcome == .held {
            if row.item.file.kind == .raw { raws += 1 } else { pictures += 1 }
        }
        return heldKinds(pictures: pictures, raws: raws)
    }

    private func lines(_ s: ImportSummary) -> [SummaryLine] {
        var out: [SummaryLine] = []
        if s.count(.uploaded) > 0 {
            out.append(SummaryLine(symbol: "checkmark.circle.fill", color: Theme.positive, text: "\(plural(s.count(.uploaded), "JPEG")) uploaded to Immich\(s.favorites > 0 ? ", \(s.favorites) as \(s.favorites == 1 ? "a favorite" : "favorites")" : "")"))
        }
        let imported = s.count(.imported)
        if imported > 0 {
            let folders = s.folders.map { "\($0.folder) (\($0.count))" }.joined(separator: ", ")
            out.append(SummaryLine(symbol: "checkmark.circle.fill", color: Theme.positive, text: "\(plural(imported, "photo")) copied to the library and checked: \(folders)"))
        }
        if s.sidecars > 0 {
            out.append(SummaryLine(symbol: "doc.badge.gearshape", color: Theme.positive, text: "\(plural(s.sidecars, "sidecar")) (.xmp, .dop) copied with \(s.sidecars == 1 ? "its photo" : "their photos")"))
        }
        if s.count(.held) > 0 {
            out.append(SummaryLine(symbol: "tray.full", color: Theme.info, text: "\(heldWords(s)) held on this Mac. \(model.heldPlan)"))
        }
        if s.count(.present) > 0 {
            out.append(SummaryLine(symbol: "checkmark.circle", color: Theme.text3, text: "\(s.count(.present)) already there"))
        }
        if s.count(.rejected) > 0 {
            out.append(SummaryLine(symbol: "xmark.bin", color: Theme.text3, text: "\(s.count(.rejected)) rejected in Hyperfocal earlier, and left rejected"))
        }
        if s.count(.gone) > 0 {
            out.append(SummaryLine(symbol: "arrow.uturn.backward.circle", color: Theme.text3, text: "\(s.count(.gone)) imported before and since moved or removed, and left alone"))
        }
        if s.count(.ignored) > 0 {
            out.append(SummaryLine(symbol: "minus.circle", color: Theme.text3, text: "\(plural(s.count(.ignored), "video or other file", "videos and other files")) left on the card"))
        }
        if s.count(.skipped) > 0 {
            out.append(SummaryLine(symbol: "pause.circle", color: Theme.critical, text: "\(plural(s.count(.skipped), "photo")) not sent, and still on the card"))
        }
        if let speeds = s.speeds {
            out.append(SummaryLine(symbol: "speedometer", color: Theme.text3, text: speeds))
        }
        if s.rescanAsked {
            out.append(SummaryLine(symbol: "arrow.triangle.2.circlepath", color: Theme.text3, text: "Hyperfocal is looking for the new photos"))
        } else if let why = s.rescanProblem {
            out.append(SummaryLine(symbol: "exclamationmark.triangle", color: Theme.critical, text: "Hyperfocal wasn't told about the new photos: \(why)"))
        }
        if let deleted = model.deleted {
            let kept = model.notDeleted > 0 ? "; \(model.notDeleted) couldn't be deleted" : ""
            out.append(SummaryLine(symbol: "trash", color: Theme.text3, text: "\(plural(deleted, "imported photo")) deleted from the card\(kept)"))
        }
        if model.ejected {
            out.append(SummaryLine(symbol: "eject", color: Theme.text3, text: "The card was ejected and can be removed"))
        }
        return out
    }

    private func headline(_ s: ImportSummary) -> Headline {
        if s.stopped { return Headline(title: "Stopped", symbol: "stop.circle.fill", color: Theme.critical) }
        if s.count(.failed) > 0 {
            return Headline(title: "Finished with \(plural(s.count(.failed), "problem"))", symbol: "exclamationmark.triangle.fill", color: Theme.critical)
        }
        if s.problem != nil { return Headline(title: "Finished, without the JPEGs", symbol: "exclamationmark.triangle.fill", color: Theme.critical) }
        let did = s.count(.imported) + s.count(.uploaded) + s.count(.held)
        if did == 0 { return Headline(title: "Nothing new to import", symbol: "checkmark.circle.fill", color: Theme.text2) }
        if s.count(.held) > 0 && s.count(.imported) + s.count(.uploaded) == 0 {
            return Headline(title: "Held on this Mac", symbol: "tray.full.fill", color: Theme.info)
        }
        if s.count(.held) > 0 { return Headline(title: "Import complete, with photos held", symbol: "checkmark.circle.fill", color: Theme.positive) }
        return Headline(title: "Import complete", symbol: "checkmark.circle.fill", color: Theme.positive)
    }

    @ViewBuilder private func failures(_ s: ImportSummary) -> some View {
        if !s.failures.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(s.failures.prefix(6).enumerated()), id: \.offset) { _, f in
                    SummaryRow(line: SummaryLine(symbol: "exclamationmark.triangle.fill", color: Theme.negative, text: "\(f.name): \(f.why)"))
                }
                if s.failures.count > 6 {
                    Text("…and \(s.failures.count - 6) more, marked in the list below.").foregroundColor(Theme.text3).padding(.leading, 26)
                }
            }
        }
    }

    @ViewBuilder private func actions(_ s: ImportSummary) -> some View {
        HStack(spacing: 8) {
            Button("Done") { model.done() }
                .hf(.primary)
                .keyboardShortcut(.defaultAction)
            if s.count(.held) > 0 {
                Button("Show Held Photos") { model.showHeld() }.hf()
            }
            if model.deleted == nil && !s.deletable.isEmpty && !model.ejected {
                Button("Delete from Card…") { model.offerDelete() }.hf(.danger)
            }
            if model.sourceVolume != nil && !model.ejected {
                Button("Eject") { model.eject() }.hf()
            }
            if model.libraryPath != nil && s.count(.imported) > 0 {
                Button("Show in Finder") { model.revealLibrary(s.folders.first?.folder) }.hf()
            }
            Spacer(minLength: 8)
            Button("Show Log") { model.openLog() }.hf(.ghost)
        }
    }

    @ViewBuilder private func report(_ s: ImportSummary) -> some View {
        let head = headline(s)
        HStack(alignment: .top, spacing: 14) {
            IconTile(symbol: head.symbol, tint: head.color, size: 44)
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(head.title).font(.system(size: 20, weight: .semibold))
                    if let problem = s.problem {
                        Text(problem).foregroundColor(Theme.text2).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    }
                }
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(lines(s)) { line in
                        SummaryRow(line: line)
                    }
                    failures(s)
                }
                actions(s)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 18)
        .padding(.bottom, 16)
    }

    var body: some View {
        if let s = model.summary {
            VStack(alignment: .leading, spacing: 0) {
                report(s)
                Hairline()
                FileTable(destinations: [], rows: model.rows, favorites: model.settings.favorites)
            }
        } else {
            EmptyState(model: model)
        }
    }
}
