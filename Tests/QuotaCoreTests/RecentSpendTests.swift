import XCTest
@testable import QuotaCore

final class RecentSpendTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_787_760_000)

    func testAWindowSumsFromTheSlotItOpenedIn() {
        var spend = RecentSpend(scannedAt: now)
        // Before the window, in the slot it opened in, inside it, and from another CLI.
        spend.add(usd: 9, tokens: 900, billable: 90, at: now.addingTimeInterval(-4 * 3_600), source: .claudeCode)
        spend.add(usd: 1, tokens: 100, billable: 10, at: now.addingTimeInterval(-3 * 3_600 + 60), source: .claudeCode)
        spend.add(usd: 2, tokens: 200, billable: 20, at: now.addingTimeInterval(-600), source: .claudeCode)
        spend.add(usd: 5, tokens: 500, billable: 50, at: now.addingTimeInterval(-600), source: .codexCLI)

        let window = UsageWindow(
            title: "5h", usedPercent: 25, resetsAt: now.addingTimeInterval(2 * 3_600 - 60), windowSeconds: 18_000)
        let result = spend.spend(in: window, source: .claudeCode, now: now)

        XCTAssertEqual(result?.spent.usd ?? 0, 3, accuracy: 0.0001)
        XCTAssertEqual(result?.spent.tokens, 300)
        XCTAssertEqual(result?.spent.billableTokens, 30)
        XCTAssertEqual(result?.estimatedFullUSD ?? 0, 12, accuracy: 0.0001)
    }

    func testNoEstimateFromASliverOfTheWindow() {
        let spent = RecentSpend.Slot(usd: 1, tokens: 10)
        XCTAssertNil(WindowSpend(openedAt: now, spent: spent, usedPercent: 2).estimatedFullUSD)
        XCTAssertNil(WindowSpend(openedAt: now, spent: RecentSpend.Slot(), usedPercent: 40).estimatedFullUSD)
        XCTAssertEqual(WindowSpend(openedAt: now, spent: spent, usedPercent: 5).estimatedFullUSD ?? 0, 20, accuracy: 0.0001)
    }

    func testWindowsItCannotCoverAreLeftOut() {
        let spend = RecentSpend(scannedAt: now)
        let reset = UsageWindow(title: "5h", usedPercent: 10, resetsAt: now.addingTimeInterval(-60), windowSeconds: 18_000)
        let cycle = UsageWindow(title: "Month", usedPercent: 10, resetsAt: now.addingTimeInterval(86_400))
        let long = UsageWindow(title: "30d", usedPercent: 10, resetsAt: now.addingTimeInterval(86_400), windowSeconds: 30 * 86_400)
        let scoped = UsageWindow(
            title: "7d · Fable", usedPercent: 10, resetsAt: now.addingTimeInterval(86_400), windowSeconds: 604_800, scope: "Fable")
        for window in [reset, cycle, long, scoped] {
            XCTAssertNil(spend.spend(in: window, source: .claudeCode, now: now), window.title)
        }
    }
}
