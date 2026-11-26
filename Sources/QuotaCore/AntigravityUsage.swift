import Foundation

// MARK: - Antigravity (its own conversation databases, read locally)

/// Token counts from the conversations Antigravity keeps on this Mac.
///
/// Each conversation is a SQLite file in `~/.gemini/antigravity/conversations`.
/// Its `gen_metadata` table holds one protobuf row per model call, with the
/// model and the call's token counts; its `steps` table holds the time of each
/// step, and a call names the step it ended on. Only those numbers, the model
/// name and the workspace folder are read — never a message.
///
/// The protobuf has no published schema. The fields below were matched
/// against 462 calls from Antigravity 2.34.0 on 2026-11-22; see `calls`.
public enum AntigravityUsage {
    public struct Call: Equatable, Sendable {
        public var timestamp: Date
        public var model: String
        /// Prompt tokens not served from the cache.
        public var input: Int
        public var output: Int
        public var cacheRead: Int
        public var conversation: String
        /// The row in `gen_metadata`: with the conversation, one call's identity.
        public var index: Int
        public var workspace: String?
    }

    public static var conversations: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".gemini/antigravity/conversations")
    }

    /// Every call in one conversation file. Calls whose step has no time are
    /// left out: there is no day to put them on.
    ///
    /// The conversation open in Antigravity is in WAL mode, and its newest
    /// calls sit in the `-wal` file until the app checkpoints, which a read
    /// with `immutable=1` does not see. Such a file is read from a private
    /// copy of all three files instead, so Antigravity's own are never
    /// opened for writing, not even to replay the log.
    public static func calls(inDatabase url: URL) -> [Call] {
        let fm = FileManager.default
        let wal = url.path + "-wal"
        guard fm.fileExists(atPath: wal) else { return calls(reading: url, named: url) }
        let copy = fm.temporaryDirectory.appendingPathComponent("quotabar-antigravity-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: copy) }
        let target = copy.appendingPathComponent(url.lastPathComponent)
        do {
            try fm.createDirectory(at: copy, withIntermediateDirectories: true)
            try fm.copyItem(at: url, to: target)
            try fm.copyItem(atPath: wal, toPath: target.path + "-wal")
            if fm.fileExists(atPath: url.path + "-shm") {
                try fm.copyItem(atPath: url.path + "-shm", toPath: target.path + "-shm")
            }
        } catch {
            return calls(reading: url, named: url)
        }
        return calls(reading: target, named: url, replayLog: true)
    }

    private static func calls(reading file: URL, named url: URL, replayLog: Bool = false) -> [Call] {
        let path = file.path
        let rows = { (query: String) in SQLiteRead.blobs(inFile: path, query: query, immutable: !replayLog) }
        let conversation = url.deletingPathExtension().lastPathComponent
        var stepTimes: [Int: Date] = [:]
        for row in rows("SELECT idx, metadata FROM steps") {
            guard let idx = row.int, let blob = row.blob,
                  let seconds = Proto(blob).message(1)?.varint(1)
            else { continue }
            stepTimes[idx] = Date(timeIntervalSince1970: TimeInterval(seconds))
        }
        let workspace = rows("SELECT 0, data FROM trajectory_metadata_blob")
            .first?.blob
            .flatMap { Proto($0).message(1)?.string(1) }
            .flatMap(Self.folder(fromURI:))
        return rows("SELECT idx, data FROM gen_metadata ORDER BY idx").compactMap { row in
            guard let blob = row.blob, let call = Proto(blob).message(1) else { return nil }
            guard let usage = call.message(4) else { return nil }
            let labels = call.messages(20).reduce(into: [String: String]()) { labels, pair in
                if let key = pair.string(1), let value = pair.string(2) { labels[key] = value }
            }
            guard let last = labels["last_step_index"].flatMap(Int.init), let when = stepTimes[last]
            else { return nil }
            // 2: fresh prompt. 5: prompt served from the cache, on top of 2
            // — a median of 130k against 2's 3k. 3: everything generated,
            // thinking (9) plus the answer (10); the two add up to it on
            // every call.
            let input = usage.varint(2) ?? 0
            let output = usage.varint(3) ?? 0
            let cacheRead = usage.varint(5) ?? 0
            guard input + output + cacheRead > 0 else { return nil }
            return Call(
                timestamp: when,
                model: Self.modelID(id: call.string(19), name: call.string(21)),
                input: input,
                output: output,
                cacheRead: cacheRead,
                conversation: conversation,
                index: row.int ?? 0,
                workspace: workspace)
        }
    }

    /// Every model key from Antigravity starts with this. Claude Opus run
    /// through Antigravity and Claude Opus run in Claude Code share an id,
    /// and the ledger keeps one owner per model key; without the prefix one
    /// source's model would be counted as the other's.
    public static let modelPrefix = "antigravity/"

    /// `antigravity/claude-opus-5-5`: the id the call names, with the effort
    /// level Antigravity appends dropped so the price is the listed model's.
    /// A call without an id falls back to its display name, lower-cased and
    /// hyphenated the same way: `Claude Opus 5.5 (Medium)` → `claude-opus-5-5`.
    static func modelID(id: String?, name: String?) -> String {
        if let id, !id.isEmpty {
            return modelPrefix + id.replacingOccurrences(
                of: #"-(low|medium|high|xhigh)$"#, with: "", options: .regularExpression)
        }
        guard let name, !name.isEmpty else { return modelPrefix + "unknown" }
        let base = name.replacingOccurrences(of: #"\s*\([^)]*\)\s*$"#, with: "", options: .regularExpression)
        return modelPrefix + base.lowercased()
            .replacingOccurrences(of: ".", with: "-")
            .replacingOccurrences(of: " ", with: "-")
    }

    /// The id to price: an Antigravity key without its prefix, anything
    /// else as it is.
    public static func priced(_ model: String) -> String {
        model.hasPrefix(modelPrefix) ? String(model.dropFirst(modelPrefix.count)) : model
    }

    /// `file:///Users/me/project` → `/Users/me/project`.
    static func folder(fromURI raw: String) -> String? {
        guard raw.hasPrefix("file://"), let url = URL(string: raw), url.isFileURL else { return nil }
        let path = url.path
        return path.isEmpty ? nil : path
    }
}

// MARK: - Protobuf, as far as these rows need it

/// Reads the wire format just enough to walk to a field by number: varints,
/// nested messages and strings. Anything malformed reads as absent.
struct Proto {
    private enum Value {
        case varint(UInt64)
        case bytes(Data)
    }

    private let fields: [(Int, Value)]

    init(_ data: Data) {
        fields = Self.decode([UInt8](data)) ?? []
    }

    func varint(_ number: Int) -> Int? {
        for (field, value) in fields where field == number {
            if case let .varint(raw) = value { return Int(truncatingIfNeeded: raw) }
        }
        return nil
    }

    func message(_ number: Int) -> Proto? {
        messages(number).first
    }

    func messages(_ number: Int) -> [Proto] {
        fields.compactMap { field, value in
            guard field == number, case let .bytes(data) = value else { return nil }
            let inner = Proto(data)
            return inner.fields.isEmpty ? nil : inner
        }
    }

    func string(_ number: Int) -> String? {
        for (field, value) in fields where field == number {
            if case let .bytes(data) = value, let text = String(data: data, encoding: .utf8), !text.isEmpty {
                return text
            }
        }
        return nil
    }

    private static func decode(_ bytes: [UInt8]) -> [(Int, Value)]? {
        var out: [(Int, Value)] = []
        var index = 0
        func readVarint() -> UInt64? {
            var result: UInt64 = 0
            var shift: UInt64 = 0
            while index < bytes.count, shift < 64 {
                let byte = bytes[index]
                index += 1
                result |= UInt64(byte & 0x7F) << shift
                if byte < 0x80 { return result }
                shift += 7
            }
            return nil
        }
        while index < bytes.count {
            guard let key = readVarint() else { return nil }
            let field = Int(key >> 3)
            guard field > 0 else { return nil }
            switch key & 7 {
            case 0:
                guard let value = readVarint() else { return nil }
                out.append((field, .varint(value)))
            case 1:
                guard index + 8 <= bytes.count else { return nil }
                index += 8
            case 5:
                guard index + 4 <= bytes.count else { return nil }
                index += 4
            case 2:
                guard let length = readVarint(), length <= UInt64(bytes.count - index) else { return nil }
                let end = index + Int(length)
                out.append((field, .bytes(Data(bytes[index..<end]))))
                index = end
            default:
                return nil
            }
        }
        return out
    }
}
