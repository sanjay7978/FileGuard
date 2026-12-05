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
    /// The SQLite database (on disk in live mode; in memory, seeded with labelled demo data, in demo mode).
    public let database: FileGuardDatabase
    /// Demo mode: seed `database` with demo history at start.
    public let seedDemoHistory: Bool
    /// IncidentDetectionEngine (rule-based alerts).
    public let incidents: IncidentService
    /// A problem found while composing the environment (e.g. database recovered or unavailable).
    public let startupIssue: FileGuardError?

    public init(configuration: AppConfiguration, monitoring: any FileMonitoringService, history: any HistoryStore,
                settings: SettingsStore, folderAccess: FolderAccessManager, database: FileGuardDatabase,
                startupIssue: FileGuardError? = nil, seedDemoHistory: Bool = false, incidents: IncidentService? = nil) {
        self.database = database
        self.incidents = incidents ?? IncidentService(database: database, notifier: RecordingNotifier())
        self.seedDemoHistory = seedDemoHistory
        self.startupIssue = startupIssue
        self.configuration = configuration
        self.monitoring = monitoring
        self.history = history
        self.settings = settings
        self.folderAccess = folderAccess
    }

    public var isDemo: Bool { configuration.demoMode }

    /// Real services: FSEvents monitoring engine + SQLite history at `configuration.databaseURL`.
    /// If the database was damaged it is replaced (the damaged file kept) and `startupIssue` says so; if it
    /// cannot be opened at all, an in-memory database is used and `startupIssue` warns that nothing persists.
    public static func live(configuration: AppConfiguration, settings: SettingsStore = SettingsStore(),
                            folderAccess: FolderAccessManager = FolderAccessManager(),
                            options: MonitoringEngine.Options = MonitoringEngine.Options(),
                            notifier: any IncidentNotifier = RecordingNotifier()) -> AppEnvironment {
        var issue: FileGuardError?
        let database: FileGuardDatabase
        do {
            database = try FileGuardDatabase.open(at: configuration.databaseURL)
            if let r = database.recovery { issue = .databaseRecovered(backupName: r.backupURL.lastPathComponent) }
        } catch {
            Log.database.fault("Database unavailable: \(String(describing: error), privacy: .public)")
            issue = .storageFailure(underlying: String(describing: error))
            database = try! FileGuardDatabase.inMemory()   // schema is static: only fails on programmer error
        }
        let incidents = IncidentService(database: database, notifier: notifier)
        let engine = MonitoringEngine(configuration: configuration, database: database, access: folderAccess,
                                      options: options, retentionPolicy: { settings.retentionPolicy }, incidents: incidents)
        return AppEnvironment(configuration: configuration, monitoring: engine, history: database,
                              settings: settings, folderAccess: folderAccess, database: database, startupIssue: issue,
                              incidents: incidents)
    }

    /// Demo services: scripted, clearly labelled mock data in an in-memory database (never written to disk).
    public static func demo(configuration: AppConfiguration, settings: SettingsStore = SettingsStore(),
                            interval: Duration? = .seconds(4), seedHistory: Bool = true) -> AppEnvironment {
        let database = try! FileGuardDatabase.inMemory()   // static schema: only fails on programmer error
        return AppEnvironment(configuration: configuration, monitoring: MockMonitoringService(history: database, interval: interval),
                              history: database, settings: settings, folderAccess: FolderAccessManager(),
                              database: database, seedDemoHistory: seedHistory)
    }

    public static func make(configuration: AppConfiguration, settings: SettingsStore = SettingsStore(),
                            notifier: any IncidentNotifier = RecordingNotifier()) -> AppEnvironment {
        configuration.demoMode ? demo(configuration: configuration, settings: settings)
                               : live(configuration: configuration, settings: settings, notifier: notifier)
    }
}
