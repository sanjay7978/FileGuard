import Darwin
import Foundation

/// Items FileGuard ignores entirely: not scanned, not descended into, no events.
public struct ExclusionRules: Codable, Sendable, Hashable {
    /// fnmatch(3) patterns matched against each path component's name (e.g. ".DS_Store", "*.swp").
    public var namePatterns: [String]
    /// Paths relative to the monitored folder; the item and everything beneath it is excluded.
    public var relativePaths: [String]

    public init(namePatterns: [String] = [], relativePaths: [String] = []) {
        self.namePatterns = namePatterns
        self.relativePaths = relativePaths.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "/")) }
    }

    /// macOS housekeeping items that carry no user meaning.
    public static let `default` = ExclusionRules(namePatterns: [
        ".DS_Store", ".Spotlight-V100", ".fseventsd", ".Trashes", ".TemporaryItems",
        ".DocumentRevisions-V100", ".VolumeIcon.icns", "Icon\r",
    ])

    /// These rules plus `other`'s (duplicates removed, order kept).
    public func merged(with other: ExclusionRules) -> ExclusionRules {
        var names = namePatterns, paths = relativePaths
        for n in other.namePatterns where !names.contains(n) { names.append(n) }
        for p in other.relativePaths where !paths.contains(p) { paths.append(p) }
        return ExclusionRules(namePatterns: names, relativePaths: paths)
    }

    public static let maxUserRules = 200

    /// Parses the user's list (one rule per line). A line with a "/" is a path inside each monitored folder
    /// ("build/", "docs/drafts"); anything else is a name pattern matched anywhere ("node_modules", "*.log").
    /// Rules that would exclude everything ("*", ".", "/", "**") or escape the folder ("..") are rejected.
    public static func parseUserRules(_ text: String) -> (rules: ExclusionRules, rejected: [String]) {
        var names: [String] = [], paths: [String] = [], rejected: [String] = []
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            let trimmed = line.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let parts = trimmed.split(separator: "/")
            if trimmed.isEmpty || ["*", ".", "**", "*.*"].contains(trimmed) || parts.contains("..") || parts.contains(".") {
                rejected.append(line); continue
            }
            if line.contains("/") { if !paths.contains(trimmed) { paths.append(trimmed) } }
            else if !names.contains(trimmed) { names.append(trimmed) }
            if names.count + paths.count >= maxUserRules { break }
        }
        return (ExclusionRules(namePatterns: names, relativePaths: paths), rejected)
    }

    /// The user's rules as editable text (one per line; paths end with "/").
    public var userText: String {
        (namePatterns + relativePaths.map { $0 + "/" }).joined(separator: "\n")
    }

    /// `relativePath` is relative to the monitored folder ("." for the folder itself, which is never excluded).
    public func isExcluded(relativePath: String) -> Bool {
        guard relativePath != "." && !relativePath.isEmpty else { return false }
        for p in relativePaths where relativePath == p || relativePath.hasPrefix(p + "/") { return true }
        guard !namePatterns.isEmpty else { return false }
        for component in relativePath.split(separator: "/") {
            let name = String(component)
            for pattern in namePatterns where fnmatch(pattern, name, 0) == 0 { return true }
        }
        return false
    }
}
