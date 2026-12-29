import Foundation
import SQLite3

/// Minimal read-only SQLite access over the system `libsqlite3`.
///
/// Several desktop apps (Cursor, VS Code forks) keep their signed-in session
/// in a `state.vscdb`, which is an ordinary SQLite file. Reading it needs no
/// keychain prompt and no third-party dependency — just a single-column
/// lookup, which is all this wraps.
enum SQLiteRead {
    /// SQLite wants this sentinel to mark a transient string it must copy.
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    /// Runs a query and returns every row as an array of column strings.
    /// Numeric columns come back as their text form; callers parse.
    static func rows(inFile path: String, query: String, immutable: Bool = true) -> [[String?]] {
        guard FileManager.default.fileExists(atPath: path) else { return [] }
        var db: OpaquePointer?
        let uri = immutable ? "file:\(path)?immutable=1" : "file:\(path)"
        let flags = immutable ? SQLITE_OPEN_READONLY | SQLITE_OPEN_URI : SQLITE_OPEN_READWRITE | SQLITE_OPEN_URI
        guard sqlite3_open_v2(uri, &db, flags, nil) == SQLITE_OK
        else {
            sqlite3_close(db)
            return []
        }
        defer { sqlite3_close(db) }

        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(statement) }

        var out: [[String?]] = []
        let columns = Int(sqlite3_column_count(statement))
        while sqlite3_step(statement) == SQLITE_ROW {
            var row: [String?] = []
            for index in 0..<columns {
                if let raw = sqlite3_column_text(statement, Int32(index)) {
                    row.append(String(cString: raw))
                } else {
                    row.append(nil)
                }
            }
            out.append(row)
        }
        return out
    }

    /// Rows of an integer column and a blob column, in that order. Empty on
    /// any failure, like `rows`. For tables whose payload is binary, which
    /// `rows` would cut short at the first zero byte.
    ///
    /// `immutable: false` is only for a private copy: SQLite then reads the
    /// copy's `-wal` file too, which it may need to open for writing.
    static func blobs(inFile path: String, query: String, immutable: Bool = true) -> [(int: Int?, blob: Data?)] {
        guard FileManager.default.fileExists(atPath: path) else { return [] }
        var db: OpaquePointer?
        let uri = immutable ? "file:\(path)?immutable=1" : "file:\(path)"
        let flags = immutable ? SQLITE_OPEN_READONLY | SQLITE_OPEN_URI : SQLITE_OPEN_READWRITE | SQLITE_OPEN_URI
        guard sqlite3_open_v2(uri, &db, flags, nil) == SQLITE_OK
        else {
            sqlite3_close(db)
            return []
        }
        defer { sqlite3_close(db) }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK,
              sqlite3_column_count(statement) >= 2
        else { return [] }
        defer { sqlite3_finalize(statement) }
        var out: [(int: Int?, blob: Data?)] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            let number = sqlite3_column_type(statement, 0) == SQLITE_NULL ? nil : Int(sqlite3_column_int64(statement, 0))
            var blob: Data?
            let length = Int(sqlite3_column_bytes(statement, 1))
            if length > 0, let bytes = sqlite3_column_blob(statement, 1) {
                blob = Data(bytes: bytes, count: length)
            }
            out.append((number, blob))
        }
        return out
    }

    /// Opens `path` read-only and returns the first column of the first row,
    /// for a query bound with a single text parameter. nil on any failure —
    /// a locked or absent database must degrade, never throw.
    static func firstString(inFile path: String, query: String, bind: String) -> String? {
        guard FileManager.default.fileExists(atPath: path) else { return nil }

        var db: OpaquePointer?
        // A live app holds a write lock; open read-only and over the immutable
        // URI so a WAL-mode file opens without needing its sidecar files.
        let uri = "file:\(path)?immutable=1"
        guard sqlite3_open_v2(uri, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK else {
            sqlite3_close(db)
            return nil
        }
        defer { sqlite3_close(db) }

        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(statement) }

        sqlite3_bind_text(statement, 1, bind, -1, transient)
        guard sqlite3_step(statement) == SQLITE_ROW,
              let raw = sqlite3_column_text(statement, 0)
        else { return nil }
        return String(cString: raw)
    }
}
