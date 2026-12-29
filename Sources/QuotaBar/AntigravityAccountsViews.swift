import SwiftUI
import QuotaCore

// MARK: - On the Antigravity card

/// Under the Antigravity card's arrow: every kept account, the signed-in one
/// first, each with what its tightest model group has left, and a switch for
/// the others. Then the conversations, which every account shares. Until an
/// account is kept, one line offers to keep the signed-in one.
struct AntigravityAccountsSection: View {
    @ObservedObject var store: UsageStore
    @ObservedObject var accounts: AntigravityAccountsModel
    var compact = false

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 6 : 8) {
            HStack {
                Text(L10n.t("Accounts", "账号"))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.primary)
                Spacer()
                if accounts.activeID != nil, !accounts.isActiveSaved {
                    Pressable(action: { store.saveCurrentAntigravityAccount() }) {
                        Text(L10n.t("Save current", "保存当前账号"))
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Color.primary.opacity(0.9))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Color.primary.opacity(0.12)))
                    }
                    .disabled(accounts.working)
                    .help(L10n.t(
                        "Keep this sign-in in QuotaBar so you can switch back to it without signing in again.",
                        "把这个登录保存在 QuotaBar 里，以后切回来不用重新登录。"))
                }
            }
            if let active = activeAccount {
                row(active, active: true)
            }
            ForEach(accounts.others) { account in
                row(account, active: false)
            }
            if accounts.conversations > 0 {
                Text(L10n.t(
                    "\(accounts.conversations) conversations, shared by every account: switching keeps them.",
                    "\(accounts.conversations) 个会话，所有账号共用：切换账号后会话照常可用。"))
                    .font(.system(size: 10))
                    .foregroundStyle(Color.primary.opacity(0.5))
            }
            if let notice = store.antigravitySwitchNotice {
                Text(notice)
                    .font(.system(size: 10))
                    .foregroundStyle(Color.primary.opacity(0.6))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .task { await accounts.readOthers() }
    }

    private var activeAccount: AntigravityAccount? {
        guard let id = accounts.activeID else { return nil }
        if let kept = accounts.saved.first(where: { $0.id == id }) { return kept }
        return AntigravityAccount(id: id, email: accounts.activeEmail ?? id,
                                  plan: store.states[.antigravity]?.snapshot?.planName, savedAt: .now)
    }

    private func row(_ account: AntigravityAccount, active: Bool) -> some View {
        let accent = Color(hex: ProviderID.antigravity.accentHex)
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Circle()
                    .fill(active ? accent : Color.primary.opacity(0.22))
                    .frame(width: 6, height: 6)
                Text(accounts.label(account, masked: store.isPrivacyMasked))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(Color.primary.opacity(active ? 0.95 : 0.72))
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let plan = account.plan, !plan.isEmpty {
                    Text(plan.uppercased())
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .foregroundStyle(Color.primary.opacity(0.55))
                }
                Spacer(minLength: 6)
                if active {
                    Text(L10n.t("In use", "使用中"))
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(accent)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(accent.opacity(0.16)))
                } else {
                    Pressable(action: { store.switchAntigravityAccount(account.id) }) {
                        Text(L10n.t("Switch", "切换"))
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Color.primary.opacity(0.9))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Color.primary.opacity(0.12)))
                    }
                    .disabled(accounts.working)
                    .help(L10n.t(
                        "Sign Antigravity in as this account. Its agent restarts with it; a reply being written is cut off. Conversations stay.",
                        "让 Antigravity 改用这个账号。它的智能体会用新账号重启，正在生成的回复会中断；会话记录不受影响。"))
                }
            }
            Group {
                if let line = statusLine(account, active: active) {
                    Text(line).foregroundStyle(Color.primary.opacity(0.55))
                } else if !active {
                    Text(L10n.t(
                        "Switch to read this account. Its quota is whatever agy or the open app reports after the switch.",
                        "切换过去才能看到这个账号的额度。切换后由 agy 或正在运行的应用来读。"))
                        .foregroundStyle(Color.primary.opacity(0.45))
                }
            }
            .font(.system(size: 10))
            .lineLimit(2)
            .padding(.leading, 12)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(active ? accent.opacity(0.12) : Color.primary.opacity(0.045)))
    }

    /// The tightest model group and when it resets: "Claude 剩余 40% · 3小时后重置".
    private func statusLine(_ account: AntigravityAccount, active: Bool) -> String? {
        let snapshot = active ? store.states[.antigravity]?.snapshot : accounts.readings[account.id]?.snapshot
        guard let snapshot,
              let tightest = snapshot.windows.filter({ $0.usedPercent != nil }).max(by: { $0.usedPercent! < $1.usedPercent! }),
              let used = tightest.usedPercent
        else { return nil }
        let shown = store.meterMode.shownPercent(fromUsed: used)
        let name = tightest.shortLabel ?? tightest.title
        var line = store.meterMode == .used
            ? L10n.t("\(name) \(QuotaFormat.percent(shown)) used", "\(name) 已用 \(QuotaFormat.percent(shown))")
            : L10n.t("\(name) \(QuotaFormat.percent(shown)) left", "\(name) 剩余 \(QuotaFormat.percent(shown))")
        if let resetsAt = tightest.resetsAt { line += " · " + store.resetText(resetsAt) }
        return line
    }
}

