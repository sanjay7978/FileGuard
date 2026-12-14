import Foundation
import Testing
@testable import FileGuardCore

/// A fresh mkdtemp() folder under $TMPDIR, deleted when the test finishes.
/// Integration tests must only ever touch paths inside one of these.
/// Removal grace used by integration tests. Locally a short grace keeps tests fast; on CI (GitHub Actions sets `CI`) the
/// app's real default (1.0 s) is used, because slow shared runners can deliver the two halves of a rename further apart
/// than 0.4 s, which then (correctly, per MONITORING_ACCURACY) reads as removed + created.
let testRemovalGrace: TimeInterval = ProcessInfo.processInfo.environment["CI"] != nil ? FolderMonitor.Options().removalGrace : 0.4

final class TemporaryWorkspace {
    let url: URL

    init() throws {
        var template = (NSTemporaryDirectory() + "fileguard-it.XXXXXX").utf8CString
        let made = template.withUnsafeMutableBufferPointer { mkdtemp($0.baseAddress!) }
        guard let made else { throw CocoaError(.fileWriteUnknown) }
        url = URL(fileURLWithPath: String(cString: made), isDirectory: true).resolvingSymlinksInPath()
    }

    deinit { try? FileManager.default.removeItem(at: url) }

    func file(_ name: String, _ contents: String = "x") throws -> URL {
        let u = url.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(contents.utf8).write(to: u)
        return u
    }
}

@Suite("Filesystem integration")
struct FilesystemIntegrationTests {
    @Test func dataDirectoryIsCreatedOwnerOnly() throws {
        let ws = try TemporaryWorkspace()
        let config = AppConfiguration(dataDirectory: ws.url.appendingPathComponent("AppSupport/FileGuard"), demoMode: false)
        try config.prepareDataDirectory()
        let attrs = try FileManager.default.attributesOfItem(atPath: config.dataDirectory.path)
        #expect((attrs[.posixPermissions] as? NSNumber)?.intValue == 0o700)
        try config.prepareDataDirectory()   // idempotent
    }

    @Test func dataDirectoryFailureIsTyped() throws {
        let ws = try TemporaryWorkspace()
        let blocker = try ws.file("not-a-dir")   // a file where a directory is needed
        let config = AppConfiguration(dataDirectory: blocker.appendingPathComponent("FileGuard"), demoMode: false)
        #expect(throws: FileGuardError.self) { try config.prepareDataDirectory() }
    }

    @Test(arguments: [false, true])
    func bookmarkFollowsRenamedFolder(securityScoped: Bool) throws {
        // Bookmarks track the folder's identity, not its path — the same idea as ADR-0002.
        let ws = try TemporaryWorkspace()
        let folder = ws.url.appendingPathComponent("Projects")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let access = FolderAccessManager(securityScoped: securityScoped)
        let bookmark = try access.makeBookmark(for: folder)

        let renamed = ws.url.appendingPathComponent("Projects-2026")
        try FileManager.default.moveItem(at: folder, to: renamed)

        let resolved = try access.resolve(bookmark, displayName: "Projects")
        #expect(resolved.url.resolvingSymlinksInPath().path == renamed.path)
        let listed = access.withAccess(to: resolved.url) { (try? FileManager.default.contentsOfDirectory(atPath: $0.path)) != nil }
        #expect(listed)
    }

    @Test func bookmarkToDeletedFolderFailsWithTypedError() throws {
        let ws = try TemporaryWorkspace()
        let folder = ws.url.appendingPathComponent("Gone")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let access = FolderAccessManager(securityScoped: false)
        let bookmark = try access.makeBookmark(for: folder)
        try FileManager.default.removeItem(at: folder)
        #expect(throws: FileGuardError.folderInaccessible(displayName: "Gone")) {
            try access.resolve(bookmark, displayName: "Gone")
        }
    }

    @Test func workspaceIsCleanedUp() throws {
        var path = ""
        do {
            let ws = try TemporaryWorkspace()
            path = ws.url.path
            _ = try ws.file("a/b/c.txt")
        }
        #expect(!FileManager.default.fileExists(atPath: path))
    }
}

@Suite("Path canonicalization")
struct PathCanonicalizationTests {
    @Test func keepsPrivatePrefixThatFSEventsReports() throws {
        // Regression: URL.resolvingSymlinksInPath() turns /private/var/… into /var/…, which never
        // matches FSEvents paths, so every event was discarded as out of scope.
        let ws = try TemporaryWorkspace()
        let viaSymlink = "/var/" + canonicalPath(ws.url).components(separatedBy: "/private/var/").last!
        #expect(canonicalPath(viaSymlink).hasPrefix("/private/var/"))
        #expect(canonicalPath(ws.url) == canonicalPath(viaSymlink))
        #expect(canonicalPath("/nonexistent/a/../b") == "/nonexistent/b")
    }
}
