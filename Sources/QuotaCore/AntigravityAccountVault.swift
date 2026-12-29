import Foundation

// MARK: - Where the signed-in account lives

/// The one sign-in Antigravity, its language server and the `agy` CLI all
/// read, behind a protocol so tests never touch the login keychain.
public protocol AntigravityLiveSignIn: Sendable {
    func read() -> String?
    /// Replaces the item's secret, keeping the item and who may read it.
    func write(_ secret: String) -> Bool
}

/// The login keychain's `gemini` / `antigravity` item (or, for the unified
/// sign-in, `antigravity-unified`), through
/// `/usr/bin/security` as go-keyring does: the item trusts that tool, so it
/// is read and updated without a prompt. The secret goes in on stdin
/// (`security -i`), never in arguments `ps` would show.
public struct KeychainLiveSignIn: AntigravityLiveSignIn {
    static let unifiedAccount = "antigravity-unified"

    let account: String

    public init(unified: Bool = false) { account = unified ? Self.unifiedAccount : "antigravity" }

    public func read() -> String? { LocalCredentials.antigravityKeychainSecret(account: account) }

    public func write(_ secret: String) -> Bool {
        // One command per line; base64 has no quote, backslash or newline.
        guard !secret.isEmpty, secret.allSatisfy({ $0 != "\"" && $0 != "\\" && !$0.isNewline }) else { return false }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        process.arguments = ["-i"]
        let input = Pipe()
        process.standardInput = input
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return false }
        let line = "add-generic-password -U -s \"gemini\" -a \"\(account)\" -w \"\(secret)\"\n"
        input.fileHandleForWriting.write(Data(line.utf8))
        try? input.fileHandleForWriting.close()
        process.waitUntilExit()
        return process.terminationStatus == 0 && read() == secret
    }
}

// MARK: - The vault

