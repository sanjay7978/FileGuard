import Foundation

/// The explainable rules FileGuard evaluates (Phase 6). Thresholds are starting points, not definitions of
/// "suspicious" — users can change them, and every incident explains the numbers behind it.
public enum IncidentRule: String, Codable, Sendable, Hashable, CaseIterable {
    case bulkRemoval = "bulk-removal"
    case bulkModification = "bulk-modification"
    case massRename = "mass-rename"
    case importantFolderChange = "important-folder-change"
    case unusualActivity = "unusual-activity"
    case accessLost = "access-lost"
    case folderUnavailable = "folder-unavailable"

    public var displayName: String {
        switch self {
        case .bulkRemoval: "Many files removed"
        case .bulkModification: "Many files changed"
        case .massRename: "Many files renamed or moved"
        case .importantFolderChange: "Change in an important folder"
        case .unusualActivity: "Unusually high activity"
        case .accessLost: "Access to a folder was lost"
        case .folderUnavailable: "A monitored folder disappeared"
        }
    }
}

public enum IncidentSeverity: Int, Codable, Sendable, Hashable, CaseIterable, Comparable {
    case low = 1, medium = 2, high = 3
    public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
    public var displayName: String {
        switch self {
        case .low: "Low"
        case .medium: "Medium"
        case .high: "High"
        }
    }
}

public enum IncidentStatus: String, Codable, Sendable, Hashable, CaseIterable {
    /// Needs the user's attention.
    case open
    /// The user looked at it and kept it (expected or handled).
    case reviewed
    /// The user marked it as not a problem.
    case dismissed
}

/// A group of related changes that crossed a rule's threshold, with the evidence behind it.
public struct Incident: Identifiable, Sendable, Hashable {
    public let id: UUID
    public let folderID: MonitoredFolder.ID
    public let rule: IncidentRule
    public var severity: IncidentSeverity
    public var status: IncidentStatus
    public let openedAt: Date
    public var updatedAt: Date
    public var closedAt: Date?
    public var title: String
    /// Why FileGuard opened it: observed numbers, time span, threshold, what they can and cannot mean.
    public var explanation: String
    /// Number of distinct affected paths.
    public var affectedCount: Int
    /// Up to `Incident.sampleLimit` affected paths (relative), first seen first.
    public var samplePaths: [String]
    /// Counts per change kind (rawValue → count).
    public var kindCounts: [String: Int]
    /// Time span of the evidence (observation times).
    public var firstEventAt: Date?
    public var lastEventAt: Date?
    /// Safe things the user can do. FileGuard never acts on files or apps by itself.
    public var recommendations: [String]
    public var reviewNote: String?
    /// The threshold that was crossed, as configured at the time (for the explanation).
    public var thresholdDescription: String
    /// Demo incidents are simulated and labelled.
    public var isDemo: Bool

    public static let sampleLimit = 200

    public init(id: UUID = UUID(), folderID: MonitoredFolder.ID, rule: IncidentRule, severity: IncidentSeverity,
                status: IncidentStatus = .open, openedAt: Date, updatedAt: Date? = nil, closedAt: Date? = nil, title: String,
                explanation: String, affectedCount: Int = 0, samplePaths: [String] = [], kindCounts: [String: Int] = [:],
                firstEventAt: Date? = nil, lastEventAt: Date? = nil, recommendations: [String] = [], reviewNote: String? = nil,
                thresholdDescription: String = "", isDemo: Bool = false) {
        self.id = id
        self.folderID = folderID
        self.rule = rule
        self.severity = severity
        self.status = status
        self.openedAt = openedAt
        self.updatedAt = updatedAt ?? openedAt
        self.closedAt = closedAt
        self.title = title
        self.explanation = explanation
        self.affectedCount = affectedCount
        self.samplePaths = samplePaths
        self.kindCounts = kindCounts
        self.firstEventAt = firstEventAt
        self.lastEventAt = lastEventAt
        self.recommendations = recommendations
        self.reviewNote = reviewNote
        self.thresholdDescription = thresholdDescription
        self.isDemo = isDemo
    }

    public var duration: TimeInterval? {
        guard let a = firstEventAt, let b = lastEventAt else { return nil }
        return b.timeIntervalSince(a)
    }
}

