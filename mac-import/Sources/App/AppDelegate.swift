// The app itself. Opened to import, it has a window, settings and menus. Started for a
// link from Hyperfocal (Open in), it has nothing to see: no window, no Dock icon, and
// it quits by itself a little after the last link.

import AppKit
import SwiftUI

private extension NSToolbarItem.Identifier {
    static let brand = NSToolbarItem.Identifier("brand")
    static let settings = NSToolbarItem.Identifier("settings")
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSToolbarDelegate {
    /// The import's state. It exists only once the window does: started for a link, the
    /// app reads no keychain, watches no cards and delivers nothing.
    private var model: AppModel?
    private var window: NSWindow?
    private var settingsWindow: NSWindow?
    private let card: String?
    /// Open the settings at this pane on launch (the screenshots in Tests/window.sh).
    private let settingsPane: Int?

    private let links = LinkHandler()
    private var linkArrived = false
    private var quitTimer: Timer?
    private var quitRequests: DispatchSourceSignal?
    private var giveUpWaiting = false

    /// Show the held photos on launch (the same).
    private let showsHeld: Bool

    init(card: String?, settingsPane: Int? = nil, showsHeld: Bool = false) {
        self.showsHeld = showsHeld
        self.card = card
        self.settingsPane = settingsPane
        super.init()
    }

    // MARK: Starting

    func applicationWillFinishLaunching(_ notification: Notification) {
        // Hyperfocal's darkroom, whatever the system's appearance.
        NSApp.appearance = NSAppearance(named: .darkAqua)
        // Before launch completes, so the link that started the app arrives here too.
        NSAppleEventManager.shared().setEventHandler(
            self, andSelector: #selector(getURL(_:reply:)), forEventClass: AEEventClass(kInternetEventClass), andEventID: AEEventID(kAEGetURL))
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        listenForQuitRequests()
        links.finished = { [weak self] in self?.linkFinished() }
        Allowed.adoptOpenerApprovals()
        OpenIn.claimLinks()

        if card != nil || settingsPane != nil || showsHeld {
            showMainWindow()
            return
        }
        // Started for a link: stay in the background.
        if linkArrived { return }
        let event = NSAppleEventManager.shared().currentAppleEvent
        if let e = event, e.eventClass == AEEventClass(kInternetEventClass), e.eventID == AEEventID(kAEGetURL) { return }
        // Opened by a person (Finder, Spotlight, the Dock).
        if let e = event, e.eventClass == AEEventClass(kCoreEventClass), e.eventID == AEEventID(kAEOpenApplication) {
            showMainWindow()
            return
        }
        // No telling what started it: give a link a moment to arrive before opening the window.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self = self, !self.linkArrived else { return }
            self.showMainWindow()
        }
    }

    /// install.sh asks a running copy to quit (SIGTERM) before it replaces the app. The
    /// request is turned down while an import runs.
    private func listenForQuitRequests() {
        signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        source.setEventHandler { [weak self] in
            if let model = self?.model, model.phase == .importing { return }
            NSApp.terminate(nil)
        }
        source.resume()
        quitRequests = source
    }

    // MARK: Links from Hyperfocal (Open in)

    @objc func getURL(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
        linkArrived = true
        quitTimer?.invalidate()
        guard let text = event.paramDescriptor(forKeyword: AEKeyword(keyDirectObject))?.stringValue, let url = URL(string: text) else {
            linkFinished()
            return
        }
        links.handle(url)
    }

    /// With no window open, the app quits a while after the last link.
    private func linkFinished() {
        guard window == nil else { return }
        quitTimer?.invalidate()
        quitTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: false) { [weak self] _ in
            guard let self = self, self.window == nil, !self.links.isBusy else { return }
            NSApp.terminate(nil)
        }
    }

    // MARK: The window

