// The settings window: where the library is, how photos are filed, the servers, what
// Hyperfocal's Open in may use, and what happens around an import.

import AppKit
import SwiftUI

enum SettingsPane: Int, CaseIterable, Identifiable {
    case library
    case folders
    case servers
    case openIn
    case general

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .library: return "Library"
        case .folders: return "Folders"
        case .servers: return "Immich & Hyperfocal"
        case .openIn: return "Open in"
        case .general: return "General"
        }
    }

    var symbol: String {
        switch self {
        case .library: return "externaldrive"
        case .folders: return "folder"
        case .servers: return "network"
        case .openIn: return "arrow.up.forward.app"
        case .general: return "gearshape"
        }
    }

    var summary: String {
        switch self {
        case .library: return "Where your photos are kept, and the share it is on."
        case .folders: return "Where a photo is filed, by camera and by the date it was taken."
        case .servers: return "Where JPEGs go, and who checks the copies and is told about new photos."
        case .openIn: return "Opening a photo from Hyperfocal in your editor."
        case .general: return "What happens around an import."
        }
    }
}

struct SettingsView: View {
    @ObservedObject var model: AppModel
    @State var pane: SettingsPane

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(SettingsPane.allCases) { item in
                    SidebarItem(pane: item, selected: item == pane) { pane = item }
                }
                Spacer(minLength: 0)
            }
            .padding(10)
            .frame(width: 204)
            .frame(maxHeight: .infinity)
            .background(Theme.shell)
            Rectangle().fill(Theme.border).frame(width: 1)
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(pane.title).font(.system(size: 18, weight: .semibold))
                    Text(pane.summary).font(.system(size: 12)).foregroundColor(Theme.text2)
                }
                .padding(.horizontal, 22)
                .padding(.top, 16)
                .padding(.bottom, 4)
                detail.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(Theme.bg)
        }
        .foregroundColor(Theme.text)
        .tint(Theme.accent)
        .frame(width: 820, height: 640)
    }

    @ViewBuilder private var detail: some View {
        switch pane {
        case .library: LibrarySettings(model: model)
        case .folders: FolderSettings(model: model)
        case .servers: ServerSettings(model: model)
        case .openIn: OpenInSettings()
        case .general: GeneralSettings(model: model)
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
                    .foregroundColor(selected ? Theme.text : Theme.text2)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 9)
            .frame(height: 32)
            .background(selected ? Theme.accentBgStrong : (hovering ? Theme.surface2 : Color.clear))
            .clipShape(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

/// Small grey explanatory text under a setting.
private struct Hint: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text).font(.system(size: 12)).foregroundColor(Theme.text2).fixedSize(horizontal: false, vertical: true)
    }
}

/// A Test button with its spinner and its answer.
private struct TestRow: View {
    @ObservedObject var model: AppModel
    let name: String
    let enabled: Bool
    let action: () -> Void

    private var passed: Bool { (model.tests[name] ?? "").hasPrefix("✓") }

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Button("Test") { action() }
                .hf(.secondary, .small)
                .disabled(!enabled || model.testing.contains(name))
            if model.testing.contains(name) {
                ProgressView().controlSize(.small)
            }
            if let result = model.tests[name] {
                Text(result)
                    .font(.system(size: 12))
                    .foregroundColor(passed ? Theme.positive : Theme.negative)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
    }
}

/// The settings' forms, on the window's own background.
private struct SettingsForm: ViewModifier {
    func body(content: Content) -> some View {
        content
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
    }
}

struct LibrarySettings: View {
    @ObservedObject var model: AppModel

    private var chosen: String { model.settings.expectedLibraryPath }

