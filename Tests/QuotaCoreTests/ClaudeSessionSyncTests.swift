import XCTest
@testable import QuotaCore

final class ClaudeSessionSyncTests: XCTestCase {
    private var root: URL!

    override func setUp() {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("claude-sync-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
    }

    func testCopiesOnlyTheChosenServer() throws {
        let a = root.appendingPathComponent("a")
        let b = root.appendingPathComponent("b")
        let state = root.appendingPathComponent("state.json")
        try write("local_a", host: "host-a", cli: "cli-a", transcript: "/remote/a.jsonl", to: a)
        try write("local_b", host: "other", cli: "cli-b", transcript: "/remote/b.jsonl", to: a)
        try FileManager.default.createDirectory(at: b, withIntermediateDirectories: true)

        let preview = try ClaudeSessionSync.preview(host: "host-a", first: a, second: b, state: state)
        XCTAssertEqual(preview.created, 1)
        XCTAssertEqual(preview.conflicts, 0)

        let applied = try ClaudeSessionSync.apply(host: "host-a", first: a, second: b, state: state, requireQuit: false)
        XCTAssertEqual(applied.created, 1)
        XCTAssertTrue(exists("local_a", in: b))
        XCTAssertFalse(exists("local_b", in: b))

        let again = try ClaudeSessionSync.preview(host: "host-a", first: a, second: b, state: state)
        XCTAssertEqual(again.created, 0)
    }

    func testAllServersCopiesEverySSHEntry() throws {
        let a = root.appendingPathComponent("a")
        let b = root.appendingPathComponent("b")
        let state = root.appendingPathComponent("state.json")
        try write("local_a", host: "host-a", cli: "cli-a", transcript: "/remote/a.jsonl", to: a)
        try write("local_b", host: "other", cli: "cli-b", transcript: "/remote/b.jsonl", to: a)
        try FileManager.default.createDirectory(at: b, withIntermediateDirectories: true)

        let applied = try ClaudeSessionSync.apply(
            host: ClaudeSessionSync.allHosts, first: a, second: b, state: state, requireQuit: false)
        XCTAssertEqual(applied.created, 2)
        XCTAssertTrue(exists("local_a", in: b))
        XCTAssertTrue(exists("local_b", in: b))
    }

    /// Account A runs out, B continues the session, then A comes back: B's newer
    /// pointer goes back to A, and both lists end up with every session.
    func testTwoAccountsTakeTurns() throws {
        let a = root.appendingPathComponent("account-a")
        let b = root.appendingPathComponent("account-b")
        let state = root.appendingPathComponent("state.json")
        try write("local_task", host: "host-a", cli: "cli-1", transcript: "/remote/1.jsonl", to: a)
        try FileManager.default.createDirectory(at: b, withIntermediateDirectories: true)

        _ = try ClaudeSessionSync.apply(host: "host-a", first: a, second: b, state: state, requireQuit: false)
        XCTAssertTrue(exists("local_task", in: b))

        // Under B the session resumes into a new transcript, and B starts another one.
        try write("local_task", host: "host-a", cli: "cli-2", transcript: "/remote/2.jsonl", to: b)
        try write("local_new", host: "host-a", cli: "cli-3", transcript: "/remote/3.jsonl", to: b)

        // The pickers may come back in the other order; the baseline is the same.
        let back = try ClaudeSessionSync.apply(host: "host-a", first: b, second: a, state: state, requireQuit: false)
        XCTAssertEqual(back.created, 1)
        XCTAssertEqual(back.updated, 1)
        XCTAssertEqual(back.conflicts, 0)
        XCTAssertEqual(try field("cliSessionId", of: "local_task", in: a), "cli-2")
        XCTAssertTrue(exists("local_new", in: a))
    }

    func testLeavesAForkAlone() throws {
        let a = root.appendingPathComponent("a")
        let b = root.appendingPathComponent("b")
        let state = root.appendingPathComponent("state.json")
        try write("local_a", host: "host-a", cli: "cli-a", transcript: "/remote/one.jsonl", to: a)
        try write("local_a", host: "host-a", cli: "cli-a", transcript: "/remote/two.jsonl", to: b)

        let preview = try ClaudeSessionSync.preview(host: "host-a", first: a, second: b, state: state)
        XCTAssertEqual(preview.created, 0)
        XCTAssertEqual(preview.updated, 0)
        XCTAssertEqual(preview.conflicts, 1)
        let kept = try Data(contentsOf: b.appendingPathComponent("local_a.json"))
        _ = try ClaudeSessionSync.apply(host: "host-a", first: a, second: b, state: state, requireQuit: false)
        let after = try Data(contentsOf: b.appendingPathComponent("local_a.json"))
        XCTAssertEqual(kept, after)
    }

    /// Two entries that already agree still get a baseline, so a later change
    /// on one side is an update, not a conflict for ever.
    func testAnAgreedEntryCanLaterBeUpdated() throws {
        let a = root.appendingPathComponent("a")
        let b = root.appendingPathComponent("b")
        let state = root.appendingPathComponent("state.json")
        try write("local_a", host: "host-a", cli: "cli-a", transcript: "/remote/one.jsonl", to: a)
        try write("local_a", host: "host-a", cli: "cli-a", transcript: "/remote/one.jsonl", to: b)
        _ = try ClaudeSessionSync.apply(host: "host-a", first: a, second: b, state: state, requireQuit: false)

        try write("local_a", host: "host-a", cli: "cli-a", transcript: "/remote/two.jsonl", to: a)
        let preview = try ClaudeSessionSync.preview(host: "host-a", first: a, second: b, state: state)
        XCTAssertEqual(preview.updated, 1)
        XCTAssertEqual(preview.conflicts, 0)

        _ = try ClaudeSessionSync.apply(host: "host-a", first: a, second: b, state: state, requireQuit: false)
        XCTAssertEqual(try field("sshRemoteTranscriptPath", of: "local_a", in: b), "/remote/two.jsonl")
        XCTAssertEqual(try field("title", of: "local_a", in: b), "kept")
    }

    func testStaleErrorStateIsNotCopied() throws {
        let a = root.appendingPathComponent("a")
        let b = root.appendingPathComponent("b")
        let state = root.appendingPathComponent("state.json")
        try write(
            "local_a", host: "host-a", cli: "cli-a", transcript: "/remote/a.jsonl", to: a,
            extra: ["error": "boom", "errorRows": [1], "priorErrorMark": "x"])
        try FileManager.default.createDirectory(at: b, withIntermediateDirectories: true)
        _ = try ClaudeSessionSync.apply(host: "host-a", first: a, second: b, state: state, requireQuit: false)
        let copied = try JSONSerialization.jsonObject(
            with: Data(contentsOf: b.appendingPathComponent("local_a.json"))) as? [String: Any]
        XCTAssertNotNil(copied)
        XCTAssertNil(copied?["error"])
        XCTAssertNil(copied?["errorRows"])
        XCTAssertNil(copied?["priorErrorMark"])
    }

    func testRefusesTheSameListTwice() throws {
        let a = root.appendingPathComponent("a")
        try write("local_a", host: "host-a", cli: "cli-a", transcript: "/remote/a.jsonl", to: a)
        XCTAssertThrowsError(try ClaudeSessionSync.preview(host: "host-a", first: a, second: a)) { error in
            XCTAssertEqual(error as? ClaudeSessionSync.Failure, .sameFolder)
        }
    }

    /// After signing out of one account and into another, the new account's
    /// empty list is where sessions go; the old account's empty folder under
    /// the new organization is a leftover.
    func testMarksTheSignedInAccountAndLeftovers() throws {
        let sessions = root.appendingPathComponent("Claude/claude-code-sessions")
        let old = sessions.appendingPathComponent("old-account")
        try write("local_a", host: "host-a", cli: "cli-a", transcript: "/remote/a.jsonl",
                  to: old.appendingPathComponent("old-org"))
        try FileManager.default.createDirectory(
            at: old.appendingPathComponent("new-org"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: sessions.appendingPathComponent("new-account/new-org"), withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: ["lastKnownAccountUuid": "new-account"])
            .write(to: root.appendingPathComponent("Claude/config.json"))

        let lists = ClaudeSessionSync.sessionLists(support: root)
        func list(_ account: String, _ organization: String) -> ClaudeSessionSync.SessionList? {
            lists.first { $0.account == account && $0.organization == organization }
        }
        XCTAssertEqual(lists.count, 3)
        XCTAssertEqual(list("old-account", "old-org")?.isLeftover, false)
        XCTAssertEqual(list("old-account", "new-org")?.isLeftover, true)
        XCTAssertEqual(list("new-account", "new-org")?.signedIn, true)
        XCTAssertEqual(list("new-account", "new-org")?.isLeftover, false)
    }

    /// A session on this Mac has no SSH host: it syncs on its own as
    /// `localHost`, with every server under `allHosts`, and never with one server.
    func testSessionsOnThisMacSyncAlone() throws {
        let a = root.appendingPathComponent("a")
        let b = root.appendingPathComponent("b")
        let state = root.appendingPathComponent("state.json")
        try write("local_ssh", host: "host-a", cli: "cli-s", transcript: "/remote/s.jsonl", to: a)
        try writeLocal("local_mac", cli: "cli-m", cwd: "/Users/me/project", to: a)
        try FileManager.default.createDirectory(at: b, withIntermediateDirectories: true)

        XCTAssertEqual(ClaudeSessionSync.hosts(first: a, second: b), ["host-a", ClaudeSessionSync.localHost])
        XCTAssertEqual(try ClaudeSessionSync.preview(host: "host-a", first: a, second: b, state: state).created, 1)
        XCTAssertEqual(try ClaudeSessionSync.preview(
            host: ClaudeSessionSync.allHosts, first: a, second: b, state: state).created, 2)

        let applied = try ClaudeSessionSync.apply(
            host: ClaudeSessionSync.localHost, first: a, second: b, state: state, requireQuit: false)
        XCTAssertEqual(applied.created, 1)
        XCTAssertTrue(exists("local_mac", in: b))
        XCTAssertFalse(exists("local_ssh", in: b))
        XCTAssertEqual(try field("cwd", of: "local_mac", in: b), "/Users/me/project")
    }

    func testPickerHostsComeFromSSHConfigThenThisMac() throws {
        let config = root.appendingPathComponent("ssh-config")
        try """
            Host alpha
            Host *
            Host beta
            """.write(to: config, atomically: true, encoding: .utf8)
        XCTAssertEqual(
            ClaudeSessionSync.pickerHosts(config: config),
            ["alpha", "beta", ClaudeSessionSync.localHost])
        XCTAssertEqual(
            ClaudeSessionSync.pickerHosts(config: root.appendingPathComponent("missing")),
            [ClaudeSessionSync.localHost])
    }

    /// Claude Desktop may record HostName instead of the SSH alias; picking
    /// the alias still finds that session.
    func testPickingAnAliasAlsoMatchesHostName() throws {
        let a = root.appendingPathComponent("a")
        let b = root.appendingPathComponent("b")
        let state = root.appendingPathComponent("state.json")
        let config = root.appendingPathComponent("ssh-config")
        try """
            Host alpha
                HostName 10.0.0.1
            """.write(to: config, atomically: true, encoding: .utf8)
        try write("local_a", host: "10.0.0.1", cli: "cli-a", transcript: "/remote/a.jsonl", to: a)
        try write("local_b", host: "other", cli: "cli-b", transcript: "/remote/b.jsonl", to: a)
        try FileManager.default.createDirectory(at: b, withIntermediateDirectories: true)

        let applied = try ClaudeSessionSync.apply(
            host: "alpha", first: a, second: b, state: state, sshConfig: config, requireQuit: false)
        XCTAssertEqual(applied.created, 1)
        XCTAssertTrue(exists("local_a", in: b))
        XCTAssertFalse(exists("local_b", in: b))
    }

    private func writeLocal(_ sid: String, cli: String, cwd: String, to folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let object: [String: Any] = ["sessionId": sid, "cliSessionId": cli, "cwd": cwd, "title": "kept"]
        try JSONSerialization.data(withJSONObject: object).write(to: folder.appendingPathComponent(sid + ".json"))
    }

    private func write(
        _ sid: String, host: String, cli: String, transcript: String, to folder: URL,
        extra: [String: Any] = [:]) throws
    {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var object: [String: Any] = [
            "sessionId": sid,
            "cliSessionId": cli,
            "sshRemoteTranscriptPath": transcript,
            "sshConfig": ["sshHost": host],
            "title": "kept",
        ]
        for (key, value) in extra { object[key] = value }
        let data = try JSONSerialization.data(withJSONObject: object)
        try data.write(to: folder.appendingPathComponent(sid + ".json"))
    }

    private func exists(_ sid: String, in folder: URL) -> Bool {
        FileManager.default.fileExists(atPath: folder.appendingPathComponent(sid + ".json").path)
    }

    private func field(_ key: String, of sid: String, in folder: URL) throws -> String? {
        let data = try Data(contentsOf: folder.appendingPathComponent(sid + ".json"))
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        return object?[key] as? String
    }
}
