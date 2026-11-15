import CryptoKit
import Foundation

/// Copies Claude Desktop SSH session *entries* between two session lists —
/// two accounts, or the official app and the third-party data folder — so a
/// session started under one account shows up under the other after a CC
/// Switch change.
///
/// Claude Desktop keeps one list per account, under
/// `claude-code-sessions/<account>/<organization>/local_*.json`. An entry has
/// no account field; the chat itself stays in the remote transcript both
/// accounts already share. Nothing here touches CC Switch, tokens, or that
/// transcript. A session whose two entries disagree, with no shared baseline,
/// is left untouched.
public enum ClaudeSessionSync {
    /// Every SSH host and this Mac, instead of one.
    public static let allHosts = "*"
    /// Sessions that run on this Mac, with no SSH host. Their transcripts are
    /// in `~/.claude/projects`, which every account on the Mac shares.
    public static let localHost = "@mac"

    public struct Report: Equatable, Sendable {
        public var host: String
        public var created: Int
        public var updated: Int
        public var conflicts: Int
        /// Claude Desktop is still running, so nothing was written.
        public var claudeRunning: Bool

        public init(host: String, created: Int, updated: Int, conflicts: Int, claudeRunning: Bool) {
            self.host = host
            self.created = created
            self.updated = updated
            self.conflicts = conflicts
            self.claudeRunning = claudeRunning
        }
    }

    public enum Failure: Error, Equatable {
        case noFolders
        case sameFolder
        case unreadable(String)
    }

    /// One account's session list in Claude Desktop.
    public struct SessionList: Hashable, Sendable, Identifiable {
        public var url: URL
        /// In `Claude-3p`, the data folder the app uses in third-party mode.
        public var thirdParty: Bool
        public var account: String
        public var organization: String
        public var entries: Int
        public var lastActivity: Date?
        /// The account this data folder is signed in to now
        /// (`lastKnownAccountUuid` in its `config.json`).
        public var signedIn: Bool = false
        /// Entries per SSH host, with `localHost` for this Mac's sessions.
        public var hosts: [String: Int] = [:]
        public var id: String { url.path }

        /// An empty list of an account that is not signed in: what Claude
        /// Desktop leaves behind mid-switch, under the old account and the new
        /// organization. Nothing to sync from, and not where the next session goes.
        public var isLeftover: Bool { entries == 0 && !signedIn }
    }

    private static let drop: Set<String> = [
        "sshRemoteProcessId", "error", "errorAt", "errorCategory",
        "errorRows", "priorErrorMark",
        "remoteMcpServersConfig", "enabledMcpTools", "withheldConnectorHosts",
        "bridgeSessionId", "bridgeSessionIds", "steeredByRemoteClient",
        "publishedArtifacts", "isStarred",
    ]
    private static let pointerKeys = ["cliSessionId", "sshRemoteTranscriptPath", "cwd", "originCwd"]
    private static let sshKeys = ["sshHost", "sshPort", "sshUser", "user", "username"]

    /// Every account's session list on this Mac, most recently used first.
    /// An account that has signed in but never opened Code has an empty list.
    public static func sessionLists(support: URL? = nil, fileManager: FileManager = .default) -> [SessionList] {
        let support = support ?? fileManager.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support", isDirectory: true)
        var lists: [SessionList] = []
        for (folder, thirdParty) in [("Claude", false), ("Claude-3p", true)] {
            let data = support.appendingPathComponent(folder, isDirectory: true)
            let current = signedInAccount(in: data)
            let root = data.appendingPathComponent("claude-code-sessions", isDirectory: true)
            for account in children(of: root, fileManager) {
                for organization in children(of: account, fileManager) {
                    let files = entryFiles(in: organization, fileManager)
                    let latest = files.compactMap {
                        (try? fileManager.attributesOfItem(atPath: $0.path))?[.modificationDate] as? Date
                    }.max()
                    var hosts: [String: Int] = [:]
                    for object in scan(organization, fileManager).records.values {
                        if let host = entryHost(object) { hosts[host, default: 0] += 1 }
                    }
                    lists.append(SessionList(
                        url: organization,
                        thirdParty: thirdParty,
                        account: account.lastPathComponent,
                        organization: organization.lastPathComponent,
                        entries: files.count,
                        lastActivity: latest,
                        signedIn: current == account.lastPathComponent,
                        hosts: hosts))
                }
            }
        }
        return lists.sorted {
            switch ($0.lastActivity, $1.lastActivity) {
            case let (a?, b?): return a > b
            case (.some, nil): return true
            case (nil, .some): return false
            case (nil, nil): return $0.url.path < $1.url.path
            }
        }
    }

