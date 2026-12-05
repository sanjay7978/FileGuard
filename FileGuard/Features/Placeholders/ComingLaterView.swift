import FileGuardCore
import SwiftUI

/// Clearly labelled placeholder for screens that belong to later phases. Shows no fake data.
struct ComingLaterView: View {
    let item: SidebarItem

    var body: some View {
        ContentUnavailableView {
            Label("\(item.title) — not available yet", systemImage: item.symbol)
        } description: {
            VStack(spacing: 10) {
                Text(summary)
                if let p = item.plannedPhase {
                    Text("Planned for Phase \(p) of the roadmap. Nothing on this screen is active, and no \(noun) are being evaluated.")
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: 520)
        }
        .accessibilityElement(children: .combine)
    }

    private var summary: String {
        switch item {
        case .incidents:
            "FileGuard will flag unusual activity — such as many files disappearing in a short time — and explain the evidence behind each alert. It will never block apps or change files."
        case .recovery:
            "FileGuard will help you find a recoverable copy — an existing file elsewhere, the Trash or a backup you choose — and restore it safely without overwriting anything."
        case .developer:
            "Start a named session before running a build or an AI coding agent, and get a report of every file created, changed, moved or removed during it."
        default: ""
        }
    }

    private var noun: String {
        switch item {
        case .incidents: "incidents"
        case .recovery: "recovery options"
        default: "sessions"
        }
    }
}
