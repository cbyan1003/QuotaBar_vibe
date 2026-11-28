import Foundation

// MARK: - Antigravity's own language server

/// The quota Antigravity itself shows, asked of the language server the app
/// runs on the loopback interface (issue #4).
///
/// The sign-in token Antigravity leaves in the keychain and in
/// `~/.gemini/jetski-standalone-oauth-token` is written when you sign in and
/// not again: an hour later it has expired however long the app stays open,
/// and refreshing it would take Antigravity's own OAuth client, which is not
/// QuotaBar's to carry. The language server needs no token of ours, and it
/// answers with the limits as the app groups them — Gemini, and Claude and
/// GPT, each with a 5-hour and a weekly limit — where the cloud route lists
/// every model on its own and no weekly figure at all.
///
/// It is found by its command line: the `language_server` inside
/// `Antigravity.app`, with the CSRF token it checks on every call — a
/// `--csrf_token` flag up to 2.14, an environment variable by 2.34. Its
/// ports are whatever was free at launch, so `lsof` names them; one speaks
/// HTTPS with a certificate of its own, one plain HTTP, and both answer the
/// same. The IDE ships the same binary but answers the quota summary with
/// 404, so only the app's servers are asked. Measured against Antigravity
/// 2.14.0 on 2026-09-16 and 2.34.0 on 2026-11-22.
enum AntigravityLocal {
    struct Server: Equatable {
        let pid: Int32
        let csrfToken: String
    }

    enum Reading {
        case quota(UsageSnapshot)
        /// Neither the app nor its language server is running.
        case notRunning
        /// Antigravity is running, but no server gave a quota.
        case noAnswer
    }

    static let service = "exa.language_server_pb.LanguageServerService"