    /// SSH hosts named by entries in either list, sorted, then `localHost`
    /// when either list has a session on this Mac.
    public static func hosts(
        first: URL? = nil,
        second: URL? = nil,
        fileManager: FileManager = .default) -> [String]
    {
        guard let pair = pair(first: first, second: second, fileManager: fileManager) else { return [] }
        var names = Set<String>()
        for folder in [pair.first, pair.second] {
            for object in scan(folder, fileManager).records.values {
                if let host = entryHost(object) { names.insert(host) }
            }
        }
        let local = names.remove(localHost) != nil
        return names.sorted() + (local ? [localHost] : [])
    }

    /// What the server pickers offer: concrete Host aliases from SSH config,
    /// then this Mac. Missing config still leaves this Mac.
    public static func pickerHosts(
        config: URL? = nil,
        fileManager: FileManager = .default) -> [String]
    {
        var aliases = SSHConfig.hosts(config: config, fileManager: fileManager).map(\.alias)
        if !aliases.contains(localHost) { aliases.append(localHost) }
        return aliases
    }

    /// What a sync of `host` would write, both ways. Reads only.
    public static func preview(
        host: String,
        first: URL? = nil,
        second: URL? = nil,
        state: URL? = nil,
        sshConfig: URL? = nil,
        fileManager: FileManager = .default) throws -> Report
    {
        try plan(
            host: host, first: first, second: second, state: state,
            sshConfig: sshConfig, fileManager: fileManager).report
    }

    /// Writes the safe half of `preview`. Refuses while Claude Desktop is open.
    @discardableResult
    public static func apply(
        host: String,
        first: URL? = nil,
        second: URL? = nil,
        state: URL? = nil,
        sshConfig: URL? = nil,
        fileManager: FileManager = .default,
        requireQuit: Bool = true) throws -> Report
    {
        let planned = try plan(
            host: host, first: first, second: second, state: state,
            sshConfig: sshConfig, fileManager: fileManager)
        if requireQuit, claudeIsRunning() {
            return Report(host: host, created: 0, updated: 0, conflicts: planned.report.conflicts, claudeRunning: true)
        }
        let stateURL = state ?? stateFile(for: planned.pair, fileManager)
        var stored = loadState(stateURL, pair: planned.pair, fileManager: fileManager)
        // Entries that already agree get a baseline too. Without one, the first
        // later change on either side reads as a conflict, forever.
        for (sid, mark) in planned.agreed { stored.baseline[sid] = mark }
        for action in planned.actions {
            let target = action.destination.appendingPathComponent(action.sid + ".json")
            try atomicWrite(try encode(action.object), to: target, fileManager: fileManager)
            stored.baseline[action.sid] = action.pointer
        }
        try atomicWrite(try encode(stored.object), to: stateURL, fileManager: fileManager)
        return planned.report
    }

    public static func claudeIsRunning() -> Bool {
        let check = Process()
        check.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        check.arguments = ["-x", "Claude"]
        check.standardOutput = FileHandle.nullDevice
        check.standardError = FileHandle.nullDevice
        do { try check.run() } catch { return false }
        check.waitUntilExit()
        return check.terminationStatus == 0
    }

    // MARK: Plan

    private struct Pair: Equatable {
        var first: URL
        var second: URL
        /// The same for A–B and B–A, so swapping the two pickers keeps the baseline.
        var signature: String { canonical([first.path, second.path].sorted()) }
    }

    private struct Action {
        enum Kind { case create, updatePointer }
        var kind: Kind
        var sid: String
        var destination: URL
        var object: [String: Any]
        var pointer: String
    }

    private struct Planned {
        var pair: Pair
        var actions: [Action]
        /// Entries both sides hold with the same pointer, for the chosen host.
        var agreed: [String: String]
        var report: Report
    }

