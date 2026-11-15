import SwiftUI
import QuotaCore

// MARK: - Model

/// The two session lists to keep in step — two accounts, or official and
/// third-party — as Settings picked them. The menu panel reads the same keys,
/// so both places sync the same pair. With nothing picked: the list used most
/// recently, and the account signed in now in the same mode.
enum ClaudeSessionPair {
    static let firstKey = "bar.quota.claudeSyncFirst"
    static let secondKey = "bar.quota.claudeSyncSecond"

    /// The lists worth offering: leftovers drop out, unless one is a saved pick.
    static func visible(_ lists: [ClaudeSessionSync.SessionList]) -> [ClaudeSessionSync.SessionList] {
        let defaults = UserDefaults.standard
        let saved = [defaults.string(forKey: firstKey), defaults.string(forKey: secondKey)]
        return lists.filter { !$0.isLeftover || saved.contains($0.id) }
    }

    static func resolve(_ all: [ClaudeSessionSync.SessionList])
        -> (first: ClaudeSessionSync.SessionList?, second: ClaudeSessionSync.SessionList?)
    {
        let lists = visible(all)
        let defaults = UserDefaults.standard
        let savedFirst = defaults.string(forKey: firstKey) ?? ""
        let savedSecond = defaults.string(forKey: secondKey) ?? ""
        let first = lists.first { $0.id == savedFirst } ?? lists.first
        let others = lists.filter { $0.id != first?.id }
        let second = others.first { $0.id == savedSecond }
            ?? others.first { $0.signedIn && $0.thirdParty == first?.thirdParty }
            ?? others.first { $0.signedIn }
            ?? others.first
        return (first, second)
    }

    /// What the server pickers show for `host`.
    static func hostName(_ host: String) -> String {
        switch host {
        case ClaudeSessionSync.allHosts: L10n.t("All (servers + this Mac)", "全部（服务器 + 本机）")
        case ClaudeSessionSync.localHost: L10n.t("This Mac", "本机 Mac")
        default: host
        }
    }

    /// `allHosts` only when there is more than one machine to choose from.
    static func pickerOptions(_ hosts: [String]) -> [String] {
        hosts.count > 1 ? [ClaudeSessionSync.allHosts] + hosts : hosts
    }

    /// A saved Host still in `~/.ssh/config`, or `allHosts` / this Mac.
    static func resolvedHost(_ saved: String, in hosts: [String]) -> String {
        if hosts.contains(saved) { return saved }
        if hosts.count > 1 { return ClaudeSessionSync.allHosts }
        return hosts.first ?? ClaudeSessionSync.allHosts
    }

    /// The short name in a list's per-place counts: "host-a", "本机".
    static func placeName(_ host: String) -> String {
        host == ClaudeSessionSync.localHost ? L10n.t("this Mac", "本机") : host
    }

    /// Every place any of `lists` has sessions on: SSH hosts sorted, this Mac last.
    static func places(in lists: [ClaudeSessionSync.SessionList]) -> [String] {
        var names = Set(lists.flatMap { $0.hosts.keys })
        let local = names.remove(ClaudeSessionSync.localHost) != nil
        return names.sorted() + (local ? [ClaudeSessionSync.localHost] : [])
    }
}

/// What the menu panel needs of `ClaudeSessionSync`: which SSH server is
/// chosen, what a sync of it would write, and a way to run it. The disk work
/// happens off the main actor; the panel only ever holds a `Report`.
///
/// The chosen server and the two lists are the ones Settings uses
/// (`hostKey`, `ClaudeSessionPair`), so the two places never disagree.
@MainActor
final class ClaudeSessionSyncModel: ObservableObject {
    static let hostKey = "bar.quota.claudeSyncHost"

    @Published private(set) var hosts: [String] = []
    @Published private(set) var host = ClaudeSessionSync.allHosts
    /// The two lists a sync writes to; nil until found.
    private var first: URL?
    private var second: URL?
    /// What a sync would do now; nil until read, or when the folders are missing.
    @Published private(set) var report: ClaudeSessionSync.Report?
    @Published private(set) var claudeRunning = false
    @Published private(set) var working = false
    /// The last sync's outcome, until the next read.
    @Published private(set) var notice: String?

