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
        case .developer:
            "Start a named session before running a build or an AI coding agent, and get a report of every file created, changed, moved or removed during it."
        default: ""
        }
    }

    private var noun: String {
"sessions"
    }
}
