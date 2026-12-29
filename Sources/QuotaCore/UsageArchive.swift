import Foundation

// MARK: - QuotaBar's own record of local token usage

/// One model's traffic on one day under one CLI.
public struct ArchiveEntry: Codable, Equatable, Sendable {
    public var usd: Double = 0
    public var input: Int = 0
    public var output: Int = 0
    public var cacheRead: Int = 0
    public var cacheWrite: Int = 0

    public init(usd: Double = 0, input: Int = 0, output: Int = 0, cacheRead: Int = 0, cacheWrite: Int = 0) {
        self.usd = usd
        self.input = input
        self.output = output
        self.cacheRead = cacheRead
        self.cacheWrite = cacheWrite
    }

    public var allTokens: Int { input + output + cacheRead + cacheWrite }
    public var billableTokens: Int { input + output }

    public func tokens(_ counting: TokenCounting) -> Int {
        counting == .all ? allTokens : billableTokens
    }

    mutating func add(_ other: ArchiveEntry) {
        usd += other.usd
        input += other.input
        output += other.output
        cacheRead += other.cacheRead
        cacheWrite += other.cacheWrite
    }
}

/// Fresh input, output, both cache parts and the estimate, over whatever a
/// usage figure covers: a day, a month, a CLI, a model, a window.
public struct TokenMix: Sendable, Equatable {
    public var input = 0
    public var output = 0
    public var cacheWrite = 0
    public var cacheRead = 0
    public var usd = 0.0

    public init(input: Int = 0, output: Int = 0, cacheWrite: Int = 0, cacheRead: Int = 0, usd: Double = 0) {
        self.input = input
        self.output = output
        self.cacheWrite = cacheWrite
        self.cacheRead = cacheRead
        self.usd = usd
    }

    public var all: Int { input + output + cacheWrite + cacheRead }
    public var billable: Int { input + output }
    public var cache: Int { cacheWrite + cacheRead }
    public var isEmpty: Bool { all == 0 && usd == 0 }

    public func tokens(_ counting: TokenCounting) -> Int {
        counting == .all ? all : billable
    }

    /// How much of the prompt side was served from cache: cache reads over
    /// fresh input plus cache reads. Nil when there was no prompt side.
    public var cacheHitRate: Double? {
        let prompt = input + cacheRead
        return prompt > 0 ? Double(cacheRead) / Double(prompt) : nil
    }

    mutating func add(_ entry: ArchiveEntry) {
        input += entry.input
        output += entry.output
        cacheWrite += entry.cacheWrite
        cacheRead += entry.cacheRead
        usd += entry.usd
    }

    public mutating func add(_ other: TokenMix) {
        input += other.input
        output += other.output
        cacheWrite += other.cacheWrite
        cacheRead += other.cacheRead
        usd += other.usd
    }
}

/// One stretch of the archive, a local day or a month folded from its days,
/// split by CLI and by model. Models are keyed with their effort levels
/// folded, the way the model list shows them.
public struct UsageSlice: Sendable, Equatable, Identifiable {
    public var start: Date
    public var mix = TokenMix()
    public var bySource: [CostSource: TokenMix] = [:]
    public var byModel: [ModelKey: TokenMix] = [:]

    public var id: TimeInterval { start.timeIntervalSince1970 }

    public init(start: Date) {
        self.start = start
    }

    public mutating func add(_ other: UsageSlice) {
        mix.add(other.mix)
        for (source, part) in other.bySource { bySource[source, default: TokenMix()].add(part) }
        for (key, part) in other.byModel { byModel[key, default: TokenMix()].add(part) }
    }

    /// The same slice with only one CLI's traffic in it.
    public func only(_ source: CostSource) -> UsageSlice {
        var out = UsageSlice(start: start)
        out.mix = bySource[source] ?? TokenMix()
        if !out.mix.isEmpty { out.bySource[source] = out.mix }
        out.byModel = byModel.filter { $0.key.source == source }
        return out
    }