    /// The app is on this Mac, signed in or not.
    static var isInstalled: Bool {
        let fm = FileManager.default
        return ["/Applications/Antigravity.app", fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications/Antigravity.app").path]
            .contains { fm.fileExists(atPath: $0) }
    }

    static func read() async -> Reading {
        let list = await Task.detached { ToolRunner.run("/bin/ps", ["-ax", "-o", "pid=,command="], timeout: 5) }.value
        let text = list.map { String(decoding: $0.output, as: UTF8.self) } ?? ""
        var servers = servers(inProcessList: text)
        // Antigravity 2.34 passes the token in the server's environment
        // instead (see `servers`). Only those servers' environments are read:
        // `ps -E` for every process would read every secret in every shell.
        for pid in unlabelledServers(inProcessList: text) {
            let own = await Task.detached {
                ToolRunner.run("/bin/ps", ["-E", "-p", String(pid), "-o", "pid=,command="], timeout: 5)
            }.value
            servers += Self.servers(inProcessList: own.map { String(decoding: $0.output, as: UTF8.self) } ?? "")
        }
        guard !servers.isEmpty || isAppRunning(inProcessList: text) else { return .notRunning }
        for server in servers {
            let lsof = await Task.detached {
                ToolRunner.run("/usr/sbin/lsof", ["-nP", "-iTCP", "-sTCP:LISTEN", "-a", "-p", String(server.pid)], timeout: 5)
            }.value
            for port in ports(inListing: lsof.map { String(decoding: $0.output, as: UTF8.self) } ?? "") {
                for scheme in ["https", "http"] {
                    guard let summary = await call("RetrieveUserQuotaSummary", scheme: scheme, port: port, server: server),
                          var snapshot = try? parseSummary(summary)
                    else { continue }
                    if let status = await call("GetUserStatus", scheme: scheme, port: port, server: server) {
                        (snapshot.planName, snapshot.account) = userStatus(status)
                    }
                    return .quota(snapshot)
                }
            }
        }
        return .noAnswer
    }

    // MARK: Finding it

    /// What Antigravity 2.34 calls the token in the server's environment.
    static let tokenVariable = "ANTIGRAVITY_SERVER_CSRF_TOKEN"

    /// The app's language servers in `ps -o pid=,command=` output, with
    /// their tokens.
    ///
    /// Up to 2.14 the token was a `--csrf_token` flag. By 2.34 the server is
    /// started without it and reads it from its environment instead, which
    /// `ps -E` appends to the line; the flag is checked first, so either
    /// kind of line is read.
    static func servers(inProcessList text: String) -> [Server] {
        appServers(inProcessList: text).compactMap { pid, line in
            guard let token = flag("--csrf_token", in: line) ?? environment(tokenVariable, in: line),
                  !token.isEmpty
            else { return nil }
            return Server(pid: pid, csrfToken: token)
        }
    }

    /// The app's servers whose line carries no token: on 2.34, every one.
    static func unlabelledServers(inProcessList text: String) -> [Int32] {
        let labelled = Set(servers(inProcessList: text).map(\.pid))
        return appServers(inProcessList: text).map(\.pid).filter { !labelled.contains($0) }
    }

    private static func appServers(inProcessList text: String) -> [(pid: Int32, line: String)] {
        text.split(separator: "\n").compactMap { raw in
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard line.contains("/Antigravity.app/"), line.contains("/language_server"),
                  let space = line.firstIndex(of: " "), let pid = Int32(line[..<space])
            else { return nil }
            return (pid, line)
        }
    }

    /// After a switch: ends the app's language servers so the app starts
    /// fresh ones, which read the new sign-in. The window and its
    /// conversations stay open; a reply being written is cut off. This is
    /// Antigravity-Manager's hot switch, which it found reliable on 2.34.
    /// Returns whether the app was open.
    @discardableResult
    static func reloadServers() async -> Bool {
        let list = await Task.detached { ToolRunner.run("/bin/ps", ["-ax", "-o", "pid=,command="], timeout: 5) }.value
        let text = list.map { String(decoding: $0.output, as: UTF8.self) } ?? ""
        for (pid, _) in appServers(inProcessList: text) { kill(pid, SIGTERM) }
        return isAppRunning(inProcessList: text)
    }

    /// `NAME=value` among the words `ps -E` appended to a command line.
    static func environment(_ name: String, in line: String) -> String? {
        line.split(separator: " ")
            .first { $0.hasPrefix(name + "=") }
            .map { String($0.dropFirst(name.count + 1)) }
    }

    /// The app itself, so a server that is still starting is told apart
    /// from an app that is not open.
    static func isAppRunning(inProcessList text: String) -> Bool {
        text.contains("/Antigravity.app/Contents/MacOS/Antigravity")
    }

    static func flag(_ name: String, in line: String) -> String? {
        let parts = line.split(separator: " ")
        for (index, part) in parts.enumerated() {
            if part == name, index + 1 < parts.count { return String(parts[index + 1]) }
            if part.hasPrefix(name + "=") { return String(part.dropFirst(name.count + 1)) }
        }
        return nil
    }

    /// Listening loopback ports in `lsof -nP -iTCP -sTCP:LISTEN` output.
    static func ports(inListing text: String) -> [Int] {
        text.split(separator: "\n").compactMap { line in
            guard line.contains("(LISTEN)"),
                  line.contains("127.0.0.1:") || line.contains("[::1]:") || line.contains("localhost:"),
                  let match = line.range(of: #":(\d+) \(LISTEN\)"#, options: .regularExpression)
            else { return nil }
            return Int(line[match].dropFirst().prefix { $0.isNumber })
        }
    }

    // MARK: Asking it

    static func call(_ method: String, scheme: String, port: Int, server: Server) async -> Data? {
        guard let url = URL(string: "\(scheme)://127.0.0.1:\(port)/\(service)/\(method)") else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 4)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("1", forHTTPHeaderField: "Connect-Protocol-Version")
        request.setValue(server.csrfToken, forHTTPHeaderField: "X-Codeium-Csrf-Token")
        request.httpBody = Data(#"{"metadata":{"ideName":"antigravity","extensionName":"antigravity","ideVersion":"unknown","locale":"en"}}"#.utf8)
        guard let (data, response) = try? await Loopback.shared.session.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200
        else { return nil }
        return data
    }

    /// Its own session: no proxy — the owner's proxy has no business with
    /// loopback — and the server's self-signed certificate accepted for
    /// 127.0.0.1 and nothing else.
    final class Loopback: NSObject, URLSessionDelegate, @unchecked Sendable {
        static let shared = Loopback()

        lazy var session: URLSession = {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.connectionProxyDictionary = [:]
            configuration.timeoutIntervalForRequest = 4
            configuration.urlCache = nil
            configuration.httpCookieStorage = nil
            return URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        }()

        func urlSession(
            _ session: URLSession,
            didReceive challenge: URLAuthenticationChallenge,
            completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void)
        {
            let space = challenge.protectionSpace
            guard space.authenticationMethod == NSURLAuthenticationMethodServerTrust,
                  space.host == "127.0.0.1", let trust = space.serverTrust
            else { return completionHandler(.performDefaultHandling, nil) }
            completionHandler(.useCredential, URLCredential(trust: trust))
        }
    }

    // MARK: Reading the answer

    struct Summary: Decodable {
        struct Response: Decodable { let groups: [Group]? }
        struct Group: Decodable {
            let displayName: String?
            let buckets: [Bucket]?
        }
        struct Bucket: Decodable {
            let bucketId: String?
            let window: String?
            let remainingFraction: Double?
            let resetTime: String?
        }
        let response: Response?
    }

    /// `{"response":{"groups":[{"displayName":"Gemini Models","buckets":[{"bucketId":"gemini-5h",
    /// "window":"5h","remainingFraction":1,"resetTime":"2026-09-16T14:42:11Z"}, …]}, …]}}`
    ///
    /// One window per bucket, scoped to its group. The answer is protobuf's
    /// JSON, which leaves out a field at its zero value: a bucket with no
    /// `remainingFraction` has none left, not an unknown amount. A bucket
    /// whose window cannot be read is left out rather than guessed at.
    static func parseSummary(_ data: Data, plan: String? = nil, account: String? = nil) throws -> UsageSnapshot {
        guard let summary = try? JSONDecoder().decode(Summary.self, from: data) else { throw ProviderError.badResponse }
        var windows: [UsageWindow] = []
        for group in summary.response?.groups ?? [] {
            let scope = groupName(group.displayName)
            let buckets = (group.buckets ?? []).compactMap { bucket -> (Int, Summary.Bucket)? in
                windowSeconds(bucket.window ?? bucket.bucketId).map { ($0, bucket) }
            }
            for (seconds, bucket) in buckets.sorted(by: { $0.0 < $1.0 }) {
                let remaining = min(max(bucket.remainingFraction ?? 0, 0), 1)
                windows.append(UsageWindow(
                    title: "\(WindowTitle.forSeconds(seconds)) · \(scope)",
                    usedPercent: (1 - remaining) * 100,
                    resetsAt: LocalCredentials.parseFlexibleISO(bucket.resetTime),
                    windowSeconds: seconds,
                    scope: scope))
            }
        }
        guard !windows.isEmpty else { throw ProviderError.badResponse }
        return UsageSnapshot(planName: plan, account: account, windows: windows)
    }

    /// "Gemini Models" → "Gemini", "Claude and GPT models" → "Claude and GPT".
    static func groupName(_ raw: String?) -> String {
        let name = (raw ?? "").trimmingCharacters(in: .whitespaces)
        let trimmed = name.replacingOccurrences(of: #"\s+models$"#, with: "", options: [.regularExpression, .caseInsensitive])
        return trimmed.isEmpty ? "Antigravity" : trimmed
    }

    /// `5h`, `weekly`, `daily`, or a bucket id ending in one of them.
    static func windowSeconds(_ raw: String?) -> Int? {
        guard let value = raw?.lowercased() else { return nil }
        if value.hasSuffix("weekly") || value.hasSuffix("week") { return 604_800 }
        if value.hasSuffix("daily") || value.hasSuffix("day") { return 86_400 }
        if value.hasSuffix("monthly") { return 2_592_000 }
        if let match = value.range(of: #"(\d+)h$"#, options: .regularExpression),
           let hours = Int(value[match].dropLast())
        {
            return hours * 3600
        }
        return nil
    }

    /// `GetUserStatus`: the plan as the app names it and the signed-in address.
    static func userStatus(_ data: Data) -> (plan: String?, account: String?) {
        guard let root = ProviderJSON.object(data) as? [String: Any],
              let status = root["userStatus"] as? [String: Any]
        else { return (nil, nil) }
        let plan = ((status["planStatus"] as? [String: Any])?["planInfo"] as? [String: Any])?["planName"] as? String
        let email = status["email"] as? String
        return (plan.flatMap { $0.isEmpty ? nil : $0 }, email.flatMap { $0.isEmpty ? nil : $0 })
    }
}
