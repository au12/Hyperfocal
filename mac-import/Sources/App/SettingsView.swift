// The settings window: a sidebar with a pane for each part of the app. The rows and
// fields are in SettingsParts.swift. Longer explanations are in the README, not here.

import AppKit
import SwiftUI

/// (Their numbers are what --settings takes, for the pictures in Tests/window.sh.)
enum SettingsPane: Int, CaseIterable, Identifiable {
    case library
    case folders
    case immich
    case hyperfocal
    case importing
    case holding
    case openIn
    case advanced

    var id: Int { rawValue }

    /// The sidebar's groups.
    static let groups: [(title: String, panes: [SettingsPane])] = [
        ("Where photos go", [.library, .folders, .immich, .hyperfocal]),
        ("Importing", [.importing, .holding]),
        ("App", [.openIn, .advanced]),
    ]

    var title: String {
        switch self {
        case .library: return "Library"
        case .folders: return "Folders"
        case .immich: return "Immich"
        case .hyperfocal: return "Hyperfocal"
        case .importing: return "Cards"
        case .holding: return "Holding"
        case .openIn: return "Open in"
        case .advanced: return "Advanced"
        }
    }

    var symbol: String {
        switch self {
        case .library: return "externaldrive"
        case .folders: return "folder"
        case .immich: return "photo.on.rectangle"
        case .hyperfocal: return "camera.aperture"
        case .importing: return "sdcard"
        case .holding: return "tray.full"
        case .openIn: return "arrow.up.forward.app"
        case .advanced: return "slider.horizontal.3"
        }
    }

    var summary: String {
        switch self {
        case .library: return "The folder on your server that RAW photos are copied to."
        case .folders: return "How RAW photos are filed inside the library."
        case .immich: return "Where JPEGs are uploaded."
        case .hyperfocal: return "Checks the copies on the server, and shows new photos right away."
        case .importing: return "What happens when a card goes in, and when its import is done."
        case .holding: return "Keeping photos on this Mac, to send to the server later."
        case .openIn: return "Opening a photo from Hyperfocal in an editor on this Mac."
        case .advanced: return "Speed, the import history and the log."
        }
    }
}

struct SettingsView: View {
    static let size = CGSize(width: 860, height: 660)

    @ObservedObject var model: AppModel
    @State var pane: SettingsPane

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(SettingsPane.groups, id: \.title) { group in
                    Text(group.title)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(Theme.text3)
                        .padding(.leading, 9)
                        .padding(.top, group.title == SettingsPane.groups[0].title ? 4 : 16)
                        .padding(.bottom, 4)
                    ForEach(group.panes) { item in
                        SidebarItem(pane: item, selected: item == pane) { pane = item }
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(10)
            .frame(width: 190)
            .frame(maxHeight: .infinity)
            .background(Theme.shell)
            Rectangle().fill(Theme.border).frame(width: 1)
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(pane.title).font(.system(size: 20, weight: .semibold))
                    Text(pane.summary).font(.system(size: 13)).foregroundColor(Theme.text2)
                }
                .padding(.horizontal, 26)
                .padding(.top, 16)
                .padding(.bottom, 8)
                detail.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(Theme.bg)
        }
        .foregroundColor(Theme.text)
        .tint(Theme.accent)
        .frame(width: SettingsView.size.width, height: SettingsView.size.height)
    }

    @ViewBuilder private var detail: some View {
        switch pane {
        case .library: LibrarySettings(model: model)
        case .folders: FolderSettings(model: model)
        case .immich: ImmichSettings(model: model)
        case .hyperfocal: HyperfocalSettings(model: model)
        case .importing: CardSettings(model: model)
        case .holding: HoldingSettings(model: model)
        case .openIn: OpenInSettings()
        case .advanced: AdvancedSettings(model: model)
        }
    }
}

