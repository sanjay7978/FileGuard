import FileGuardCore
import SwiftUI

/// First-run explanation: what FileGuard does, what it doesn't, and its honest limits. Then: choose a folder.
struct OnboardingView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 14) {
                Image(systemName: "checkmark.shield.fill").font(.system(size: 44)).foregroundStyle(.tint)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Welcome to FileGuard").font(.largeTitle.weight(.bold))
                    Text("A black box recorder for your files.").font(.title3).foregroundStyle(.secondary)
                }
            }

            VStack(alignment: .leading, spacing: 12) {
                Point(symbol: "folder.badge.person.crop", title: "Only the folders you choose",
                      text: "FileGuard watches nothing until you pick a folder. Good first choices: a project or coursework folder — not your whole home folder. You can stop at any time.")
                Point(symbol: "lock.shield", title: "Private and local",
                      text: "Names, locations and change times stay on this Mac. Monitoring never reads file contents (only optional per-folder versions do, if you turn them on). Nothing is ever uploaded; FileGuard works offline.")
                Point(symbol: "arrow.triangle.branch", title: "Follows files across renames and moves",
                      text: "Find a file by a name it used to have, and see where it went.")
                Point(symbol: "exclamationmark.bubble", title: "Honest about what it can't know",
                      text: "macOS doesn't tell FileGuard which app changed a file, or where a file went after leaving the folder (for example to the Trash). FileGuard labels every conclusion as observed or inferred and shows any gaps.")
                Point(symbol: "hand.raised", title: "Never changes your files",
                      text: "FileGuard doesn't modify, delete or move your files. It isn't an antivirus or a backup — keep using Time Machine.")
                Point(symbol: "menubar.rectangle", title: "Lives in the menu bar",
                      text: "Closing this window keeps monitoring on. Find FileGuard under the shield icon in the menu bar; alerts appear only when something unusual happens.")
            }

            Spacer(minLength: 0)
            HStack {
                Button("Not Now") { app.completeOnboarding(); dismiss() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Choose a Folder…") {
                    Task {
                        app.completeOnboarding()
                        dismiss()
                        if let url = await FolderPicker.choose() { await app.addFolder(url) }
                    }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(28)
        .frame(width: 580, height: 640)
    }
}

private struct Point: View {
    let symbol: String
    let title: String
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol).font(.title2).foregroundStyle(.tint).frame(width: 30).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
