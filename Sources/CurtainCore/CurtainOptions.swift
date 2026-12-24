import Foundation

/// The menu's switches, kept in UserDefaults. Everything is on by default.
public struct CurtainOptions: Equatable, Sendable {
    /// Turn the keyboard backlight off while closed.
    public var keyboardLightOff: Bool
    /// Take the built-in display's brightness to zero while closed (the screen is black either way).
    public var dimDisplay: Bool
    /// Hold the display awake, so macOS does not sleep or lock behind the curtain and only Esc wakes it.
    public var keepAwake: Bool
    /// Look for a newer release at launch and about once a day.
    public var autoCheckUpdates: Bool
    /// Install what the check finds (while the curtain is open) and relaunch, without asking.
    public var autoInstallUpdates: Bool

    public init(keyboardLightOff: Bool = true, dimDisplay: Bool = true, keepAwake: Bool = true,
                autoCheckUpdates: Bool = true, autoInstallUpdates: Bool = true) {
        self.keyboardLightOff = keyboardLightOff; self.dimDisplay = dimDisplay; self.keepAwake = keepAwake
        self.autoCheckUpdates = autoCheckUpdates; self.autoInstallUpdates = autoInstallUpdates
    }

    public enum Key: String, CaseIterable, Sendable {
        case keyboardLightOff, dimDisplay, keepAwake, autoCheckUpdates, autoInstallUpdates
    }

    /// Automatic installs need automatic checks: with checking off, nothing is installed by itself.
    public var installsUpdatesAutomatically: Bool { autoCheckUpdates && autoInstallUpdates }

    /// Reads the options from a defaults domain; a key that was never written keeps its default.
    public init(defaults: UserDefaults) {
        var o = CurtainOptions()
        for key in Key.allCases {
            if let value = defaults.object(forKey: key.rawValue) as? Bool { o[key] = value }
        }
        self = o
    }

    public func save(to defaults: UserDefaults) {
        for key in Key.allCases { defaults.set(self[key], forKey: key.rawValue) }
    }

    public subscript(key: Key) -> Bool {
        get {
            switch key {
            case .keyboardLightOff: keyboardLightOff
            case .dimDisplay: dimDisplay
            case .keepAwake: keepAwake
            case .autoCheckUpdates: autoCheckUpdates
            case .autoInstallUpdates: autoInstallUpdates
            }
        }
        set {
            switch key {
            case .keyboardLightOff: keyboardLightOff = newValue
            case .dimDisplay: dimDisplay = newValue
            case .keepAwake: keepAwake = newValue
            case .autoCheckUpdates: autoCheckUpdates = newValue
            case .autoInstallUpdates: autoInstallUpdates = newValue
            }
        }
    }
}