    /// Nothing to offer on a Mac without two Claude Desktop session lists:
    /// the section stays out of the card. The server list itself comes from
    /// `~/.ssh/config`, and always includes this Mac.
    var isAvailable: Bool { !hosts.isEmpty }

    /// What the server menu offers: every server at once when there is more
    /// than one to choose from.
    var options: [String] { ClaudeSessionPair.pickerOptions(hosts) }

    /// Entries a sync would write.
    var pending: Int { (report?.created ?? 0) + (report?.updated ?? 0) }
    var conflicts: Int { report?.conflicts ?? 0 }
    var canSync: Bool { !working && !claudeRunning && pending > 0 }

    /// Previews and snapshots: sample servers, and no reading or writing of the
    /// real session folders.
    private var seeded = false

    func seedForPreview(host: String, created: Int, updated: Int, conflicts: Int, running: Bool = false) {
        seeded = true
        hosts = [host]
        self.host = host
        claudeRunning = running
        report = ClaudeSessionSync.Report(
            host: host, created: created, updated: updated, conflicts: conflicts, claudeRunning: false)
    }

    func refresh() async {
        guard !seeded else { return }
        let saved = UserDefaults.standard.string(forKey: Self.hostKey) ?? ClaudeSessionSync.allHosts
        let found = await Task.detached { () -> (URL?, URL?, [String]) in
            let pair = ClaudeSessionPair.resolve(ClaudeSessionSync.sessionLists())
            guard let first = pair.first?.url, let second = pair.second?.url else { return (nil, nil, []) }
            return (first, second, ClaudeSessionSync.pickerHosts())
        }.value
        first = found.0
        second = found.1
        hosts = found.2
        host = ClaudeSessionPair.resolvedHost(saved, in: found.2)
        await read()
    }

    func choose(_ picked: String) {
        guard !seeded, picked != host else { return }
        host = picked
        UserDefaults.standard.set(picked, forKey: Self.hostKey)
        notice = nil
        Task { await read() }
    }

    func sync() {
        guard canSync, !seeded, let first, let second else { return }
        let chosen = host
        working = true
        notice = nil
        Task {
            let outcome = await Task.detached { () -> Result<ClaudeSessionSync.Report, Error> in
                Result {
                    try ClaudeSessionSync.apply(
                        host: chosen, first: first, second: second, sshConfig: SSHConfig.defaultConfig)
                }
            }.value
            working = false
            switch outcome {
            case let .success(done):
                notice = done.claudeRunning
                    ? L10n.t("Quit Claude Desktop first. Nothing was written.", "请先退出 Claude Desktop，没有写入。")
                    : L10n.t(
                        "Synced \(done.created + done.updated). Reopen Claude Desktop.",
                        "已同步 \(done.created + done.updated) 条，重新打开 Claude Desktop。")
            case .failure:
                notice = L10n.t("Nothing was written.", "没有写入。")
            }
            await read()
        }
    }

    private func read() async {
        let chosen = host
        guard !chosen.isEmpty, let first, let second else {
            report = nil
            return
        }
        let result = await Task.detached { () -> (ClaudeSessionSync.Report?, Bool) in
            (try? ClaudeSessionSync.preview(
                host: chosen, first: first, second: second, sshConfig: SSHConfig.defaultConfig),
             ClaudeSessionSync.claudeIsRunning())
        }.value
        guard chosen == host else { return }
        report = result.0
        claudeRunning = result.1
    }
}

// MARK: - On the Claude card

/// Under the Claude card's arrow, like the Codex accounts: the server whose
/// sessions are kept in step between the two session lists picked in
/// Settings, what a sync would write, and the button. Nothing on a Mac that
/// has no such sessions.
struct ClaudeSessionSyncSection: View {
    @ObservedObject var model: ClaudeSessionSyncModel
    var compact = false

