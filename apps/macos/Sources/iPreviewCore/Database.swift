import Foundation
import SQLite3

private let copySQLiteText = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

struct SQLiteError: LocalizedError {
    let message: String
    let code: Int32?

    init(message: String, code: Int32? = nil) {
        self.message = message
        self.code = code
    }

    var isIncompatible: Bool {
        guard let code else { return false }
        return [SQLITE_ERROR, SQLITE_CORRUPT, SQLITE_SCHEMA, SQLITE_CONSTRAINT, SQLITE_NOTADB].contains(code & 0xff)
    }

    var errorDescription: String? { "媒体库数据库错误：\(message)" }
}

enum SQLiteValue {
    case integer(Int64)
    case text(String)
    case blob(Data)
    case null
}

final class Database {
    private let connection: OpaquePointer
    private let workspaceLock: WorkspaceLock?

    init(url: URL, readOnly: Bool = false, workspaceLock: WorkspaceLock? = nil) throws {
        var connection: OpaquePointer?
        let access = readOnly ? SQLITE_OPEN_READONLY : SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE
        let result = sqlite3_open_v2(url.path, &connection, access | SQLITE_OPEN_FULLMUTEX, nil)
        guard let connection else {
            throw SQLiteError(message: "无法打开数据库（\(result)）", code: result)
        }
        guard result == SQLITE_OK else {
            let message = String(cString: sqlite3_errmsg(connection))
            sqlite3_close(connection)
            throw SQLiteError(message: message, code: result)
        }
        self.connection = connection
        self.workspaceLock = workspaceLock
        sqlite3_busy_timeout(connection, 5_000)
    }

    deinit { sqlite3_close(connection) }

    func script(_ sql: String) throws {
        try check(sqlite3_exec(connection, sql, nil, nil, nil))
    }

    func execute(_ sql: String, _ values: [SQLiteValue] = []) throws {
        try statement(sql, values) { statement in
            try check(sqlite3_step(statement), expected: SQLITE_DONE)
        }
    }

    func select<Row>(_ sql: String, _ values: [SQLiteValue] = [], row: (OpaquePointer) -> Row) throws -> [Row] {
        try statement(sql, values) { statement in
            var rows: [Row] = []
            var result = sqlite3_step(statement)
            while result == SQLITE_ROW {
                rows.append(row(statement))
                result = sqlite3_step(statement)
            }
            try check(result, expected: SQLITE_DONE)
            return rows
        }
    }

    func repeated(_ sql: String, bindings: [[SQLiteValue]]) throws {
        try statement(sql, []) { statement in
            for values in bindings {
                try bind(values, to: statement)
                try check(sqlite3_step(statement), expected: SQLITE_DONE)
                try check(sqlite3_reset(statement))
            }
        }
    }

    func transaction<T>(write: Bool = true, _ operation: () throws -> T) throws -> T {
        try script(write ? "BEGIN IMMEDIATE" : "BEGIN")
        do {
            let value = try operation()
            try script("COMMIT")
            return value
        } catch {
            let operationError = error
            do {
                try script("ROLLBACK")
            } catch {
                throw SQLiteError(message: "\(operationError.localizedDescription)；回滚失败：\(error.localizedDescription)")
            }
            throw operationError
        }
    }

    func checkpointWAL() throws {
        try check(sqlite3_wal_checkpoint_v2(connection, "main", SQLITE_CHECKPOINT_TRUNCATE, nil, nil))
    }

    func backup(to destination: Database) throws {
        guard let backup = sqlite3_backup_init(destination.connection, "main", connection, "main") else {
            try destination.check(sqlite3_errcode(destination.connection))
            preconditionFailure("SQLite backup initialization failed without an error")
        }
        let copied = sqlite3_backup_step(backup, -1)
        let finished = sqlite3_backup_finish(backup)
        try destination.check(copied, expected: SQLITE_DONE)
        try destination.check(finished)
    }

    var insertedID: Int64 { sqlite3_last_insert_rowid(connection) }

    private func statement<T>(_ sql: String, _ values: [SQLiteValue], operation: (OpaquePointer) throws -> T) throws -> T {
        var statement: OpaquePointer?
        try check(sqlite3_prepare_v2(connection, sql, -1, &statement, nil))
        let prepared = statement!
        defer { sqlite3_finalize(prepared) }

        try bind(values, to: prepared)
        return try operation(prepared)
    }

    private func bind(_ values: [SQLiteValue], to statement: OpaquePointer) throws {
        for (index, value) in values.enumerated() {
            let position = Int32(index + 1)
            switch value {
            case .integer(let integer):
                try check(sqlite3_bind_int64(statement, position, integer))
            case .text(let text):
                try check(sqlite3_bind_text(statement, position, text, -1, copySQLiteText))
            case .blob(let data):
                try data.withUnsafeBytes {
                    try check(sqlite3_bind_blob(statement, position, $0.baseAddress, Int32($0.count), copySQLiteText))
                }
            case .null:
                try check(sqlite3_bind_null(statement, position))
            }
        }
    }

    private func check(_ result: Int32, expected: Int32 = SQLITE_OK) throws {
        guard result == expected else {
            throw SQLiteError(message: String(cString: sqlite3_errmsg(connection)), code: result)
        }
    }
}

func textColumn(_ row: OpaquePointer, _ index: Int32) -> String {
    let length = Int(sqlite3_column_bytes(row, index))
    let bytes = UnsafeBufferPointer(start: sqlite3_column_text(row, index), count: length)
    return String(decoding: bytes, as: UTF8.self)
}
