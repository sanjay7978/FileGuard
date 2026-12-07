import Darwin
import Foundation

/// Read-only Git status (ADR-0015). Runs a real `git` binary with options that stop it from writing to the
/// repository or running repository-configured programs:
/// - `--no-optional-locks` + `GIT_OPTIONAL_LOCKS=0`: `status` does not refresh/write the index.
/// - `core.fsmonitor=false`: a repository-configured monitor hook is not executed.
/// - every configured content filter (`filter.<name>.clean/process`) is overridden with an empty command, so no
///   filter program runs; `core.untrackedCache=false`; submodules are ignored; no prompts, no system config.
/// It only ever runs `status`, `config --get-regexp` and `rev-list --count`, all read-only.
/// `/usr/bin/git` (the Xcode shim) is never used: `xcrun` refuses to run inside the App Sandbox and could
/// otherwise trigger a Command Line Tools install prompt.
public struct GitInspector: Sendable {
    public let executable: String
    public var timeout: TimeInterval = 20
    public var maxOutputBytes = 16 << 20
    public var maxEntries = 20_000

    public init(executable: String) { self.executable = executable }

    /// Real Git installations, in preference order. `/usr/bin/git` is deliberately absent.
    public static let candidates = [
        "/Library/Developer/CommandLineTools/usr/bin/git",
        "/Applications/Xcode.app/Contents/Developer/usr/bin/git",
        "/opt/homebrew/bin/git",
        "/usr/local/bin/git",
    ]

    /// The first installed Git, or nil (then Git comparison is shown as unavailable, never faked).
    public static func locate(candidates: [String] = candidates) -> GitInspector? {
        candidates.first { FileManager.default.isExecutableFile(atPath: $0) && isTrustedBinary($0) }.map(GitInspector.init(executable:))
    }