    var body: some View {
        Group {
            if model.isAvailable {
                VStack(alignment: .leading, spacing: compact ? 6 : 8) {
                    Text(L10n.t("Session sync", "会话同步"))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Color.primary)
                    row
                }
            }
        }
    }

    private var accent: Color { Color(hex: ProviderID.claude.accentHex) }

    private var inSync: Bool { model.report != nil && model.pending == 0 && model.conflicts == 0 }

    private var row: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Circle()
                    .fill(inSync ? Palette.live : (model.report == nil ? Color.primary.opacity(0.22) : Palette.amber))
                    .frame(width: 6, height: 6)
                hostLabel
                Spacer(minLength: 6)
                action
            }
            status
                .font(.system(size: 10))
                .lineLimit(2)
                .padding(.leading, 12)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.primary.opacity(0.045)))
    }

    /// The server's name; a pop-up only when there is more than one to choose.
    @ViewBuilder
    private var hostLabel: some View {
        let label = Text(ClaudeSessionPair.hostName(model.host))
            .font(.system(size: 11, design: .monospaced))
            .foregroundStyle(Color.primary.opacity(0.85))
            .lineLimit(1)
            .truncationMode(.middle)
        if model.options.count > 1 {
            Menu {
                ForEach(model.options, id: \.self) { name in
                    Toggle(ClaudeSessionPair.hostName(name), isOn: Binding(
                        get: { model.host == name },
                        set: { on in if on { model.choose(name) } }))
                }
            } label: {
                label
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
        } else {
            label
        }
    }

    @ViewBuilder
    private var action: some View {
        if model.working {
            ProgressView().controlSize(.small).scaleEffect(0.7).frame(width: 14, height: 14)
        } else if model.pending > 0 {
            Pressable(action: { model.sync() }) {
                Text(L10n.t("Sync \(model.pending)", "同步 \(model.pending) 条"))
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(model.canSync ? accent : Color.primary.opacity(0.4))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(Capsule().fill((model.canSync ? accent : Color.primary).opacity(0.16)))
            }
            .disabled(!model.canSync)
            .help(L10n.t(
                "Copies session entries for the SSH host picked from ~/.ssh/config, this Mac, or all of them between the two session lists picked in Settings. The chat itself is not copied.",
                "在设置里选的两份会话列表之间，补齐从 ~/.ssh/config 选的主机、本机或全部的会话入口，不复制聊天内容。"))
        } else if inSync {
            Text(L10n.t("In sync", "已同步"))
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Palette.live)
                .padding(.horizontal, 8)
                .padding(.vertical, 2)
                .background(Capsule().fill(Palette.live.opacity(0.16)))
        }
    }

    @ViewBuilder
    private var status: some View {
        if let notice = model.notice {
            Text(notice).foregroundStyle(Color.primary.opacity(0.6))
        } else if model.report == nil {
            Text(L10n.t("Reading…", "读取中…")).foregroundStyle(Color.primary.opacity(0.45))
        } else if model.pending > 0, model.claudeRunning {
            Text(L10n.t("Quit Claude Desktop (⌘Q) to sync.", "先用 ⌘Q 退出 Claude Desktop 才能同步。"))
                .foregroundStyle(Palette.amber)
        } else if model.pending > 0 || model.conflicts > 0 {
            Text(counts).foregroundStyle(Color.primary.opacity(0.5))
        }
    }

    private var counts: String {
        let created = model.report?.created ?? 0
        let updated = model.report?.updated ?? 0
        var parts: [String] = []
        if created > 0 { parts.append(L10n.t("\(created) to add", "新增 \(created)")) }
        if updated > 0 { parts.append(L10n.t("\(updated) to update", "更新 \(updated)")) }
        if model.conflicts > 0 { parts.append(L10n.t("\(model.conflicts) kept as conflicts", "冲突 \(model.conflicts) 条保持不动")) }
        return parts.joined(separator: " · ")
    }
}

// MARK: - In the card's right-click menu

/// Sync now, or pick which server to sync.
struct ClaudeSessionSyncMenu: View {
    @ObservedObject var model: ClaudeSessionSyncModel

    var body: some View {
        Menu(L10n.t("Claude Session Sync", "Claude 会话同步")) {
            Button(model.pending > 0
                ? L10n.t("Sync \(model.pending) Sessions Now", "立即同步 \(model.pending) 条会话")
                : L10n.t("Already in Sync", "已同步")) { model.sync() }
                .disabled(!model.canSync)
            if model.claudeRunning && model.pending > 0 {
                Text(L10n.t("Quit Claude Desktop first", "先退出 Claude Desktop"))
            }
            if model.options.count > 1 {
                Divider()
                ForEach(model.options, id: \.self) { name in
                    Toggle(ClaudeSessionPair.hostName(name), isOn: Binding(
                        get: { model.host == name },
                        set: { on in if on { model.choose(name) } }))
                }
            }
        }
        .task { await model.refresh() }
    }
}
