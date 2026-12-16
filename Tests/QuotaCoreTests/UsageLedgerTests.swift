import XCTest
@testable import QuotaCore

final class UsageLedgerTests: XCTestCase {
    private var calendar: Calendar!

    override func setUp() {
        calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    }

    func testMonthsSumEachMonthThroughToday() {
        let june = date(2026, 6, 1)
        let july = date(2026, 7, 15)
        let august = date(2026, 8, 2)
        let later = date(2026, 8, 21)
        let today = date(2026, 8, 20, hour: 12)
        let ledger = UsageLedger(
            year: 2026,
            days: [
                day(june, claude: 100, codex: 50, usd: 1),
                day(july, claude: 10, codex: 0, usd: 2),
                day(date(2025, 7, 1), claude: 999, codex: 0, usd: 9),
                day(august, claude: 7, codex: 3, usd: 3),
                day(later, claude: 40, codex: 0, usd: 4),
            ],
            today: today)

        let months = ledger.months(calendar: calendar)
        XCTAssertEqual(months.map(\.month), Array(1...8))
        XCTAssertEqual(months[0].tokens, 0)
        XCTAssertEqual(months[5].tokens, 150)
        XCTAssertEqual(months[5].activeDays, 1)
        XCTAssertEqual(months[5].usd, 1, accuracy: 0.001)
        XCTAssertEqual(months[5].bySource, [
            UsageMonthSource(source: .claudeCode, tokens: 100),
            UsageMonthSource(source: .codexCLI, tokens: 50),
        ])
        XCTAssertEqual(months[6].tokens, 10)
        XCTAssertEqual(months[7].tokens, 10, "a day after today stays out of August")
        XCTAssertEqual(months[7].usd, 3, accuracy: 0.001)
    }

    func testCompositionKeepsFreshInputApartFromCache() {
        var june = UsageDay(day: date(2026, 6, 2))
        june.input = 40
        june.output = 10
        june.cacheWrite = 5
        june.cacheRead = 60
        june.usd = 2
        var later = UsageDay(day: date(2026, 8, 25))
        later.input = 100
        later.cacheRead = 100
        let ledger = UsageLedger(year: 2026, days: [june, later], today: date(2026, 8, 20))

        let mix = ledger.composition(calendar: calendar)
        XCTAssertEqual(mix.fresh, 40)
        XCTAssertEqual(mix.output, 10)
        XCTAssertEqual(mix.cacheWrite, 5)
        XCTAssertEqual(mix.cacheRead, 60)
        XCTAssertEqual(mix.count(.billable), 50)
        XCTAssertEqual(mix.count(.cache), 65)
        XCTAssertEqual(mix.count(.all), 115)
        XCTAssertEqual(mix.usd, 2, accuracy: 0.001)

        let juneMonth = ledger.months(calendar: calendar)[5]
        XCTAssertEqual(juneMonth.count(.billable), 50)
        XCTAssertEqual(juneMonth.count(.cache), 65)
    }

    func testTheEffortLevelComesOffWhereverItSits() {
        XCTAssertEqual(UsageLedger.baseModel("antigravity/claude-opus-5-5-xhigh"), "antigravity/claude-opus-5-5")
        XCTAssertEqual(UsageLedger.baseModel("gpt-5"), "gpt-5")
        XCTAssertEqual(UsageLedger.baseModel("grok-4.7-xhigh-fast"), "grok-4.7-fast")
        XCTAssertEqual(UsageLedger.baseModel("gpt-5.6-sol-low-fast"), "gpt-5.6-sol-fast")
        XCTAssertEqual(UsageLedger.baseModel("claude-4.6-opus-high-thinking"), "claude-4.6-opus-thinking")
        XCTAssertEqual(UsageLedger.baseModel("kimi-k3-max"), "kimi-k3")
        XCTAssertEqual(UsageLedger.baseModel("composer-2.5-fast"), "composer-2.5-fast")
        XCTAssertEqual(UsageLedger.baseModel("high"), "high")
    }

    func testAFoldedRowCoversItsEffortLevelsUnderOneCLIOnly() {
        var day = UsageDay(day: date(2026, 6, 2))
        day.models = [
            .cursor: ["claude-opus-5-5-high": 5, "claude-opus-5-5": 2, "grok-4.7-xhigh": 7, "grok-4.7-high-fast": 4],
            .claudeCode: ["claude-opus-5-5": 10],
        ]
        let ledger = UsageLedger(year: 2026, days: [day], today: date(2026, 6, 3))

        let folded = ModelKey(name: "claude-opus-5-5", source: .cursor, folded: true)
        let plain = ModelKey(name: "claude-opus-5-5", source: .cursor, folded: false)
        XCTAssertEqual(day.tokens(in: .model(folded)), 7)
        XCTAssertEqual(day.tokens(in: .model(plain)), 2)
        XCTAssertEqual(day.tokens(in: .model(ModelKey(name: "claude-opus-5-5", source: .claudeCode, folded: true))), 10)

        let rows = ledger.models(folded: true)
        XCTAssertEqual(rows.map(\.key.name), ["claude-opus-5-5", "claude-opus-5-5", "grok-4.7", "grok-4.7-fast"])
        XCTAssertEqual(rows.map(\.key.source), [.claudeCode, .cursor, .cursor, .cursor])
        XCTAssertEqual(rows.map(\.tokens), [10, 7, 7, 4])
        XCTAssertEqual(ledger.models(within: .cursor).count, 4)
    }

    func testAFutureYearHasNoMonths() {
        let ledger = UsageLedger(year: 2027, days: [day(date(2027, 1, 1), claude: 5, codex: 0, usd: 0)], today: date(2026, 8, 1))
        XCTAssertTrue(ledger.months(calendar: calendar).isEmpty)
    }

    private func date(_ year: Int, _ month: Int, _ day: Int, hour: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    private func day(_ date: Date, claude: Int, codex: Int, usd: Double) -> UsageDay {
        var day = UsageDay(day: date)
        if claude > 0 { day.bySource[.claudeCode] = claude }
        if codex > 0 { day.bySource[.codexCLI] = codex }
        day.usd = usd
        return day
    }
}
