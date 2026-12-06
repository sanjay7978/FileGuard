import AppKit
import FileGuardCore
import SwiftUI

// MARK: - Event & status styling

extension FileEventKind {
    var symbol: String {
        switch self {
        case .created: "plus.circle.fill"
        case .modified: "pencil.circle.fill"
        case .metadataChanged: "info.circle.fill"
        case .renamed: "character.cursor.ibeam"
        case .moved: "arrow.right.circle.fill"
        case .replaced: "arrow.triangle.2.circlepath.circle.fill"
        case .hardLinkCreated: "link.circle.fill"
        case .removed: "minus.circle.fill"
        case .movedIntoScope: "arrow.down.circle.fill"
        case .transient: "sparkle"
        case .contentEvicted: "icloud.and.arrow.up"
        case .contentDownloaded: "icloud.and.arrow.down"
        }
    }

    var tint: Color {
        switch self {
        case .created, .movedIntoScope: .green
        case .modified, .metadataChanged, .replaced: .blue
        case .renamed, .moved, .hardLinkCreated: .purple
        case .removed: .orange
        case .transient: .gray
        case .contentEvicted, .contentDownloaded: .teal
        }
    }

    /// Chart grouping keeps the legend short.
    var chartGroup: String {
        switch self {
        case .created, .movedIntoScope, .hardLinkCreated: "Added"
        case .modified, .metadataChanged, .replaced: "Changed"
        case .renamed, .moved: "Renamed / moved"
        case .removed: "Removed"
        case .transient, .contentEvicted, .contentDownloaded: "Other"
        }
    }
}

extension MonitoringStatus {
    var tint: Color {
        switch self {
        case .monitoring: .green
        case .degraded: .orange
        case .paused: .yellow
        default: .secondary
        }
    }
}

extension FolderState {
    var symbol: String {
        switch self {
        case .monitoring: "checkmark.circle.fill"
        case .paused: "pause.circle.fill"
        case .unavailable: "exclamationmark.triangle.fill"
        default: "hourglass.circle.fill"
        }
    }

    var tint: Color {
        switch self {
        case .monitoring: .green
        case .paused: .yellow
        case .unavailable: .orange
        default: .secondary
        }
    }

    var isUnavailable: Bool { if case .unavailable = self { return true }; return false }
}

// MARK: - Badges

struct KindLabel: View {
    let kind: FileEventKind

    var body: some View {
        Label {
            Text(kind.displayName)
        } icon: {
            Image(systemName: kind.symbol).foregroundStyle(kind.tint)
        }
    }
}

struct ConfidenceBadge: View {
    let confidence: Confidence
    var compact = false

    var body: some View {
        Text(compact ? shortName : confidence.displayName)
            .font(.caption2.weight(.medium))
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(color.opacity(0.16), in: .capsule)
            .foregroundStyle(color)
            .help(explanation)
            .accessibilityLabel("Confidence: \(confidence.displayName). \(explanation)")
    }

    private var shortName: String {
        switch confidence {
        case .observed: "Observed"
        case .inferredHigh: "Inferred"
        case .inferredLow: "Uncertain"
        case .unknown: "Unknown"
        }
    }

    private var color: Color {
        switch confidence {
        case .observed: .green
        case .inferredHigh: .blue
        case .inferredLow: .orange
        case .unknown: .gray
        }
    }

    private var explanation: String {
        switch confidence {
        case .observed: "macOS reported this change and the file's current state confirms it."
        case .inferredHigh: "Reconstructed from strong evidence, usually the same file identity."
        case .inferredLow: "Plausible but uncertain: the source or destination is unknown."
        case .unknown: "FileGuard cannot tell."
        }
    }
}

struct DemoBadge: View {
    var body: some View {
        Text("DEMO")
            .font(.caption2.weight(.bold))
            .padding(.horizontal, 5).padding(.vertical, 1)
            .background(.purple.opacity(0.18), in: .capsule)
            .foregroundStyle(.purple)
            .accessibilityLabel("Demo data, not real activity")
    }
}

struct ComingLaterBadge: View {
    let phase: Int
    var body: some View {
        Text("Phase \(phase)")
            .font(.caption2.weight(.medium))
            .padding(.horizontal, 5).padding(.vertical, 1)
            .background(.secondary.opacity(0.15), in: .capsule)
            .foregroundStyle(.secondary)
            .accessibilityLabel("Not available yet, planned for phase \(phase)")
    }
}

// MARK: - Layout

/// A titled, rounded card used across the dashboard and details.
struct Card<Content: View, Accessory: View>: View {
    let title: String
    var systemImage: String?
    @ViewBuilder var accessory: () -> Accessory
    @ViewBuilder var content: () -> Content

