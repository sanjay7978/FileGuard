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
