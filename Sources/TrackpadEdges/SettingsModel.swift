// What the settings window shows, kept in step with the controller.

import AppKit
import Combine
import ServiceManagement
import SwiftUI
import EdgeCore

/// The fingers on the pad right now. Its own object so 30 updates a second redraw only the preview.
final class TouchPreviewModel: ObservableObject {
    @Published var touches: [TouchPoint] = []
}

final class SettingsModel: ObservableObject {
    @Published private(set) var settings: Settings
    @Published private(set) var trusted: Bool
    @Published private(set) var trackpadFound: Bool
    @Published private(set) var surface: SurfaceSize
    @Published private(set) var openAtLogin = false
    /// One line under "Open at login" when it needs explaining; nil otherwise.
    @Published private(set) var openAtLoginNote: String?

    let touches = TouchPreviewModel()
    private let controller: EdgeController

    init(controller: EdgeController) {
        self.controller = controller
        settings = controller.settings
        trusted = controller.isTrusted
        trackpadFound = controller.services.touch.isRunning
        surface = controller.surface
        refreshOpenAtLogin()
    }

    /// A binding the form's controls write through; every write goes to the controller.
    var binding: Binding<Settings> {
        Binding(get: { self.settings }, set: { self.controller.update($0) })
    }

    func restoreDefaults() {
        controller.update(Settings())
    }

    func grantAccessibility() {
        controller.requestAccessibility()
    }

    // MARK: Fed by the app delegate

    func settingsChanged(_ new: Settings) {
        if new != settings { settings = new }
    }

    func statusChanged() {
        if trusted != controller.isTrusted { trusted = controller.isTrusted }
        let found = controller.services.touch.isRunning
        if trackpadFound != found { trackpadFound = found }
        if surface != controller.surface { surface = controller.surface }
    }

    func showTouches(_ frame: TouchFrame) {
        if touches.touches != frame.touches { touches.touches = frame.touches }
    }

    func clearTouches() {
        if !touches.touches.isEmpty { touches.touches = [] }
    }

    // MARK: Open at login

    /// Login items belong to app bundles; the bare binary from `swift build` cannot be one.
    var openAtLoginAvailable: Bool {
        Bundle.main.bundleIdentifier != nil && Bundle.main.bundleURL.pathExtension == "app"
    }

    func refreshOpenAtLogin() {
        guard openAtLoginAvailable else {
            openAtLogin = false
            openAtLoginNote = "Only available from the installed app"
            return
        }
        switch SMAppService.mainApp.status {
        case .enabled:
            openAtLogin = true
            openAtLoginNote = nil
        case .requiresApproval:
            openAtLogin = true
            openAtLoginNote = "Allow it in System Settings > General > Login Items"
        default:
            openAtLogin = false
            openAtLoginNote = nil
        }
    }

    func setOpenAtLogin(_ on: Bool) {
        guard openAtLoginAvailable else { return }
        do {
            if on {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            refreshOpenAtLogin()
        } catch {
            refreshOpenAtLogin()
            openAtLoginNote = error.localizedDescription
        }
    }
}