    init(_ title: String, systemImage: String? = nil, @ViewBuilder accessory: @escaping () -> Accessory = { EmptyView() },
         @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.systemImage = systemImage
        self.accessory = accessory
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                if let systemImage {
                    Label(title, systemImage: systemImage).font(.headline)
                } else {
                    Text(title).font(.headline)
                }
                Spacer()
                accessory()
            }
            .accessibilityAddTraits(.isHeader)
            content()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background.secondary, in: .rect(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.separator.opacity(0.5)))
    }
}

struct StatTile: View {
    let title: String
    let value: String
    let systemImage: String
    var tint: Color = .accentColor
    var footnote: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: systemImage)
                .font(.subheadline).foregroundStyle(.secondary)
                .labelStyle(TintedIconLabelStyle(tint: tint))
            Text(value).font(.system(.title, design: .rounded).weight(.semibold)).monospacedDigit()
                .contentTransition(.numericText())
            if let footnote { Text(footnote).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background.secondary, in: .rect(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.separator.opacity(0.5)))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title): \(value)\(footnote.map { ". \($0)" } ?? "")")
    }
}

struct TintedIconLabelStyle: LabelStyle {
    let tint: Color
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 6) {
            configuration.icon.foregroundStyle(tint)
            configuration.title
        }
    }
}

// MARK: - Banners

struct Banner: View {
    enum Style { case demo, warning, error, info }
    let style: Style
    let title: String
    var message: String?
    var actionTitle: String?
    var action: (() -> Void)?
    var dismiss: (() -> Void)?

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol).foregroundStyle(tint).font(.title3).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.callout.weight(.semibold)).lineLimit(2)
                // No vertical fixedSize: outside a scroll view it inflates the window's minimum height when SwiftUI
                // measures with a narrow proposal (text wraps word by word). Cap the lines instead.
                if let message { Text(message).font(.caption).foregroundStyle(.secondary).lineLimit(3) }
            }
            Spacer()
            if let actionTitle, let action { Button(actionTitle, action: action).controlSize(.small) }
            if let dismiss {
                Button { dismiss() } label: { Image(systemName: "xmark") }
                    .buttonStyle(.borderless).accessibilityLabel("Dismiss")
            }
        }
        .padding(10)
        .background(tint.opacity(0.12), in: .rect(cornerRadius: 10))
        .accessibilityElement(children: .contain)
    }

    private var symbol: String {
        switch style {
        case .demo: "theatermasks.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .error: "xmark.octagon.fill"
        case .info: "info.circle.fill"
        }
    }

    private var tint: Color {
        switch style {
        case .demo: .purple
        case .warning: .orange
        case .error: .red
        case .info: .blue
        }
    }
}

// MARK: - Finder & formatting

@MainActor
enum Finder {
    /// Reveals a file only after verifying it exists at that path NOW (spec: verify before opening Finder).
    /// Returns false when it is not there — callers must say so instead of opening Finder.
    @discardableResult
    static func revealIfPresent(folderPath: String, relativePath: String) -> Bool {
        let path = relativePath == "." ? folderPath : folderPath + "/" + relativePath
        guard FileManager.default.fileExists(atPath: path) else { return false }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
        return true
    }

    static func exists(folderPath: String, relativePath: String) -> Bool {
        FileManager.default.fileExists(atPath: relativePath == "." ? folderPath : folderPath + "/" + relativePath)
    }
}

@MainActor
enum Fmt {
    static let relative: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter(); f.unitsStyle = .short; return f
    }()

    static func ago(_ d: Date, now: Date = Date()) -> String { relative.localizedString(for: d, relativeTo: now) }
    static func bytes(_ n: Int64?) -> String { n.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "—" }
    static func name(_ path: String) -> String { (path as NSString).lastPathComponent }
    /// "1 h 05 min", "12 min 03 s", "40 s".
    static func duration(_ from: Date, _ to: Date) -> String {
        let s = max(0, Int(to.timeIntervalSince(from)))
        if s >= 3600 { return String(format: "%d h %02d min", s / 3600, (s % 3600) / 60) }
        if s >= 60 { return String(format: "%d min %02d s", s / 60, s % 60) }
        return "\(s) s"
    }
    static func parent(_ path: String) -> String {
        let p = (path as NSString).deletingLastPathComponent
        return p.isEmpty ? "Top level" : p
    }
}

/// System folder picker. The chosen folder is the user's explicit consent (and, in the sandbox, what
/// grants FileGuard read access to it).
@MainActor
enum FolderPicker {
    static func choose(message: String = "Choose a folder for FileGuard to monitor. FileGuard reads names and metadata only, and never changes files.",
                       prompt: String = "Monitor Folder", directory: URL? = nil) async -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        panel.prompt = prompt
        panel.message = message
        panel.directoryURL = directory
        return await panel.begin() == .OK ? panel.url : nil
    }
}