    /// Local days grouped into calendar months, in order. A month is there
    /// only when one of `days` falls in it.
    public static func months(_ days: [UsageSlice], calendar: Calendar = .current) -> [UsageSlice] {
        var out: [UsageSlice] = []
        for day in days {
            let start = calendar.dateInterval(of: .month, for: day.start)?.start ?? day.start
            if out.last?.start != start { out.append(UsageSlice(start: start)) }
            out[out.count - 1].add(day)
        }
        return out
    }

    /// Slices folded into one, started at the first.
    public static func folding<S: Sequence>(_ slices: S) -> UsageSlice where S.Element == UsageSlice {
        var out: UsageSlice?
        for slice in slices {
            if out == nil { out = UsageSlice(start: slice.start) }
            out?.add(slice)
        }
        return out ?? UsageSlice(start: .distantPast)
    }

    /// CLIs that logged anything, largest first by `counting`. A tie breaks
    /// on the name, so two equal CLIs do not swap rows between refreshes.
    public func sources(_ counting: TokenCounting) -> [(source: CostSource, mix: TokenMix)] {
        bySource.filter { !$0.value.isEmpty }
            .sorted { lhs, rhs in
                let left = lhs.value.tokens(counting), right = rhs.value.tokens(counting)
                if left != right { return left > right }
                return lhs.key.displayName < rhs.key.displayName
            }
            .map { (source: $0.key, mix: $0.value) }
    }

    /// Models that logged anything, largest first by `counting`.
    public func models(_ counting: TokenCounting) -> [(key: ModelKey, mix: TokenMix)] {
        byModel.filter { !$0.value.isEmpty }
            .sorted { lhs, rhs in
                let left = lhs.value.tokens(counting), right = rhs.value.tokens(counting)
                if left != right { return left > right }
                return lhs.key.name < rhs.key.name
            }
            .map { (key: $0.key, mix: $0.value) }
    }
}

/// Day key ("2026-09-12", local) → CLI raw value → model id → entry.
public typealias ArchiveDays = [String: [String: [String: ArchiveEntry]]]

/// What a stretch of the archive adds up to.
public struct ArchiveSummary: Sendable, Equatable {
    public struct Day: Sendable, Equatable, Identifiable {
        public var day: Date
        public var usd: Double
        public var tokens: Int
        public var id: TimeInterval { day.timeIntervalSince1970 }
    }

    public struct Source: Sendable, Equatable, Identifiable {
        public var source: CostSource
        public var usd: Double
        public var tokens: Int
        public var id: String { source.rawValue }
    }

    public var start: Date
    public var end: Date
    public var usd: Double = 0
    public var tokens: Int = 0
    /// Every day in the range, oldest first, empty days included.
    public var days: [Day] = []
    public var sources: [Source] = []
    public var models: [ModelSpend] = []
    public var activeDays: Int = 0

    public var hasData: Bool { usd > 0 || tokens > 0 }

    /// Running total per day, for the share card's curve.
    public func cumulative(_ metric: KeyPath<Day, Double>) -> [Double] {
        var total = 0.0
        return days.map { total += $0[keyPath: metric]; return total }
    }
}

/// QuotaBar's own record of the tokens the local CLIs logged, after
/// codex-island's usage history: kept in Application Support, merged on every
/// scan, never shrunk. Claude Code prunes old session files; a count taken
/// from the logs alone would quietly fall when it does. Only counts, models,
/// days and dollars are kept — no conversations, no credentials.
public struct UsageArchive: Codable, Equatable, Sendable {
    public var version = 1
    public var days: ArchiveDays = [:]
    /// When the logs were last read, and whether a full read has happened.
    public var lastScan: Date?
    public var fullScanDone = false
    /// The `accountingRevision` the kept figures were counted under; nil
    /// before revisions were recorded.
    public var accountingRevision: Int?

    /// Raised when a CLI's logs start being counted or priced differently.
    /// The next scan reads everything, and for `recountedSources` its figures
    /// replace the kept ones instead of only ever growing them. Revision 2:
    /// Codex fast-tier pricing, and its re-sent snapshots no longer counted twice.
    public static let currentAccountingRevision = 2
    public static let recountedSources: Set<String> = [CostSource.codexCLI.rawValue]

