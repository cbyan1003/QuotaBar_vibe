import Foundation

// MARK: - Antigravity accounts QuotaBar keeps

/// An Antigravity account QuotaBar keeps, so it can be switched to without
/// signing in again and its quota read while another is signed in. What is
/// kept is the sign-in exactly as Antigravity wrote it to the keychain, in
/// QuotaBar's own keychain items; this is the part that is not secret.
public struct AntigravityAccount: Codable, Sendable, Equatable, Identifiable {
    /// The address, lower-cased: Google's sign-in carries no other stable id.
    public let id: String
    public var email: String
    public var plan: String?
    public var savedAt: Date

    public init(id: String, email: String, plan: String?, savedAt: Date) {
        self.id = id
        self.email = email
        self.plan = plan
        self.savedAt = savedAt
    }
}

/// Antigravity's sign-in: the login keychain's `gemini` / `antigravity`
/// item, which the app, its language server and the `agy` CLI all read.
/// go-keyring writes `go-keyring-base64:` and the JSON in base64:
/// `{"token": {"access_token", "token_type", "refresh_token", "expiry",
/// "expires_in"}, "auth_method", "id_token_email", "writer_id"}` as of
/// 2.34.0. The JSON is kept as written and written back unchanged, apart
/// from the tokens a refresh replaces.
public struct AntigravitySignIn: Sendable, Equatable {
    public let json: Data
    public let email: String
    public let accessToken: String
    public let refreshToken: String?
    public let expiry: Date?
    /// Written by the unified sign-in, which 2.43 keeps apart from the
    /// older one. Neither is read in the other's place.
    public let isUnified: Bool

    public var id: String { email.lowercased() }

    public init?(json: Data) {
        guard let root = try? JSONSerialization.jsonObject(with: json) as? [String: Any],
              let token = root["token"] as? [String: Any],
              let access = token["access_token"] as? String, !access.isEmpty
        else { return nil }
        let fromIDToken = (root["id_token"] as? String).flatMap(LocalCredentials.jwtPayload)?["email"] as? String
        guard let email = ((root["id_token_email"] as? String)?.agNonEmpty ?? fromIDToken?.agNonEmpty) else { return nil }
        self.json = json
        self.email = email
        self.accessToken = access
        self.refreshToken = (token["refresh_token"] as? String)?.agNonEmpty
        self.expiry = LocalCredentials.parseFlexibleISO(token["expiry"] as? String)
        self.isUnified = root["unified"] as? Bool ?? false
    }

    static let keychainPrefix = "go-keyring-base64:"

    public init?(keychainSecret secret: String) {
        let data = secret.hasPrefix(Self.keychainPrefix)
            ? Data(base64Encoded: String(secret.dropFirst(Self.keychainPrefix.count)))
            : Data(secret.utf8)
        guard let data else { return nil }
        self.init(json: data)
    }

    /// The value go-keyring would have written.
    public var keychainSecret: String { Self.keychainPrefix + json.base64EncodedString() }

    /// Five minutes' margin, so a read never starts with a token about to go.
    public func needsRefresh(now: Date = .now) -> Bool {
        guard let expiry else { return true }
        return expiry.timeIntervalSince(now) < 300
    }

    /// The same sign-in with the access token a refresh handed back. Google
    /// keeps the refresh token, so it stays as it was unless a new one came.
    public func refreshed(with tokens: AntigravityTokenRefresh.Tokens, now: Date = .now) -> AntigravitySignIn? {
        guard var root = try? JSONSerialization.jsonObject(with: json) as? [String: Any],
              var token = root["token"] as? [String: Any]
        else { return nil }
        token["access_token"] = tokens.accessToken
        if let refresh = tokens.refreshToken { token["refresh_token"] = refresh }
        let expiry = now.addingTimeInterval(TimeInterval(tokens.expiresIn))
        token["expiry"] = Self.expiryFormatter.string(from: expiry)
        token["expires_in"] = tokens.expiresIn
        root["token"] = token
        guard let out = try? JSONSerialization.data(withJSONObject: root, options: [.sortedKeys]) else { return nil }
        return AntigravitySignIn(json: out)
    }

    /// RFC 3339 with fractional seconds, which Go's time parser reads.
    static let expiryFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
}

public enum AntigravityAccountError: LocalizedError, Equatable {
    case notSignedIn
    case notSaved
    case keychain
    case writeFailed(String)
    case signInAgain(email: String?)
    /// Kept from the sign-in Antigravity used before (or after) it changed
    /// how it signs in; the app would not read it.
    case savedForOtherSignIn(email: String)
    /// The installed app's OAuth client could not be found, so a kept
    /// account's token cannot be renewed to read its quota.
    case noClient

    public var errorDescription: String? {
        switch self {
        case .notSignedIn:
            L10n.t("Antigravity isn't signed in on this Mac. Sign in to Antigravity first.", "这台 Mac 上的 Antigravity 没有登录。先在 Antigravity 里登录。")
        case .notSaved:
            L10n.t("That account isn't saved in QuotaBar.", "QuotaBar 里没有保存这个账号。")
        case .keychain:
            L10n.t("The keychain refused to store the account.", "钥匙串拒绝保存这个账号。")
        case let .writeFailed(reason):
            L10n.t("Couldn't write Antigravity's sign-in: \(reason)", "无法写入 Antigravity 的登录信息：\(reason)")
        case let .signInAgain(email):
            L10n.t(
                "\(email ?? "This account")'s saved sign-in no longer works. Sign in to it in Antigravity and save it again.",
                "\(email.map { "\($0) " } ?? "这个账号")保存的登录已失效。在 Antigravity 里重新登录它，再保存一次。")
        case let .savedForOtherSignIn(email):
            L10n.t(
                "\(email) was saved before Antigravity changed how it signs in, so that copy can't be used. Sign in to it once in Antigravity and save it here again. Nothing was switched.",
                "\(email) 是在 Antigravity 更换登录方式之前保存的，这份登录已经用不了。在 Antigravity 里重新登录一次这个账号，再回来保存。这次没有切换。")
        case .noClient:
            L10n.t(
                "Couldn't find Antigravity's sign-in client in the installed app, so this account's quota can't be read until you switch to it.",
                "在已安装的 Antigravity 里找不到它的登录客户端，这个账号的额度要切换过去之后才能读到。")
        }
    }
}