    private static func plan(
        host: String,
        first: URL?,
        second: URL?,
        state: URL?,
        sshConfig: URL?,
        fileManager: FileManager) throws -> Planned
    {
        let wanted = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !wanted.isEmpty, let pair = pair(first: first, second: second, fileManager: fileManager)
        else { throw Failure.noFolders }
        guard pair.first.standardizedFileURL.path != pair.second.standardizedFileURL.path
        else { throw Failure.sameFolder }
        let left = scan(pair.first, fileManager)
        let right = scan(pair.second, fileManager)
        if let problem = (left.problems + right.problems).first {
            throw Failure.unreadable(problem)
        }
        let stored = loadState(state ?? stateFile(for: pair, fileManager), pair: pair, fileManager: fileManager)
        let matching = matchingHosts(wanted, sshConfig: sshConfig, fileManager: fileManager)
        let forward = actions(
            from: left, to: right, destination: pair.second, matching: matching, baselines: stored.baseline)
        let back = actions(
            from: right, to: left, destination: pair.first, matching: matching, baselines: stored.baseline)
        // A session updated both ways is a fork. Keep both files.
        var seen = Set<String>()
        var actions: [Action] = []
        var conflicts = forward.conflicts + back.conflicts
        for action in forward.actions + back.actions {
            if seen.contains(action.sid) {
                conflicts.append(action.sid)
                actions.removeAll { $0.sid == action.sid }
                continue
            }
            seen.insert(action.sid)
            actions.append(action)
        }
        let report = Report(
            host: wanted,
            created: actions.filter { $0.kind == .create }.count,
            updated: actions.filter { $0.kind == .updatePointer }.count,
            conflicts: Set(conflicts).count,
            claudeRunning: false)
        // A fork is not agreed on, whichever direction saw it first.
        let agreed = forward.agreed.merging(back.agreed) { first, _ in first }
            .filter { !conflicts.contains($0.key) }
        return Planned(pair: pair, actions: actions, agreed: agreed, report: report)
    }

    private struct Direction {
        var actions: [Action]
        var conflicts: [String]
        var agreed: [String: String] = [:]
    }

    /// `nil` means every host (`allHosts`). Otherwise the alias the owner
    /// picked, plus its SSH `HostName` when the config is given.
    private static func matchingHosts(
        _ wanted: String,
        sshConfig: URL?,
        fileManager: FileManager) -> Set<String>?
    {
        if wanted == allHosts { return nil }
        if wanted == localHost { return [localHost] }
        guard let sshConfig else { return [wanted] }
        return SSHConfig.names(matching: wanted, in: SSHConfig.hosts(config: sshConfig, fileManager: fileManager))
    }

    private static func actions(
        from source: Index,
        to destination: Index,
        destination folder: URL,
        matching: Set<String>?,
        baselines: [String: String]) -> Direction
    {
        var actions: [Action] = []
        var conflicts: [String] = []
        var agreed: [String: String] = [:]
        for (sid, object) in source.records.sorted(by: { $0.key < $1.key }) {
            guard let entryHost = entryHost(object), matching.map({ $0.contains(entryHost) }) ?? true
            else { continue }
            if entryHost != localHost, (object["sshRemoteTranscriptPath"] as? String ?? "").isEmpty { continue }
            guard let cli = object["cliSessionId"] as? String, !cli.isEmpty else { continue }
            let bare = sid.hasPrefix("local_") ? String(sid.dropFirst("local_".count)) : sid
            if !source.deleted.isDisjoint(with: [sid, bare, cli]) || !destination.deleted.isDisjoint(with: [sid, bare, cli]) {
                continue
            }
            let mark = pointer(object)
            if destination.records[sid] == nil {
                if let ident = identity(object), destination.identities.contains(ident) { continue }
                actions.append(Action(kind: .create, sid: sid, destination: folder, object: cleaned(object), pointer: mark))
                continue
            }
            let existing = destination.records[sid] ?? [:]
            let there = pointer(existing)
            if there == mark {
                agreed[sid] = mark
                continue
            }
            guard let base = baselines[sid] else {
                conflicts.append(sid)
                continue
            }
            let sourceChanged = mark != base
            let destinationChanged = there != base
            if sourceChanged && !destinationChanged {
                if sshIdentity(object) != sshIdentity(existing) {
                    conflicts.append(sid)
                    continue
                }
                actions.append(Action(
                    kind: .updatePointer,
                    sid: sid,
                    destination: folder,
                    object: merged(existing, with: object),
                    pointer: mark))
            } else if sourceChanged && destinationChanged {
                conflicts.append(sid)
            }
        }
        return Direction(actions: actions, conflicts: conflicts, agreed: agreed)
    }