    public var needsRecount: Bool { (accountingRevision ?? 1) < Self.currentAccountingRevision }

    public init() {}

    // MARK: Keys

    private static let keyFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    public static func dayKey(_ date: Date) -> String {
        keyFormatter.string(from: date)
    }

    public static func date(forKey key: String) -> Date? {
        keyFormatter.date(from: key)
    }

    // MARK: Merge

    /// Folds a fresh scan in. Per day, CLI and model the larger of the two
    /// readings wins: a later scan of the same logs only ever grows a count,
    /// so a smaller one means the logs lost something, and the archive keeps
    /// what it had.
    /// `recounting` CLIs take the fresh figure outright wherever the scan
    /// found that day and model.
    public mutating func merge(_ fresh: ArchiveDays, scannedAt: Date, full: Bool, recounting: Set<String> = []) {
        for (day, sources) in fresh {
            for (source, models) in sources {
                for (model, entry) in models {
                    let kept = days[day]?[source]?[model]
                    if kept == nil || entry.allTokens >= kept!.allTokens || recounting.contains(source) {
                        days[day, default: [:]][source, default: [:]][model] = entry
                    }
                }
            }
        }
        lastScan = scannedAt
        if full { fullScanDone = true }
    }

    public var firstDay: Date? {
        days.keys.filter { key in
            days[key]?.values.contains { $0.values.contains { $0.allTokens > 0 || $0.usd > 0 } } ?? false
        }.min().flatMap(Self.date(forKey:))
    }

    /// How far back Cursor's account history should be read.
    ///
    /// The log scan is incremental once a full pass has happened, which would
    /// otherwise hide every Cursor day older than that window the first time
    /// Cursor is added. Until the archive holds any Cursor row, reach back to
    /// the start of last year — far enough for this year's grid and for a
    /// rolling month that crosses New Year. After that, follow the log cutoff.
    public func cursorScanStart(now: Date = Date(), calendar: Calendar = .current) -> Date {
        let year = calendar.component(.year, from: now)
        let floor = calendar.date(from: DateComponents(year: year - 1, month: 1, day: 1))
            ?? now.addingTimeInterval(-400 * 86_400)
        let hasCursor = days.values.contains { $0[CostSource.cursor.rawValue] != nil }
        guard hasCursor, let incremental = incrementalCutoff(calendar: calendar) else { return floor }
        return incremental
    }

    /// How far back Antigravity's conversation files are read: to the start
    /// of last year until the archive holds an Antigravity row, as for
    /// Cursor, so the first pass after this source was added fills in its
    /// history instead of only the last two days.
    public func antigravityScanStart(now: Date = Date(), calendar: Calendar = .current) -> Date {
        let year = calendar.component(.year, from: now)
        let floor = calendar.date(from: DateComponents(year: year - 1, month: 1, day: 1))
            ?? now.addingTimeInterval(-400 * 86_400)
        let has = days.values.contains { $0[CostSource.antigravity.rawValue] != nil }
        guard has, let incremental = incrementalCutoff(calendar: calendar) else { return floor }
        return incremental
    }

    /// Where the next scan should start: two days before the last one, so a
    /// session still being written at the last scan is read in full.
    public func incrementalCutoff(calendar: Calendar = .current) -> Date? {
        guard fullScanDone, let lastScan else { return nil }
        let start = calendar.startOfDay(for: lastScan)
        return calendar.date(byAdding: .day, value: -2, to: start)
    }

    // MARK: Queries