private struct SidebarItem: View {
    let pane: SettingsPane
    let selected: Bool
    let choose: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: choose) {
            HStack(spacing: 9) {
                Image(systemName: pane.symbol)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(selected ? Theme.accent : Theme.text2)
                    .frame(width: 20)
                Text(pane.title)
                    .font(.system(size: 13, weight: selected ? .medium : .regular))
                    .foregroundColor(Theme.text)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 9)
            .frame(height: 30)
            .background(selected ? Theme.accentBgStrong : (hovering ? Theme.surface2 : Color.clear))
            .clipShape(RoundedRectangle(cornerRadius: Theme.radiusSmall, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

// MARK: Where photos go

struct LibrarySettings: View {
    @ObservedObject var model: AppModel

    var body: some View {
        SettingsPage {
            SettingsGroup("Library") {
                SettingRow("Library folder", "The folder that holds your year folders. Connect the share in Finder once, then choose it here.") {
                    FolderValue(path: model.settings.expectedLibraryPath, button: "Choose…") { model.chooseLibraryFolder() }
                }
            }
            SettingsGroup("Network share") {
                SettingsNote("Filled in when you choose the folder, and connected by itself when it has dropped. For a library on a disk, leave Server empty.")
                SettingRow("Server", "Its IP address. Often much faster than its name.") {
                    ValueField("Server", text: $model.settings.server, prompt: "10.0.10.5")
                }
                if isBonjourName(model.settings.server) {
                    SettingsNote("This is the server's name, which can make copying many times slower.", warning: true) {
                        Button("Use Its Address") { model.useServerAddress() }.hf(.secondary, .small)
                    }
                }
                if let note = model.addressNote {
                    SettingsNote(note)
                }
                SettingRow("Share") {
                    ValueField("Share", text: $model.settings.share, prompt: "Photo")
                }
                SettingRow("Folder in the share") {
                    ValueField("Folder in the share", text: $model.settings.folder, prompt: "Library")
                }
                SettingRow("User name", "macOS asks for the password the first time, and keeps it in your keychain.") {
                    ValueField("User name", text: $model.settings.user, prompt: "Your name on the server")
                }
                TestRow(
                    model: model, name: "library", detail: "Connects the share, writes to it, and says how fast it is.", enabled: model.settings.hasLibrary
                ) { model.testLibrary() }
            }
        }
    }
}

struct FolderSettings: View {
    @ObservedObject var model: AppModel

    private let sample = WallTime(year: 2026, month: 12, day: 5, hour: 14, minute: 3, second: 22)

    private func example(_ template: String) -> String {
        if let problem = folderTemplateProblem(template) { return problem }
        return "5 December 2026 goes to \(expandFolder(template, date: sample) ?? "")"
    }

    private func matchBinding(_ i: Int) -> Binding<String> {
        Binding(
            get: { i < model.settings.rules.cameras.count ? model.settings.rules.cameras[i].match : "" },
            set: { if i < model.settings.rules.cameras.count { model.settings.rules.cameras[i].match = $0 } })
    }

    private func folderBinding(_ i: Int) -> Binding<String> {
        Binding(
            get: { i < model.settings.rules.cameras.count ? model.settings.rules.cameras[i].folder : "" },
            set: { if i < model.settings.rules.cameras.count { model.settings.rules.cameras[i].folder = $0 } })
    }

    private func remove(_ i: Int) {
        if i < model.settings.rules.cameras.count { model.settings.rules.cameras.remove(at: i) }
    }

    private func cameraDetail(_ i: Int) -> String {
        guard i < model.settings.rules.cameras.count else { return "" }
        return example(model.settings.rules.cameras[i].folder)
    }

    var body: some View {
        SettingsPage {
            SettingsGroup("Every camera") {
                SettingRow("Folder", example(model.settings.rules.defaultFolder)) {
                    ValueField("Folder", text: $model.settings.rules.defaultFolder, prompt: "{YYYY}/{MM}{DD}")
                }
                SettingsNote("{YYYY} or {YY} is the year, {MM} the month and {DD} the day the photo was taken.")
            }
            SettingsGroup("Cameras with a folder of their own") {
                ForEach(Array(model.settings.rules.cameras.indices), id: \.self) { i in
                    SettingRow("Camera name contains", cameraDetail(i)) {
                        HStack(spacing: 8) {
                            ValueField("Camera", text: matchBinding(i), prompt: "GR III", width: 110)
                            Image(systemName: "arrow.right").font(.system(size: 11, weight: .semibold)).foregroundColor(Theme.text3)
                            ValueField("Folder", text: folderBinding(i), prompt: "{YYYY}/GRIII/{MM}", width: 170)
                            IconButton(symbol: "trash", help: "Remove this camera") { remove(i) }
                        }
                    }
                }
                SettingRow("Another camera", "Files its photos in a folder you choose, instead of the one above.") {
                    Button("Add a Camera") {
                        model.settings.rules.cameras.append(CameraRule(match: "", folder: "{YYYY}/{MM}{DD}"))
                    }
                    .hf(.secondary, .small)
                }
            }
            SettingsGroup("With the photos") {
                ToggleRow("Copy sidecars", "Edits saved beside a RAW photo (.xmp, .dop) go into the library with it.", isOn: $model.settings.copySidecars)
                SettingRow("Reject folder", "Hyperfocal's folder for rejects. Photos in it count as imported, so a card doesn't bring them back.") {
                    ValueField("Reject folder", text: $model.settings.rejectFolder, prompt: "_Rejected")
                }
            }
        }
    }
}

struct ImmichSettings: View {
    @ObservedObject var model: AppModel

    var body: some View {
        SettingsPage {
            SettingsGroup("Server") {
                SettingRow("Address", "Without one, JPEGs stay on the card.") {
                    ValueField("Address", text: $model.settings.immichURL, prompt: "http://10.0.10.5:2283")
                }
                SettingRow("API key", "Made in Immich under Account Settings → API Keys, with the permission asset.upload.") {
                    ValueField("API key", text: $model.immichKey, prompt: "Paste the key", secret: true)
                }
                TestRow(
                    model: model, name: "immich", detail: "Checks the address and the key.", enabled: !model.settings.immichURL.trimmed.isEmpty
                ) { model.testImmich() }
            }
            SettingsGroup("Favorites") {
                ToggleRow("Photos rated in the camera", "Become favorites in Immich. The RAW photo's stars count for its JPEG.", isOn: $model.settings.favoriteFromStars)
                SettingRow("Fewest stars", active: model.settings.favoriteFromStars) {
                    ChoiceField(
                        "Fewest stars", selection: $model.settings.favoriteStars,
                        choices: (1...5).map { (value: $0, title: String(repeating: "★", count: $0) + "  " + starsAndUp($0)) })
                }
                ToggleRow(
                    "Photos protected in the camera", "Become favorites too. For cameras without star ratings, like the GR III.",
                    isOn: $model.settings.favoriteProtected)
            }
        }
    }
}

struct HyperfocalSettings: View {
    @ObservedObject var model: AppModel

    var body: some View {
        SettingsPage {
            SettingsGroup("Server") {
                SettingRow("Address", "Optional. With it, new photos show in Hyperfocal as soon as they are imported.") {
                    ValueField("Address", text: $model.settings.hyperfocalURL, prompt: "http://10.0.10.5:8080")
                }
                SettingRow("Password", "Only if your Hyperfocal has one.") {
                    ValueField("Password", text: $model.hyperfocalPassword, prompt: "None", secret: true)
                }
                TestRow(
                    model: model, name: "hyperfocal", detail: "Checks the address, and whether Hyperfocal can check copies.",
                    enabled: !model.settings.hyperfocalURL.trimmed.isEmpty
                ) { model.testHyperfocal() }
            }
            SettingsGroup("Checking copies") {
                ToggleRow(
                    "Check copies on the server", "About twice as fast: a copy isn't sent back over the network to be checked.",
                    isOn: $model.settings.checkOnServer)
            }
        }
    }
}

// MARK: Importing

struct CardSettings: View {
    @ObservedObject var model: AppModel

    var body: some View {
        SettingsPage {
            SettingsGroup("When a card goes in") {
                ToggleRow(
                    "Open Hyperfocal Import", "Only for a camera card with photos that aren't imported yet.",
                    isOn: Binding(get: { model.openOnInsert }, set: { model.setOpenOnInsert($0) }))
                ToggleRow("Start importing without asking", isOn: $model.settings.autoImport)
            }
            SettingsGroup("When an import is done") {
                ToggleRow(
                    "Ask to delete the photos from the card", "Only photos that are proven to be on the server. Videos always stay.",
                    isOn: $model.settings.askDelete)
                ToggleRow("Eject the card", "If everything went well.", isOn: $model.settings.ejectWhenDone)
            }
        }
    }
}

struct HoldingSettings: View {
    @ObservedObject var model: AppModel

    var body: some View {
        SettingsPage {
            SettingsGroup("New cards") {
                SettingRow("Usual import", "The highlighted button on the import page. The others are always there beside it.") {
                    ChoiceField(
                        "Usual import", selection: $model.settings.holdByDefault,
                        choices: [
                            (value: HoldMode.none, title: "Import everything"), (value: HoldMode.raw, title: "Hold RAW, upload JPEGs"),
                            (value: HoldMode.all, title: "Hold everything"),
                        ])
                }
            }
            SettingsGroup("When the server is slow or away") {
                ToggleRow("Offer to hold", "Asks during an import whether to hold the RAW photos, or everything.", isOn: $model.settings.offerHold)
                SettingRow("Slow means below", active: model.settings.offerHold) {
                    NumberField("Slow means below", value: $model.settings.slowMBPerSecond, unit: "MB/s")
                }
                SettingRow("And more left than", active: model.settings.offerHold) {
                    NumberField("And more left than", value: $model.settings.slowMinutesLeft, unit: "minutes")
                }
            }
            SettingsGroup("Held photos") {
                ToggleRow(
                    "Send them automatically", "When the server can be reached and the app is open. Never over a metered network.",
                    isOn: $model.settings.sendHeldByItself)
                SettingRow("Kept in") {
                    FolderValue(path: model.holdFolder, button: "Show") {
                        try? FileManager.default.createDirectory(atPath: model.holdFolder, withIntermediateDirectories: true)
                        model.revealHeld()
                    }
                }
                SettingRow("Waiting now") {
                    HStack(spacing: 8) {
                        Text(model.heldCount == 0 ? "None" : plural(model.heldCount, "photo")).font(.system(size: 13)).monospacedDigit()
                        if model.heldCount > 0 {
                            Button("Review") { model.showHeld() }.hf(.secondary, .small)
                        }
                    }
                }
            }
        }
    }
}

// MARK: App

/// What Hyperfocal's Open in may use on this Mac: the folders and apps allowed so far.
struct OpenInSettings: View {
    @State private var roots: [String] = []
    @State private var apps: [String] = []
    @State private var isHandler = true
    @State private var otherHandler = ""

    private func refresh() {
        roots = Allowed.roots
        apps = Allowed.apps.map { OpenIn.shownName(forAllowed: $0) }
        isHandler = OpenIn.isHandler
        otherHandler = OpenIn.handler().map { OpenIn.finderName($0) } ?? ""
    }

    private func value(_ text: String) -> some View {
        Text(text).font(.system(size: 13)).foregroundColor(Theme.text2)
    }

    private func entry(_ name: String, _ symbol: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 12, weight: .medium)).foregroundColor(Theme.text2).frame(width: 18)
            Text(name).font(.system(size: 13)).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .frame(height: 38)
        .overlay(alignment: .bottom) { Hairline() }
    }

    var body: some View {
        SettingsPage {
            SettingsGroup("Links from Hyperfocal") {
                SettingRow("Opened by", "The editors themselves are chosen in Hyperfocal, under Settings → Open in.") {
                    if isHandler {
                        HStack(spacing: 6) {
                            Image(systemName: "checkmark.circle.fill").foregroundColor(Theme.positive)
                            Text("This app").foregroundColor(Theme.text)
                        }
                        .font(.system(size: 13))
                    } else {
                        HStack(spacing: 8) {
                            Text(otherHandler.isEmpty ? "No app" : otherHandler).font(.system(size: 13)).foregroundColor(Theme.critical)
                            Button("Use This App") { OpenIn.claimLinks { refresh() } }.hf(.secondary, .small)
                        }
                    }
                }
            }
            SettingsGroup("Allowed folders") {
                if roots.isEmpty { SettingsNote("None yet. You are asked the first time a photo is opened from one.") }
                ForEach(roots, id: \.self) { entry($0, "folder") }
            }
            SettingsGroup("Allowed apps") {
                if apps.isEmpty { SettingsNote("None yet. You are asked the first time a photo is opened in one.") }
                ForEach(apps, id: \.self) { entry($0, "app") }
            }
            SettingsGroup("Reset") {
                SettingRow("Forget allowed folders and apps", "You are asked again the next time.", active: !(roots.isEmpty && apps.isEmpty)) {
                    Button("Forget") {
                        Allowed.forget()
                        refresh()
                    }
                    .hf(.danger, .small)
                }
            }
        }
        .onAppear { refresh() }
    }
}

struct AdvancedSettings: View {
    @ObservedObject var model: AppModel
    @State private var confirmForget = false

    var body: some View {
        SettingsPage {
            SettingsGroup("Files at a time") {
                SettingRow("JPEGs to Immich", "The usual number is 4. More rarely helps.") {
                    CountField("JPEGs to Immich", value: $model.settings.parallelUploads, in: 1...8)
                }
                SettingRow("RAW photos to the library", "The usual number is 3.") {
                    CountField("RAW photos to the library", value: $model.settings.parallelCopies, in: 1...8)
                }
            }
            SettingsGroup("History and log") {
                SettingRow("Log", "What each import did, file by file.") {
                    Button("Show Log") { model.openLog() }.hf(.secondary, .small)
                }
                SettingRow("Import history", "Every photo imported from this Mac, so a card read again adds nothing.") {
                    Button("Forget…") { confirmForget = true }.hf(.danger, .small)
                }
            }
        }
        .alert("Forget what was imported?", isPresented: $confirmForget) {
            Button("Forget", role: .destructive) { model.forgetHistory() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("No photo is touched. Cards read afterwards are compared with the library's folders only; photos held on this Mac stay remembered.")
        }
    }
}
