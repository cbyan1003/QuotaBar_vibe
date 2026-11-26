import SQLite3
import XCTest
@testable import QuotaCore

/// Antigravity's conversation files, rebuilt in the shape 2.34.0 wrote them
/// on 2026-11-22: protobuf rows in `steps` and `gen_metadata`. Field numbers
/// and values follow a real call; no message text.
final class AntigravityUsageTests: XCTestCase {
    private var root: URL!

    override func setUp() {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("antigravity-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
    }

    func testACallIsCountedOnItsLastStepsTime() throws {
        let db = root.appendingPathComponent("conv-1.db")
        try makeDatabase(at: db, steps: [2: 1_795_500_000, 3: 1_795_500_600], calls: [
            call(id: "gemini-4-neon", name: "Gemini 4 Neon (High)", fresh: 2194, output: 185, cached: 14583, lastStep: "2"),
            call(id: "claude-opus-5-5-medium", name: "Claude Opus 5.5 (Medium)", fresh: 632, output: 187, cached: 0, lastStep: "3"),
            // No step with a time: no day to put it on.
            call(id: "gemini-4-neon", name: "Gemini 4 Neon (High)", fresh: 10, output: 10, cached: 0, lastStep: "9"),
        ], workspace: "file:///Users/me/project")

        let calls = AntigravityUsage.calls(inDatabase: db)
        XCTAssertEqual(calls.count, 2)
        XCTAssertEqual(calls[0].timestamp, Date(timeIntervalSince1970: 1_795_500_000))
        XCTAssertEqual(calls[0].model, "antigravity/gemini-4-neon")
        XCTAssertEqual(calls[0].input, 2194)
        XCTAssertEqual(calls[0].output, 185)
        XCTAssertEqual(calls[0].cacheRead, 14583)
        XCTAssertEqual(calls[0].workspace, "/Users/me/project")
        XCTAssertEqual(calls[0].conversation, "conv-1")
        XCTAssertEqual(calls[1].model, "antigravity/claude-opus-5-5", "the effort level is not part of the model")
        XCTAssertEqual(calls[1].timestamp, Date(timeIntervalSince1970: 1_795_500_600))
    }

    func testModelKeysAndPricing() {
        XCTAssertEqual(AntigravityUsage.modelID(id: "gemini-4-neon", name: "Gemini 4 Neon (XHigh)"), "antigravity/gemini-4-neon")
        XCTAssertEqual(AntigravityUsage.modelID(id: nil, name: "Claude Opus 5.5 (Medium)"), "antigravity/claude-opus-5-5")
        XCTAssertEqual(AntigravityUsage.modelID(id: nil, name: nil), "antigravity/unknown")
        XCTAssertEqual(AntigravityUsage.priced("antigravity/claude-opus-5-5"), "claude-opus-5-5")
        XCTAssertEqual(AntigravityUsage.priced("claude-opus-5-5"), "claude-opus-5-5", "Claude Code's own ids pass through")
    }

    func testTheEstimatorCountsAntigravityAsItsOwnSource() throws {
        let conversations = root.appendingPathComponent("conversations")
        try FileManager.default.createDirectory(at: conversations, withIntermediateDirectories: true)
        let now = Date()
        try makeDatabase(at: conversations.appendingPathComponent("conv.db"),
                         steps: [1: Int(now.timeIntervalSince1970) - 60],
                         calls: [call(id: "gemini-4-neon", name: "Gemini 4 Neon (High)", fresh: 1000, output: 200, cached: 5000, lastStep: "1")],
                         workspace: nil)
        let paths = CostPaths(
            claudeProjects: root.appendingPathComponent("none-claude"),
            codexSessions: root.appendingPathComponent("none-codex"),
            antigravityConversations: conversations)
        let summary = CostEstimator.summary(paths: paths, now: now)
        XCTAssertEqual(summary.todayTokens, 6200)
        XCTAssertEqual(summary.spend(.today).tokens(from: .antigravity, .all), 6200)
    }

    // MARK: Building a conversation file

    private func call(id: String?, name: String, fresh: Int, output: Int, cached: Int, lastStep: String) -> Data {
        var usage = Data()
        usage += field(1, varint: 1532)
        usage += field(2, varint: fresh)
        usage += field(3, varint: output)
        if cached > 0 { usage += field(5, varint: cached) }
        usage += field(6, varint: 24)
        usage += field(10, varint: output)
        var body = Data()
        body += field(3, varint: 1532)
        body += field(4, bytes: usage)
        if let id { body += field(19, string: id) }
        body += field(20, bytes: field(1, string: "last_step_index") + field(2, string: lastStep))
        body += field(20, bytes: field(1, string: "model_enum") + field(2, string: "MODEL_PLACEHOLDER_M532"))
        body += field(21, string: name)
        return field(1, bytes: body)
    }

    private func makeDatabase(at url: URL, steps: [Int: Int], calls: [Data], workspace: String?) throws {
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        for sql in [
            "CREATE TABLE steps (idx integer PRIMARY KEY, metadata blob)",
            "CREATE TABLE gen_metadata (idx integer PRIMARY KEY, data blob, size integer NOT NULL DEFAULT 0)",
            "CREATE TABLE trajectory_metadata_blob (id text PRIMARY KEY, data blob)",
        ] {
            XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK)
        }
        for (idx, seconds) in steps {
            insert(db, "INSERT INTO steps (idx, metadata) VALUES (?, ?)", idx, field(1, bytes: field(1, varint: seconds)))
        }
        for (idx, blob) in calls.enumerated() {
            insert(db, "INSERT INTO gen_metadata (idx, data) VALUES (?, ?)", idx, blob)
        }
        if let workspace {
            insert(db, "INSERT INTO trajectory_metadata_blob (id, data) VALUES ('main', ?)", nil, field(1, bytes: field(1, string: workspace)))
        }
    }

    private func insert(_ db: OpaquePointer?, _ sql: String, _ idx: Int?, _ blob: Data) {
        var statement: OpaquePointer?
        XCTAssertEqual(sqlite3_prepare_v2(db, sql, -1, &statement, nil), SQLITE_OK)
        defer { sqlite3_finalize(statement) }
        var column: Int32 = 1
        if let idx {
            sqlite3_bind_int64(statement, column, Int64(idx))
            column += 1
        }
        _ = blob.withUnsafeBytes { bytes in
            sqlite3_bind_blob(statement, column, bytes.baseAddress, Int32(blob.count), unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        }
        XCTAssertEqual(sqlite3_step(statement), SQLITE_DONE)
    }

    private func varint(_ value: Int) -> Data {
        var value = UInt64(value)
        var out = Data()
        while value >= 0x80 {
            out.append(UInt8(value & 0x7F) | 0x80)
            value >>= 7
        }
        out.append(UInt8(value))
        return out
    }

    private func field(_ number: Int, varint value: Int) -> Data {
        varint(number << 3) + varint(value)
    }

    private func field(_ number: Int, bytes: Data) -> Data {
        varint(number << 3 | 2) + varint(bytes.count) + bytes
    }

    private func field(_ number: Int, string: String) -> Data {
        field(number, bytes: Data(string.utf8))
    }
}