// MARK: - Renewing a kept account's access token

/// Google's token endpoint, with the installed app's own OAuth client, read
/// from its language server rather than copied into QuotaBar. Only kept
/// accounts that are not signed in are renewed, and only to read their
/// quota: the signed-in one is the app's to renew. Google does not rotate
/// refresh tokens, so a renewal here never spends the app's copy.
public enum AntigravityTokenRefresh {
    static let endpoint = URL(string: "https://oauth2.googleapis.com/token")!

    public struct Tokens: Sendable, Equatable {
        public var accessToken: String
        public var refreshToken: String?
        public var expiresIn: Int
    }

    public struct Client: Sendable, Equatable {
        public let id: String
        public let secret: String
    }

    static let binaries = [
        "/Applications/Antigravity.app/Contents/Resources/bin/language_server",
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Applications/Antigravity.app/Contents/Resources/bin/language_server").path,
    ]

    /// The language server's desktop client, `1071006060591-…`, and the one
    /// `GOCSPX-` secret it carries. Read once per launch; nil when the app
    /// is not installed or a later version changed it.
    public static func installedClient() -> Client? {
        clientCache.value
    }

    private static let clientCache = Lazy<Client?> {
        for path in binaries {
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: path), options: .alwaysMapped),
                  let client = client(inBinary: data)
            else { continue }
            return client
        }
        return nil
    }

    /// A Go binary keeps its strings end to end with nothing between, so
    /// each value is cut by its known shape: the id ends at its domain, and
    /// a `GOCSPX-` secret is 28 characters after the prefix.
    static func client(inBinary data: Data) -> Client? {
        let idPrefix = Data("1071006060591-".utf8)
        let domain = Data(".apps.googleusercontent.com".utf8)
        let secretPrefix = Data("GOCSPX-".utf8)
        guard let idStart = data.range(of: idPrefix),
              let idEnd = data.range(of: domain, in: idStart.upperBound..<min(idStart.upperBound + 80, data.endIndex)),
              data[idStart.upperBound..<idEnd.lowerBound].allSatisfy(isLowerAlphanumeric),
              let secretStart = data.range(of: secretPrefix),
              secretStart.upperBound + 28 <= data.endIndex
        else { return nil }
        let secretBytes = data[secretStart.upperBound..<secretStart.upperBound + 28]
        guard secretBytes.allSatisfy(isSecretCharacter) else { return nil }
        let id = String(decoding: data[idStart.lowerBound..<idEnd.upperBound], as: UTF8.self)
        let secret = String(decoding: data[secretStart.lowerBound..<secretStart.upperBound + 28], as: UTF8.self)
        return Client(id: id, secret: secret)
    }

    private static func isLowerAlphanumeric(_ byte: UInt8) -> Bool {
        (byte >= 0x30 && byte <= 0x39) || (byte >= 0x61 && byte <= 0x7A)
    }

    private static func isSecretCharacter(_ byte: UInt8) -> Bool {
        (byte >= 0x30 && byte <= 0x39) || (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x61 && byte <= 0x7A)
            || byte == 0x5F || byte == 0x2D
    }

    @Sendable public static func refresh(_ refreshToken: String) async throws -> Tokens {
        guard let client = installedClient() else { throw AntigravityAccountError.noClient }
        var form = URLComponents()
        form.queryItems = [
            URLQueryItem(name: "client_id", value: client.id),
            URLQueryItem(name: "client_secret", value: client.secret),
            URLQueryItem(name: "refresh_token", value: refreshToken),
            URLQueryItem(name: "grant_type", value: "refresh_token"),
        ]
        let body = (form.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B")
        let response = try await HTTP.send(
            "POST", endpoint,
            headers: ["Content-Type": "application/x-www-form-urlencoded", "Accept": "application/json"],
            body: Data(body.utf8))
        return try parse(status: response.status, data: response.data)
    }

    static func parse(status: Int, data: Data) throws -> Tokens {
        let root = ProviderJSON.object(data) as? [String: Any]
        guard (200...299).contains(status) else {
            let code = (root?["error"] as? String) ?? ""
            if code == "invalid_grant" || code == "unauthorized_client" { throw AntigravityAccountError.signInAgain(email: nil) }
            throw ProviderError.http(status)
        }
        guard let access = root?["access_token"] as? String, !access.isEmpty else { throw ProviderError.badResponse }
        let expiresIn = (root?["expires_in"] as? NSNumber)?.intValue ?? 3599
        return Tokens(accessToken: access, refreshToken: (root?["refresh_token"] as? String)?.agNonEmpty, expiresIn: expiresIn)
    }
}

/// A value worked out once, the first time it is asked for.
final class Lazy<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value?
    private var done = false
    private let make: () -> Value

    init(_ make: @escaping () -> Value) { self.make = make }

    var value: Value {
        lock.lock()
        defer { lock.unlock() }
        if !done {
            stored = make()
            done = true
        }
        return stored!
    }
}

extension String {
    /// nil for "", for optional fields that come back empty.
    var agNonEmpty: String? { isEmpty ? nil : self }
}
