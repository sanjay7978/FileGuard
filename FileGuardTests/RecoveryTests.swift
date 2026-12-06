import Foundation
import Testing
@testable import FileGuardCore

@Suite("Recovery — names, settings, availability")
struct RecoveryTests {
    @Test func sanitizeNeverProducesAPathOrHiddenTraversal() {
        #expect(RecoveryEngine.sanitize("../../etc/passwd") == "..-..-etc-passwd")
        #expect(RecoveryEngine.sanitize("a/b:c") == "a-b-c")
        #expect(RecoveryEngine.sanitize("..") == "Restored file")
        #expect(RecoveryEngine.sanitize("  ") == "Restored file")
        #expect(RecoveryEngine.sanitize("bad\u{0}\u{7}name.txt") == "badname.txt")
        #expect(RecoveryEngine.sanitize(String(repeating: "é", count: 300)).utf8.count <= 240)
    }

    @Test func uniqueNameNeverReturnsAnExistingName() {
        let fs = FakeFileSystem(root: "/R")
        #expect(RecoveryEngine.uniqueName("Report.docx", in: "/R", probe: fs) == "Report.docx")
        _ = fs.create("/R/Report.docx")
        #expect(RecoveryEngine.uniqueName("Report.docx", in: "/R", probe: fs) == "Report (restored).docx")
        _ = fs.create("/R/Report (restored).docx")
        #expect(RecoveryEngine.uniqueName("Report.docx", in: "/R", probe: fs) == "Report (restored 2).docx")
        _ = fs.create("/R/Makefile")
        #expect(RecoveryEngine.uniqueName("Makefile", in: "/R", probe: fs) == "Makefile (restored)")
        // APFS is case-insensitive: a differently-cased name is still a conflict.
        #expect(RecoveryEngine.uniqueName("report.DOCX", in: "/R", probe: fs) != "report.DOCX")
        #expect(RecoveryEngine.restoredCounter("Report (restored 7).docx") == 7)
        #expect(RecoveryEngine.restoredCounter("Report (restored).docx") == 1)
        #expect(RecoveryEngine.restoredCounter("Report.docx") == 0)
    }

    @Test func versioningIsOffByDefaultAndExcludesSecrets() {
        let s = VersioningSettings()
        #expect(s.enabledFolders.isEmpty)
        #expect(!s.isEnabled(UUID()))
        for secret in [".env", ".env.local", "config/server.pem", "id_rsa", "id_ed25519.pub", "vault.kdbx", "aws/credentials", "x.p12"] {
            #expect(s.isSensitive(secret), "\(secret) must never be copied")
        }
        for normal in ["essay.docx", "src/main.swift", "environment.md", "keynote.key.txt"] {
            #expect(!s.isSensitive(normal), "\(normal) is ordinary")
        }
        var custom = s
        custom.sensitivePatterns = ["Private/*"]
        #expect(custom.isSensitive("Private/diary.txt"))
        #expect(custom.isSensitive("Private/2026/diary.txt"))      // everything inside the folder
        #expect(!custom.isSensitive("Public/diary.txt"))
        custom.sensitivePatterns = ["Taxes/*.pdf"]
        #expect(custom.isSensitive("Taxes/2025.pdf") && !custom.isSensitive("Taxes/notes.txt"))
    }

    @Test func settingsRoundTripThroughTheDatabase() async throws {
        let db = try FileGuardDatabase.inMemory()
        #expect(try await db.versioningSettings() == .default)
        var s = VersioningSettings()
        s.enabledFolders = [UUID().uuidString]
        s.quotaBytes = 123
        s.retentionDays = 7
        try await db.saveVersioningSettings(s)
        #expect(try await db.versioningSettings() == s)
    }

    @Test func restoreOptionsAreOnlyVersionsAndBackupFiles() {
        let v = FileVersion(id: 1, folderID: UUID(), recordID: nil, path: "a", name: "a", sha256: "x", size: 1, modifiedAt: nil, capturedAt: Date())
        func opt(_ k: RecoveryOption.Kind) -> RecoveryOption { RecoveryOption(id: "o", kind: k, title: "", detail: "", confidence: .observed) }
        #expect(opt(.version(v)).canRestore)
        #expect(opt(.backupFile(url: URL(fileURLWithPath: "/b"), size: 1, modifiedAt: nil, match: "")).canRestore)
        #expect(!opt(.checkTrash).canRestore)
        #expect(!opt(.timeMachineGuide).canRestore)
        #expect(!opt(.revealExisting(absolutePath: "/a")).canRestore)
        #expect(RecoveryAvailability.allCases.count == 6)
        #expect(RecoveryAvailability.allCases.allSatisfy { !$0.title.lowercased().contains("guarantee") })
    }
}
