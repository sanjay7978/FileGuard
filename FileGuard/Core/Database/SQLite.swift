import Foundation
import SQLite3

/// Minimal, strict wrapper over the system SQLite C API (ADR-0009: no third-party dependency).
///
/// Not thread-safe by design: one `SQLiteConnection` is owned by exactly one actor (`FileGuardDatabase`).
/// All SQL uses bound parameters — values are never interpolated into SQL text.

public struct SQLiteError: Error, CustomStringConvertible, Sendable, Equatable {
    public let code: Int32
    public let message: String
    public let sql: String?

    public var description: String { "SQLite error \(code): \(message)\(sql.map { " [\($0.prefix(80))]" } ?? "")" }
    /// Database file is damaged or not a database.
    public var isCorruption: Bool { code & 0xFF == SQLITE_CORRUPT || code & 0xFF == SQLITE_NOTADB }
    /// Disk full / I/O failure — data could not be written.
    public var isStorageFailure: Bool { code & 0xFF == SQLITE_FULL || code & 0xFF == SQLITE_IOERR }
}

/// A value that can be bound to or read from a statement.
public enum SQLValue: Sendable, Equatable {
    case null
    case integer(Int64)
    case real(Double)
    case text(String)
    case blob(Data)
}

/// Values that can be bound to SQL parameters. Sendable: every conformer is an immutable value type, and older Swift
/// compilers (6.1, used by CI) otherwise reject passing bound arguments into transactions.
public protocol SQLBindable: Sendable { var sqlValue: SQLValue { get } }
extension Int: SQLBindable { public var sqlValue: SQLValue { .integer(Int64(self)) } }
extension Int64: SQLBindable { public var sqlValue: SQLValue { .integer(self) } }
extension UInt64: SQLBindable { public var sqlValue: SQLValue { .integer(Int64(bitPattern: self)) } }
extension UInt32: SQLBindable { public var sqlValue: SQLValue { .integer(Int64(self)) } }
extension Double: SQLBindable { public var sqlValue: SQLValue { .real(self) } }
extension Bool: SQLBindable { public var sqlValue: SQLValue { .integer(self ? 1 : 0) } }
extension String: SQLBindable { public var sqlValue: SQLValue { .text(self) } }
extension Data: SQLBindable { public var sqlValue: SQLValue { .blob(self) } }
extension Date: SQLBindable { public var sqlValue: SQLValue { .real(timeIntervalSince1970) } }
extension UUID: SQLBindable { public var sqlValue: SQLValue { .text(uuidString) } }
extension SQLValue: SQLBindable { public var sqlValue: SQLValue { self } }
extension Optional: SQLBindable where Wrapped: SQLBindable {
    public var sqlValue: SQLValue { self?.sqlValue ?? .null }
}

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

public final class SQLiteStatement {
    fileprivate let handle: OpaquePointer
    private let db: OpaquePointer
    let sql: String

    fileprivate init(handle: OpaquePointer, db: OpaquePointer, sql: String) {
        self.handle = handle
        self.db = db
        self.sql = sql
    }

    deinit { sqlite3_finalize(handle) }

    @discardableResult
    func bind(_ values: [SQLBindable]) throws -> SQLiteStatement {
        sqlite3_reset(handle)
        sqlite3_clear_bindings(handle)
        for (i, v) in values.enumerated() {
            let idx = Int32(i + 1)
            let rc: Int32
            switch v.sqlValue {
            case .null: rc = sqlite3_bind_null(handle, idx)
            case .integer(let x): rc = sqlite3_bind_int64(handle, idx, x)
            case .real(let x): rc = sqlite3_bind_double(handle, idx, x)
            case .text(let s): rc = sqlite3_bind_text(handle, idx, s, -1, SQLITE_TRANSIENT)
            case .blob(let d):
                rc = d.withUnsafeBytes { sqlite3_bind_blob(handle, idx, $0.baseAddress, Int32(d.count), SQLITE_TRANSIENT) }
            }
            guard rc == SQLITE_OK else { throw error(rc) }
        }
        return self
    }

    /// Advances; returns true while a row is available.
    func step() throws -> Bool {
        let rc = sqlite3_step(handle)
        switch rc {
        case SQLITE_ROW: return true
        case SQLITE_DONE: return false
        default: throw error(rc)
        }
    }

    func run(_ values: [SQLBindable] = []) throws {
        try bind(values)
        while try step() {}
    }

    func rows<T>(_ values: [SQLBindable] = [], _ map: (SQLiteRow) throws -> T) throws -> [T] {
        try bind(values)
        var out: [T] = []
        let row = SQLiteRow(handle: handle)
        while try step() { out.append(try map(row)) }
        return out
    }

    func first<T>(_ values: [SQLBindable] = [], _ map: (SQLiteRow) throws -> T) throws -> T? {
        try bind(values)
        defer { sqlite3_reset(handle) }
        return try step() ? map(SQLiteRow(handle: handle)) : nil
    }

    private func error(_ rc: Int32) -> SQLiteError {
        SQLiteError(code: sqlite3_extended_errcode(db), message: String(cString: sqlite3_errmsg(db)), sql: sql)
    }
}

/// Column accessor for the current row (valid only inside the mapping closure).
public struct SQLiteRow {
    fileprivate let handle: OpaquePointer