    // MARK: Indexes

    private struct Index {
        var records: [String: [String: Any]]
        var identities: Set<String>
        var deleted: Set<String>
        var problems: [String]
    }

    private static func scan(_ folder: URL, _ fileManager: FileManager) -> Index {
        var index = Index(records: [:], identities: [], deleted: [], problems: [])
        let names = (try? fileManager.contentsOfDirectory(atPath: folder.path)) ?? []
        for name in names where name.hasPrefix("deleted_") {
            var raw = String(name.dropFirst("deleted_".count))
            index.deleted.insert(raw)
            if raw.hasSuffix(".json") {
                raw.removeLast(5)
                index.deleted.insert(raw)
            }
        }
        for url in entryFiles(in: folder, fileManager) {
            let name = url.lastPathComponent
            guard let data = try? Data(contentsOf: url),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            else {
                index.problems.append(name)
                continue
            }
            let sid = String(name.dropLast(5))
            guard object["sessionId"] as? String == sid else {
                index.problems.append(name)
                continue
            }
            index.records[sid] = object
            if let ident = identity(object) { index.identities.insert(ident) }
        }
        return index
    }

    /// The two lists to sync. With none given: the busiest official list and
    /// the busiest third-party list, the pairing this started with. A side
    /// with no entries yet still counts — it is where the first entry goes.
    private static func pair(first: URL?, second: URL?, fileManager: FileManager) -> Pair? {
        if let first, let second {
            return Pair(first: first, second: second)
        }
        let lists = sessionLists(fileManager: fileManager).filter { !$0.isLeftover }
        let busiest = { (thirdParty: Bool) -> URL? in
            let side = lists.filter { $0.thirdParty == thirdParty }
            return (side.filter { $0.entries > 0 }.max { $0.entries < $1.entries } ?? side.first)?.url
        }
        guard let official = busiest(false), let third = busiest(true) else { return nil }
        return Pair(first: official, second: third)
    }

