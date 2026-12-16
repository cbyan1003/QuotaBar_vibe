import Foundation

// MARK: - A year of local token traffic, by day, CLI and model

/// One local calendar day's token traffic across every CLI that logs it.
/// Every day of the year is present, so a grid can be drawn straight from
/// the array; the future ones simply hold zeros.
public struct UsageDay: Sendable, Equatable, Identifiable {
    public var day: Date
    /// Tokens including cache reads and writes — what the CLIs themselves
    /// count as "tokens", and what makes two providers comparable.
    public var bySource: [CostSource: Int]
    /// Tokens per model under each CLI. Claude Code and Cursor both log
    /// `claude-sonnet-5-5`, and those are two rows, not one.
    public var models: [CostSource: [String: Int]]
    public var usd: Double
    public var input: Int
    public var output: Int
    public var cacheRead: Int
    public var cacheWrite: Int

    public var id: TimeInterval { day.timeIntervalSince1970 }

    public init(day: Date) {
        self.day = day
        bySource = [:]
        models = [:]
        usd = 0
        input = 0
        output = 0
        cacheRead = 0
        cacheWrite = 0
    }

    public var tokens: Int { bySource.values.reduce(0, +) }

    public func tokens(in scope: LedgerScope) -> Int {
        switch scope {
        case .all: tokens
        case let .source(source): bySource[source] ?? 0
        case let .model(key):
            (models[key.source] ?? [:]).reduce(0) { sum, item in
                sum + (key.matches(item.key) ? item.value : 0)
            }
        }
    }

    mutating func add(model: String, tokens: Int, from source: CostSource) {
        models[source, default: [:]][model, default: 0] += tokens
    }

    /// The CLI with the most tokens that day — the cell's hue.
    public var leadingSource: CostSource? {
        bySource.filter { $0.value > 0 }.max { $0.value < $1.value }?.key
    }

    /// Contributing CLIs, largest first, for the split stripe under a cell.
    public var contributions: [(source: CostSource, tokens: Int)] {
        bySource.filter { $0.value > 0 }
            .sorted { $0.value > $1.value }
            .map { (source: $0.key, tokens: $0.value) }
    }

    mutating func add(_ other: UsageDay) {
        for (source, count) in other.bySource { bySource[source, default: 0] += count }
        for (source, models) in other.models {
            for (model, count) in models { add(model: model, tokens: count, from: source) }
        }
        usd += other.usd
        input += other.input
        output += other.output
        cacheRead += other.cacheRead
        cacheWrite += other.cacheWrite
    }
}

/// What a figure or a grid is filtered to.
public enum LedgerScope: Hashable, Sendable {
    case all
    case source(CostSource)
    case model(ModelKey)

    public var source: CostSource? {
        if case let .source(source) = self { return source }
        return nil
    }
}

/// One row of the model list: a model under one CLI. Folded, `name` is the
/// base model and stands for every effort level logged under it.
public struct ModelKey: Hashable, Sendable {
    public var name: String
    public var source: CostSource
    public var folded: Bool

    public init(name: String, source: CostSource, folded: Bool) {
        self.name = name
        self.source = source
        self.folded = folded
    }

    public func matches(_ model: String) -> Bool {
        folded ? UsageLedger.baseModel(model) == name : model == name
    }
}

/// What a usage chart is counting. Cache is kept apart from fresh input:
/// some CLIs report input already including cache reads, and adding the two
/// would bill every cache hit twice. The ledger's `input` is the fresh part.
public enum UsageMetric: String, CaseIterable, Identifiable, Sendable {
    case all
    case billable
    case cache

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .all: L10n.t("All", "全部")
        case .billable: L10n.t("Excluding cache", "不含缓存")
        case .cache: L10n.t("Cache only", "仅缓存")
        }
    }
}

/// Fresh input, output and the two cache parts, over one span.
public struct UsageComposition: Sendable, Equatable {
    public var fresh: Int = 0
    public var output: Int = 0
    public var cacheWrite: Int = 0
    public var cacheRead: Int = 0
    public var usd: Double = 0

    public var tokens: Int { fresh + output + cacheWrite + cacheRead }
    public var billable: Int { fresh + output }
    public var cache: Int { cacheWrite + cacheRead }

    public func count(_ metric: UsageMetric) -> Int {
        switch metric {
        case .all: tokens
        case .billable: billable
        case .cache: cache
        }
    }

    /// Cache reads as a share of every token. Zero when the span is empty.
    public var cacheReadShare: Double {
        tokens > 0 ? Double(cacheRead) / Double(tokens) : 0
    }
}

