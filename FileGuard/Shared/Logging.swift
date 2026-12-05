import OSLog

/// App-wide loggers. One subsystem, one category per module.
///
/// Privacy rule (AGENTS.md): file paths and names are private. Always interpolate them with
/// `privacy: .private` (the default for dynamic strings) — never `.public`. View logs with:
///   log stream --predicate 'subsystem == "io.github.sanjay7978.fileguard"' --level debug
public enum Log {
    public static let subsystem = "io.github.sanjay7978.fileguard"

    public static let app = Logger(subsystem: subsystem, category: "App")
    public static let monitoring = Logger(subsystem: subsystem, category: "Monitoring")
    public static let database = Logger(subsystem: subsystem, category: "Database")
    public static let permissions = Logger(subsystem: subsystem, category: "Permissions")
    public static let settings = Logger(subsystem: subsystem, category: "Settings")
    public static let ui = Logger(subsystem: subsystem, category: "UI")
}