    /// Totals over `start...end` (local days, inclusive).
    public func summary(
        from start: Date,
        to end: Date,
        counting: TokenCounting = .all,
        calendar: Calendar = .current) -> ArchiveSummary
    {
        let first = calendar.startOfDay(for: start)
        let last = calendar.startOfDay(for: end)
        var out = ArchiveSummary(start: first, end: last)
        var perSource: [CostSource: (Double, Int)] = [:]
        var perModel: [String: ModelSpend] = [:]
        var cursor = first
        while cursor <= last {
            let key = Self.dayKey(cursor)
            var usd = 0.0
            var tokens = 0
            var all = ArchiveEntry()
            for (raw, models) in days[key] ?? [:] {
                guard let source = CostSource(rawValue: raw) else { continue }
                for (model, entry) in models {
                    usd += entry.usd
                    tokens += entry.tokens(counting)
                    all.add(entry)
                    let current = perSource[source] ?? (0, 0)
                    perSource[source] = (current.0 + entry.usd, current.1 + entry.tokens(counting))
                    var spend = perModel[model] ?? ModelSpend(model: model, source: source)
                    spend.usd += entry.usd
                    spend.tokens += entry.allTokens
                    spend.billableTokens += entry.billableTokens
                    perModel[model] = spend
                }
            }
            out.days.append(.init(day: cursor, usd: usd, tokens: tokens))
            out.usd += usd
            out.tokens += tokens
            if tokens > 0 || usd > 0 { out.activeDays += 1 }
            guard let next = calendar.date(byAdding: .day, value: 1, to: cursor) else { break }
            cursor = next
        }
        out.sources = perSource.map { .init(source: $0.key, usd: $0.value.0, tokens: $0.value.1) }
            .filter { $0.usd > 0 || $0.tokens > 0 }
            .sorted { $0.usd == $1.usd ? $0.tokens > $1.tokens : $0.usd > $1.usd }
        out.models = perModel.values.filter { $0.usd > 0 || $0.tokens > 0 }
            .sorted { $0.usd == $1.usd ? $0.tokens > $1.tokens : $0.usd > $1.usd }
        return out
    }

    /// The last `count` days per CLI, oldest first, for a provider's trend.
    public func trend(for source: CostSource, days count: Int, counting: TokenCounting = .all, now: Date = Date(), calendar: Calendar = .current) -> [ArchiveSummary.Day] {
        let end = calendar.startOfDay(for: now)
        guard let start = calendar.date(byAdding: .day, value: -(count - 1), to: end) else { return [] }
        var out: [ArchiveSummary.Day] = []
        var cursor = start
        while cursor <= end {
            let models = days[Self.dayKey(cursor)]?[source.rawValue] ?? [:]
            out.append(.init(
                day: cursor,
                usd: models.values.reduce(0) { $0 + $1.usd },
                tokens: models.values.reduce(0) { $0 + $1.tokens(counting) }))
            guard let next = calendar.date(byAdding: .day, value: 1, to: cursor) else { break }
            cursor = next
        }
        return out
    }

    /// Every local day from `start` through `end`, oldest first, quiet days
    /// included, so a chart keeps its axis. A 30-day window that crosses New
    /// Year reads last year's days too, which the year ledger cannot.
    public func usageDays(from start: Date, through end: Date, calendar: Calendar = .current) -> [UsageSlice] {
        var out: [UsageSlice] = []
        var cursor = calendar.startOfDay(for: start)
        let last = calendar.startOfDay(for: end)
        while cursor <= last {
            var slice = UsageSlice(start: cursor)
            for (raw, models) in days[Self.dayKey(cursor)] ?? [:] {
                guard let source = CostSource(rawValue: raw) else { continue }
                for (model, entry) in models {
                    slice.mix.add(entry)
                    slice.bySource[source, default: TokenMix()].add(entry)
                    let key = ModelKey(name: UsageLedger.baseModel(model), source: source, folded: true)
                    slice.byModel[key, default: TokenMix()].add(entry)
                }
            }
            out.append(slice)
            guard let next = calendar.date(byAdding: .day, value: 1, to: cursor) else { break }
            cursor = next
        }
        return out
    }
}

/// The archive on disk. Reads and writes happen off the main actor; the
/// store hands out value copies.
public final class UsageArchiveStore: @unchecked Sendable {
    public static let shared = UsageArchiveStore()

    private let lock = NSLock()
    private let fileURL: URL
    private var archive: UsageArchive
    /// Filled from the same pass over the logs.
    public let projects: ProjectArchiveStore