    public func isNull(_ i: Int32) -> Bool { sqlite3_column_type(handle, i) == SQLITE_NULL }
    public func int64(_ i: Int32) -> Int64 { sqlite3_column_int64(handle, i) }
    public func int(_ i: Int32) -> Int { Int(sqlite3_column_int64(handle, i)) }
    public func uint64(_ i: Int32) -> UInt64 { UInt64(bitPattern: sqlite3_column_int64(handle, i)) }
    public func double(_ i: Int32) -> Double { sqlite3_column_double(handle, i) }
    public func string(_ i: Int32) -> String {
        guard let c = sqlite3_column_text(handle, i) else { return "" }
        return String(cString: c)
    }
    public func data(_ i: Int32) -> Data {
        let n = Int(sqlite3_column_bytes(handle, i))
        guard n > 0, let p = sqlite3_column_blob(handle, i) else { return Data() }
        return Data(bytes: p, count: n)
    }
    public func date(_ i: Int32) -> Date { Date(timeIntervalSince1970: double(i)) }

    public func optionalString(_ i: Int32) -> String? { isNull(i) ? nil : string(i) }
    public func optionalInt64(_ i: Int32) -> Int64? { isNull(i) ? nil : int64(i) }
    public func optionalUInt64(_ i: Int32) -> UInt64? { isNull(i) ? nil : uint64(i) }
    public func optionalDate(_ i: Int32) -> Date? { isNull(i) ? nil : date(i) }
    public func optionalData(_ i: Int32) -> Data? { isNull(i) ? nil : data(i) }
}

public final class SQLiteConnection {
    let handle: OpaquePointer
    public let path: String
    private var cache: [String: SQLiteStatement] = [:]
    private var transactionDepth = 0

    /// Opens (creating if needed) a database. `path == ":memory:"` gives an in-memory database.
    public init(path: String, readOnly: Bool = false) throws {
        var db: OpaquePointer?
        let flags = (readOnly ? SQLITE_OPEN_READONLY : SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE)
            | SQLITE_OPEN_NOMUTEX | SQLITE_OPEN_EXRESCODE
        let rc = sqlite3_open_v2(path, &db, flags, nil)
        guard rc == SQLITE_OK, let db else {
            let msg = db.map { String(cString: sqlite3_errmsg($0)) } ?? "cannot open"
            if let db { sqlite3_close_v2(db) }
            throw SQLiteError(code: rc, message: msg, sql: nil)
        }
        handle = db
        self.path = path
        sqlite3_busy_timeout(db, 5_000)
    }

    deinit {
        cache.removeAll()
        sqlite3_close_v2(handle)
    }

    /// Executes one or more statements without parameters (schema, pragmas).
    public func execute(_ sql: String) throws {
        var err: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(handle, sql, nil, nil, &err)
        if rc != SQLITE_OK {
            let msg = err.map { String(cString: $0) } ?? "error"
            sqlite3_free(err)
            throw SQLiteError(code: sqlite3_extended_errcode(handle), message: msg, sql: sql)
        }
    }

    /// Cached prepared statement.
    public func statement(_ sql: String) throws -> SQLiteStatement {
        if let s = cache[sql] { return s }
        var stmt: OpaquePointer?
        let rc = sqlite3_prepare_v3(handle, sql, -1, UInt32(SQLITE_PREPARE_PERSISTENT), &stmt, nil)
        guard rc == SQLITE_OK, let stmt else {
            throw SQLiteError(code: sqlite3_extended_errcode(handle), message: String(cString: sqlite3_errmsg(handle)), sql: sql)
        }
        let s = SQLiteStatement(handle: stmt, db: handle, sql: sql)
        cache[sql] = s
        return s
    }

    public func run(_ sql: String, _ values: [SQLBindable] = []) throws { try statement(sql).run(values) }

    public func rows<T>(_ sql: String, _ values: [SQLBindable] = [], _ map: (SQLiteRow) throws -> T) throws -> [T] {
        try statement(sql).rows(values, map)
    }

    public func first<T>(_ sql: String, _ values: [SQLBindable] = [], _ map: (SQLiteRow) throws -> T) throws -> T? {
        try statement(sql).first(values, map)
    }

    public func scalarInt(_ sql: String, _ values: [SQLBindable] = []) throws -> Int64 {
        try first(sql, values) { $0.int64(0) } ?? 0
    }

    public var lastInsertRowID: Int64 { sqlite3_last_insert_rowid(handle) }
    public var changes: Int { Int(sqlite3_changes(handle)) }

    /// Runs `body` in a transaction (nested calls use savepoints). Rolls back on any thrown error.
    /// If COMMIT itself fails (disk full, I/O error, deferred constraint), the transaction is rolled back and the
    /// depth counter stays correct, so later transactions keep working (Phase 9 fix: it used to be decremented twice).
    public func transaction<T>(_ body: () throws -> T) throws -> T {
        let outer = transactionDepth == 0
        let name = "sp\(transactionDepth)"
        try execute(outer ? "BEGIN IMMEDIATE" : "SAVEPOINT \(name)")
        transactionDepth += 1
        defer { transactionDepth -= 1 }
        let result: T
        do {
            result = try body()
        } catch {
            try? execute(outer ? "ROLLBACK" : "ROLLBACK TO \(name); RELEASE \(name)")
            throw error
        }
        do {
            try execute(outer ? "COMMIT" : "RELEASE \(name)")
        } catch {
            try? execute(outer ? "ROLLBACK" : "ROLLBACK TO \(name); RELEASE \(name)")
            throw error
        }
        return result
    }

    public var userVersion: Int {
        get { Int((try? scalarInt("PRAGMA user_version")) ?? 0) }
    }

    public func setUserVersion(_ v: Int) throws { try execute("PRAGMA user_version = \(v)") }
}
