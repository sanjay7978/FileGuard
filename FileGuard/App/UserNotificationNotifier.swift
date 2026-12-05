import FileGuardCore
import Foundation
import UserNotifications

/// Delivers incident alerts with macOS notifications. Permission is requested only when there is something to
/// alert about (or when the user taps "Allow Notifications" in Settings) — never at launch.
struct UserNotificationNotifier: IncidentNotifier {
    static let categoryID = "FILEGUARD_INCIDENT"

    func notify(_ incident: Incident, escalated: Bool) async {
        let center = UNUserNotificationCenter.current()
        if await center.notificationSettings().authorizationStatus == .notDetermined {
            _ = try? await center.requestAuthorization(options: [.alert, .sound])
        }
        guard await center.notificationSettings().authorizationStatus == .authorized else { return }
        let content = UNMutableNotificationContent()
        content.title = escalated ? "Still growing: \(incident.title)" : incident.title
        let firstSentence = incident.explanation.split(separator: ".").first.map(String.init) ?? incident.explanation
        content.body = firstSentence + ". Open FileGuard to review — nothing has been changed."
        content.threadIdentifier = incident.folderID.uuidString
        content.categoryIdentifier = Self.categoryID
        content.userInfo = ["incidentID": incident.id.uuidString]
        content.interruptionLevel = incident.severity == .high ? .timeSensitive : .active
        let request = UNNotificationRequest(identifier: incident.id.uuidString + (escalated ? "-escalated" : ""), content: content, trigger: nil)
        try? await center.add(request)
    }

    /// Explicit opt-in from Settings. Returns whether alerts are allowed.
    static func requestPermission() async -> Bool {
        let center = UNUserNotificationCenter.current()
        _ = try? await center.requestAuthorization(options: [.alert, .sound])
        return await center.notificationSettings().authorizationStatus == .authorized
    }

    static func isAuthorized() async -> Bool {
        await UNUserNotificationCenter.current().notificationSettings().authorizationStatus == .authorized
    }
}
