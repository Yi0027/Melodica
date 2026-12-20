// Services,SQLiteDatabase.swift
// Thread-safe nonisolated SQLite3 wrapper with WAL mode, typed statements, transactions, and schema migrations.

#if os(macOS) || os(iOS)
import Foundation
import SQLite3

/// Errors surfaced by the embedded SQLite3 storage wrapper.
nonisolated enum SQLiteError: Error, LocalizedError {
    case openFailed(String)
    case prepareFailed(String)
    case stepFailed(String)
    case execFailed(String)

    var errorDescription: String? {
        switch self {
        case .openFailed(let msg): return "SQLite open failed: \(msg)"
        case .prepareFailed(let msg): return "SQLite prepare failed: \(msg)"
        case .stepFailed(let msg): return "SQLite step failed: \(msg)"
        case .execFailed(let msg): return "SQLite exec failed: \(msg)"
        }
    }
}

/// Prepared statement wrapper supporting typed 1-based parameter binding and 0-based column extraction.
nonisolated final class SQLiteStatement {
    private static let transientDestructor = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private let db: OpaquePointer
    private let stmt: OpaquePointer

    init(db: OpaquePointer, sql: String) throws {
        self.db = db
        var compiled: OpaquePointer?
        let rc = sqlite3_prepare_v2(db, sql, -1, &compiled, nil)
        guard rc == SQLITE_OK, let compiled else {
            let err = String(cString: sqlite3_errmsg(db))
            throw SQLiteError.prepareFailed("\(err) [SQL: \(sql)]")
        }
        self.stmt = compiled
    }

    deinit {
        sqlite3_finalize(stmt)
    }

    func reset() {
        sqlite3_reset(stmt)
        sqlite3_clear_bindings(stmt)
    }

    @discardableResult
    func step() throws -> Bool {
        let rc = sqlite3_step(stmt)
        switch rc {
        case SQLITE_ROW:
            return true
        case SQLITE_DONE:
            return false
        default:
            let err = String(cString: sqlite3_errmsg(db))
            throw SQLiteError.stepFailed(err)
        }
    }

    // MARK: - 1-based Binders

    func bind(_ value: String?, at index: Int32) {
        if let value {
            _ = value.withCString { cStr in
                sqlite3_bind_text(stmt, index, cStr, -1, Self.transientDestructor)
            }
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    func bind(_ value: Int?, at index: Int32) {
        if let value {
            sqlite3_bind_int64(stmt, index, Int64(value))
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    func bind(_ value: Int64?, at index: Int32) {
        if let value {
            sqlite3_bind_int64(stmt, index, value)
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    func bind(_ value: Double?, at index: Int32) {
        if let value, value.isFinite {
            sqlite3_bind_double(stmt, index, value)
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    func bind(_ value: Float?, at index: Int32) {
        if let value, value.isFinite {
            sqlite3_bind_double(stmt, index, Double(value))
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    func bind(_ value: Data?, at index: Int32) {
        if let value {
            if value.isEmpty {
                sqlite3_bind_blob(stmt, index, nil, 0, Self.transientDestructor)
            } else {
                _ = value.withUnsafeBytes { rawBuf in
                    sqlite3_bind_blob(stmt, index, rawBuf.baseAddress, Int32(value.count), Self.transientDestructor)
                }
            }
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    // MARK: - 0-based Column Readers

    func columnString(_ index: Int32) -> String? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL,
              let cStr = sqlite3_column_text(stmt, index) else {
            return nil
        }
        return String(cString: cStr)
    }

    func columnInt(_ index: Int32) -> Int? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL else { return nil }
        return Int(sqlite3_column_int64(stmt, index))
    }

    func columnInt64(_ index: Int32) -> Int64? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL else { return nil }
        return sqlite3_column_int64(stmt, index)
    }

    func columnDouble(_ index: Int32) -> Double? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL else { return nil }
        return sqlite3_column_double(stmt, index)
    }

    func columnFloat(_ index: Int32) -> Float? {
        guard let d = columnDouble(index), d.isFinite else { return nil }
        return Float(d)
    }

    func columnData(_ index: Int32) -> Data? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL else { return nil }
        let byteCount = Int(sqlite3_column_bytes(stmt, index))
        guard byteCount > 0, let ptr = sqlite3_column_blob(stmt, index) else {
            return Data()
        }
        return Data(bytes: ptr, count: byteCount)
    }
}

/// Active SQLite connection passed to serialized blocks inside `SQLiteDatabase`.
nonisolated final class SQLiteConnection {
    private let db: OpaquePointer

    init(db: OpaquePointer) {
        self.db = db
    }

    func exec(_ sql: String) throws {
        var errMsg: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(db, sql, nil, nil, &errMsg)
        if rc != SQLITE_OK {
            let msg = errMsg.map { String(cString: $0) } ?? String(cString: sqlite3_errmsg(db))
            if let errMsg { sqlite3_free(errMsg) }
            throw SQLiteError.execFailed("\(msg) [SQL: \(sql)]")
        }
    }

    func prepare(_ sql: String) throws -> SQLiteStatement {
        try SQLiteStatement(db: db, sql: sql)
    }

    func inTransaction<T>(_ body: () throws -> T) throws -> T {
        try exec("BEGIN IMMEDIATE;")
        do {
            let result = try body()
            try exec("COMMIT;")
            return result
        } catch {
            try? exec("ROLLBACK;")
            throw error
        }
    }

    var userVersion: Int32 {
        get {
            guard let stmt = try? prepare("PRAGMA user_version;"),
                  (try? stmt.step()) == true,
                  let version = stmt.columnInt(0) else {
                return 0
            }
            return Int32(version)
        }
        set {
            try? exec("PRAGMA user_version = \(newValue);")
        }
    }

    func migrate(to targetVersion: Int32, migrations: [(Int32, (SQLiteConnection) throws -> Void)]) throws {
        let current = userVersion
        guard current < targetVersion else { return }
        for (version, step) in migrations.sorted(by: { $0.0 < $1.0 }) {
            guard version > current && version <= targetVersion else { continue }
            try inTransaction {
                try step(self)
                userVersion = version
            }
        }
    }

    func checkpoint() {
        _ = sqlite3_wal_checkpoint_v2(db, nil, SQLITE_CHECKPOINT_PASSIVE, nil, nil)
    }
}

/// Serialized WAL-mode SQLite database wrapper ensuring non-blocking off-main execution under Swift 6 concurrency.
nonisolated final class SQLiteDatabase: @unchecked Sendable {
    let url: URL
    private let queue: DispatchQueue
    private let schemaVersion: Int32
    private let migrations: [(Int32, (SQLiteConnection) throws -> Void)]
    private var db: OpaquePointer?

    init(
        url: URL,
        label: String,
        schemaVersion: Int32,
        migrations: [(Int32, (SQLiteConnection) throws -> Void)]
    ) {
        self.url = url
        self.queue = DispatchQueue(label: label, qos: .userInitiated)
        self.schemaVersion = schemaVersion
        self.migrations = migrations
        try? sync { _ in }
    }

    deinit {
        if let db {
            sqlite3_close_v2(db)
        }
    }

    private func ensureOpenOnQueue() throws -> SQLiteConnection {
        if let db {
            return SQLiteConnection(db: db)
        }

        let dir = url.deletingLastPathComponent()
        if !FileManager.default.fileExists(atPath: dir.path) {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            #if os(iOS)
            try? FileManager.default.setAttributes(
                [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                ofItemAtPath: dir.path
            )
            #endif
        }

        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        let rc = sqlite3_open_v2(url.path, &handle, flags, nil)
        guard rc == SQLITE_OK, let handle else {
            let msg = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "Unknown open error"
            if let handle { sqlite3_close_v2(handle) }
            throw SQLiteError.openFailed(msg)
        }

        self.db = handle

        #if os(iOS)
        try? FileManager.default.setAttributes(
            [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
            ofItemAtPath: url.path
        )
        #endif

        let conn = SQLiteConnection(db: handle)
        try conn.exec("""
            PRAGMA journal_mode = WAL;
            PRAGMA synchronous = NORMAL;
            PRAGMA busy_timeout = 5000;
            PRAGMA foreign_keys = ON;
            PRAGMA temp_store = MEMORY;
        """)
        try conn.migrate(to: schemaVersion, migrations: migrations)
        return conn
    }

    /// Synchronously runs `block` on the dedicated serial database queue.
    func sync<T>(_ block: (SQLiteConnection) throws -> T) throws -> T {
        try queue.sync {
            let conn = try ensureOpenOnQueue()
            return try block(conn)
        }
    }

    /// Asynchronously enqueues write/maintenance work onto the serial database queue.
    func asyncWrite(_ block: @escaping @Sendable (SQLiteConnection) -> Void) {
        queue.async { [weak self] in
            guard let self, let conn = try? self.ensureOpenOnQueue() else { return }
            block(conn)
        }
    }

    /// Closes the SQLite handle and deletes `.sqlite`, `-wal`, and `-shm` files (for factory resets).
    func closeAndRemoveFiles() {
        queue.sync {
            if let db {
                sqlite3_close_v2(db)
                self.db = nil
            }
            let fm = FileManager.default
            let paths = [
                url.path,
                url.path + "-wal",
                url.path + "-shm"
            ]
            for path in paths {
                if fm.fileExists(atPath: path) {
                    try? fm.removeItem(atPath: path)
                }
            }
        }
    }
}
#endif
