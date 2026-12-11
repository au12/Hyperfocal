// The settings window: where the library is, how photos are filed, the servers, and
// what happens around an import.

import AppKit
import SwiftUI

struct SettingsView: View {
    @ObservedObject var model: AppModel
    @State var tab = 0

    private let titles = ["Library", "Folders", "Immich & Hyperfocal", "General"]

    var body: some View {
        VStack(spacing: 0) {
            Picker("Section", selection: $tab) {
                ForEach(0..<titles.count, id: \.self) { i in
                    Text(titles[i]).tag(i)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 20)
            .padding(.top, 14)
            .padding(.bottom, 4)
            Group {
                switch tab {
                case 0: LibrarySettings(model: model)
                case 1: FolderSettings(model: model)
                case 2: ServerSettings(model: model)
                default: GeneralSettings(model: model)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 640, height: 600)
    }
}

/// Small grey explanatory text under a setting.
private struct Hint: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

/// A Test button with its spinner and its answer.
private struct TestRow: View {
    @ObservedObject var model: AppModel
    let name: String
    let enabled: Bool
    let action: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Button("Test") { action() }.disabled(!enabled || model.testing.contains(name))
            if model.testing.contains(name) {
                ProgressView().controlSize(.small)
            }
            if let result = model.tests[name] {
                Text(result)
                    .font(.callout)
                    .foregroundStyle(result.hasPrefix("✓") ? Color.green : Color.red)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
    }
}

struct LibrarySettings: View {
    @ObservedObject var model: AppModel

    var body: some View {
        Form {
            Section {
                LabeledContent("Library folder") {
                    HStack {
                        Text(model.settings.expectedLibraryPath.isEmpty ? "Not chosen" : model.settings.expectedLibraryPath)
                            .foregroundStyle(model.settings.expectedLibraryPath.isEmpty ? Color.secondary : Color.primary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                        Button("Choose…") { model.chooseLibraryFolder() }
                    }
                }
                Hint("The folder that holds your year folders, for example /Volumes/Photo/Library. Connect the share in Finder once and choose the folder here: the share's details below are read from it.")
            }
            Section("Share, connected when it isn't") {
                TextField("Server", text: $model.settings.server, prompt: Text("10.0.10.5"))
                TextField("Share", text: $model.settings.share, prompt: Text("Photo"))
                TextField("Name", text: $model.settings.user, prompt: Text("your name on the server"))
                TextField("Folder in the share", text: $model.settings.folder, prompt: Text("Library"))
                Hint("Before photos are read or written, the share is mounted from this server if it isn't already. Put the server's address here (not its name) to always connect by address. macOS asks for the password the first time and keeps it in your keychain; this app never sees it. Leave Server empty for a library on a disk.")
            }
            Section {
                TestRow(model: model, name: "library", enabled: model.settings.hasLibrary) { model.testLibrary() }
            }
        }
        .formStyle(.grouped)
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

    var body: some View {
        Form {
            Section("RAW photos") {
                TextField("Folder", text: $model.settings.rules.defaultFolder, prompt: Text("{YYYY}/{MM}{DD}"))
                Hint(example(model.settings.rules.defaultFolder))
            }
            Section("Cameras with a folder of their own") {
                ForEach(Array(model.settings.rules.cameras.indices), id: \.self) { i in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            TextField("Camera", text: matchBinding(i), prompt: Text("GR III")).labelsHidden().frame(width: 150)
                            Image(systemName: "arrow.right").foregroundStyle(.secondary)
                            TextField("Folder", text: folderBinding(i), prompt: Text("{YYYY}/GRIII/{MM}")).labelsHidden()
                            Button {
                                if i < model.settings.rules.cameras.count { model.settings.rules.cameras.remove(at: i) }
                            } label: {
                                Image(systemName: "minus.circle")
                            }
                            .buttonStyle(.borderless)
                            .help("Remove this camera")
                        }
                        if i < model.settings.rules.cameras.count, let problem = folderTemplateProblem(model.settings.rules.cameras[i].folder) {
                            Text(problem).font(.callout).foregroundStyle(.red)
                        }
                    }
                }
                Button("Add a Camera") {
                    model.settings.rules.cameras.append(CameraRule(match: "", folder: "{YYYY}/{MM}{DD}"))
                }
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
        .formStyle(.grouped)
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
            Section("Hyperfocal") {
                TextField("Address", text: $model.settings.hyperfocalURL, prompt: Text("http://10.0.10.5:8080"))
                SecureField("Password", text: $model.hyperfocalPassword, prompt: Text("only if Hyperfocal has one"))
                Hint("Optional. After an import Hyperfocal is asked to look for the new photos right away, so they are there when you open it.")
                TestRow(model: model, name: "hyperfocal", enabled: !model.settings.hyperfocalURL.trimmed.isEmpty) { model.testHyperfocal() }
            }
        }
        .formStyle(.grouped)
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
                Hint("Opening is done by a small background item that macOS starts whenever a disk is connected; it looks for a camera card and opens the app. Nothing keeps running in between.")
            }
            Section("When an import is done") {
                Toggle("Ask whether to delete the imported photos from the card", isOn: $model.settings.askDelete)
                Hint("The answer is No unless you choose otherwise. Only photos that were copied and checked can be deleted; videos and everything else always stay.")
                Toggle("Eject the card when everything went well", isOn: $model.settings.ejectWhenDone)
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
                    }
                }
                Hint("Held photos are copied and checked like any other, laid out as they will be in the library, and sent on whenever the server can be reached while the app is open. They are never deleted from the card until they are on the server.")
            }
            Section("History") {
                HStack {
                    Button("Forget What Was Imported…") { confirmForget = true }
                    Button("Show Log") { model.openLog() }
                }
                Hint("The app remembers every photo it imported, so a card that is read again adds nothing, even when a photo has since been moved or rejected. Forgetting this makes it go by what is in the folders alone.")
            }
        }
        .formStyle(.grouped)
        .alert("Forget what was imported?", isPresented: $confirmForget) {
            Button("Forget", role: .destructive) { model.forgetHistory() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("No photo is touched. Cards read afterwards are compared with the library's folders only; photos held on this Mac stay remembered.")
        }
    }
}
