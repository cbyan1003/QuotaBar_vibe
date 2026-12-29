import XCTest
@testable import QuotaCore

/// Kept Antigravity accounts and switching between them. The sign-in is
/// shaped as Antigravity 2.34.0 wrote it to the keychain on 2026-11-28 (keys
/// only; every value here is made up).
final class AntigravityAccountsTests: XCTestCase {
    private var root: URL!
    private var gemini: URL { root.appendingPathComponent(".gemini") }
    private var appSupport: URL { root.appendingPathComponent("Antigravity") }
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUp() {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ag-accounts-\(UUID().uuidString)")
        for dir in [gemini.appendingPathComponent("antigravity/conversations"), appSupport] {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
    }

    final class FakeLive: AntigravityLiveSignIn, @unchecked Sendable {
        var secret: String?
        var writes = 0
        init(_ secret: String?) { self.secret = secret }
        func read() -> String? { secret }
        func write(_ secret: String) -> Bool {
            self.secret = secret
            writes += 1
            return true
        }
    }

    private func signIn(_ email: String, access: String = "ya29.a", refresh: String = "1//r", expiresIn: TimeInterval = 3600, unified: Bool = false) -> String {
        var json: [String: Any] = [
            "token": [
                "access_token": access,
                "token_type": "Bearer",
                "refresh_token": refresh,
                "expiry": AntigravitySignIn.expiryFormatter.string(from: now.addingTimeInterval(expiresIn)),
                "expires_in": 3599,
            ],
            "auth_method": "consumer",
            "id_token_email": email,
            "writer_id": "w",
        ]
        if unified { json["unified"] = true }
        let data = try! JSONSerialization.data(withJSONObject: json)
        return "go-keyring-base64:" + data.base64EncodedString()
    }

    private func vault(_ live: FakeLive, unified: FakeLive = FakeLive(nil), storage: MemoryCredentialStorage = MemoryCredentialStorage(),
                       refresher: @escaping @Sendable (String) async throws -> AntigravityTokenRefresh.Tokens = { _ in
                           XCTFail("no renewal expected"); return .init(accessToken: "", refreshToken: nil, expiresIn: 0)
                       }) -> AntigravityAccountVault {
        AntigravityAccountVault(live: live, unifiedLive: unified, storage: storage, geminiDirectory: gemini, appSupport: appSupport, refresher: refresher)
    }

    func testTheKeychainSecretSaysWhoItIs() throws {
        let parsed = try XCTUnwrap(AntigravitySignIn(keychainSecret: signIn("Me@Example.com")))
        XCTAssertEqual(parsed.email, "Me@Example.com")
        XCTAssertEqual(parsed.id, "me@example.com")
        XCTAssertEqual(parsed.refreshToken, "1//r")
        XCTAssertEqual(parsed.expiry?.timeIntervalSince1970 ?? 0, now.timeIntervalSince1970 + 3600, accuracy: 1)
        XCTAssertFalse(parsed.needsRefresh(now: now))
        XCTAssertTrue(parsed.needsRefresh(now: now.addingTimeInterval(3500)))
        XCTAssertEqual(AntigravitySignIn(keychainSecret: parsed.keychainSecret), parsed)
    }

    func testSwitchingKeepsTheAccountLeftAndRewritesTheSignIn() async throws {
        let live = FakeLive(signIn("a@example.com", access: "ya29.A"))
        let storage = MemoryCredentialStorage()
        let vault = vault(live, storage: storage)
        try await vault.saveCurrent(plan: "Pro", now: now)

        // Sign in to B in the app, keep it too.
        live.secret = signIn("b@example.com", access: "ya29.B")
        try await vault.saveCurrent(now: now)
        let ids = await vault.accounts().map(\.id)
        XCTAssertEqual(ids, ["a@example.com", "b@example.com"])

        // B renewed its token in the app since it was kept.
        live.secret = signIn("b@example.com", access: "ya29.B2")
        // Caches that pin the old user, and the file copy the app left.
        let scope = appSupport.appendingPathComponent("credential-user-scope")
        try "u1".write(to: scope, atomically: true, encoding: .utf8)
        let fileCopy = gemini.appendingPathComponent("jetski-standalone-oauth-token")
        try "{}".write(to: fileCopy, atomically: true, encoding: .utf8)
        let appStorage = appSupport.appendingPathComponent("app_storage.json")
        try #"{"agy.onboarding.lastLoginUsername":"b@example.com","sidebarWidth":300}"#.write(to: appStorage, atomically: true, encoding: .utf8)

        try await vault.switchTo("a@example.com", now: now)

        let signedIn = await vault.current()
        XCTAssertEqual(signedIn?.email, "a@example.com")
        XCTAssertEqual(signedIn?.accessToken, "ya29.A")
        let keptB = await vault.stored("b@example.com")
        XCTAssertEqual(keptB?.accessToken, "ya29.B2", "the account left is kept with its newest token")
        XCTAssertFalse(FileManager.default.fileExists(atPath: scope.path))
        XCTAssertEqual(AntigravitySignIn(json: try Data(contentsOf: fileCopy))?.email, "a@example.com")
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: fileCopy.path)[.posixPermissions] as? Int, 0o600)
        let stored = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: appStorage)) as? [String: Any])
        XCTAssertEqual(stored["agy.onboarding.lastLoginUsername"] as? String, "a@example.com")
        XCTAssertEqual(stored["sidebarWidth"] as? Int, 300, "other keys untouched")
        XCTAssertNil(stored["jetski.onboarding.lastLoginUsername"], "keys the app did not write are not added")
        let list = await vault.accounts()
        XCTAssertEqual(list.first?.plan, "Pro")

        // Already signed in: nothing written.
        let writes = live.writes
        try await vault.switchTo("a@example.com", now: now)
        XCTAssertEqual(live.writes, writes)
    }

    /// 2.43's unified sign-in: its own item and files, and the older ones
    /// left behind with whoever was signed in before.
    func testTheUnifiedSignInIsReadAndSwitchedInItsOwnPlace() async throws {
        FileManager.default.createFile(atPath: gemini.appendingPathComponent("antigravity-unified-session").path, contents: Data())
        let cli = gemini.appendingPathComponent("antigravity-cli")
        try FileManager.default.createDirectory(at: cli, withIntermediateDirectories: true)
        let oldCopy = cli.appendingPathComponent("antigravity-oauth-token")
        let newCopy = cli.appendingPathComponent("antigravity-oauth-token-unified")
        for url in [oldCopy, newCopy] { try "{}".write(to: url, atomically: true, encoding: .utf8) }

        let old = FakeLive(signIn("stale@example.com"))
        let unified = FakeLive(signIn("a@example.com", access: "ya29.A", unified: true))
        let vault = vault(old, unified: unified)
        let first = await vault.current()
        XCTAssertEqual(first?.email, "a@example.com", "not the one the older item still names")
        try await vault.saveCurrent(now: now)
        unified.secret = signIn("b@example.com", unified: true)

        try await vault.switchTo("a@example.com", now: now)

        let signedIn = await vault.current()
        XCTAssertEqual(signedIn?.email, "a@example.com")
        XCTAssertEqual(signedIn?.isUnified, true)
        XCTAssertEqual(old.writes, 0)
        XCTAssertEqual(try String(contentsOf: oldCopy, encoding: .utf8), "{}")
        XCTAssertEqual(AntigravitySignIn(json: try Data(contentsOf: newCopy))?.email, "a@example.com")
        let ids = await vault.accounts().map(\.id)
        XCTAssertEqual(ids, ["a@example.com", "b@example.com"], "the account left is kept")
    }

    func testAnAccountKeptFromTheOlderSignInIsRefusedNotWritten() async throws {
        let old = FakeLive(signIn("a@example.com"))
        let unified = FakeLive(signIn("b@example.com", unified: true))
        let vault = vault(old, unified: unified)
        try await vault.saveCurrent(now: now)
        FileManager.default.createFile(atPath: gemini.appendingPathComponent("antigravity-unified-session").path, contents: Data())
        do {
            try await vault.switchTo("a@example.com", now: now)
            XCTFail("expected a refusal")
        } catch {
            XCTAssertEqual(error as? AntigravityAccountError, .savedForOtherSignIn(email: "a@example.com"))
        }
        XCTAssertEqual(old.writes + unified.writes, 0)
    }

    func testNoFileCopyIsCreatedWhereTheAppLeftNone() async throws {
        let live = FakeLive(signIn("a@example.com"))
        let vault = vault(live)
        try await vault.saveCurrent(now: now)
        live.secret = signIn("b@example.com")
        try await vault.switchTo("a@example.com", now: now)
        XCTAssertFalse(FileManager.default.fileExists(atPath: gemini.appendingPathComponent("jetski-standalone-oauth-token").path))
    }

    func testAKeptAccountIsRenewedToBeReadAndTheSignedInOneNever() async throws {
        let live = FakeLive(signIn("a@example.com", access: "ya29.A", expiresIn: -60))
        let storage = MemoryCredentialStorage()
        let seed = vault(live, storage: storage)
        try await seed.saveCurrent(now: now)
        live.secret = signIn("b@example.com", access: "ya29.B")

        let renewed = vault(live, storage: storage) { refresh in
            XCTAssertEqual(refresh, "1//r")
            return .init(accessToken: "ya29.A2", refreshToken: nil, expiresIn: 3599)
        }
        let a = try await renewed.credentials(for: "a@example.com", now: now)
        XCTAssertEqual(a.accessToken, "ya29.A2")
        XCTAssertEqual(a.refreshToken, "1//r", "Google keeps the refresh token")
        let storedA = await renewed.stored("a@example.com")
        let keptA = try XCTUnwrap(storedA)
        XCTAssertEqual(keptA.accessToken, "ya29.A2")
        XCTAssertFalse(keptA.needsRefresh(now: now))

        // The signed-in account is the app's own, used as it is.
        let b = try await renewed.credentials(for: "b@example.com", now: now)
        XCTAssertEqual(b.accessToken, "ya29.B")
    }

    func testARevokedSignInSaysWhichAccount() async throws {
        let live = FakeLive(signIn("a@example.com", expiresIn: -60))
        let storage = MemoryCredentialStorage()
        try await vault(live, storage: storage).saveCurrent(now: now)
        live.secret = signIn("b@example.com")
        let revoked = vault(live, storage: storage) { _ in
            try AntigravityTokenRefresh.parse(status: 400, data: Data(#"{"error":"invalid_grant"}"#.utf8))
        }
        do {
            _ = try await revoked.credentials(for: "a@example.com", now: now)
            XCTFail("expected sign in again")
        } catch {
            XCTAssertEqual(error as? AntigravityAccountError, .signInAgain(email: "a@example.com"))
        }
    }

    func testTheClientIsFoundInTheLanguageServer() {
        // Go packs its strings with nothing between them. The made-up values
        // are put together here so no line reads as a real credential.
        let id = "1071006060591" + "-" + "abc123def456" + ".apps.googleusercontent.com"
        let secret = "GOCSPX" + "-" + String(repeating: "x", count: 28)
        var binary = Data(repeating: 0, count: 64)
        binary += Data((secret + "Grpc_Timeout:xyz").utf8)
        binary += Data(repeating: 1, count: 16)
        binary += Data((id + "https://other").utf8)
        let client = AntigravityTokenRefresh.client(inBinary: binary)
        XCTAssertEqual(client?.id, id)
        XCTAssertEqual(client?.secret, secret)
        XCTAssertNil(AntigravityTokenRefresh.client(inBinary: Data("nothing here".utf8)))
    }

    func testConversationsAreCountedNotMoved() async throws {
        let folder = gemini.appendingPathComponent("antigravity/conversations")
        for name in ["a.db", "b.db", "b.db-wal"] {
            FileManager.default.createFile(atPath: folder.appendingPathComponent(name).path, contents: Data())
        }
        let count = await vault(FakeLive(nil)).conversationCount()
        XCTAssertEqual(count, 2)
    }
}
