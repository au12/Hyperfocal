// The app itself: its two windows and its menus.

import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let model = AppModel()
    private var window: NSWindow!
    private var settingsWindow: NSWindow?
    private let card: String?
    /// Open the settings at this tab on launch (the screenshots in Tests/window.sh).
    private let settingsTab: Int?

    init(card: String?, settingsTab: Int? = nil) {
        self.card = card
        self.settingsTab = settingsTab
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildMenu()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 640), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered,
            defer: false)
        window.title = "Hyperfocal Import"
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: MainView(model: model))
        window.delegate = self
        if !window.setFrameUsingName("HyperfocalImportMain") { window.center() }
        window.setFrameAutosaveName("HyperfocalImportMain")
        self.window = window
        model.window = window
        model.showSettings = { [weak self] in self?.showSettings() }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        model.start(card: card)
        if settingsTab != nil || !model.settings.hasLibrary {
            showSettings()
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { window.makeKeyAndOrderFront(nil) }
        return true
    }

    /// Asks whether to stop the running import. When the answer is yes, the import is told
    /// to stop and the app quits by itself once it has (so no copy is cut off mid-file).
    private func stopAndQuitIfConfirmed() {
        let alert = NSAlert()
        alert.messageText = "An import is running"
        alert.informativeText = "Photos already copied stay copied. The rest stay on the card and are picked up the next time it is read."
        alert.addButton(withTitle: "Keep Importing")
        alert.addButton(withTitle: "Stop and Quit")
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        model.quitAfterStop = true
        model.stopImport()
        // If a server never lets go of the file in hand, quit anyway.
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self] in
            self?.giveUpWaiting = true
            NSApp.terminate(nil)
        }
    }

    private var giveUpWaiting = false

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if sender === window && model.phase == .importing {
            if !model.quitAfterStop { stopAndQuitIfConfirmed() }
            return false
        }
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if model.phase == .importing && !giveUpWaiting {
            if !model.quitAfterStop { stopAndQuitIfConfirmed() }
            return .terminateCancel
        }
        model.saveNow()
        Log.shared.write("Hyperfocal Import quit.")
        Log.shared.flush()
        return .terminateNow
    }

    // MARK: Settings window

    @objc func showSettings() {
        if settingsWindow == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 600), styleMask: [.titled, .closable], backing: .buffered, defer: false)
            w.title = "Hyperfocal Import Settings"
            w.isReleasedWhenClosed = false
            w.contentView = NSHostingView(rootView: SettingsView(model: model, tab: settingsTab ?? 0))
            w.center()
            settingsWindow = w
        }
        settingsWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    // MARK: Menus

    @objc private func chooseFolder() { model.chooseFolder() }
    @objc private func readAgain() { model.readAgain() }
    @objc private func deliverHeld() { model.deliver(manual: true) }
    @objc private func showHeld() { model.revealHeld() }
    @objc private func showLog() { model.openLog() }
    @objc private func showMain() { window.makeKeyAndOrderFront(nil) }

    @objc private func showHelp() {
        if let url = URL(string: "https://github.com/au12/Hyperfocal/tree/main/mac-import#readme") {
            NSWorkspace.shared.open(url)
        }
    }

    private func item(_ title: String, _ action: Selector?, _ key: String = "", mine: Bool = false, modifiers: NSEvent.ModifierFlags = [.command]) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
        i.keyEquivalentModifierMask = modifiers
        if mine { i.target = self }
        return i
    }

    private func buildMenu() {
        let bar = NSMenu()
        func add(_ title: String, _ items: [NSMenuItem]) -> NSMenu {
            let menu = NSMenu(title: title)
            for i in items { menu.addItem(i) }
            let top = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            top.submenu = menu
            bar.addItem(top)
            return menu
        }
        _ = add(
            "Hyperfocal Import",
            [
                item("About Hyperfocal Import", #selector(NSApplication.orderFrontStandardAboutPanel(_:))),
                .separator(),
                item("Settings…", #selector(showSettings), ",", mine: true),
                .separator(),
                item("Hide Hyperfocal Import", #selector(NSApplication.hide(_:)), "h"),
                item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", modifiers: [.command, .option]),
                item("Show All", #selector(NSApplication.unhideAllApplications(_:))),
                .separator(),
                item("Quit Hyperfocal Import", #selector(NSApplication.terminate(_:)), "q"),
            ])
        _ = add(
            "File",
            [
                item("Choose Folder…", #selector(chooseFolder), "o", mine: true),
                item("Read Card Again", #selector(readAgain), "r", mine: true),
                .separator(),
                item("Deliver Held Photos", #selector(deliverHeld), "d", mine: true),
                item("Show Held Photos", #selector(showHeld), mine: true),
                .separator(),
                item("Show Log", #selector(showLog), "l", mine: true, modifiers: [.command, .shift]),
                .separator(),
                item("Close", #selector(NSWindow.performClose(_:)), "w"),
            ])
        _ = add(
            "Edit",
            [
                item("Undo", Selector(("undo:")), "z"),
                item("Redo", Selector(("redo:")), "z", modifiers: [.command, .shift]),
                .separator(),
                item("Cut", #selector(NSText.cut(_:)), "x"),
                item("Copy", #selector(NSText.copy(_:)), "c"),
                item("Paste", #selector(NSText.paste(_:)), "v"),
                item("Select All", #selector(NSText.selectAll(_:)), "a"),
            ])
        let windowMenu = add(
            "Window",
            [
                item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
                item("Zoom", #selector(NSWindow.performZoom(_:))),
                .separator(),
                item("Hyperfocal Import", #selector(showMain), "0", mine: true),
            ])
        _ = add("Help", [item("Hyperfocal Import Help", #selector(showHelp), "?", mine: true)])
        NSApp.mainMenu = bar
        NSApp.windowsMenu = windowMenu
    }
}