    private func showMainWindow() {
        if let window = window {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        quitTimer?.invalidate()
        quitTimer = nil
        // Until now the app was a background item (it may have been started for a link).
        let wasActive = NSApp.isActive
        NSApp.setActivationPolicy(.regular)
        buildMenu()

        let model = AppModel()
        self.model = model
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 960, height: 680), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered,
            defer: false)
        window.title = "Hyperfocal Import"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.backgroundColor = Theme.nsShell
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 860, height: 580)
        let toolbar = NSToolbar(identifier: "HyperfocalImportMain")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        window.toolbar = toolbar
        window.toolbarStyle = .unified
        window.contentView = NSHostingView(rootView: MainView(model: model))
        window.delegate = self
        if !window.setFrameUsingName("HyperfocalImportWindow") { window.center() }
        window.setFrameAutosaveName("HyperfocalImportWindow")
        self.window = window
        model.window = window
        model.showSettings = { [weak self] in self?.showSettings() }
        window.makeKeyAndOrderFront(nil)
        if wasActive {
            // An app that turns from a background item into an ordinary one while it is
            // in front keeps the previous app's menu bar until it comes to the front anew.
            NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first?.activate(options: [])
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                NSApp.activate(ignoringOtherApps: true)
                window.makeKeyAndOrderFront(nil)
            }
        } else {
            NSApp.activate(ignoringOtherApps: true)
        }
        model.start(card: card)
        if showsHeld { model.showHeld() }
        if settingsPane != nil || !model.settings.hasLibrary {
            showSettings()
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // Started for a link there is no window, and an answered alert is not a reason to quit.
        window != nil
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if window == nil || !flag { showMainWindow() }
        return true
    }

    /// Asks whether to stop the running import. When the answer is yes, the import is told
    /// to stop and the app quits by itself once it has (so no copy is cut off mid-file).
    private func stopAndQuitIfConfirmed(_ model: AppModel) {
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

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if sender === window, let model = model, model.phase == .importing {
            if !model.quitAfterStop { stopAndQuitIfConfirmed(model) }
            return false
        }
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model = model else { return .terminateNow }
        if model.phase == .importing && !giveUpWaiting {
            if !model.quitAfterStop { stopAndQuitIfConfirmed(model) }
            return .terminateCancel
        }
        model.saveNow()
        Log.shared.write("Hyperfocal Import quit.")
        Log.shared.flush()
        return .terminateNow
    }

    // MARK: The title bar

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.brand, .flexibleSpace, .settings]
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.brand, .flexibleSpace, .settings]
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        if itemIdentifier == .brand {
            let item = NSToolbarItem(itemIdentifier: itemIdentifier)
            let view = NSHostingView(rootView: BrandMark())
            view.frame.size = view.fittingSize
            item.view = view
            item.label = "Hyperfocal Import"
            return item
        }
        if itemIdentifier == .settings {
            let item = NSToolbarItem(itemIdentifier: itemIdentifier)
            item.image = NSImage(systemSymbolName: "gearshape", accessibilityDescription: "Settings")
            item.label = "Settings"
            item.toolTip = "Settings"
            item.isBordered = true
            item.target = self
            item.action = #selector(showSettings)
            return item
        }
        return nil
    }

    // MARK: Settings window

    @objc func showSettings() {
        guard let model = model else { return }
        if settingsWindow == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: SettingsView.size.width, height: SettingsView.size.height), styleMask: [.titled, .closable], backing: .buffered, defer: false)
            w.title = "Hyperfocal Import Settings"
            w.titlebarAppearsTransparent = true
            w.titlebarSeparatorStyle = .none
            w.backgroundColor = Theme.nsShell
            w.isReleasedWhenClosed = false
            let pane = SettingsPane(rawValue: settingsPane ?? 0) ?? .library
            w.contentView = NSHostingView(rootView: SettingsView(model: model, pane: pane))
            w.center()
            settingsWindow = w
        }
        settingsWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    // MARK: Menus

    @objc private func chooseFolder() { model?.chooseFolder() }
    @objc private func readAgain() { model?.readAgain() }
    @objc private func sendHeld() { model?.sendHeld() }
    @objc private func showHeld() { model?.showHeld() }
    @objc private func revealHeld() { model?.revealHeld() }
    @objc private func showLog() { model?.openLog() }

    /// The same as the button left of the version in the window's status bar.
    @objc private func checkForUpdates() {
        if let model = model, model.phase == .importing || model.delivering {
            NSSound.beep()
            return
        }
        Updater.shared.checkAndInstall()
    }
    @objc private func showMain() { window?.makeKeyAndOrderFront(nil) }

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
                item("Check for Updates…", #selector(checkForUpdates), mine: true),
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
                item("Show Held Photos", #selector(showHeld), "d", mine: true, modifiers: [.command, .shift]),
                item("Send Held Photos", #selector(sendHeld), "d", mine: true),
                item("Show Held Photos in Finder", #selector(revealHeld), mine: true),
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