/// The kept accounts and the sign-in Antigravity reads. An actor so a
/// renewal and a switch of one account never overlap.
public actor AntigravityAccountVault {
    public static let shared = AntigravityAccountVault()

    let live: AntigravityLiveSignIn
    let unifiedLive: AntigravityLiveSignIn
    let storage: CredentialStorage
    /// `~/.gemini`, where the app may also leave a copy of the sign-in.
    let geminiDirectory: URL
    /// `~/Library/Application Support/Antigravity`.
    let appSupport: URL
    private let refresher: @Sendable (String) async throws -> AntigravityTokenRefresh.Tokens

    static let indexKey = "antigravity-accounts"
    static func blobKey(_ id: String) -> String { "antigravity-account.\(id)" }

    private var refreshing: [String: Task<AntigravitySignIn, Error>] = [:]

    public init(
        live: AntigravityLiveSignIn = KeychainLiveSignIn(),
        unifiedLive: AntigravityLiveSignIn = KeychainLiveSignIn(unified: true),
        storage: CredentialStorage = KeychainStorage(),
        geminiDirectory: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".gemini"),
        appSupport: URL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Antigravity"),
        refresher: @escaping @Sendable (String) async throws -> AntigravityTokenRefresh.Tokens = AntigravityTokenRefresh.refresh)
    {
        self.live = live
        self.unifiedLive = unifiedLive
        self.storage = storage
        self.geminiDirectory = geminiDirectory
        self.appSupport = appSupport
        self.refresher = refresher
    }

    /// Whether Antigravity is on its unified sign-in: 2.43 leaves the empty
    /// file `~/.gemini/antigravity-unified-session`, and from then on reads
    /// `antigravity-unified` and never the older item. That one can linger
    /// with an account signed out long ago, so it is not a fallback.
    private var usesUnifiedSignIn: Bool {
        FileManager.default.fileExists(atPath: geminiDirectory.appendingPathComponent("antigravity-unified-session").path)
    }

    private var activeLive: AntigravityLiveSignIn { usesUnifiedSignIn ? unifiedLive : live }

    /// The account Antigravity is signed in as.
    public func current() -> AntigravitySignIn? {
        activeLive.read().flatMap(AntigravitySignIn.init(keychainSecret:))
    }

    public func accounts() -> [AntigravityAccount] {
        guard let raw = readItem(Self.indexKey),
              let list = try? JSONDecoder().decode([AntigravityAccount].self, from: Data(raw.utf8))
        else { return [] }
        return list
    }

    func stored(_ id: String) -> AntigravitySignIn? {
        readItem(Self.blobKey(id)).flatMap { AntigravitySignIn(json: Data($0.utf8)) }
    }

    /// The in-memory store tests use never falls through to the keychain.
    private func readItem(_ account: String) -> String? {
        if storage is KeychainStorage { return Keychain.read(account: account) }
        return storage.read(account: account)
    }

    @discardableResult
    public func saveCurrent(plan: String? = nil, now: Date = .now) throws -> AntigravityAccount {
        guard let signIn = current() else { throw AntigravityAccountError.notSignedIn }
        return try keep(signIn, plan: plan, now: now)
    }

    public func remove(_ id: String) {
        storage.delete(account: Self.blobKey(id))
        writeIndex(accounts().filter { $0.id != id })
    }

    /// Signs Antigravity in as `id`. The account being left is kept first,
    /// with whatever tokens the app last wrote, so nothing is lost. Then the
    /// keychain item every Antigravity surface reads is rewritten, the file
    /// copy with it where there is one, and the caches that pin the old
    /// user are cleared. Conversations are not per account and stay put.
    public func switchTo(_ id: String, now: Date = .now) async throws {
        if let running = refreshing[id] { _ = try? await running.value }
        guard let target = stored(id) else { throw AntigravityAccountError.notSaved }
        let leaving = current()
        if leaving?.id == id { return }
        // Before anything is written: in the wrong place it would change
        // nothing, and look as if it had.
        guard target.isUnified == usesUnifiedSignIn else {
            throw AntigravityAccountError.savedForOtherSignIn(email: target.email)
        }
        if let leaving { try keep(leaving, plan: nil, now: now) }
        guard activeLive.write(target.keychainSecret) else { throw AntigravityAccountError.keychain }
        try writeFileCopy(target)
        clearUserCaches()
        recordLastLogin(target.email)
    }

    /// The token to read `id`'s quota with: the signed-in account's own, or
    /// a kept one renewed here when it is near its end.
    public func credentials(for id: String, now: Date = .now) async throws -> AntigravitySignIn {
        if let signedIn = current(), signedIn.id == id { return signedIn }
        if let running = refreshing[id] { return try await running.value }
        guard let signIn = stored(id) else { throw AntigravityAccountError.notSaved }
        guard signIn.needsRefresh(now: now) else { return signIn }
        let job = Task { try await self.renew(signIn, now: now) }
        refreshing[id] = job
        defer { refreshing[id] = nil }
        return try await job.value
    }

    private func renew(_ signIn: AntigravitySignIn, now: Date) async throws -> AntigravitySignIn {
        guard let refreshToken = signIn.refreshToken else { throw AntigravityAccountError.signInAgain(email: signIn.email) }
        let tokens: AntigravityTokenRefresh.Tokens
        do {
            tokens = try await refresher(refreshToken)
        } catch AntigravityAccountError.signInAgain {
            throw AntigravityAccountError.signInAgain(email: signIn.email)
        }
        guard let fresh = signIn.refreshed(with: tokens, now: now) else { throw ProviderError.badResponse }
        // Switched to while the renewal was out: the app holds it now.
        if current()?.id == fresh.id { return fresh }
        try keep(fresh, plan: nil, now: now)
        return fresh
    }

    /// Records the plan a reading found, for the list.
    public func note(plan: String?, for id: String) {
        guard let plan, !plan.isEmpty else { return }
        var list = accounts()
        guard let index = list.firstIndex(where: { $0.id == id }), list[index].plan != plan else { return }
        list[index].plan = plan
        writeIndex(list)
    }

    // MARK: Storage

    @discardableResult
    private func keep(_ signIn: AntigravitySignIn, plan: String?, now: Date) throws -> AntigravityAccount {
        guard storage.write(String(decoding: signIn.json, as: UTF8.self), account: Self.blobKey(signIn.id)) else {
            throw AntigravityAccountError.keychain
        }
        var list = accounts()
        if let index = list.firstIndex(where: { $0.id == signIn.id }) {
            list[index].email = signIn.email
            if let plan { list[index].plan = plan }
            writeIndex(list)
            return list[index]
        }
        let account = AntigravityAccount(id: signIn.id, email: signIn.email, plan: plan, savedAt: now)
        list.append(account)
        writeIndex(list)
        return account
    }

    private func writeIndex(_ list: [AntigravityAccount]) {
        guard let data = try? JSONEncoder().encode(list) else { return }
        storage.write(String(decoding: data, as: UTF8.self), account: Self.indexKey)
    }

    /// `~/.gemini/jetski-standalone-oauth-token`, which the language server
    /// falls back to. Rewritten only where the app left one; on 2.34 it
    /// usually has not, and the keychain item is what counts.
    private func writeFileCopy(_ signIn: AntigravitySignIn) throws {
        let pretty = (try? JSONSerialization.jsonObject(with: signIn.json))
            .flatMap { try? JSONSerialization.data(withJSONObject: $0, options: [.prettyPrinted, .sortedKeys]) }
            ?? signIn.json
        // The app's, and the `agy` CLI's own when it has written one.
        for name in ["jetski-standalone-oauth-token", "antigravity-cli/antigravity-oauth-token"] {
            let url = geminiDirectory.appendingPathComponent(signIn.isUnified ? name + "-unified" : name)
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            try Self.writeOwnerOnly(pretty, to: url)
        }
    }

    /// Conversations on this Mac. Antigravity keeps them in
    /// `~/.gemini/antigravity/conversations`, one file each, not under any
    /// account, so every account sees the same ones and a switch leaves
    /// them where they are.
    public func conversationCount() -> Int {
        let folder = geminiDirectory.appendingPathComponent("antigravity/conversations")
        return ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
            .filter { $0.hasSuffix(".db") }.count
    }

    /// Ends the app's language servers so it starts new ones with the new
    /// sign-in. Whether the app was open.
    public static func reloadAntigravity() async -> Bool {
        await AntigravityLocal.reloadServers()
    }

    /// The user-scope id and sign-in check the app caches for the account
    /// it last saw; left behind, 2.34 refuses the new account's token
    /// (Antigravity-Manager #4026). The app writes them again on start.
    private func clearUserCaches() {
        let fm = FileManager.default
        for url in [
            appSupport.appendingPathComponent("credential-user-scope"),
            geminiDirectory.appendingPathComponent("credential-user-scope"),
            geminiDirectory.appendingPathComponent("needs-auth-cache.json"),
            geminiDirectory.appendingPathComponent("antigravity/credential-user-scope"),
            geminiDirectory.appendingPathComponent("antigravity/needs-auth-cache.json"),
        ] {
            try? fm.removeItem(at: url)
        }
    }

    /// `app_storage.json` remembers the last address for its sign-in
    /// screen; only those keys change, and only when present.
    private func recordLastLogin(_ email: String) {
        let url = appSupport.appendingPathComponent("app_storage.json")
        guard let data = try? Data(contentsOf: url),
              var root = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return }
        var changed = false
        for key in ["agy.onboarding.lastLoginUsername", "jetski.onboarding.lastLoginUsername"] where root[key] != nil {
            root[key] = email
            changed = true
        }
        guard changed, let out = try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted]) else { return }
        try? Self.writeOwnerOnly(out, to: url)
    }

    static func writeOwnerOnly(_ data: Data, to url: URL) throws {
        let fm = FileManager.default
        let temporary = url.deletingLastPathComponent()
            .appendingPathComponent(".\(url.lastPathComponent).quotabar-\(UUID().uuidString)")
        guard fm.createFile(atPath: temporary.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            throw AntigravityAccountError.writeFailed(L10n.t("the folder is not writable", "文件夹不可写"))
        }
        if rename(temporary.path, url.path) != 0 {
            let reason = String(cString: strerror(errno))
            try? fm.removeItem(at: temporary)
            throw AntigravityAccountError.writeFailed(reason)
        }
    }
}
