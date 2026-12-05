import Foundation

/// Composition root: the single place where concrete implementations are chosen.
/// Views and models receive services through this value — never by constructing them directly —
/// so tests and demo mode can swap implementations without touching UI code.
public struct AppEnvironment: Sendable {
    public let configuration: AppConfiguration
    public let monitoring: any FileMonitoringService
    public let history: any HistoryStore
    public let settings: SettingsStore
    public let folderAccess: FolderAccessManager

    public init(configuration: AppConfiguration, monitoring: any FileMonitoringService, history: any HistoryStore,
                settings: SettingsStore, folderAccess: FolderAccessManager) {
        self.configuration = configuration
        self.monitoring = monitoring
        self.history = history
        self.settings = settings
        self.folderAccess = folderAccess
    }

    public var isDemo: Bool { configuration.demoMode }

    /// Real services. Until Phase 2/3 these are honest placeholders (no monitoring, in-memory history).
    public static func live(configuration: AppConfiguration, settings: SettingsStore = SettingsStore()) -> AppEnvironment {
        AppEnvironment(configuration: configuration, monitoring: InactiveMonitoringService(),
                       history: InMemoryHistoryStore(), settings: settings, folderAccess: FolderAccessManager())
    }

    /// Demo services: scripted, clearly labelled mock data.
    public static func demo(configuration: AppConfiguration, settings: SettingsStore = SettingsStore(),
                            interval: Duration? = .seconds(4)) -> AppEnvironment {
        AppEnvironment(configuration: configuration, monitoring: MockMonitoringService(interval: interval),
                       history: InMemoryHistoryStore(capacity: 500), settings: settings,
                       folderAccess: FolderAccessManager())
    }

    public static func make(configuration: AppConfiguration, settings: SettingsStore = SettingsStore()) -> AppEnvironment {
        configuration.demoMode ? demo(configuration: configuration, settings: settings)
                               : live(configuration: configuration, settings: settings)
    }
}
