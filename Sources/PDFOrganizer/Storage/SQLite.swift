import Foundation
import SQLite3

/// Tells SQLite to copy bound strings immediately.
private let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

enum SQLValue {
    case null
    case int(Int64)
    case double(Double)
    case text(String)
}

struct SQLRow {
    fileprivate let values: [String: SQLValue]

    func int(_ key: String) -> Int64 {
        switch values[key] {
        case .int(let v): return v
        case .double(let v): return Int64(v)
        case .text(let s): return Int64(s) ?? 0
        default: return 0
        }
    }

    func double(_ key: String) -> Double {
        switch values[key] {
        case .int(let v): return Double(v)
        case .double(let v): return v
        case .text(let s): return Double(s) ?? 0
        default: return 0
        }
    }

    func string(_ key: String) -> String? {
        switch values[key] {
        case .text(let s): return s
        case .int(let v): return String(v)
        case .double(let v): return String(v)
        default: return nil
        }
    }
}

struct SQLiteError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// Minimal thread-safe SQLite wrapper. All calls are serialized with a recursive lock,
/// so a transaction on one thread blocks other threads until it commits.
final class SQLiteDB: @unchecked Sendable {
    private var handle: OpaquePointer?
    private let lock = NSRecursiveLock()
    private var transactionDepth = 0

    init(path: String) throws {
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        if sqlite3_open_v2(path, &handle, flags, nil) != SQLITE_OK {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown error"
            sqlite3_close(handle)
            throw SQLiteError(message: "Cannot open database: \(message)")
        }
        sqlite3_busy_timeout(handle, 5000)
        try execute("PRAGMA journal_mode=WAL; PRAGMA foreign_keys=ON;")
    }

    deinit {
        sqlite3_close(handle)
    }

    private var lastError: String {
        String(cString: sqlite3_errmsg(handle))
    }

    /// Runs one or more statements without parameters.
    func execute(_ sql: String) throws {
        lock.lock(); defer { lock.unlock() }
        var errorPointer: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(handle, sql, nil, nil, &errorPointer) != SQLITE_OK {
            let message = errorPointer.map { String(cString: $0) } ?? lastError
            sqlite3_free(errorPointer)
            throw SQLiteError(message: message)
        }
    }

    private func prepare(_ sql: String, _ params: [SQLValue]) throws -> OpaquePointer {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw SQLiteError(message: "\(lastError)\n\(sql)")
        }
        for (index, param) in params.enumerated() {
            let position = Int32(index + 1)
            switch param {
            case .null: sqlite3_bind_null(statement, position)
            case .int(let v): sqlite3_bind_int64(statement, position, v)
            case .double(let v): sqlite3_bind_double(statement, position, v)
            case .text(let v): sqlite3_bind_text(statement, position, v, -1, sqliteTransient)
            }
        }
        return statement
    }

    /// Runs a single statement and returns the last inserted row id.
    @discardableResult
    func run(_ sql: String, _ params: [SQLValue] = []) throws -> Int64 {
        lock.lock(); defer { lock.unlock() }
        let statement = try prepare(sql, params)
        defer { sqlite3_finalize(statement) }
        let rc = sqlite3_step(statement)
        guard rc == SQLITE_DONE || rc == SQLITE_ROW else {
            throw SQLiteError(message: "\(lastError)\n\(sql)")
        }
        return sqlite3_last_insert_rowid(handle)
    }

    func query(_ sql: String, _ params: [SQLValue] = []) throws -> [SQLRow] {
        lock.lock(); defer { lock.unlock() }
        let statement = try prepare(sql, params)
        defer { sqlite3_finalize(statement) }

        let columnCount = sqlite3_column_count(statement)
        let names: [String] = (0..<columnCount).map { String(cString: sqlite3_column_name(statement, $0)) }
        var rows: [SQLRow] = []

        while true {
            let rc = sqlite3_step(statement)
            if rc == SQLITE_DONE { break }
            guard rc == SQLITE_ROW else { throw SQLiteError(message: "\(lastError)\n\(sql)") }
            var values = [String: SQLValue](minimumCapacity: Int(columnCount))
            for column in 0..<columnCount {
                let name = names[Int(column)]
                switch sqlite3_column_type(statement, column) {
                case SQLITE_INTEGER:
                    values[name] = .int(sqlite3_column_int64(statement, column))
                case SQLITE_FLOAT:
                    values[name] = .double(sqlite3_column_double(statement, column))
                case SQLITE_NULL:
                    values[name] = .null
                default:
                    if let text = sqlite3_column_text(statement, column) {
                        values[name] = .text(String(cString: text))
                    } else {
                        values[name] = .null
                    }
                }
            }
            rows.append(SQLRow(values: values))
        }
        return rows
    }

    /// Nested calls join the outermost transaction.
    func transaction(_ body: () throws -> Void) throws {
        lock.lock(); defer { lock.unlock() }
        let isOutermost = transactionDepth == 0
        if isOutermost { try execute("BEGIN IMMEDIATE") }
        transactionDepth += 1
        do {
            try body()
            transactionDepth -= 1
            if isOutermost { try execute("COMMIT") }
        } catch {
            transactionDepth -= 1
            if isOutermost { try? execute("ROLLBACK") }
            throw error
        }
    }
}