    var body: some View {
        Form {
            Section {
                LabeledContent("Library folder") {
                    HStack {
                        Text(chosen.isEmpty ? "Not chosen" : chosen)
                            .foregroundColor(chosen.isEmpty ? Theme.text3 : Theme.text)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                        Button("Choose…") { model.chooseLibraryFolder() }.hf(.secondary, .small)
                    }
                }
                Hint("The folder that holds your year folders, for example /Volumes/Photo/Library. Connect the share in Finder once and choose the folder here: the share's details below are read from it.")
            }
            Section("Share, connected when it isn't") {
                TextField("Server", text: $model.settings.server, prompt: Text("10.0.10.5"))
                TextField("Share", text: $model.settings.share, prompt: Text("Photo"))
                TextField("Name", text: $model.settings.user, prompt: Text("your name on the server"))
                TextField("Folder in the share", text: $model.settings.folder, prompt: Text("Library"))
                if isBonjourName(model.settings.server) {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text("This is the server's Bonjour name. Connecting by its address is often much faster (on one network, 7.5 MB/s by name against 111 MB/s by address).")
                            .font(.system(size: 12)).foregroundColor(Theme.critical).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        Button("Use Its Address") { model.useServerAddress() }.hf(.secondary, .small)
                    }
                }
                if let note = model.addressNote {
                    Hint(note)
                }
                Hint("Before photos are read, written or opened from Hyperfocal, the share is mounted from this server if it isn't already. Put the server's address here (not its name) to always connect by address; a share connected by its Bonjour name is connected again by the address when nothing is using it. macOS asks for the password the first time and keeps it in your keychain; this app never sees it. Leave Server empty for a library on a disk.")
            }
            Section {
                TestRow(model: model, name: "library", enabled: model.settings.hasLibrary) { model.testLibrary() }
            }
        }
        .modifier(SettingsForm())
    }
}

struct FolderSettings: View {
    @ObservedObject var model: AppModel

    private let sample = WallTime(year: 2026, month: 12, day: 5, hour: 14, minute: 3, second: 22)

    private func example(_ template: String) -> String {
        if let problem = folderTemplateProblem(template) { return problem }
        return "A photo taken on 5 December 2026 goes to \(expandFolder(template, date: sample) ?? "")"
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

    var body: some View {
        Form {
            Section("RAW photos") {
                TextField("Folder", text: $model.settings.rules.defaultFolder, prompt: Text("{YYYY}/{MM}{DD}"))
                Hint(example(model.settings.rules.defaultFolder))
                Toggle("Copy sidecars (.xmp, .dop) with their photos", isOn: $model.settings.copySidecars)
                Hint("Edits saved next to a photo (DxO PhotoLab's IMG_0001.CR3.dop, an XMP file from Lightroom, Capture One or darktable) go into the library with it, renamed as the photo is. A sidecar never replaces a file already in the library, and goes only with a photo that is being imported.")
            }
            Section("Cameras with a folder of their own") {
                ForEach(Array(model.settings.rules.cameras.indices), id: \.self) { i in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            TextField("Camera", text: matchBinding(i), prompt: Text("GR III")).labelsHidden().frame(width: 150)
                            Image(systemName: "arrow.right").foregroundColor(Theme.text3)
                            TextField("Folder", text: folderBinding(i), prompt: Text("{YYYY}/GRIII/{MM}")).labelsHidden()
                            IconButton(symbol: "minus.circle", help: "Remove this camera") { remove(i) }
                        }
                        if i < model.settings.rules.cameras.count, let problem = folderTemplateProblem(model.settings.rules.cameras[i].folder) {
                            Text(problem).font(.system(size: 12)).foregroundColor(Theme.negative)
                        }
                    }
                }
                Button("Add a Camera") {
                    model.settings.rules.cameras.append(CameraRule(match: "", folder: "{YYYY}/{MM}{DD}"))
                }
                .hf(.secondary, .small)
                Hint("A camera matches when its name, as the photo records it (“RICOH GR III”, “Canon EOS R6”), contains the text on the left; capitals don't matter. {YYYY}, {YY}, {MM} and {DD} stand for the date the photo was taken, from its EXIF capture time. A photo without one is filed by the file's creation date, and failing that by the day of the import.")
            }
            Section("JPEG and HEIF pictures") {
                Hint("Pictures are not filed in the library. They are uploaded to Immich, which is set up under Immich & Hyperfocal. Videos and all other files are left on the card.")
            }
            Section("Rejects") {
                TextField("Hyperfocal's reject folder", text: $model.settings.rejectFolder, prompt: Text("_Rejected"))
                Hint("A photo you rejected in Hyperfocal sits in this folder beside the others. It counts as imported, so a card that still holds it doesn't bring it back.")
            }
        }
        .modifier(SettingsForm())
    }
}

