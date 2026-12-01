import AppKit
import Sparkle
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var panel: PanelController!
    private var hotKey: HotKey!
    private var statusItem: NSStatusItem!
    private var settingsWindow: NSWindow?
    private let settings = SettingsModel()
    private var updaterController: SPUStandardUpdaterController?
    private let uploadDialogs = UploadDialogs()
    private let browserUploads = BrowserUploadController()

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if browserUploads.hasSession { browserUploads.show(); return false }
        panel?.show()
        return false
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls where url.scheme == "leaf-upload" {
            panel?.hide()
            browserUploads.receive(url)
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Command-line searches and render tests are not installed application bundles.
        if Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") != nil {
            updaterController = SPUStandardUpdaterController(
                startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
        }
        installMenu()
        panel = PanelController(openSettings: { [weak self] in self?.showSettings() })
        hotKey = HotKey { [weak self] in self?.togglePanel() }
        settings.registerHotKey = { [weak self] in self?.registerHotKey() ?? false }
        if !registerHotKey() {
            settings.hotKeyError = "\(Store.shared.hotKey.label) is taken by another app. Pick a new shortcut."
        }
        settings.applyAppearance()
        do { try BrowserExtensionSetup.installChromeHost() }
        catch { settings.browserExtensionError = error.localizedDescription }
        setUpStatusItem()
        requestFolderAccess()

        let arguments = CommandLine.arguments
        if !arguments.contains("--render") {
            uploadDialogs.onChange = { [weak self] dialog in
                guard let self else { return }
                guard !self.browserUploads.hasBrowserSession else { return }
                if let dialog {
                    self.panel.hide()
                    self.browserUploads.useUploadDialog(dialog,
                        choose: { [weak monitor = self.uploadDialogs] url, done in
                            monitor?.choose(url, in: dialog, completion: done)
                        }, cancel: { [weak monitor = self.uploadDialogs] done in
                            monitor?.cancel(in: dialog, completion: done)
                        })
                } else {
                    self.browserUploads.useUploadDialog(nil)
                }
            }
            uploadDialogs.onPermissionChange = { [weak self] allowed in
                self?.settings.uploadAccessibility = allowed
            }
            uploadDialogs.start()
            if Store.shared.useUploadDialogs, !UserDefaults.standard.bool(forKey: "requestedUploadAccessibility") {
                UserDefaults.standard.set(true, forKey: "requestedUploadAccessibility")
                UploadDialogs.requestAccess()
            }
        }
        if let index = arguments.firstIndex(of: "--render"), index + 1 < arguments.count {
            let down = arguments.firstIndex(of: "--down").flatMap { Int(arguments[$0 + 1]) } ?? 0
            panel.renderOffscreen(query: arguments[index + 1], down: down,
                                  preview: arguments.contains("--preview")) { window in
                print("window \(window)")
                fflush(stdout)
                DispatchQueue.main.asyncAfter(deadline: .now() + 6) { NSApp.terminate(nil) }
            }
        } else if let index = arguments.firstIndex(of: "--show") {
            panel.show(query: index + 1 < arguments.count ? arguments[index + 1] : nil)
        } else if !UserDefaults.standard.bool(forKey: "launchedBefore") {
            UserDefaults.standard.set(true, forKey: "launchedBefore")
            panel.show()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        uploadDialogs.stop()
    }

    /// Spotlight silently leaves out files in Desktop, Documents and Downloads until the
    /// app has access, and macOS only asks when the app reads a folder itself. Reading
    /// each one at launch makes macOS ask once, instead of results quietly going missing.
    private func requestFolderAccess() {
        DispatchQueue.global(qos: .utility).async {
            for folder in ["Downloads", "Desktop", "Documents"] {
                _ = try? FileManager.default.contentsOfDirectory(atPath: NSHomeDirectory() + "/" + folder)
            }
        }
    }

    @discardableResult
    private func registerHotKey() -> Bool {
        let key = Store.shared.hotKey
        let ok = hotKey.register(code: key.code, modifiers: key.modifiers)
        statusItem?.menu?.item(at: 0)?.title = "Open Leaf  \(key.label)"
        return ok
    }

    private func setUpStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = LeafLogo.image(size: 18)
        statusItem.button?.image?.accessibilityDescription = "Leaf"
        statusItem.button?.setAccessibilityLabel("Leaf")
        let menu = NSMenu()
        menu.addItem(withTitle: "Open Leaf  \(Store.shared.hotKey.label)", action: #selector(togglePanel), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "Settings…", action: #selector(showSettings), keyEquivalent: ",")
        menu.addItem(updateMenuItem())
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Leaf", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
        menu.items.forEach {
            if $0.target == nil, $0.action != #selector(NSApplication.terminate(_:)) { $0.target = self }
        }
        statusItem.menu = menu
    }

    private func updateMenuItem() -> NSMenuItem {
        let item = NSMenuItem(title: "Check for Updates…",
                              action: #selector(SPUStandardUpdaterController.checkForUpdates(_:)),
                              keyEquivalent: "")
        item.target = updaterController
        if updaterController == nil { item.isEnabled = false }
        return item
    }

    @objc private func togglePanel() {
        if browserUploads.hasSession { browserUploads.toggle() }
        else { panel.toggle() }
    }

    @objc func showSettings() {
        if settingsWindow == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 460),
                                  styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.title = "Leaf Settings"
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.contentView = NSHostingView(rootView: SettingsView(model: settings))
            window.center()
            settingsWindow = window
        }
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        if notification.object as? NSWindow === settingsWindow { settings.stopRecording() }
    }

    func windowDidResignKey(_ notification: Notification) {
        if notification.object as? NSWindow === settingsWindow { settings.stopRecording() }
    }

    /// Menu-bar apps have no visible menu, but text editing shortcuts
    /// (paste, select all, undo) only work when an Edit menu exists.
    private func installMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Settings…", action: #selector(showSettings), keyEquivalent: ",")
        appMenu.addItem(updateMenuItem())
        appMenu.addItem(withTitle: "Hide", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appItem.submenu = appMenu
        main.addItem(appItem)

        let editItem = NSMenuItem()
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        main.addItem(editItem)
        NSApp.mainMenu = main
    }
}
