import Darwin
import Foundation

/// Concrete `Host` aliases from OpenSSH config files — `~/.ssh/config` and
/// whatever it `Include`s. Wildcards (`Host *`, `Host *.example`) are skipped;
/// those are defaults, not servers to pick.
public enum SSHConfig {
    public struct Host: Hashable, Sendable, Equatable {
        public var alias: String
        public var hostName: String?

        public init(alias: String, hostName: String? = nil) {
            self.alias = alias
            self.hostName = hostName
        }
    }

    public static var defaultConfig: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".ssh/config")
    }

    /// Aliases in file order, first occurrence kept. Missing files yield `[]`.
    public static func hosts(
        config: URL? = nil,
        fileManager: FileManager = .default) -> [Host]
    {
        let root = config ?? defaultConfig
        var seen = Set<String>()
        var result: [Host] = []
        var visited = Set<String>()
        parse(
            file: root,
            relativeTo: root.deletingLastPathComponent(),
            fileManager: fileManager,
            visited: &visited
        ) { alias, hostName in
            guard seen.insert(alias).inserted else { return }
            result.append(Host(alias: alias, hostName: hostName))
        }
        return result
    }

    /// Every name a picked alias should match: the alias itself, and its
    /// `HostName` when they differ — Claude Desktop may record either.
    public static func names(matching picked: String, in hosts: [Host]) -> Set<String> {
        var names: Set<String> = [picked]
        for host in hosts {
            if host.alias == picked, let hostName = host.hostName, !hostName.isEmpty {
                names.insert(hostName)
            }
            if host.hostName == picked {
                names.insert(host.alias)
            }
        }
        return names
    }

    // MARK: Parse

    private static func parse(
        file: URL,
        relativeTo directory: URL,
        fileManager: FileManager,
        visited: inout Set<String>,
        emit: (String, String?) -> Void)
    {
        let path = file.standardizedFileURL.path
        guard visited.insert(path).inserted else { return }
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return }

        var patterns: [String] = []
        var hostName: String? = nil
        var inMatch = false
        /// Hosts from an `Include` inside the current block. They come after
        /// the block's own aliases, which are only known once the block ends.
        var fromIncludes: [(String, String?)] = []

        func flush() {
            if !inMatch {
                for pattern in patterns where isConcrete(pattern) {
                    emit(pattern, hostName)
                }
            }
            for (alias, name) in fromIncludes { emit(alias, name) }
            patterns = []
            hostName = nil
            inMatch = false
            fromIncludes = []
        }

        for raw in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let tokens = tokens(of: String(raw))
            guard let keyword = tokens.first?.lowercased() else { continue }
            var args = Array(tokens.dropFirst())
            if args.first == "=" { args.removeFirst() }
            switch keyword {
            case "host":
                flush()
                patterns = args
            case "match":
                flush()
                inMatch = true
            case "hostname":
                if !inMatch, let value = args.first, !value.isEmpty { hostName = value }
            case "include":
                for pattern in args {
                    for included in expand(pattern, relativeTo: directory, fileManager: fileManager) {
                        parse(
                            file: included,
                            relativeTo: included.deletingLastPathComponent(),
                            fileManager: fileManager,
                            visited: &visited) { alias, name in fromIncludes.append((alias, name)) }
                    }
                }
            default:
                break
            }
        }
        flush()
    }

    /// A name someone can `ssh` to, not a wildcard or a negated pattern.
    private static func isConcrete(_ pattern: String) -> Bool {
        !pattern.isEmpty
            && !pattern.hasPrefix("!")
            && !pattern.contains("*")
            && !pattern.contains("?")
    }

    private static func tokens(of line: String) -> [String] {
        let line = line.replacingOccurrences(of: "\r", with: "")
        var result: [String] = []
        var current = ""
        var quote: Character?
        func push() {
            guard !current.isEmpty else { return }
            result.append(current)
            current = ""
        }
        for character in line {
            if let mark = quote {
                if character == mark { quote = nil } else { current.append(character) }
                continue
            }
            if character == "#" {
                break
            }
            if character == "\"" || character == "'" {
                quote = character
                continue
            }
            if character.isWhitespace {
                push()
                continue
            }
            current.append(character)
        }
        push()
        if let first = result.first, let eq = first.firstIndex(of: "=") {
            let key = String(first[..<eq])
            let value = String(first[first.index(after: eq)...])
            result[0] = key
            if !value.isEmpty { result.insert(value, at: 1) }
        }
        return result.filter { !$0.isEmpty }
    }

    private static func expand(
        _ pattern: String,
        relativeTo directory: URL,
        fileManager: FileManager) -> [URL]
    {
        var path = pattern
        if path == "~" || path.hasPrefix("~/") {
            path = (path as NSString).expandingTildeInPath
        } else if !path.hasPrefix("/") {
            path = directory.appendingPathComponent(path).path
        }
        if !path.contains("*") && !path.contains("?") {
            let url = URL(fileURLWithPath: path)
            return fileManager.fileExists(atPath: url.path) ? [url] : []
        }
        let folder = URL(fileURLWithPath: path).deletingLastPathComponent()
        let filePattern = URL(fileURLWithPath: path).lastPathComponent
        let names = (try? fileManager.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.sorted()
            .filter { globMatch(filePattern, $0) }
            .map { folder.appendingPathComponent($0) }
            .filter { url in
                var isDir: ObjCBool = false
                return fileManager.fileExists(atPath: url.path, isDirectory: &isDir) && !isDir.boolValue
            }
    }

    private static func globMatch(_ pattern: String, _ name: String) -> Bool {
        fnmatch(pattern, name, 0) == 0
    }
}