/// Something that changed about an incident (for notifications and the UI).
public enum IncidentUpdate: Sendable, Hashable {
    case opened(Incident)
    /// New evidence was added; `escalated` = severity went up.
    case grew(Incident, escalated: Bool)
    /// Status or note changed by the user, or a related folder came back.
    case changed(Incident)

    public var incident: Incident {
        switch self {
        case .opened(let i), .grew(let i, _), .changed(let i): i
        }
    }
}

/// User-configurable detection settings (stored in the database).
public struct DetectionSettings: Codable, Sendable, Equatable {
    public struct Threshold: Codable, Sendable, Equatable {
        public var enabled: Bool
        /// Number of distinct files…
        public var count: Int
        /// …within this many seconds.
        public var windowSeconds: Int

        public init(enabled: Bool = true, count: Int, windowSeconds: Int) {
            self.enabled = enabled
            self.count = max(1, count)
            self.windowSeconds = max(1, windowSeconds)
        }

        public var description: String { "\(count) file\(count == 1 ? "" : "s") within \(Self.span(windowSeconds))" }

        public static func span(_ s: Int) -> String {
            s < 120 ? "\(s) seconds" : s % 60 == 0 ? "\(s / 60) minutes" : "\(s) seconds"
        }
    }

    public struct Baseline: Codable, Sendable, Equatable {
        public var enabled: Bool
        /// Size of the window compared with the baseline.
        public var windowMinutes: Int
        /// Activity must exceed this many times the usual amount for the same window length…
        public var multiplier: Double
        /// …and at least this many changes (so quiet folders don't alert on small bursts).
        public var minimumEvents: Int
        /// Baselines need this much history before the rule is active.
        public var minimumHistoryHours: Int

        public init(enabled: Bool = true, windowMinutes: Int = 10, multiplier: Double = 10, minimumEvents: Int = 300, minimumHistoryHours: Int = 24) {
            self.enabled = enabled
            self.windowMinutes = max(1, windowMinutes)
            self.multiplier = max(1, multiplier)
            self.minimumEvents = max(1, minimumEvents)
            self.minimumHistoryHours = max(1, minimumHistoryHours)
        }
    }

    public var bulkRemoval = Threshold(count: 50, windowSeconds: 30)
    public var bulkModification = Threshold(count: 200, windowSeconds: 60)
    public var massRename = Threshold(count: 50, windowSeconds: 60)
    public var importantFolderChange = Threshold(count: 1, windowSeconds: 300)
    public var unusualActivity = Baseline()
    public var folderAccess = true
    /// Important locations per folder: folder id → relative paths ("." = the whole folder).
    public var importantPaths: [String: [String]] = [:]
    /// Detection-only exclusions (still monitored and recorded, never alerted on): name patterns or relative paths.
    public var exclusions: [String] = ["node_modules", ".git", "DerivedData", ".build", "*.tmp", "*.swp", "~$*"]
    /// Related changes arriving within this time of the last evidence extend the same incident.
    public var groupingWindowSeconds = 120
    public var notificationsEnabled = true
    /// Minimum time between two alerts for the same folder and rule.
    public var notificationCooldownSeconds = 600
    /// Global cap on alerts per hour (all folders and rules).
    public var maxNotificationsPerHour = 6

    public init() {}

    public static let `default` = DetectionSettings()

    public func threshold(for rule: IncidentRule) -> Threshold? {
        switch rule {
        case .bulkRemoval: bulkRemoval
        case .bulkModification: bulkModification
        case .massRename: massRename
        case .importantFolderChange: importantFolderChange
        default: nil
        }
    }

    public func importantPaths(for folder: MonitoredFolder.ID) -> [String] { importantPaths[folder.uuidString] ?? [] }

    /// True when `relativePath` is excluded from detection.
    public func isExcluded(_ relativePath: String) -> Bool {
        var names: [String] = []
        var paths: [String] = []
        for e in exclusions {
            let t = e.trimmingCharacters(in: .whitespaces)
            guard !t.isEmpty else { continue }
            if t.contains("/") { paths.append(t) } else { names.append(t) }
        }
        return ExclusionRules(namePatterns: names, relativePaths: paths).isExcluded(relativePath: relativePath)
    }
}
