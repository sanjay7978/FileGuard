import Foundation

/// Decides whether an incident update deserves an alert (ADR-0013). Pure and testable.
///
///  - An incident alerts once when it opens, and at most once more if its severity escalates.
///  - Cooldown: no second alert for the same folder + rule within `notificationCooldownSeconds`
///    (duplicate-alert suppression) — unless the user has reviewed/dismissed the earlier one.
///  - A global hourly cap protects against alert storms across many folders.
///  - Changes made by the user (review/dismiss) and demo incidents never alert.
public struct NotificationPolicy: Sendable {
    public private(set) var lastAlert: [IncidentDetector.Key: Date] = [:]
    public private(set) var alerted: Set<UUID> = []
    public private(set) var escalationAlerted: Set<UUID> = []
    public private(set) var recent: [Date] = []

    public init() {}

    /// The user reviewed or dismissed an incident: they have seen this folder + rule, so the cooldown no longer
    /// applies — the next incident is new information and may alert (found in beta round 0).
    public mutating func acknowledge(folder: MonitoredFolder.ID, rule: IncidentRule) {
        lastAlert[IncidentDetector.Key(folder: folder, rule: rule)] = nil
    }

    public mutating func shouldNotify(_ update: IncidentUpdate, settings: DetectionSettings, now: Date) -> Bool {
        guard settings.notificationsEnabled else { return false }
        let i = update.incident
        guard !i.isDemo, i.status == .open else { return false }
        let key = IncidentDetector.Key(folder: i.folderID, rule: i.rule)
        switch update {
        case .changed:
            return false
        case .opened:
            guard !alerted.contains(i.id) else { return false }
            if let last = lastAlert[key], now.timeIntervalSince(last) < Double(settings.notificationCooldownSeconds) { return false }
        case .grew(_, let escalated):
            guard escalated, alerted.contains(i.id) || lastAlert[key] != nil, !escalationAlerted.contains(i.id) else { return false }
        }
        recent.removeAll { now.timeIntervalSince($0) > 3600 }
        guard recent.count < settings.maxNotificationsPerHour else { return false }
        recent.append(now)
        lastAlert[key] = now
        if case .grew = update { escalationAlerted.insert(i.id) } else { alerted.insert(i.id) }
        return true
    }
}

/// Delivers alerts (live: UserNotifications in the app; tests: a recorder).
public protocol IncidentNotifier: Sendable {
    func notify(_ incident: Incident, escalated: Bool) async
}

/// Records alerts instead of showing them (tests, demo).
public actor RecordingNotifier: IncidentNotifier {
    public private(set) var delivered: [(Incident, Bool)] = []
    public init() {}
    public func notify(_ incident: Incident, escalated: Bool) { delivered.append((incident, escalated)) }
    public var count: Int { delivered.count }
}
