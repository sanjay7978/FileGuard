import Foundation

/// SettingsManager: typed access to user preferences. Backed by `UserDefaults` (thread-safe),
/// with an injectable suite so tests never touch the real preferences.
public final class SettingsStore: @unchecked Sendable {
    // @unchecked: UserDefaults is documented as thread-safe; this type holds no other state.
    private let defaults: UserDefaults

    public enum Key: String, CaseIterable, Sendable {
        case historyRetentionDays
        case showActivityCountInMenuBar
        case notificationsEnabled
    }

    public static let defaultRetentionDays = 90
    public static let retentionRange = 1...3650

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        defaults.register(defaults: [
            Key.historyRetentionDays.rawValue: Self.defaultRetentionDays,
            Key.showActivityCountInMenuBar.rawValue: true,
            Key.notificationsEnabled.rawValue: true,
        ])
    }

    /// Clamped to `retentionRange` on write and read.
    public var historyRetentionDays: Int {
        get { clamp(defaults.integer(forKey: Key.historyRetentionDays.rawValue)) }
        set { defaults.set(clamp(newValue), forKey: Key.historyRetentionDays.rawValue) }
    }

    public var showActivityCountInMenuBar: Bool {
        get { defaults.bool(forKey: Key.showActivityCountInMenuBar.rawValue) }
        set { defaults.set(newValue, forKey: Key.showActivityCountInMenuBar.rawValue) }
    }

    public var notificationsEnabled: Bool {
        get { defaults.bool(forKey: Key.notificationsEnabled.rawValue) }
        set { defaults.set(newValue, forKey: Key.notificationsEnabled.rawValue) }
    }

    public func resetToDefaults() {
        for k in Key.allCases { defaults.removeObject(forKey: k.rawValue) }
    }

    private func clamp(_ v: Int) -> Int { min(max(v, Self.retentionRange.lowerBound), Self.retentionRange.upperBound) }
}