    /// A Git binary is used only if it (after resolving links, as Homebrew installs a link) is a regular file owned by
    /// root or the current user and not writable by group or others.
    static func isTrustedBinary(_ path: String) -> Bool {
        var st = stat()
        guard let real = realpath(path, nil) else { return false }
        defer { free(real) }
        guard stat(real, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { return false }
        return (st.st_uid == 0 || st.st_uid == getuid()) && (st.st_mode & (S_IWGRP | S_IWOTH)) == 0
    }

    /// A repository marker: `.git` is a real directory, or a regular `gitdir:` file (worktrees), never a symlink.
    static func hasRepositoryMarker(_ dir: String) -> Bool {
        var st = stat()
        guard lstat(dir + "/.git", &st) == 0 else { return false }
        let t = st.st_mode & S_IFMT
        return t == S_IFDIR || t == S_IFREG
    }

    /// Repositories at the folder root or one level below it (folder-relative paths; "" = the folder itself).
    /// Detection only checks for a `.git` entry; it does not run Git. Hidden folders are skipped.
    public static func repositories(in folderRoot: String, limit: Int = 20) -> [String] {
        let fm = FileManager.default
        if hasRepositoryMarker(folderRoot) { return [""] }
        guard let children = try? fm.contentsOfDirectory(atPath: folderRoot) else { return [] }
        return children.sorted().filter { name in
            guard !name.hasPrefix(".") else { return false }
            let p = folderRoot + "/" + name
            // lstat semantics: never follow a symlinked child out of the folder.
            guard (try? fm.attributesOfItem(atPath: p)[.type] as? FileAttributeType) == .typeDirectory else { return false }
            return hasRepositoryMarker(p)
        }.prefix(limit).map { $0 }
    }

    // MARK: Snapshot

    public func snapshot(folderID: MonitoredFolder.ID, folderRoot: String, repoPath: String, now: Date = Date()) async -> GitSnapshot {
        let root = repoPath.isEmpty ? folderRoot : folderRoot + "/" + repoPath
        let overrides: [String]
        switch await run(["config", "-z", "--get-regexp", #"^filter\..*\.(clean|process|smudge)$"#], in: root) {
        case .success(let out):
            guard let o = Self.filterOverrides(fromConfig: out.data) else {
                return GitSnapshot(folderID: folderID, repoPath: repoPath, takenAt: now,
                                   unavailableReason: "Not compared: this repository configures a content filter with an unusual name, which FileGuard can't safely switch off, so Git was not run.")
            }
            overrides = o
        case .failure(let e) where e.exitStatus == 1: overrides = []   // no matching config keys
        case .failure(let e): return GitSnapshot(folderID: folderID, repoPath: repoPath, takenAt: now, unavailableReason: e.message)
        }
        let args = overrides + ["status", "--porcelain=v2", "--branch", "-z", "--untracked-files=all", "--ignore-submodules=all"]
        switch await run(args, in: root) {
        case .failure(let e):
            return GitSnapshot(folderID: folderID, repoPath: repoPath, takenAt: now, unavailableReason: e.message)
        case .success(let out):
            let parsed = Self.parseStatus(out.data, maxEntries: maxEntries)
            return GitSnapshot(folderID: folderID, repoPath: repoPath, takenAt: now, head: parsed.head, branch: parsed.branch,
                               entries: parsed.entries, unavailableReason: nil, truncated: parsed.truncated || out.truncated)
        }
    }

    /// `git rev-list --count from..to` (read-only). Nil when unknown (e.g. history rewritten).
    public func commitCount(from: String, to: String, folderRoot: String, repoPath: String) async -> Int? {
        guard Self.isObjectID(from), Self.isObjectID(to) else { return nil }
        let root = repoPath.isEmpty ? folderRoot : folderRoot + "/" + repoPath
        guard case .success(let out) = await run(["rev-list", "--count", "\(from)..\(to)"], in: root) else { return nil }
        return Int(String(decoding: out.data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
    }

    static func isObjectID(_ s: String) -> Bool {
        (s.count == 40 || s.count == 64) && s.allSatisfy { $0.isHexDigit }
    }

    /// `-c filter.<name>.clean= -c filter.<name>.process= -c filter.<name>.smudge= -c filter.<name>.required=false`
    /// for every filter named in the configuration, so `status` runs no filter program. Nil when a name contains
    /// characters that could change how `-c key=value` is parsed (e.g. "="): then Git must not be run at all.
    static func filterOverrides(fromConfig data: Data) -> [String]? {
        var names = Set<String>()
        for record in data.split(separator: 0) {
            let key = String(decoding: record.prefix { $0 != 0x0A }, as: UTF8.self)   // "filter.<name>.<op>\n<value>"
            guard key.hasPrefix("filter."), let dot = key.lastIndex(of: ".") else { continue }
            let name = key[key.index(key.startIndex, offsetBy: 7)..<dot]
            guard !name.isEmpty, name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "-_.".contains($0)) }) else { return nil }
            names.insert(String(name))
        }
        return names.sorted().flatMap { n in
            ["-c", "filter.\(n).clean=", "-c", "filter.\(n).process=", "-c", "filter.\(n).smudge=", "-c", "filter.\(n).required=false"]
        }
    }

    // MARK: Parsing (porcelain v2, -z)

    struct ParsedStatus { var head: String?; var branch: String?; var entries: [GitFileState] = []; var truncated = false }

    static func parseStatus(_ data: Data, maxEntries: Int = .max) -> ParsedStatus {
        var result = ParsedStatus()
        let records = data.split(separator: 0, omittingEmptySubsequences: true).map { String(decoding: $0, as: UTF8.self) }
        var i = 0
        func add(_ s: GitFileState) {
            if result.entries.count < maxEntries { result.entries.append(s) } else { result.truncated = true }
        }
        while i < records.count {
            let r = records[i]
            i += 1
            if r.hasPrefix("# branch.oid ") {
                let v = String(r.dropFirst(13))
                result.head = isObjectID(v) ? v : nil
            } else if r.hasPrefix("# branch.head ") {
                let v = String(r.dropFirst(14))
                result.branch = v == "(detached)" ? nil : v
            } else if r.hasPrefix("? ") {
                add(GitFileState(path: String(r.dropFirst(2)), change: .untracked, code: "??"))
            } else if r.hasPrefix("1 ") {
                let f = r.split(separator: " ", maxSplits: 8, omittingEmptySubsequences: false)
                guard f.count == 9 else { continue }
                add(GitFileState(path: String(f[8]), change: change(String(f[1])), code: String(f[1])))
            } else if r.hasPrefix("2 ") {
                let f = r.split(separator: " ", maxSplits: 9, omittingEmptySubsequences: false)
                let orig = i < records.count ? records[i] : nil
                i += 1
                guard f.count == 10 else { continue }
                let xy = String(f[1])
                add(GitFileState(path: String(f[9]), originalPath: orig, change: xy.first == "C" ? .copied : .renamed, code: xy))
            } else if r.hasPrefix("u ") {
                let f = r.split(separator: " ", maxSplits: 10, omittingEmptySubsequences: false)
                guard f.count == 11 else { continue }
                add(GitFileState(path: String(f[10]), change: .conflicted, code: String(f[1])))
            }
            // "! " (ignored) never appears: ignored files are not requested.
        }
        return result
    }

    static func change(_ xy: String) -> GitChange {
        if xy.contains("D") { return .deleted }
        if xy.first == "A" { return .added }
        if xy.contains("T") { return .typeChanged }
        if xy.first == "R" { return .renamed }
        if xy.first == "C" { return .copied }
        return .modified
    }

    // MARK: Process

    struct Output { let data: Data; let truncated: Bool }
    struct Failure: Error { let exitStatus: Int32; let message: String }

    func run(_ arguments: [String], in directory: String) async -> Result<Output, Failure> {
        let exe = executable, limit = maxOutputBytes, timeout = timeout
        return await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .utility).async {
                cont.resume(returning: Self.runBlocking(exe, arguments, directory, limit: limit, timeout: timeout))
            }
        }
    }

    static let hardening = ["--no-optional-locks", "-c", "core.fsmonitor=false", "-c", "core.untrackedCache=false",
                            "-c", "core.quotePath=false", "-c", "color.ui=false"]

    static func environment(for directory: String) -> [String: String] {
        let inherited = ProcessInfo.processInfo.environment
        var env = ["GIT_OPTIONAL_LOCKS": "0", "GIT_TERMINAL_PROMPT": "0", "GIT_CONFIG_NOSYSTEM": "1", "GIT_ATTR_NOSYSTEM": "1",
                   "GIT_CEILING_DIRECTORIES": (directory as NSString).deletingLastPathComponent,
                   "LC_ALL": "C", "PATH": "/usr/bin:/bin", "PAGER": "cat", "GIT_PAGER": "cat"]
        env["HOME"] = inherited["HOME"]           // the sandbox container's home inside the app
        env["TMPDIR"] = inherited["TMPDIR"]
        return env
    }

    static func runBlocking(_ exe: String, _ arguments: [String], _ directory: String, limit: Int, timeout: TimeInterval) -> Result<Output, Failure> {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = hardening + ["-C", directory] + arguments
        p.currentDirectoryURL = URL(fileURLWithPath: directory, isDirectory: true)
        p.environment = environment(for: directory)
        p.standardInput = FileHandle.nullDevice
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        do { try p.run() } catch {
            return .failure(Failure(exitStatus: -1, message: "Git could not be started (\(error.localizedDescription))."))
        }
        let timedOut = DataBox()
        let timer = DispatchWorkItem { if p.isRunning { timedOut.data = Data([1]); p.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: timer)
        // Read both pipes with handlers (never a blocking read loop): if a stray child process kept a pipe open after
        // Git exited or was stopped, we stop waiting after a short deadline instead of hanging (Phase 9 fix).
        let outBox = DataBox(), errBox = DataBox()
        let outEOF = DispatchSemaphore(value: 0), errEOF = DispatchSemaphore(value: 0)
        let truncatedBox = DataBox()
        out.fileHandleForReading.readabilityHandler = { h in
            let chunk = h.availableData
            if chunk.isEmpty { h.readabilityHandler = nil; outEOF.signal(); return }
            if outBox.data.count < limit { outBox.data.append(chunk.prefix(limit - outBox.data.count)) }
            if outBox.data.count >= limit { truncatedBox.data = Data([1]) }
        }
        err.fileHandleForReading.readabilityHandler = { h in
            let chunk = h.availableData
            if chunk.isEmpty { h.readabilityHandler = nil; errEOF.signal(); return }
            if errBox.data.count < 4096 { errBox.data.append(chunk.prefix(4096 - errBox.data.count)) }
        }
        p.waitUntilExit()
        timer.cancel()
        let outDone = outEOF.wait(timeout: .now() + 2) == .success
        let errDone = errEOF.wait(timeout: .now() + 1) == .success
        out.fileHandleForReading.readabilityHandler = nil
        err.fileHandleForReading.readabilityHandler = nil
        if !outDone {   // the handler may still run: don't touch its buffer
            return .failure(Failure(exitStatus: -3, message: "Git's output didn't finish (a helper process kept it open)."))
        }
        var data = outBox.data   // safe: the handler signalled EOF and was removed
        let truncated = !truncatedBox.data.isEmpty
        if p.terminationReason == .uncaughtSignal {
            return .failure(Failure(exitStatus: -2, message: timedOut.data.isEmpty ? "Git stopped unexpectedly (signal \(p.terminationStatus))."
                                                                                  : "Git did not finish within \(Int(timeout)) seconds."))
        }
        guard p.terminationStatus == 0 else {
            let msg = errDone ? String(decoding: errBox.data.prefix(400), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) : ""
            return .failure(Failure(exitStatus: p.terminationStatus, message: msg.isEmpty ? "Git exited with status \(p.terminationStatus)." : "Git: \(msg)"))
        }
        if truncated, let last = data.lastIndex(of: 0) { data = data.prefix(last) }   // drop a partial record
        return .success(Output(data: data, truncated: truncated))
    }

    final class DataBox: @unchecked Sendable { var data = Data() }
}