    public init(fileURL: URL? = nil, projects: ProjectArchiveStore? = nil) {
        let url = fileURL ?? AppSupport.directory.appendingPathComponent("usage-archive.json")
        self.fileURL = url
        self.projects = projects ?? (fileURL == nil
            ? .shared
            : ProjectArchiveStore(fileURL: url.deletingLastPathComponent().appendingPathComponent("project-archive.json")))
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        self.archive = (try? Data(contentsOf: url)).flatMap { try? decoder.decode(UsageArchive.self, from: $0) }
            ?? UsageArchive()
    }

    public var current: UsageArchive {
        lock.lock(); defer { lock.unlock() }
        return archive
    }

    /// Tokens per minute over the last two days, from the latest scan. Kept in
    /// memory only: every launch scans at least that far back again.
    public var recentActivity: ActivityMinutes {
        lock.lock(); defer { lock.unlock() }
        return activity
    }

    private var activity = ActivityMinutes()

    /// Spend per five minutes over the last eight days, from the latest scan.
    /// Memory only, for the same reason as `recentActivity`.
    public var recentSpend: RecentSpend {
        lock.lock(); defer { lock.unlock() }
        return spend
    }

    private var spend = RecentSpend()

    /// Reads the logs — everything the first time, the last few days after —
    /// and folds them in. Slow on a large log tree; call it off the main actor.
    @discardableResult
    public func update(paths: CostPaths = .default, now: Date = Date()) -> UsageArchive {
        let snapshot = current
        // The project archive came later: until it has had its own full read,
        // the scan goes all the way back for it, whatever this archive has.
        let projectCutoff = projects.current.incrementalCutoff() ?? .distantPast
        let imported = Self.importedLogStamp(paths)
        let stampURL = fileURL.deletingLastPathComponent().appendingPathComponent("imported-stamp.txt")
        let seenImport = try? String(contentsOf: stampURL, encoding: .utf8)
        // A new batch of logs from another machine has to be read together
        // with this Mac's own history. An incremental window would keep
        // whichever side happened to be larger and drop the other.
        var cutoff = min(snapshot.incrementalCutoff() ?? .distantPast, projectCutoff)
        if imported != seenImport { cutoff = .distantPast }
        let recount = snapshot.needsRecount
        if recount { cutoff = .distantPast }
        let full = cutoff == .distantPast
        // A 7-day quota window reaches past the incremental two days. After
        // the first pass, unchanged files come from the parse memo.
        let spendFloor = now.addingTimeInterval(-RecentSpend.horizon)
        cutoff = min(cutoff, spendFloor)
        let scan = CostEstimator.archiveScan(
            paths: paths, since: cutoff, now: now,
            cursorSince: min(snapshot.cursorScanStart(now: now), spendFloor),
            antigravitySince: min(snapshot.antigravityScanStart(now: now), spendFloor))
        let recounting = recount ? UsageArchive.recountedSources : []
        projects.merge(scan.projects, infos: scan.projectRefs, scannedAt: now, full: full, recounting: recounting)
        lock.lock()
        archive.merge(scan.days, scannedAt: now, full: full, recounting: recounting)
        archive.accountingRevision = UsageArchive.currentAccountingRevision
        activity = scan.activity
        spend = scan.recentSpend
        let copy = archive
        lock.unlock()
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        if let data = try? encoder.encode(copy) { AppSupport.write(data, to: fileURL) }
        if imported != seenImport {
            try? imported.write(to: stampURL, atomically: true, encoding: .utf8)
        }
        return copy
    }

    /// File count and total bytes of the copied logs. Empty when the folder
    /// is missing, so a machine with no import does not rescan every launch.
    private static func importedLogStamp(_ paths: CostPaths) -> String {
        var count = 0
        var bytes: Int64 = 0
        let roots = paths.extraClaudeProjects + paths.extraCodexSessions
        for root in roots where FileManager.default.fileExists(atPath: root.path) {
            guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.fileSizeKey]) else { continue }
            for case let url as URL in enumerator {
                let name = url.lastPathComponent
                guard name.hasSuffix(".jsonl") else { continue }
                count += 1
                let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
                bytes += Int64(size)
            }
        }
        return "\(count) \(bytes)"
    }
}