// MARK: - In the card's right-click menu

struct AntigravityAccountsMenu: View {
    @ObservedObject var store: UsageStore
    @ObservedObject var accounts: AntigravityAccountsModel

    var body: some View {
        Menu(L10n.t("Antigravity Accounts", "Antigravity 账号")) {
            ForEach(accounts.saved) { account in
                Toggle(accounts.label(account, masked: store.isPrivacyMasked), isOn: Binding(
                    get: { accounts.activeID == account.id },
                    set: { on in if on { store.switchAntigravityAccount(account.id) } }))
                    .disabled(accounts.working)
            }
            if !accounts.saved.isEmpty { Divider() }
            Button(accounts.isActiveSaved
                ? L10n.t("Update the Saved Copy of This Account", "更新当前账号的保存副本")
                : L10n.t("Save Current Account", "保存当前账号")) { store.saveCurrentAntigravityAccount() }
                .disabled(accounts.activeID == nil || accounts.working)
        }
        .task { await accounts.reload() }
    }
}

// MARK: - In Settings

struct AntigravityAccountsSettings: View {
    @ObservedObject var store: UsageStore
    @ObservedObject var accounts: AntigravityAccountsModel

    var body: some View {
        VStack(alignment: .leading, spacing: Design.space2) {
            ForEach(accounts.saved) { account in
                HStack(spacing: Design.space2) {
                    Text(account.email)
                        .font(.system(size: 12, design: .monospaced))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let plan = account.plan {
                        Text(plan).font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: Design.space2)
                    if accounts.activeID == account.id {
                        Text(L10n.t("In use", "使用中"))
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                    } else {
                        Button(L10n.t("Switch", "切换")) { store.switchAntigravityAccount(account.id) }
                            .glassAction(compact: true)
                            .disabled(accounts.working)
                    }
                    Button(L10n.t("Remove", "移除")) { store.removeAntigravityAccount(account.id) }
                        .glassAction(compact: true)
                        .disabled(accounts.working)
                        .help(L10n.t(
                            "Forget this account in QuotaBar. Antigravity keeps it if it is the one signed in.",
                            "在 QuotaBar 里忘掉这个账号。如果它正是 Antigravity 当前登录的账号，Antigravity 那边不受影响。"))
                }
            }
            HStack(spacing: Design.space2) {
                Button(accounts.isActiveSaved
                    ? L10n.t("Update Saved Copy", "更新保存副本")
                    : L10n.t("Save Current Account", "保存当前账号")) { store.saveCurrentAntigravityAccount() }
                    .glassAction(prominent: !accounts.isActiveSaved)
                    .disabled(accounts.activeID == nil || accounts.working)
                if let notice = store.antigravitySwitchNotice {
                    Text(notice)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Text(L10n.t(
                "Sign in to each account in Antigravity, then save it here. Switching rewrites the sign-in Antigravity and agy read, and restarts the agent, keeping the account you leave. QuotaBar does not ask Google with a saved token, so another account's quota appears only after you switch to it. Conversations are shared and stay. Saved sign-ins stay in this Mac's keychain.",
                "在 Antigravity 里依次登录每个账号，登录后在这里保存。切换会改写 Antigravity 和 agy 读取的那份登录，并重启智能体，同时自动保存你离开的那个账号。QuotaBar 不会拿保存的令牌去问 Google，所以另一个账号的额度要切换过去之后才会出现。会话记录所有账号共用，切换后都还在。保存的登录信息只存在这台 Mac 的钥匙串里。"))
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .task { await accounts.reload() }
    }
}
