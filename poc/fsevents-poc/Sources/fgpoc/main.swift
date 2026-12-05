import Foundation

// fgpoc — FileGuard Phase 0 FSEvents proof of concept (disposable).
//   fgpoc watch <folder> [--raw] [--json] [--state <dir>]   live monitor of ONE folder you choose
//   fgpoc scenarios [--report <file>] [--keep]              automated tests in a fresh temp folder

func realPath(_ p: String) -> String? {
    guard let r = realpath(p, nil) else { return nil }
    defer { free(r) }
    return String(cString: r)
}

func format(_ e: NormalizedEvent) -> String {
    let kind = e.kind.rawValue.uppercased().padding(toLength: 17, withPad: " ", startingAt: 0)
    let conf = "(\(e.confidence.rawValue))".padding(toLength: 16, withPad: " ", startingAt: 0)
    let what = e.previousPath.map { "\($0) → \(e.path)" } ?? e.path
    let ids = e.evidenceIDs.isEmpty ? "" : " ev=\(e.evidenceIDs.prefix(4).map(String.init).joined(separator: ","))\(e.evidenceIDs.count > 4 ? "…" : "")"
    let notes = e.notes.isEmpty ? "" : "\n      └ " + e.notes.joined(separator: "\n      └ ")
    return "\(kind)\(conf)\(what)\(e.key.map { "  [\($0)]" } ?? "")\(ids)\(notes)"
}

let jsonEncoder: JSONEncoder = {
    let e = JSONEncoder(); e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]; e.dateEncodingStrategy = .iso8601
    return e
}()

func usage() -> Never {
    print("""
    usage:
      fgpoc watch <folder> [--raw] [--json] [--state <dir>] [--latency <sec>] [--no-normalize]
      fgpoc scenarios [--report <file.md>] [--keep]
    """)
    exit(2)
}

func runWatch(_ args: [String]) -> Never {
    guard let folder = args.first, let root = realPath(folder) else { print("folder not found"); exit(2) }
    let home = realPath(NSHomeDirectory()) ?? NSHomeDirectory()
    // Safety: refuse obviously broad roots. The PoC is meant for a disposable test folder.
    guard root != "/", root != home, root.split(separator: "/").count > 2 else {
        print("Refusing to watch \(root): choose a dedicated disposable test folder."); exit(2)
    }
    let raw = args.contains("--raw"), json = args.contains("--json")
    let latency = args.firstIndex(of: "--latency").flatMap { Double(args[safe: $0 + 1] ?? "") } ?? 0.2
    let stateDir = args.firstIndex(of: "--state").flatMap { args[safe: $0 + 1] }
    var stateFile: String?
    if let s = stateDir {
        try? FileManager.default.createDirectory(atPath: s, withIntermediateDirectories: true)
        guard let rs = realPath(s), !(rs == root || rs.hasPrefix(root + "/")) else {
            print("--state must be outside the monitored folder (FileGuard never writes into it)"); exit(2)
        }
        stateFile = rs + "/checkpoint.json"
    }
    let checkpoint = stateFile.flatMap { try? Data(contentsOf: URL(fileURLWithPath: $0)) }
        .flatMap { try? JSONDecoder().decode(Checkpoint.self, from: $0) }

    let watcher = Watcher(root: root, latency: latency) { e in
        if json { print(String(decoding: try! jsonEncoder.encode(e), as: UTF8.self)) } else { print(format(e)) }
    }
    if args.contains("--no-normalize") { watcher.normalize = false }
    if raw {
        watcher.onRawBatch = { batch in
            for r in batch {
                print("  raw #\(r.id) \(Flag.describe(r.flags)) ino=\(r.fileID.map(String.init) ?? "-") \(r.path == root ? "." : r.path.replacingOccurrences(of: root + "/", with: ""))")
            }
        }
    }
    do { try watcher.start(checkpoint: checkpoint) } catch { print("\(error)"); exit(1) }
    print("Watching \(root) — \(watcher.trackedCount()) items in baseline\(checkpoint != nil ? " (resumed from checkpoint)" : ""). Ctrl-C to stop.")
    setvbuf(stdout, nil, _IOLBF, 0)

    signal(SIGINT, SIG_IGN)
    let sig = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
    sig.setEventHandler {
        let cp = watcher.stop()
        if let f = stateFile, let cp, let data = try? jsonEncoder.encode(cp) {
            try? data.write(to: URL(fileURLWithPath: f), options: .atomic)
            print("\nCheckpoint saved (last event \(cp.lastEventID)).")
        }
        exit(0)
    }
    sig.resume()
    dispatchMain()
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}

let argv = Array(CommandLine.arguments.dropFirst())
switch argv.first {
case "watch": runWatch(Array(argv.dropFirst()))
case "scenarios": exit(runScenarios(Array(argv.dropFirst())))
default: usage()
}