// MARK: - The figures the app shows, straight from the archive

extension UsageArchive {
    /// The year-to-date ledger behind the usage pane, the card's back and the
    /// island's usage page — built from the archive in memory, so it is there
    /// the moment any of them opens, instead of after a scan of the logs.
    public func ledger(now: Date = Date(), calendar: Calendar = .current) -> UsageLedger {
        let year = calendar.component(.year, from: now)
        guard let yearStart = calendar.date(from: DateComponents(year: year, month: 1, day: 1)),
              let yearEnd = calendar.date(byAdding: .year, value: 1, to: yearStart)
        else { return .empty }
        var result: [UsageDay] = []
        var cursor = yearStart
        while cursor < yearEnd {
            var day = UsageDay(day: cursor)
            for (raw, models) in days[Self.dayKey(cursor)] ?? [:] {
                guard let source = CostSource(rawValue: raw) else { continue }
                for (model, entry) in models {
                    day.bySource[source, default: 0] += entry.allTokens
                    day.add(model: model, tokens: entry.allTokens, from: source)
                    day.usd += entry.usd
                    day.input += entry.input
                    day.output += entry.output
                    day.cacheRead += entry.cacheRead
                    day.cacheWrite += entry.cacheWrite
                }
            }
            result.append(day)
            guard let next = calendar.date(byAdding: .day, value: 1, to: cursor) else { break }
            cursor = next
        }
        return UsageLedger(
            year: year,
            days: result,
            today: calendar.startOfDay(for: now),
            scannedAt: lastScan ?? now)
    }

    /// Today, yesterday and the trailing window, by CLI and by model — the
    /// spend card's figures — from the archive in memory.
    public func costSummary(lookbackDays: Int = 31, now: Date = Date(), calendar: Calendar = .current) -> CostSummary {
        let today = calendar.startOfDay(for: now)
        guard let windowStart = calendar.date(byAdding: .day, value: -(lookbackDays - 1), to: today),
              let yesterday = calendar.date(byAdding: .day, value: -1, to: today)
        else { return .empty }
        var summary = CostSummary()
        summary.windowDays = lookbackDays
        var periods: [SpendPeriod: SpendBreakdown] = [.today: SpendBreakdown(), .yesterday: SpendBreakdown(), .window: SpendBreakdown()]
        var perModel: [String: Double] = [:]
        var daily: [DailyCost] = []
        var cursor = windowStart
        while cursor <= today {
            var bucket = DailyCost(day: cursor)
            for (raw, models) in days[Self.dayKey(cursor)] ?? [:] {
                guard let source = CostSource(rawValue: raw) else { continue }
                for (model, entry) in models {
                    let tokens = entry.allTokens
                    let billable = entry.billableTokens
                    bucket.usd += entry.usd
                    bucket.tokens += tokens
                    bucket.billableTokens += billable
                    summary.windowUSD += entry.usd
                    summary.windowTokens += tokens
                    summary.windowBySource[source, default: 0] += entry.usd
                    perModel[model, default: 0] += entry.usd
                    periods[.window]?.add(entry.usd, tokens: tokens, billable: billable, model: model, from: source)
                    if cursor == today {
                        summary.todayUSD += entry.usd
                        summary.todayTokens += tokens
                        periods[.today]?.add(entry.usd, tokens: tokens, billable: billable, model: model, from: source)
                    } else if cursor == yesterday {
                        periods[.yesterday]?.add(entry.usd, tokens: tokens, billable: billable, model: model, from: source)
                    }
                }
            }
            daily.append(bucket)
            guard let next = calendar.date(byAdding: .day, value: 1, to: cursor) else { break }
            cursor = next
        }
        summary.periods = periods
        summary.daily = daily
        summary.topModel = perModel.max { $0.value < $1.value }?.key
        return summary
    }
}
