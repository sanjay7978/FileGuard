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

    /// Real services: FSEvents monitoring engine. History is in memory until Phase 3 (SQLite).
    public static func live(configuration: AppConfiguration, settings: SettingsStore = SettingsStore(),
                            folderAccess: FolderAccessManager = FolderAccessManager(),
                            options: MonitoringEngine.Options = MonitoringEngine.Options()) -> AppEnvironment {
        let history = InMemoryHistoryStore()
        let engine = MonitoringEngine(configuration: configuration, history: history, access: folderAccess, options: options)
        return AppEnvironment(configuration: configuration, monitoring: engine, history: history,
                              settings: settings, folderAccess: folderAccess)
    }

    /// Demo services: scripted, clearly labelled mock data.
    public static func demo(configuration: AppConfiguration, settings: SettingsStore = SettingsStore(),
                            interval: Duration? = .seconds(4)) -> AppEnvironment {
        let history = InMemoryHistoryStore(capacity: 500)
        return AppEnvironment(configuration: configuration, monitoring: MockMonitoringService(history: history, interval: interval),
                              history: history, settings: settings, folderAccess: FolderAccessManager())
    }

    public static func make(configuration: AppConfiguration, settings: SettingsStore = SettingsStore()) -> AppEnvironment {
        configuration.demoMode ? demo(configuration: configuration, settings: settings)
                               : live(configuration: configuration, settings: settings)
    }
}
