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
        case maxDatabaseMegabytes
        case hasCompletedOnboarding
    }

    public static let defaultRetentionDays = 90
    public static let retentionRange = 1...3650
    public static let defaultMaxDatabaseMegabytes = 500
    public static let databaseSizeRange = 50...20_000
    public static var defaultMaxDatabaseBytes: Int64 { Int64(defaultMaxDatabaseMegabytes) * 1_048_576 }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        defaults.register(defaults: [
            Key.historyRetentionDays.rawValue: Self.defaultRetentionDays,
            Key.showActivityCountInMenuBar.rawValue: true,
            Key.notificationsEnabled.rawValue: true,
            Key.maxDatabaseMegabytes.rawValue: Self.defaultMaxDatabaseMegabytes,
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

    /// Upper bound for FileGuard's history database (MB), clamped to `databaseSizeRange`.
    public var maxDatabaseMegabytes: Int {
        get { min(max(defaults.integer(forKey: Key.maxDatabaseMegabytes.rawValue), Self.databaseSizeRange.lowerBound), Self.databaseSizeRange.upperBound) }
        set { defaults.set(min(max(newValue, Self.databaseSizeRange.lowerBound), Self.databaseSizeRange.upperBound), forKey: Key.maxDatabaseMegabytes.rawValue) }
    }

    /// First-run onboarding shown (and dismissed) once.
    public var hasCompletedOnboarding: Bool {
        get { defaults.bool(forKey: Key.hasCompletedOnboarding.rawValue) }
        set { defaults.set(newValue, forKey: Key.hasCompletedOnboarding.rawValue) }
    }

    public var retentionPolicy: RetentionPolicy {
        RetentionPolicy(maxAgeDays: historyRetentionDays, maxDatabaseBytes: Int64(maxDatabaseMegabytes) * 1_048_576)
    }

    public func resetToDefaults() {
        for k in Key.allCases { defaults.removeObject(forKey: k.rawValue) }
    }

    private func clamp(_ v: Int) -> Int { min(max(v, Self.retentionRange.lowerBound), Self.retentionRange.upperBound) }
}