/// The spans the volume page sums over.
public enum LedgerPeriod: String, CaseIterable, Sendable, Identifiable {
    case today
    case week
    case month
    case year

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .today: L10n.t("Today", "今天")
        case .week: L10n.t("This week", "本周")
        case .month: L10n.t("This month", "本月")
        case .year: L10n.t("This year", "今年")
        }
    }
}

public struct UsageLedger: Sendable, Equatable {
    public var year: Int
    /// Every local day of `year`, first to last, gaps and future filled.
    public var days: [UsageDay]
    /// Start of the local day the ledger was built on; days after it are
    /// the future and drawn as such.
    public var today: Date
    public var scannedAt: Date
    public var deduplicated: Int

    public init(
        year: Int,
        days: [UsageDay],
        today: Date,
        scannedAt: Date = Date(),
        deduplicated: Int = 0)
    {
        self.year = year
        self.days = days
        self.today = today
        self.scannedAt = scannedAt
        self.deduplicated = deduplicated
    }

    public static let empty = UsageLedger(year: 0, days: [], today: .distantPast, scannedAt: .distantPast)

    public var isEmpty: Bool { days.isEmpty }
    public var hasData: Bool { days.contains { $0.tokens > 0 } }

    // MARK: Year figures

    public func total(_ scope: LedgerScope = .all) -> Int {
        days.reduce(0) { $0 + $1.tokens(in: scope) }
    }

    public func activeDays(_ scope: LedgerScope = .all) -> Int {
        days.filter { $0.tokens(in: scope) > 0 }.count
    }

    /// CLIs that logged anything this year, largest first.
    public var sources: [(source: CostSource, tokens: Int)] {
        var totals: [CostSource: Int] = [:]
        for day in days {
            for (source, count) in day.bySource { totals[source, default: 0] += count }
        }
        return totals.filter { $0.value > 0 }
            .sorted { $0.value > $1.value }
            .map { (source: $0.key, tokens: $0.value) }
    }

    private static let effortLevels: Set<String> = ["none", "minimal", "low", "medium", "high", "xhigh", "max"]
    /// Tags that can follow the effort level and are not part of it: Cursor
    /// logs `grok-4.7-xhigh-fast`, `claude-4.6-opus-high-thinking`. The fast
    /// tier is billed differently, so it keeps its own row.
    private static let trailingTags: Set<String> = ["fast", "thinking"]

    /// `model` without its effort level: `gpt-5-xhigh` → `gpt-5`,
    /// `grok-4.7-xhigh-fast` → `grok-4.7-fast`. The Antigravity prefix stays.
    public static func baseModel(_ model: String) -> String {
        var parts = model.split(separator: "-", omittingEmptySubsequences: false)
        var index = parts.count - 1
        while index > 0, trailingTags.contains(parts[index].lowercased()) { index -= 1 }
        guard index > 0, effortLevels.contains(parts[index].lowercased()) else { return model }
        parts.remove(at: index)
        return parts.joined(separator: "-")
    }

    /// This year through today: fresh input, output, cache write, cache read.
    public func composition(calendar: Calendar = .current) -> UsageComposition {
        var total = UsageComposition()
        guard year > 0 else { return total }
        for day in days where countsTowardYear(day, calendar: calendar) {
            total.fresh += day.input
            total.output += day.output
            total.cacheWrite += day.cacheWrite
            total.cacheRead += day.cacheRead
            total.usd += day.usd
        }
        return total
    }

    /// Models that logged anything, largest first; `within` narrows to one
    /// CLI, and `folded` merges each model's effort levels into one row.
    public func models(
        within source: CostSource? = nil,
        days subset: ArraySlice<UsageDay>? = nil,
        folded: Bool = false) -> [(key: ModelKey, tokens: Int)]
    {
        var totals: [ModelKey: Int] = [:]
        for day in subset ?? days[...] {
            for (owner, models) in day.models where source == nil || owner == source {
                for (model, count) in models {
                    let key = ModelKey(name: folded ? Self.baseModel(model) : model, source: owner, folded: folded)
                    totals[key, default: 0] += count
                }
            }
        }
        return totals.filter { $0.value > 0 }
            .sorted { $0.value == $1.value ? $0.key.name < $1.key.name : $0.value > $1.value }
            .map { (key: $0.key, tokens: $0.value) }
    }

    // MARK: Periods