struct ServerSettings: View {
    @ObservedObject var model: AppModel

    var body: some View {
        Form {
            Section("Immich") {
                TextField("Address", text: $model.settings.immichURL, prompt: Text("http://10.0.10.5:2283"))
                SecureField("API key", text: $model.immichKey)
                Hint("Make the key in Immich under Account Settings → API Keys. It only needs the permission asset.upload. It is kept in your keychain.")
                TestRow(model: model, name: "immich", enabled: !model.settings.immichURL.trimmed.isEmpty) { model.testImmich() }
            }
            Section("Favorites in Immich") {
                Toggle("Mark pictures rated in the camera as favorites", isOn: $model.settings.favoriteFromStars)
                Picker("Rated", selection: $model.settings.favoriteStars) {
                    ForEach(1...5, id: \.self) { stars in
                        Text(String(repeating: "★", count: stars) + "  " + starsAndUp(stars)).tag(stars)
                    }
                }
                .disabled(!model.settings.favoriteFromStars)
                Hint("Goes by the stars you gave a photo in the camera. A JPEG shot together with a RAW photo takes the RAW's stars when it has none of its own. Applies to pictures as they are uploaded; what is already in Immich isn't changed.")
                Toggle("Mark pictures protected in the camera as favorites", isOn: $model.settings.favoriteProtected)
                Hint("Works with any camera, and is the way to do it with one that has no star ratings, like the GR III. Protecting the RAW or the JPEG counts for both. With both switches on, either makes a favorite.")
            }
            Section("Hyperfocal") {
                TextField("Address", text: $model.settings.hyperfocalURL, prompt: Text("http://10.0.10.5:8080"))
                SecureField("Password", text: $model.hyperfocalPassword, prompt: Text("only if Hyperfocal has one"))
                Hint("Optional. After an import Hyperfocal is asked to look for the new photos right away, so they are there when you open it.")
                Toggle("Let Hyperfocal check each copy on the server", isOn: $model.settings.checkOnServer)
                Hint("Hyperfocal sits next to the library, so it can check a copy against the original without the copy coming back over the network: a photo then crosses it once, not twice. A copy Hyperfocal can't vouch for is read back and compared here, as before. Test says whether your Hyperfocal can.")
                TestRow(model: model, name: "hyperfocal", enabled: !model.settings.hyperfocalURL.trimmed.isEmpty) { model.testHyperfocal() }
            }
        }
        .modifier(SettingsForm())
    }
}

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

    var body: some View {
        Form {
            Section {
                LabeledContent("Links from Hyperfocal") {
                    if isHandler {
                        Label("Open with this app", systemImage: "checkmark.circle.fill").foregroundColor(Theme.positive)
                    } else {
                        HStack(spacing: 8) {
                            Text(otherHandler.isEmpty ? "Not taken by any app" : "Go to \(otherHandler)").foregroundColor(Theme.critical)
                            Button("Use This App") { OpenIn.claimLinks { refresh() } }.hf(.secondary, .small)
                        }
                    }
                }
                Hint("In Hyperfocal, Open in (⌘E) and Show in Finder open a photo's original straight from the library, in the editor you chose. This app does the opening, with no window: it connects the library's share first when it has dropped. The library folder and the editors are set in Hyperfocal, under Settings → Open in.")
            }
            Section("Allowed folders") {
                if roots.isEmpty {
                    Text("None yet").foregroundColor(Theme.text3)
                }
                ForEach(roots, id: \.self) { root in
                    Label(root, systemImage: "folder").lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                }
            }
            Section("Allowed apps") {
                if apps.isEmpty {
                    Text("None yet").foregroundColor(Theme.text3)
                }
                ForEach(apps, id: \.self) { app in
                    Label(app, systemImage: "app")
                }
            }
            Section {
                Button("Forget Allowed Folders and Apps") {
                    Allowed.forget()
                    refresh()
                }
                .hf(.secondary, .small)
                .disabled(roots.isEmpty && apps.isEmpty)
                Hint("Any web page can fire a link, so you are asked once for each folder and each app. Only image files inside an allowed folder are ever opened, and nothing is changed, moved or deleted.")
            }
        }
        .modifier(SettingsForm())
        .onAppear { refresh() }
    }
}

