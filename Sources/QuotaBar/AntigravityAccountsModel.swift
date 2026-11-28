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

    /// Every kept account but the signed-in one, read with its own token.
    func readOthers() async {
        guard !seeded else { return }
        await reload()
        let ids = others.map(\.id)
        guard !ids.isEmpty else {
            readings = [:]
            return
        }
        let vault = vault
        var fresh: [String: Reading] = [:]
        await withTaskGroup(of: (String, Reading).self) { group in
            for id in ids {
                group.addTask {
                    do {
                        let signIn = try await vault.credentials(for: id)
                        let snapshot = try await AntigravityProvider.usage(accessToken: signIn.accessToken)
                        await vault.note(plan: snapshot.planName, for: id)
                        return (id, Reading(snapshot: snapshot))
                    } catch {
                        return (id, Reading(snapshot: nil, error: error.localizedDescription))
                    }
                }
            }
            for await (id, reading) in group {
                var reading = reading
                if reading.snapshot == nil { reading.snapshot = readings[id]?.snapshot }
                fresh[id] = reading
            }
        }
        readings = fresh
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
                antigravitySwitchNotice = reloaded
                    ? L10n.t(
                        "Antigravity now signs in as \(name). Its agent restarted with the new account; your conversations are all still there.",
                        "Antigravity 已切换到 \(name)。它的智能体已用新账号重启，会话记录都还在。")
                    : L10n.t(
                        "Antigravity will sign in as \(name) when you next open it. Conversations are shared by every account.",
                        "下次打开 Antigravity 时会以 \(name) 登录。会话记录所有账号共用。")
                // The new server takes a moment to start.
                try? await Task.sleep(for: .seconds(4))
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