    /// The days a period covers, up to and including today. The week starts
    /// on the calendar's first weekday, the month and year on the 1st.
    public func days(in period: LedgerPeriod, calendar: Calendar = .current) -> ArraySlice<UsageDay> {
        guard !days.isEmpty else { return [] }
        let start: Date
        switch period {
        case .today: start = today
        case .week:
            start = calendar.dateInterval(of: .weekOfYear, for: today)?.start ?? today
        case .month:
            start = calendar.dateInterval(of: .month, for: today)?.start ?? today
        case .year:
            start = days[0].day
        }
        let lower = days.firstIndex { $0.day >= start } ?? days.endIndex
        let upper = days.firstIndex { $0.day > today } ?? days.endIndex
        return lower < upper ? days[lower..<upper] : []
    }

    private func countsTowardYear(_ day: UsageDay, calendar: Calendar) -> Bool {
        day.day <= today && calendar.component(.year, from: day.day) == year
    }

    /// Everything a period logged, folded into one bucket.
    public func sum(_ period: LedgerPeriod, source: CostSource? = nil, calendar: Calendar = .current) -> UsageDay {
        var out = UsageDay(day: today)
        for day in days(in: period, calendar: calendar) {
            if let source {
                guard let count = day.bySource[source], count > 0 else { continue }
                out.bySource[source, default: 0] += count
                for (model, tokens) in day.models[source] ?? [:] {
                    out.add(model: model, tokens: tokens, from: source)
                }
                // Cost and the in/out split are only kept per day; scale
                // them by the CLI's share, which is exact when one CLI logged
                // the day and a fair split otherwise.
                let share = Double(count) / Double(max(1, day.tokens))
                out.usd += day.usd * share
                out.input += Int(Double(day.input) * share)
                out.output += Int(Double(day.output) * share)
                out.cacheRead += Int(Double(day.cacheRead) * share)
                out.cacheWrite += Int(Double(day.cacheWrite) * share)
            } else {
                out.add(day)
            }
        }
        return out
    }

    /// Each calendar month of `year`, January through the month `today` falls
    /// in. A later month is left out; a month with no traffic stays, so June
    /// still lines up beside July. Days after `today` do not count.
    public func months(calendar: Calendar = .current) -> [UsageMonth] {
        guard year > 0 else { return [] }
        let todayYear = calendar.component(.year, from: today)
        let lastMonth: Int
        if todayYear > year {
            lastMonth = 12
        } else if todayYear == year {
            lastMonth = calendar.component(.month, from: today)
        } else {
            return []
        }
        return (1...lastMonth).map { month in
            var tokens = 0
            var usd = 0.0
            var active = 0
            var fresh = 0
            var output = 0
            var cacheWrite = 0
            var cacheRead = 0
            var bySource: [CostSource: Int] = [:]
            for day in days
            where calendar.component(.year, from: day.day) == year
                && calendar.component(.month, from: day.day) == month
                && day.day <= today
            {
                let count = day.tokens
                if count > 0 { active += 1 }
                tokens += count
                usd += day.usd
                fresh += day.input
                output += day.output
                cacheWrite += day.cacheWrite
                cacheRead += day.cacheRead
                for (source, count) in day.bySource where count > 0 {
                    bySource[source, default: 0] += count
                }
            }
            let split = bySource
                .sorted { $0.value > $1.value }
                .map { UsageMonthSource(source: $0.key, tokens: $0.value) }
            return UsageMonth(
                month: month, tokens: tokens, usd: usd, activeDays: active, bySource: split,
                fresh: fresh, output: output, cacheWrite: cacheWrite, cacheRead: cacheRead)
        }
    }
}

/// One calendar month of the usage ledger.
public struct UsageMonth: Sendable, Equatable, Identifiable {
    public var month: Int
    public var tokens: Int
    public var usd: Double
    public var activeDays: Int
    /// CLIs that logged the month, largest first.
    public var bySource: [UsageMonthSource]
    public var fresh: Int = 0
    public var output: Int = 0
    public var cacheWrite: Int = 0
    public var cacheRead: Int = 0
    public var id: Int { month }

    /// `tokens` is every part. Billable is fresh input plus output. Cache is
    /// the read and the write, which some CLIs otherwise fold into input.
    public func count(_ metric: UsageMetric) -> Int {
        switch metric {
        case .all: tokens
        case .billable: fresh + output
        case .cache: cacheRead + cacheWrite
        }
    }
}

public struct UsageMonthSource: Sendable, Equatable, Hashable {
    public var source: CostSource
    public var tokens: Int

    public init(source: CostSource, tokens: Int) {
        self.source = source
        self.tokens = tokens
    }
}