struct GeneralSettings: View {
    @ObservedObject var model: AppModel
    @State private var confirmForget = false

    var body: some View {
        Form {
            Section("When a card goes in") {
                Toggle("Open Hyperfocal Import", isOn: Binding(get: { model.openOnInsert }, set: { model.setOpenOnInsert($0) }))
                Toggle("Start importing without asking", isOn: $model.settings.autoImport)
                Hint("Opening is done by a small background item that macOS starts whenever a disk is connected. It opens the app only for a camera card (or a camera that mounts as a drive) that has just gone in with photos not yet imported: not for disk images, backup drives or an empty card. Nothing keeps running in between.")
            }
            Section("When an import is done") {
                Toggle("Ask whether to delete the imported photos from the card", isOn: $model.settings.askDelete)
                Hint("The answer is No unless you choose otherwise. Only photos that were copied and checked can be deleted; videos and everything else always stay.")
                Toggle("Eject the card when everything went well", isOn: $model.settings.ejectWhenDone)
            }
            Section("How many at a time") {
                Stepper(value: $model.settings.parallelCopies, in: 1...8) {
                    Text("Copy \(model.settings.parallelCopies) RAW \(model.settings.parallelCopies == 1 ? "photo" : "photos") to the library at a time")
                }
                Stepper(value: $model.settings.parallelUploads, in: 1...8) {
                    Text("Upload \(model.settings.parallelUploads) \(model.settings.parallelUploads == 1 ? "picture" : "pictures") to Immich at a time")
                }
                Hint("A few at a time keeps the network busy while the card is read and the server stores each file; many more rarely helps. Every copy is still checked against the original.")
            }
            Section("When the server is slow or away") {
                Toggle("Offer to hold the photos on this Mac", isOn: $model.settings.offerHold)
                LabeledContent("Slow means under") {
                    HStack(spacing: 6) {
                        TextField("MB per second", value: $model.settings.slowMBPerSecond, format: .number).labelsHidden().frame(width: 56).multilineTextAlignment(.trailing)
                        Text("MB a second, with more than")
                        TextField("minutes", value: $model.settings.slowMinutesLeft, format: .number).labelsHidden().frame(width: 44).multilineTextAlignment(.trailing)
                        Text("minutes to go")
                    }
                }
                .disabled(!model.settings.offerHold)
                Toggle("Always import to this Mac first", isOn: $model.settings.holdAlways)
                LabeledContent("Holding folder") {
                    HStack {
                        Text((model.holdFolder as NSString).abbreviatingWithTildeInPath).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                        Button("Show") {
                            try? FileManager.default.createDirectory(atPath: model.holdFolder, withIntermediateDirectories: true)
                            model.revealHeld()
                        }
                        .hf(.secondary, .small)
                    }
                }
                Hint("Held photos are copied and checked like any other, laid out as they will be in the library, and sent on whenever the server can be reached while the app is open. They are never deleted from the card until they are on the server.")
            }
            Section("History") {
                HStack {
                    Button("Forget What Was Imported…") { confirmForget = true }.hf(.secondary, .small)
                    Button("Show Log") { model.openLog() }.hf(.secondary, .small)
                }
                Hint("The app remembers every photo it imported, so a card that is read again adds nothing, even when a photo has since been moved or rejected. Forgetting this makes it go by what is in the folders alone.")
            }
        }
        .modifier(SettingsForm())
        .alert("Forget what was imported?", isPresented: $confirmForget) {
            Button("Forget", role: .destructive) { model.forgetHistory() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("No photo is touched. Cards read afterwards are compared with the library's folders only; photos held on this Mac stay remembered.")
        }
    }
}
