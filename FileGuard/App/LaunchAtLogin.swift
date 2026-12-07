import Foundation
import ServiceManagement

/// Optional launch at login (Phase 9) through the supported `SMAppService.mainApp` API: the app itself is
/// registered as a login item, visible and removable in System Settings › General › Login Items. No helper,
/// daemon or background agent is installed. Off unless the user turns it on.
@MainActor
enum LaunchAtLogin {
    enum State: Equatable { case off, on, needsApproval, unavailable(String) }

    static var state: State {
        switch SMAppService.mainApp.status {
        case .enabled: .on
        case .requiresApproval: .needsApproval
        case .notRegistered: .off
        case .notFound: .unavailable("macOS couldn't find this copy of FileGuard as a login item (move it to Applications and open it from there).")
        @unknown default: .unavailable("macOS reported an unknown login-item state.")
        }
    }

    /// Returns an error message, or nil on success.
    static func set(_ on: Bool) -> String? {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    static func openLoginItemsSettings() { SMAppService.openSystemSettingsLoginItems() }
}
