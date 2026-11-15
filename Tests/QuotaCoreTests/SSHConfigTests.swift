import XCTest
@testable import QuotaCore

final class SSHConfigTests: XCTestCase {
    private var root: URL!

    override func setUp() {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ssh-config-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
    }

    /// Concrete Host aliases, in file order; wildcards and comments drop out.
    func testReadsConcreteHostsAndSkipsWildcards() throws {
        try write(
            """
            Host alpha beta
                HostName 10.0.0.1
            Host *
                Compression yes
            Host gamma
                HostName gpu.example.invalid
            # Host ignored
            Host *.star
                User nobody
            Host !skip
            """,
            as: "config")

        let hosts = SSHConfig.hosts(config: root.appendingPathComponent("config"))
        XCTAssertEqual(hosts.map(\.alias), ["alpha", "beta", "gamma"])
        XCTAssertEqual(hosts[0].hostName, "10.0.0.1")
        XCTAssertEqual(hosts[1].hostName, "10.0.0.1")
        XCTAssertEqual(hosts[2].hostName, "gpu.example.invalid")
    }

    func testFollowsIncludeAndGlob() throws {
        let extras = root.appendingPathComponent("extras", isDirectory: true)
        try FileManager.default.createDirectory(at: extras, withIntermediateDirectories: true)
        try write("Host delta\n", as: "extras/more")
        try write(
            """
            Host alpha
            Include extras/*
            """,
            as: "config")

        XCTAssertEqual(
            SSHConfig.hosts(config: root.appendingPathComponent("config")).map(\.alias),
            ["alpha", "delta"])
    }

    func testFirstAliasWinsWhenRepeated() throws {
        try write(
            """
            Host alpha
                HostName first.example.invalid
            Host alpha
                HostName second.example.invalid
            """,
            as: "config")

        let hosts = SSHConfig.hosts(config: root.appendingPathComponent("config"))
        XCTAssertEqual(hosts, [SSHConfig.Host(alias: "alpha", hostName: "first.example.invalid")])
    }

    func testKeywordEqualsValueAndQuotes() throws {
        try write(
            """
            Host "lab box"
            HostName = box.example.invalid
            """,
            as: "config")

        let hosts = SSHConfig.hosts(config: root.appendingPathComponent("config"))
        XCTAssertEqual(hosts.map(\.alias), ["lab box"])
        XCTAssertEqual(hosts.first?.hostName, "box.example.invalid")
    }

    func testMissingFileIsEmpty() {
        XCTAssertEqual(SSHConfig.hosts(config: root.appendingPathComponent("no-such")), [])
    }

    func testNamesMatchingCoverAliasAndHostName() {
        let hosts = [
            SSHConfig.Host(alias: "alpha", hostName: "10.0.0.1"),
            SSHConfig.Host(alias: "beta", hostName: "10.0.0.1"),
        ]
        XCTAssertEqual(SSHConfig.names(matching: "alpha", in: hosts), ["alpha", "10.0.0.1"])
        XCTAssertEqual(SSHConfig.names(matching: "10.0.0.1", in: hosts), ["10.0.0.1", "alpha", "beta"])
    }

    private func write(_ text: String, as name: String) throws {
        let url = root.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }
}