    /// Only this one key is read; the file also holds the app's token cache.
    private static func signedInAccount(in data: URL) -> String? {
        guard let bytes = try? Data(contentsOf: data.appendingPathComponent("config.json")),
              let object = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any],
              let account = object["lastKnownAccountUuid"] as? String, !account.isEmpty
        else { return nil }
        return account
    }

    private static func children(of url: URL, _ fileManager: FileManager) -> [URL] {
        let items = (try? fileManager.contentsOfDirectory(
            at: url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        return items.filter { isDirectory($0, fileManager) }.sorted { $0.path < $1.path }
    }

    private static func entryFiles(in folder: URL, _ fileManager: FileManager) -> [URL] {
        let names = (try? fileManager.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.sorted()
            .filter { $0.hasPrefix("local_") && $0.hasSuffix(".json") }
            .map { folder.appendingPathComponent($0) }
            .filter { !isDirectory($0, fileManager) && fileManager.fileExists(atPath: $0.path) }
    }

    private static func isDirectory(_ url: URL, _ fileManager: FileManager) -> Bool {
        var isDir: ObjCBool = false
        return fileManager.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
    }

    // MARK: Records

    private static func sshHost(_ object: [String: Any]) -> String? {
        (object["sshConfig"] as? [String: Any])?["sshHost"] as? String
    }

    /// The SSH host an entry runs on, or `localHost` for one on this Mac.
    /// Nil for an entry with no session to resume.
    private static func entryHost(_ object: [String: Any]) -> String? {
        if let host = sshHost(object), !host.isEmpty { return host }
        guard object["sshConfig"] == nil,
              let cli = object["cliSessionId"] as? String, !cli.isEmpty,
              let cwd = object["cwd"] as? String, !cwd.isEmpty
        else { return nil }
        return localHost
    }

    private static func pointer(_ object: [String: Any]) -> String {
        var values: [String: Any] = [:]
        for key in pointerKeys {
            values[key] = object[key] ?? NSNull()
        }
        values["sshConfig"] = sshFields(object)
        return canonical(values)
    }

    private static func identity(_ object: [String: Any]) -> String? {
        guard let cli = object["cliSessionId"] as? String, !cli.isEmpty else { return nil }
        return canonical([cli, sshFields(object)])
    }

    private static func sshIdentity(_ object: [String: Any]) -> String {
        canonical(sshFields(object))
    }

    private static func sshFields(_ object: [String: Any]) -> [String: Any] {
        var ssh: [String: Any] = [:]
        if let config = object["sshConfig"] as? [String: Any] {
            for key in sshKeys where config[key] != nil { ssh[key] = config[key] }
        }
        return ssh
    }

    private static func cleaned(_ object: [String: Any]) -> [String: Any] {
        object.filter { key, _ in
            !drop.contains(key) && !key.hasPrefix("remoteControl")
        }
    }

    private static func merged(_ destination: [String: Any], with source: [String: Any]) -> [String: Any] {
        var result = destination
        for key in pointerKeys {
            if let value = source[key] { result[key] = value } else { result.removeValue(forKey: key) }
        }
        if let ssh = source["sshConfig"] { result["sshConfig"] = ssh } else { result.removeValue(forKey: "sshConfig") }
        for key in ["sshRemoteProcessId", "error", "errorAt", "errorCategory", "errorRows", "priorErrorMark"] {
            result.removeValue(forKey: key)
        }
        return result
    }

    // MARK: State and files

    private struct State {
        var pair: String
        var baseline: [String: String]
        var object: [String: Any] {
            ["pair": pair, "baseline": baseline]
        }
    }

    private static func stateFolder(_ fileManager: FileManager) -> URL {
        fileManager.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/QuotaBar/claude-session-sync", isDirectory: true)
    }

    /// One baseline file per pair of lists, so syncing A–B does not forget B–C.
    private static func stateFile(for pair: Pair, _ fileManager: FileManager) -> URL {
        let digest = SHA256.hash(data: Data(pair.signature.utf8))
        let name = digest.prefix(8).map { String(format: "%02x", $0) }.joined()
        return stateFolder(fileManager).appendingPathComponent("pair-\(name).json")
    }

    private static func loadState(_ url: URL, pair: Pair, fileManager: FileManager) -> State {
        let signature = pair.signature
        if let baseline = baseline(at: url, matching: [signature]) {
            return State(pair: signature, baseline: baseline)
        }
        // The single file the official–third-party sync kept before lists could be picked.
        let legacy = stateFolder(fileManager).appendingPathComponent("state.json")
        let older = [canonical([pair.first.path, pair.second.path]), canonical([pair.second.path, pair.first.path])]
        if url != legacy, let baseline = baseline(at: legacy, matching: older) {
            return State(pair: signature, baseline: baseline)
        }
        return State(pair: signature, baseline: [:])
    }

    private static func baseline(at url: URL, matching signatures: [String]) -> [String: String]? {
        guard let data = try? Data(contentsOf: url),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let stored = object["pair"] as? String, signatures.contains(stored),
              let baseline = object["baseline"] as? [String: String]
        else { return nil }
        return baseline
    }

    private static func encode(_ object: Any) throws -> Data {
        guard JSONSerialization.isValidJSONObject(object) else { throw Failure.unreadable("json") }
        let data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
        return data + Data("\n".utf8)
    }

    private static func atomicWrite(_ data: Data, to url: URL, fileManager: FileManager) throws {
        try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let temporary = url.deletingLastPathComponent().appendingPathComponent(".session-sync-\(UUID().uuidString)")
        try data.write(to: temporary, options: .atomic)
        try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: temporary.path)
        if fileManager.fileExists(atPath: url.path) {
            // One step: remove-then-move left a gap in which a crash lost the entry.
            _ = try fileManager.replaceItemAt(url, withItemAt: temporary)
        } else {
            try fileManager.moveItem(at: temporary, to: url)
        }
    }

    /// Stable JSON, keys sorted, so two pointer readings compare as text.
    private static func canonical(_ value: Any) -> String {
        if value is NSNull { return "null" }
        if let text = value as? String { return jsonString(text) }
        if let number = value as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                return number.boolValue ? "true" : "false"
            }
            return number.stringValue
        }
        if let array = value as? [Any] {
            return "[" + array.map(canonical).joined(separator: ",") + "]"
        }
        if let object = value as? [String: Any] {
            let body = object.keys.sorted().map { jsonString($0) + ":" + canonical(object[$0]!) }.joined(separator: ",")
            return "{" + body + "}"
        }
        return "null"
    }

    private static func jsonString(_ text: String) -> String {
        var out = "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default: out.unicodeScalars.append(scalar)
            }
        }
        out += "\""
        return out
    }
}
