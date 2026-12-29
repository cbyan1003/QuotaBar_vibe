import SwiftUI
import QuotaCore

/// The Antigravity accounts QuotaBar keeps: which there are, which one the
/// app is signed in as, what each kept one has left, and switching. Laid out
/// like `CodexAccountsModel`; the signed-in account is the Antigravity card
/// itself, and the others stay on this Mac.
@MainActor
final class AntigravityAccountsModel: ObservableObject {
    struct Reading {
        var snapshot: UsageSnapshot?
        var error: String?
    }

    @Published private(set) var saved: [AntigravityAccount] = []
    @Published private(set) var activeID: String?
    @Published private(set) var activeEmail: String?
    @Published private(set) var readings: [String: Reading] = [:]
    @Published private(set) var conversations = 0
    @Published private(set) var working = false

    let vault: AntigravityAccountVault

    init(vault: AntigravityAccountVault = .shared) {
        self.vault = vault
    }

    var others: [AntigravityAccount] { saved.filter { $0.id != activeID } }

    var isActiveSaved: Bool {
        guard let activeID else { return false }
        return saved.contains { $0.id == activeID }
    }

    private var seeded = false

    func reload() async {
        guard !seeded else { return }
        saved = await vault.accounts()
        let current = await vault.current()
        activeID = current?.id
        activeEmail = current?.email
        conversations = await vault.conversationCount()
    }

    /// The list only. Another account's quota is not read from here: that
    /// would send its saved token to Google. Switch to it, and the card
    /// reads whatever `agy` or the open app reports. `plan` is the
    /// subscription the latest reading found for the account in use.
    func readOthers(plan: String? = nil) async {
        if !seeded {
            await reload()
            readings = [:]
        }
        await notePlan(plan)
    }

    /// The saved row keeps the plan it was stored with. A later reading is
    /// the one that knows the subscription, so the list follows it.
    private func notePlan(_ plan: String?) async {
        guard let plan, !plan.isEmpty, let activeID else { return }
        guard saved.first(where: { $0.id == activeID })?.plan != plan else { return }
        await vault.note(plan: plan, for: activeID)
        saved = await vault.accounts()
    }

    @discardableResult
    func saveCurrent(plan: String?) async throws -> AntigravityAccount {
        working = true
        defer { working = false }
        let account = try await vault.saveCurrent(plan: plan)
        await reload()
        return account
    }

    func remove(_ id: String) async {
        await vault.remove(id)
        readings[id] = nil
        await reload()
    }

    /// Whether Antigravity was open, and so has been reloaded.
    func switchTo(_ id: String) async throws -> Bool {
        working = true
        defer { working = false }
        try await vault.switchTo(id)
        let reloaded = await AntigravityAccountVault.reloadAntigravity()
        await reload()
        return reloaded
    }

    func seedForPreview(saved: [AntigravityAccount], activeID: String?, readings: [String: Reading], conversations: Int) {
        seeded = true
        self.saved = saved
        self.activeID = activeID
        self.activeEmail = saved.first { $0.id == activeID }?.email
        self.readings = readings
        self.conversations = conversations
    }

    func label(_ account: AntigravityAccount, masked: Bool) -> String {
        guard !masked else {
            let index = (saved.firstIndex { $0.id == account.id } ?? 0) + 1
            return L10n.t("Account \(index)", "账号 \(index)")
        }
        return account.email
    }
}

// MARK: - Store actions

extension UsageStore {
    func switchAntigravityAccount(_ id: String) {
        Task {
            do {
                let reloaded = try await antigravityAccounts.switchTo(id)
                let name = antigravityAccounts.saved.first { $0.id == id }
                    .map { antigravityAccounts.label($0, masked: isPrivacyMasked) } ?? "Antigravity"
                flashNotice(L10n.t("Switched to \(name)", "已切换到 \(name)"))
                AntigravityProvider.invalidateCLICache()
                antigravitySwitchNotice = reloaded
                    ? L10n.t(
                        "Antigravity now signs in as \(name). Its agent restarted with the new account; your conversations are all still there.",
                        "Antigravity 已切换到 \(name)。它的智能体已用新账号重启，会话记录都还在。")
                    : L10n.t(
                        "Antigravity will sign in as \(name) when you next open it. Conversations are shared by every account.",
                        "下次打开 Antigravity 时会以 \(name) 登录。会话记录所有账号共用。")
                // The new server takes a moment to start. Then it is asked
                // who it is: the sign-in was written, but only the app can
                // say it was taken up.
                try? await Task.sleep(for: .seconds(4))
                if reloaded {
                    var account = await AntigravityProvider.signedInAccount()
                    for _ in 0..<3 where account == nil {
                        try? await Task.sleep(for: .seconds(3))
                        account = await AntigravityProvider.signedInAccount()
                    }
                    if let account, account.lowercased() != id {
                        antigravitySwitchNotice = L10n.t(
                            "Antigravity did not take the switch to \(name) and is still on another account. Quit and reopen it; if that doesn't help, sign in to \(name) there and save it again.",
                            "Antigravity 没有切换到 \(name)，仍在使用另一个账号。先退出并重新打开它；如果还不行，在里面重新登录 \(name) 再保存一次。")
                    }
                }
                refresh(.antigravity)
            } catch {
                antigravitySwitchNotice = error.localizedDescription
            }
        }
    }

    func saveCurrentAntigravityAccount() {
        Task {
            do {
                let plan = states[.antigravity]?.snapshot?.planName
                let account = try await antigravityAccounts.saveCurrent(plan: plan)
                antigravitySwitchNotice = L10n.t("Saved \(antigravityAccounts.label(account, masked: isPrivacyMasked)).",
                                                 "已保存 \(antigravityAccounts.label(account, masked: isPrivacyMasked))。")
            } catch {
                antigravitySwitchNotice = error.localizedDescription
            }
        }
    }

    func removeAntigravityAccount(_ id: String) {
        Task { await antigravityAccounts.remove(id) }
    }
}
