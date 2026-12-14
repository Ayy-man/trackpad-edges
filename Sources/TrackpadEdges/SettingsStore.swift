// Where the settings and the app's few launch flags are kept.

import Foundation
import EdgeCore

/// In this target `Settings` always means the app's settings, never SwiftUI's `Settings` scene.
typealias Settings = EdgeCore.Settings

/// Reads and writes `Settings` as JSON in a `UserDefaults`. With no defaults (the self-test) nothing is
/// read or written and every flag stays in memory.
final class SettingsStore {
    private let defaults: UserDefaults?
    private var memoryFlags: [String: Bool] = [:]

    private static let askedForAccessibilityKey = "accessibilityAsked"
    private static let launchedBeforeKey = "launchedBefore"
    private static let hadAccessibilityKey = "accessibilityHeld"

    init(defaults: UserDefaults?) {
        self.defaults = defaults
    }

    // MARK: Settings

    func load() -> Settings {
        guard let data = defaults?.data(forKey: Settings.defaultsKey) else { return Settings() }
        return Self.decode(data)
    }

    func save(_ settings: Settings) {
        guard let defaults, let data = try? JSONEncoder().encode(settings.clamped()) else { return }
        defaults.set(data, forKey: Settings.defaultsKey)
    }

    /// Decodes saved settings without trusting them. A whole, valid blob decodes directly. Otherwise each
    /// saved key is laid over the defaults one at a time and kept only if the result still decodes, so a
    /// missing key (an older version's save) or one bad value costs that one setting, not all of them.
    static func decode(_ data: Data) -> Settings {
        let decoder = JSONDecoder()
        if let whole = try? decoder.decode(Settings.self, from: data) { return whole.clamped() }

        guard let saved = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let defaultData = try? JSONEncoder().encode(Settings()),
              var merged = (try? JSONSerialization.jsonObject(with: defaultData)) as? [String: Any]
        else { return Settings() }

        var result = Settings()
        for (key, value) in saved where merged[key] != nil {
            var trial = merged
            trial[key] = value
            guard JSONSerialization.isValidJSONObject(trial),
                  let trialData = try? JSONSerialization.data(withJSONObject: trial),
                  let decoded = try? decoder.decode(Settings.self, from: trialData)
            else { continue }
            merged = trial
            result = decoded
        }
        return result.clamped()
    }

    // MARK: Launch flags

    /// True once the Accessibility prompt has been shown, so it is shown only on the first launch.
    var askedForAccessibility: Bool {
        get { flag(Self.askedForAccessibilityKey) }
        set { setFlag(Self.askedForAccessibilityKey, newValue) }
    }

    /// True once the app has run with the Accessibility permission. If it is then missing at a later
    /// launch, the permission was lost (a rebuilt app has a new signature, which voids the old grant).
    var hadAccessibility: Bool {
        get { flag(Self.hadAccessibilityKey) }
        set { setFlag(Self.hadAccessibilityKey, newValue) }
    }

    /// False on the very first launch.
    var launchedBefore: Bool {
        get { flag(Self.launchedBeforeKey) }
        set { setFlag(Self.launchedBeforeKey, newValue) }
    }

    private func flag(_ key: String) -> Bool {
        if let defaults { return defaults.bool(forKey: key) }
        return memoryFlags[key] ?? false
    }

    private func setFlag(_ key: String, _ value: Bool) {
        if let defaults { defaults.set(value, forKey: key) } else { memoryFlags[key] = value }
    }
}
