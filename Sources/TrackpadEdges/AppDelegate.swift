// The app itself: the menu bar item, the settings window, and the controller's life cycle.

import AppKit
import SwiftUI
import EdgeCore
import EdgeSystem

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
    private var controller: EdgeController?
    private var model: SettingsModel?
    private var statusItem: NSStatusItem?
    private var settingsWindow: NSWindow?
    private var signalSources: [DispatchSourceSignal] = []

    // MARK: NSApplicationDelegate

    func applicationDidFinishLaunching(_ notification: Notification) {
        let store = SettingsStore(defaults: .standard)
        let controller = EdgeController(services: .live(), store: store)
        let model = SettingsModel(controller: controller)
        self.controller = controller
        self.model = model

        controller.onSettingsChanged = { [weak self] settings in
            self?.model?.settingsChanged(settings)
            self?.updateStatusButton()
        }
        controller.onStatusChanged = { [weak self] in
            self?.model?.statusChanged()
        }
        controller.onPreviewFrame = { [weak self] frame in
            self?.model?.showTouches(frame)
        }

        NSApp.mainMenu = makeMainMenu()
        makeStatusItem()
        installSignalHandlers()

        let firstLaunch = !store.launchedBefore
        store.launchedBefore = true
        let hadAccessibility = store.hadAccessibility
        controller.start(promptForAccessibility: true)
        model.statusChanged()

        // The first time, show what the app is; after that it lives quietly in the menu bar. The one
        // exception: the permission it used to have is gone (a rebuilt copy has a new signature, which
        // voids the old grant). Say so instead of quietly working in the reduced way.
        if firstLaunch || (hadAccessibility && !controller.isTrusted) { showSettings() }
    }

    func applicationWillTerminate(_ notification: Notification) {
        controller?.shutdown()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// Opening the app again while it runs (Finder, Spotlight) opens the settings, which is also the
    /// way in when the menu bar item is hidden behind the notch.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showSettings()
        return false
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        guard settingsWindow?.isVisible == true else { return }
        controller?.refreshTrust()
        model?.refreshOpenAtLogin()
    }

    // MARK: Menu bar item

    private func makeStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.autosaveName = "TrackpadEdges"
        if let button = item.button {
            // A finger on a pad. In the system symbols since macOS 12; the fallback since macOS 11.
            let image = NSImage(systemSymbolName: "rectangle.and.hand.point.up.left",
                                accessibilityDescription: "Trackpad Edges")
                ?? NSImage(systemSymbolName: "hand.tap", accessibilityDescription: "Trackpad Edges")
            image?.isTemplate = true
            button.image = image
            button.toolTip = "Trackpad Edges"
        }
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        statusItem = item
        updateStatusButton()
    }

    /// The icon is dimmed while the app is switched off.
    private func updateStatusButton() {
        statusItem?.button?.appearsDisabled = !(controller?.settings.enabled ?? true)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard let controller, menu === statusItem?.menu else { return }
        controller.refreshTrust()
        menu.removeAllItems()

        let enabled = NSMenuItem(title: "Enabled", action: #selector(toggleEnabled), keyEquivalent: "")
        enabled.target = self
        enabled.state = controller.settings.enabled ? .on : .off
        menu.addItem(enabled)

        if !controller.services.touch.isRunning {
            // No action, so the menu draws it disabled.
            menu.addItem(NSMenuItem(title: "No trackpad found", action: nil, keyEquivalent: ""))
        }
        if !controller.isTrusted {
            menu.addItem(NSMenuItem(title: "Accessibility permission needed", action: nil, keyEquivalent: ""))
            let grant = NSMenuItem(title: "Grant…", action: #selector(grantAccessibility), keyEquivalent: "")
            grant.target = self
            menu.addItem(grant)
        }

        menu.addItem(.separator())
        let settings = NSMenuItem(title: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
        settings.target = self
        menu.addItem(settings)
        menu.addItem(.separator())
        let quit = NSMenuItem(title: "Quit Trackpad Edges", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quit.target = NSApp
        menu.addItem(quit)
    }

    @objc private func toggleEnabled() {
        guard let controller else { return }
        var settings = controller.settings
        settings.enabled.toggle()
        controller.update(settings)
    }

    @objc private func grantAccessibility() {
        controller?.requestAccessibility()
    }

    @objc private func openSettings() {
        showSettings()
    }

    // MARK: Settings window

    private func showSettings() {
        guard let controller, let model else { return }
        controller.refreshTrust()
        model.statusChanged()
        model.refreshOpenAtLogin()

        let window = settingsWindow ?? makeSettingsWindow(model: model)
        settingsWindow = window
        controller.setPreviewActive(true)

        // A menu bar app has to become a regular one for its window to take focus properly.
        NSApp.setActivationPolicy(.regular)
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        // The switch to a regular app settles a moment later; ask again so the window ends up in front.
        DispatchQueue.main.async {
            guard window.isVisible else { return }
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
        }
    }

    private func makeSettingsWindow(model: SettingsModel) -> NSWindow {
        let host = NSHostingController(rootView: SettingsView(model: model))
        host.sizingOptions = []
        let window = NSWindow(contentViewController: host)
        window.title = "Trackpad Edges"
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.isReleasedWhenClosed = false
        window.delegate = self

        let width: CGFloat = 520
        let available = (NSScreen.main?.visibleFrame.height ?? 800) - 60
        window.setContentSize(NSSize(width: width, height: min(860, available)))
        window.contentMinSize = NSSize(width: width, height: 420)
        window.contentMaxSize = NSSize(width: width, height: 1200)
        window.center()
        return window
    }

    func windowWillClose(_ notification: Notification) {
        guard (notification.object as? NSWindow) === settingsWindow else { return }
        controller?.setPreviewActive(false)
        model?.clearTouches()
        // Back to a menu bar app once the window is gone, so the Dock icon does not linger.
        DispatchQueue.main.async { [weak self] in
            guard self?.settingsWindow?.isVisible != true else { return }
            NSApp.setActivationPolicy(.accessory)
        }
    }

    // MARK: Main menu (shown only while the settings window is open)

    private func makeMainMenu() -> NSMenu {
        let main = NSMenu()

        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        let settings = NSMenuItem(title: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
        settings.target = self
        appMenu.addItem(settings)
        appMenu.addItem(.separator())
        appMenu.addItem(NSMenuItem(title: "Hide Trackpad Edges", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h"))
        appMenu.addItem(.separator())
        appMenu.addItem(NSMenuItem(title: "Quit Trackpad Edges", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        appItem.submenu = appMenu
        main.addItem(appItem)

        let windowItem = NSMenuItem()
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(NSMenuItem(title: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"))
        windowMenu.addItem(NSMenuItem(title: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m"))
        windowItem.submenu = windowMenu
        main.addItem(windowItem)
        NSApp.windowsMenu = windowMenu

        return main
    }

    // MARK: Signals

    /// `kill` (and the install script) ends the app through the normal quit path, so the touch source
    /// stops and nothing stays frozen.
    private func installSignalHandlers() {
        for number in [SIGTERM, SIGINT] {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler { NSApp.terminate(nil) }
            source.resume()
            signalSources.append(source)
        }
    }
}
