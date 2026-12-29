import SwiftUI
import QuotaCore

// MARK: - Usage pane: a year of tokens, as a grid and as figures

/// Two tabs over one ledger, on the window's own light cards. A black card
/// was tried first, after codex-island, and sat in the pane like a hole; the
/// grid reads just as well on the light surface, GitHub-style, and belongs
/// to the window it is in. What is kept from codex-island: SF Mono figures,
/// hue from the CLI that logged the day, intensity by rank among active days.
struct UsagePane: View {
    @ObservedObject var store: UsageStore
    @State private var tab: Tab

    init(store: UsageStore, tab: Tab = .heatmap) {
        self.store = store
        _tab = State(initialValue: tab)
    }

    enum Tab: Hashable, CaseIterable {
        case heatmap
        case volume

        var label: String {
            switch self {
            case .heatmap: L10n.t("Heatmap", "热力图")
            case .volume: L10n.t("Volume", "数据量")
            }
        }
    }

    var body: some View {
        ResetCalendarCard(store: store)

        HStack {
            GlassSegmented(
                options: Tab.allCases.map { (value: $0, label: $0.label) },
                selection: tab,
                onSelect: { tab = $0 })
            .frame(width: 200)
            if store.logsReady && store.ledger.hasData {
                HelpMark(footnote)
            }
            Button {
                ShareStudio.open(store: store)
            } label: {
                Label(L10n.t("Share usage card", "分享用量卡片"), systemImage: "square.and.arrow.up")
            }
            .glassAction()
            Spacer(minLength: 0)
            if !store.logsReady {
                HStack(spacing: Design.space1 + 2) {
                    ProgressView().controlSize(.mini)
                    Text(L10n.t("Scanning session logs…", "正在扫描会话日志…"))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
        }

        if !store.logsReady || !store.ledger.hasData {
            placeholder
        } else {
            switch tab {
            case .heatmap:
                MonthlyUsageCard(ledger: store.ledger)
                HeatmapCards(ledger: store.ledger)
            case .volume:
                VolumeCards(archive: store.archive)
            }
        }
        Color.clear.frame(height: 0).onAppear { store.wantLedger() }
    }

    private var placeholder: some View {
        Text(!store.logsReady
            ? L10n.t("Reading this year's session logs. The first pass over a large tree takes a while.",
                     "正在读取今年的会话日志。日志很多时，第一次要等一会儿。")
            : L10n.t("Nothing logged yet.", "还没有记录。"))
            .font(.system(size: 13))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, minHeight: 160, alignment: .center)
            .background(RoundedRectangle(cornerRadius: Design.radiusPanel, style: .continuous).fill(Design.surface))
    }

    private var footnote: String {
        let sources = store.ledger.sources.map(\.source.displayName).joined(separator: " / ")
        let scanned = QuotaFormat.age(of: store.ledger.scannedAt)
        return L10n.t(
            "From this Mac's \(sources) records. Tokens include cache reads and writes. Claude Code and Codex are priced at list rates and cannot see what a plan includes; Cursor uses the cost Cursor recorded. \(store.ledger.deduplicated) replayed turns dropped. Scanned \(scanned).",
            "来自本机的 \(sources) 记录。token 含缓存读写。Claude Code 和 Codex 按公开价目估算，看不到套餐内含的部分；Cursor 用的是 Cursor 自己记下的费用。已去重 \(store.ledger.deduplicated) 条回放记录。扫描于\(scanned)。")
    }
}

// MARK: - Shared pieces

/// "37.9" and "B" as two runs, so the unit can sit smaller and dimmer.
private struct TokenFigure {
    let value: String
    let unit: String

    init(_ count: Int) {
        let compact = QuotaFormat.compact(count)
        if let last = compact.last, last.isLetter {
            value = String(compact.dropLast())
            unit = String(last).uppercased()
        } else {
            value = compact
            unit = ""
        }
    }
}

private struct BigFigure: View {
    let count: Int
    var size: CGFloat = 30
    var color: Color = .primary

    var body: some View {
        let figure = TokenFigure(count)
        HStack(alignment: .firstTextBaseline, spacing: 3) {
            Text(figure.value)
                .font(.system(size: size, weight: .semibold, design: .monospaced))
                .foregroundStyle(color)
            if !figure.unit.isEmpty {
                Text(figure.unit)
                    .font(.system(size: size * 0.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(color.opacity(0.6))
            }
        }
        .lineLimit(1)
        .monospacedDigit()
    }
}

private struct SectionLabel: View {
    let text: String

    var body: some View {
        Text(text.uppercased())
            .font(.system(size: 10, weight: .semibold, design: .monospaced))
            .tracking(0.8)
            .foregroundStyle(.secondary)
            .lineLimit(1)
    }
}

private struct Rule: View {
    var body: some View { Divider().opacity(0.4) }
}

private func share(_ part: Int, of total: Int) -> String {
    guard total > 0 else { return "0%" }
    return "\(Int((Double(part) / Double(total) * 100).rounded()))%"
}

private extension CostSource {
    var color: Color { Color(hex: accentHex) }
}

// MARK: - Heatmap

/// A year of days, one cell each, seven to a column. Hue is the CLI that
/// logged most of the day; intensity is the day's rank among active days,
/// so a quiet month is not washed out by one enormous week. Click a chip to
/// narrow the grid to one CLI, a model row to narrow it to one model, a
/// cell to read that day.
private struct HeatmapCards: View {
    let ledger: UsageLedger
    @State private var scope: LedgerScope = .all
    @State private var selectedDay: Date?

    private var selected: UsageDay? {
        guard let selectedDay else { return nil }
        return ledger.days.first { $0.day == selectedDay }
    }

    var body: some View {
        SettingsCard(L10n.t("\(ledger.year) heatmap", "\(ledger.year) 年热力图")) {
            header
            HeatmapGrid(ledger: ledger, scope: scope, selectedDay: $selectedDay)
            if let selected {
                DayDetail(day: selected, ledger: ledger, scope: scope)
            }
        }
        SettingsCard(modelTitle) {
            ModelList(ledger: ledger, scope: $scope, day: selected)
        }
    }

    private var modelTitle: String {
        guard let selected else { return L10n.t("By model", "按模型") }
        return L10n.t("By model · \(QuotaFormat.shortDay(selected.day))", "按模型 · \(QuotaFormat.shortDay(selected.day))")
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .bottom, spacing: Design.space4) {
            VStack(alignment: .leading, spacing: 4) {
                SectionLabel(text: headerLabel)
                BigFigure(count: selected?.tokens(in: scope) ?? ledger.total(scope))
            }
            Text(subline)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .padding(.bottom, 6)
            Spacer(minLength: 0)
            chips
                .padding(.bottom, 6)
        }
    }

    private var headerLabel: String {
        if let selected {
            return DateFormatter.localizedString(from: selected.day, dateStyle: .medium, timeStyle: .none)
        }
        let year = "\(ledger.year) TOKEN"
        switch scope {
        case .all: return year
        case let .source(source): return "\(source.displayName) · \(year)"
        case let .model(key): return "\(key.name) · \(year)"
        }
    }

    private var subline: String {
        if let selected {
            guard selected.tokens > 0 else { return L10n.t("No activity", "没有活动") }
            let leader = selected.contributions.first
            if let leader, Double(leader.tokens) / Double(selected.tokens) >= 0.6 {
                return L10n.t("Mostly \(leader.source.displayName)", "主要是 \(leader.source.displayName)")
            }
            return L10n.t("Mixed use", "混合使用")
        }
        let count = ledger.activeDays(scope)
        return L10n.t("\(count) active days", "\(count) 个活跃日")
    }

    /// One chip per CLI with its share of the year; the selected one is lit.
    private var chips: some View {
        let total = ledger.total()
        return HStack(spacing: Design.space2) {
            ForEach(ledger.sources, id: \.source) { item in
                let on = scope == .source(item.source)
                Button {
                    withAnimation(.easeOut(duration: 0.2)) {
                        scope = on ? .all : .source(item.source)
                    }
                } label: {
                    HStack(spacing: 5) {
                        Circle().fill(item.source.color).frame(width: 6, height: 6)
                        Text("\(item.source.displayName) \(share(item.tokens, of: total))")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(on ? Color.primary : Color.secondary)
                    }
                    .padding(.vertical, 4)
                    .padding(.horizontal, 7)
                    .background(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(on ? item.source.color.opacity(0.16) : Design.surface))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(on
                    ? L10n.t("Show every CLI", "显示全部")
                    : L10n.t("Only \(item.source.displayName)", "只看 \(item.source.displayName)"))
            }
        }
    }
}

/// Ranks active days into six bands by quantile, so intensity reads as
/// "how busy for you" rather than as a fraction of the single busiest day.
private struct IntensityScale {
    private let sorted: [Int]

    init(values: [Int]) {
        sorted = values.filter { $0 > 0 }.sorted()
    }

    func level(_ tokens: Int) -> Int {
        guard tokens > 0, !sorted.isEmpty else { return 0 }
        var low = 0
        var high = sorted.count
        while low < high {
            let mid = (low + high) / 2
            if sorted[mid] <= tokens { low = mid + 1 } else { high = mid }
        }
        switch Double(low) / Double(sorted.count) {
        case ..<0.15: return 1
        case ..<0.35: return 2
        case ..<0.60: return 3
        case ..<0.80: return 4
        case ..<0.93: return 5
        default: return 6
        }
    }

    /// On the light surface the ladder starts higher than codex-island's
    /// does on black: a 16% tint of terracotta on white is nearly white.
    func opacity(_ tokens: Int) -> Double {
        switch level(tokens) {
        case 1: 0.22
        case 2: 0.36
        case 3: 0.5
        case 4: 0.66
        case 5: 0.83
        case 6: 1.0
        default: 0.07
        }
    }
}

private struct HeatmapGrid: View {
    let ledger: UsageLedger
    let scope: LedgerScope
    @Binding var selectedDay: Date?

    private var calendar: Calendar { .current }
    private let spacing: CGFloat = 2

    /// Sunday or Monday first, whichever the calendar says.
    private var gridStart: Date {
        guard let first = ledger.days.first?.day else { return .distantPast }
        let weekday = calendar.component(.weekday, from: first)
        let offset = (weekday - calendar.firstWeekday + 7) % 7
        return calendar.date(byAdding: .day, value: -offset, to: first) ?? first
    }

    private var weekCount: Int {
        guard let last = ledger.days.last?.day else { return 1 }
        let span = calendar.dateComponents([.day], from: gridStart, to: last).day ?? 0
        return span / 7 + 1
    }

    /// Days of the first week that belong to last year.
    private var leadingGap: Int {
        guard let first = ledger.days.first?.day else { return 0 }
        return calendar.dateComponents([.day], from: gridStart, to: first).day ?? 0
    }

    var body: some View {
        let scale = IntensityScale(values: ledger.days.map { $0.tokens(in: scope) })
        GeometryReader { proxy in
            let cell = max(6, min(14, ((proxy.size.width - CGFloat(weekCount - 1) * spacing) / CGFloat(weekCount)).rounded(.down)))
            VStack(alignment: .leading, spacing: 6) {
                monthRail(cell: cell)
                    .frame(height: 12)
                HStack(alignment: .top, spacing: spacing) {
                    ForEach(0..<weekCount, id: \.self) { week in
                        VStack(spacing: spacing) {
                            ForEach(0..<7, id: \.self) { row in
                                let index = week * 7 + row - leadingGap
                                if index >= 0, index < ledger.days.count {
                                    HeatCell(
                                        day: ledger.days[index],
                                        scope: scope,
                                        scale: scale,
                                        size: cell,
                                        isFuture: ledger.days[index].day > ledger.today,
                                        isSelected: selectedDay == ledger.days[index].day)
                                    {
                                        let day = ledger.days[index].day
                                        withAnimation(.easeOut(duration: 0.2)) {
                                            selectedDay = selectedDay == day ? nil : day
                                        }
                                    }
                                } else {
                                    Color.clear.frame(width: cell, height: cell)
                                }
                            }
                        }
                    }
                }
            }
        }
        // GeometryReader takes whatever height it is offered, so the card
        // has to say: the rail, its gap, and seven of the largest cell.
        .frame(height: 12 + 6 + 7 * 14 + 6 * spacing)
    }

    private func monthRail(cell: CGFloat) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach(1...12, id: \.self) { month in
                if let first = calendar.date(from: DateComponents(year: ledger.year, month: month, day: 1)) {
                    let offset = calendar.dateComponents([.day], from: gridStart, to: first).day ?? 0
                    Text(L10n.t(calendar.shortMonthSymbols[month - 1], "\(month)月"))
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .fixedSize()
                        .offset(x: CGFloat(offset / 7) * (cell + spacing))
                }
            }
        }
    }
}

private struct HeatCell: View {
    let day: UsageDay
    let scope: LedgerScope
    let scale: IntensityScale
    let size: CGFloat
    let isFuture: Bool
    let isSelected: Bool
    let onTap: () -> Void

    @State private var hovering = false

    private var tokens: Int { day.tokens(in: scope) }
    private var radius: CGFloat { min(3, size * 0.22) }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        Group {
            if isFuture {
                shape.fill(Color.primary.opacity(0.03))
            } else {
                fill
                    .clipShape(shape)
                    .overlay(shape.strokeBorder(stroke, lineWidth: isSelected ? 1.5 : 1))
                    .onTapGesture(perform: onTap)
                    .onHover { hovering = $0 }
                    .help(help)
            }
        }
        .frame(width: size, height: size)
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private var fill: some View {
        let opacity = tokens > 0 ? scale.opacity(tokens) : 0.07
        if let hue {
            hue.opacity(opacity)
                .overlay(alignment: .bottom) {
                    // A split day shows its mix as a stripe along the foot.
                    if case .all = scope, day.contributions.count > 1 {
                        HStack(spacing: 0) {
                            ForEach(day.contributions, id: \.source) { item in
                                item.source.color.opacity(max(0.45, opacity))
                                    .frame(width: size * CGFloat(Double(item.tokens) / Double(max(1, day.tokens))))
                            }
                        }
                        .frame(height: max(2, size * 0.2))
                    }
                }
        } else {
            Color.primary.opacity(opacity)
        }
    }

    private var hue: Color? {
        switch scope {
        case .all, .model: day.leadingSource?.color
        case let .source(source): source.color
        }
    }

    private var stroke: Color {
        if isSelected { return Color.primary.opacity(0.7) }
        if hovering { return Color.primary.opacity(0.35) }
        return .clear
    }

    private var help: String {
        let date = DateFormatter.localizedString(from: day.day, dateStyle: .medium, timeStyle: .none)
        guard tokens > 0 else { return L10n.t("\(date): nothing", "\(date)：没有活动") }
        let split = day.contributions
            .map { "\($0.source.displayName) \(share($0.tokens, of: day.tokens))" }
            .joined(separator: " · ")
        return "\(date): \(QuotaFormat.compact(tokens)) tokens · \(split)"
    }
}

/// The selected day, under the grid: total, each CLI's share, the cost.
private struct DayDetail: View {
    let day: UsageDay
    let ledger: UsageLedger
    let scope: LedgerScope

    var body: some View {
        VStack(spacing: Design.space2) {
            Rule()
            HStack(alignment: .center, spacing: Design.space4) {
                VStack(alignment: .leading, spacing: 2) {
                    SectionLabel(text: DateFormatter.localizedString(from: day.day, dateStyle: .long, timeStyle: .none))
                    Text(L10n.t("All tokens", "全部 token"))
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                }
                Spacer(minLength: 0)
                metric(L10n.t("Total", "合计"), day.tokens, color: .primary)
                ForEach(day.contributions, id: \.source) { item in
                    metric(item.source.displayName, item.tokens, color: item.source.color)
                }
                VStack(alignment: .trailing, spacing: 2) {
                    SectionLabel(text: L10n.t("Est. cost", "估算费用"))
                    Text(QuotaFormat.usd(day.usd))
                        .font(.system(size: 14, weight: .semibold, design: .monospaced))
                }
            }
        }
    }

    private func metric(_ label: String, _ count: Int, color: Color) -> some View {
        VStack(alignment: .trailing, spacing: 2) {
            SectionLabel(text: label)
            BigFigure(count: count, size: 14, color: color)
        }
    }
}

/// Models, largest first, with their share of the current scope. A row is
/// a filter: click it and the grid shows that model alone. A selected day
/// ranks that day only; with none selected the rank is the whole year.
private struct ModelList: View {
    let ledger: UsageLedger
    @Binding var scope: LedgerScope
    var day: UsageDay?
    /// `gpt-5-xhigh` and `gpt-5` share one row, and so does the heatmap filter.
    @State private var folded = true

    private var rows: [(key: ModelKey, tokens: Int)] {
        let subset: ArraySlice<UsageDay>? = day.flatMap { selected in
            guard let index = ledger.days.firstIndex(where: { $0.day == selected.day }) else { return nil }
            return ledger.days[index...index]
        }
        return Array(ledger.models(within: scope.source, days: subset, folded: folded).prefix(8))
    }

    private var total: Int {
        let filter = scope.source.map { LedgerScope.source($0) } ?? .all
        if let day { return day.tokens(in: filter) }
        return ledger.total(filter)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Design.space1) {
            HStack {
                Button {
                    folded.toggle()
                    if case .model = scope { scope = .all }
                } label: {
                    Text(folded
                        ? L10n.t("Effort levels merged", "已合并思考等级")
                        : L10n.t("Effort levels separate", "思考等级分开"))
                        .font(.system(size: 11))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
            if rows.isEmpty {
                Text(day == nil
                    ? L10n.t("No usage in this range.", "这段时间没有用量。")
                    : L10n.t("No usage this day.", "这一天没有用量。"))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 4)
            }
            ForEach(rows, id: \.key) { row in
                let source = row.key.source
                let on = scope == .model(row.key)
                Button {
                    withAnimation(.easeOut(duration: 0.2)) {
                        scope = on ? .all : .model(row.key)
                    }
                } label: {
                    HStack(spacing: Design.space2) {
                        Circle().fill(source.color).frame(width: 6, height: 6)
                        Text(row.key.name)
                            .font(.system(size: 12, design: .monospaced))
                            .lineLimit(1)
                        Text(source.displayName)
                            .font(.system(size: 10))
                            .foregroundStyle(.tertiary)
                        Spacer(minLength: Design.space2)
                        GeometryReader { proxy in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Design.track)
                                Capsule().fill(source.color.opacity(on ? 1 : 0.75))
                                    .frame(width: max(2, proxy.size.width * CGFloat(Double(row.tokens) / Double(max(1, total)))))
                            }
                        }
                        .frame(width: 120, height: 4)
                        Text(QuotaFormat.compact(row.tokens))
                            .font(.system(size: 12, design: .monospaced))
                            .frame(width: 56, alignment: .trailing)
                        Text(share(row.tokens, of: total))
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .frame(width: 36, alignment: .trailing)
                    }
                    .padding(.vertical, 4)
                    .padding(.horizontal, 6)
                    .background(
                        RoundedRectangle(cornerRadius: Design.radiusTile - 2, style: .continuous)
                            .fill(on ? source.color.opacity(0.14) : Color.clear))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }
}

private enum TokenPart {
    static let fresh = Color(hex: "3B82F6")
    static let output = Color(hex: "3DD68C")
    static let cacheWrite = Color(hex: "F5A524")
    static let cacheRead = Color(hex: "A78BFA")
}

// MARK: - Months

/// One column per month. Each column is the token mix: fresh input, output,
/// cache write, cache read. The legend is the same mix for the whole year,
/// so there is not a second card repeating it.
private struct MonthlyUsageCard: View {
    let ledger: UsageLedger

    private var rows: [UsageMonth] { ledger.months() }
    private var mix: UsageComposition { ledger.composition() }
    private var peak: Int { max(1, rows.map(\.tokens).max() ?? 1) }

    var body: some View {
        SettingsCard(
            L10n.t("By month", "按月用量"),
            help: L10n.t(
                "Each month through today, stacked as fresh input, output, cache write and cache read. Fresh input already has cache reads taken out, so a cache hit is not counted twice. The legend is the whole year.",
                "今年到今天为止，每个月堆成新输入、输出、缓存写入和缓存读取。新输入已经去掉缓存读取，一次命中不会算两次。图例是全年合计。"))
        {
            if rows.isEmpty {
                Text(L10n.t("No usage in this range.", "这段时间没有用量。"))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: Design.space3) {
                    HStack(alignment: .bottom, spacing: 4) {
                        ForEach(rows) { row in
                            column(row)
                        }
                    }
                    legend
                }
            }
        }
    }

    private var legend: some View {
        VStack(alignment: .leading, spacing: Design.space2) {
            HStack(spacing: Design.space3) {
                part(L10n.t("Fresh input", "新输入"), mix.fresh, TokenPart.fresh)
                part(L10n.t("Output", "输出"), mix.output, TokenPart.output)
                part(L10n.t("Cache write", "缓存写入"), mix.cacheWrite, TokenPart.cacheWrite)
                part(L10n.t("Cache read", "缓存读取"), mix.cacheRead, TokenPart.cacheRead)
            }
            Text("\(QuotaFormat.usd(mix.usd)) · \(perMillion)")
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.secondary)
        }
    }

    private var perMillion: String {
        guard mix.tokens > 0 else { return "—" }
        return QuotaFormat.usd(mix.usd / Double(mix.tokens) * 1_000_000) + " / MTok"
    }

    private func part(_ title: String, _ count: Int, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Circle().fill(color).frame(width: 6, height: 6)
                Text(title)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Text("\(QuotaFormat.compact(count))  \(share(count, of: mix.tokens))")
                .font(.system(size: 12, weight: .medium, design: .monospaced))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func column(_ row: UsageMonth) -> some View {
        let current = Calendar.current.component(.month, from: ledger.today) == row.month
            && Calendar.current.component(.year, from: ledger.today) == ledger.year
        let height = barHeight(row)
        return VStack(spacing: 6) {
            ZStack(alignment: .bottom) {
                Color.clear.frame(height: 100)
                VStack(spacing: 4) {
                    Text(row.tokens > 0 ? QuotaFormat.compact(row.tokens) : "—")
                        .font(.system(size: 9, weight: .medium, design: .monospaced))
                        .foregroundStyle(row.tokens > 0 ? Color.primary.opacity(0.7) : Color.primary.opacity(0.28))
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                    bars(row, height: height)
                }
            }
            Text(monthName(row.month))
                .font(.system(size: 10, weight: current ? .semibold : .regular, design: .monospaced))
                .foregroundStyle(current ? Color.primary : Color.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .help(detail(row))
    }

    /// 4pt for a quiet month, up to 72 for the busiest, so June still reads beside October.
    private func barHeight(_ row: UsageMonth) -> CGFloat {
        guard row.tokens > 0 else { return 2 }
        return max(4, 72 * CGFloat(row.tokens) / CGFloat(peak))
    }

    private func bars(_ row: UsageMonth, height: CGFloat) -> some View {
        let parts = barParts(row)
        let total = parts.reduce(0) { $0 + $1.tokens }
        return Group {
            if total == 0 {
                Capsule()
                    .fill(Design.track)
                    .frame(width: 18, height: height)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(parts.reversed().enumerated()), id: \.offset) { _, part in
                        part.color
                            .frame(height: max(1, height * CGFloat(part.tokens) / CGFloat(total)))
                    }
                }
                .frame(width: 18)
                .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
            }
        }
    }

    private func barParts(_ row: UsageMonth) -> [(color: Color, tokens: Int)] {
        [
            (color: TokenPart.fresh, tokens: row.fresh),
            (color: TokenPart.output, tokens: row.output),
            (color: TokenPart.cacheWrite, tokens: row.cacheWrite),
            (color: TokenPart.cacheRead, tokens: row.cacheRead),
        ].filter { $0.tokens > 0 }
    }

    private func monthName(_ month: Int) -> String {
        let english = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
        let index = month - 1
        guard english.indices.contains(index) else { return "\(month)" }
        return L10n.t(english[index], "\(month)月")
    }

    private func detail(_ row: UsageMonth) -> String {
        let name = monthName(row.month)
        guard row.tokens > 0 else { return L10n.t("\(name): no activity", "\(name)：没有用量") }
        return L10n.t(
            "\(name): \(QuotaFormat.compact(row.tokens)) · fresh \(QuotaFormat.compact(row.fresh)) · output \(QuotaFormat.compact(row.output)) · cache write \(QuotaFormat.compact(row.cacheWrite)) · cache read \(QuotaFormat.compact(row.cacheRead))",
            "\(name)：\(QuotaFormat.compact(row.tokens)) · 新输入 \(QuotaFormat.compact(row.fresh)) · 输出 \(QuotaFormat.compact(row.output)) · 缓存写入 \(QuotaFormat.compact(row.cacheWrite)) · 缓存读取 \(QuotaFormat.compact(row.cacheRead))")
    }
}

// MARK: - Volume

/// The stretch a Volume figure covers. Today and the rolling 7 and 30 days
/// end today; the year starts on 1 January.
private enum VolumeSpan: CaseIterable, Hashable {
    case today
    case week
    case month
    case year

    var title: String {
        switch self {
        case .today: L10n.t("Today", "今天")
        case .week: L10n.t("Last 7 days", "近 7 天")
        case .month: L10n.t("Last 30 days", "近 30 天")
        case .year: L10n.t("This year", "今年")
        }
    }
}

/// Hue says which CLI, strength says which part: input solid, output at
/// half, cache faint. The CLI accents already take five hues, and a second
/// set for the parts collided with them (Codex blue against input blue).
private enum PartInk {
    static let input = 1.0
    static let output = 0.5
    static let cache = 0.2

    /// One CLI's parts in its colour, bottom of a stack first.
    static func segments(_ mix: TokenMix, _ source: CostSource, _ counting: TokenCounting) -> [(color: Color, tokens: Int)] {
        var out: [(color: Color, tokens: Int)] = [
            (source.color.opacity(input), mix.input),
            (source.color.opacity(output), mix.output),
        ]
        if counting == .all { out.append((source.color.opacity(cache), mix.cache)) }
        return out.filter { $0.tokens > 0 }
    }

    /// Every CLI in `order`, each with its own parts.
    static func segments(_ slice: UsageSlice, order: [CostSource], _ counting: TokenCounting) -> [(color: Color, tokens: Int)] {
        order.flatMap { source in
            slice.bySource[source].map { segments($0, source, counting) } ?? []
        }
    }

    /// The key: the same three strengths in grey.
    static func swatch(_ strength: Double) -> some View {
        RoundedRectangle(cornerRadius: 2, style: .continuous)
            .fill(Color.primary.opacity(0.75 * strength))
            .overlay(
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .strokeBorder(Color.primary.opacity(strength < 0.3 ? 0.3 : 0), lineWidth: 0.5))
            .frame(width: 8, height: 8)
    }
}

/// Every figure on the tab, as one card. The four periods are its tabs;
/// the chart is the chosen period day by day (month by month for the year),
/// and a column narrows the sources and models to that day. A source row
/// narrows the whole card, periods and chart included, to one CLI, as a
/// chip does on the heatmap. Read from the archive, where each CLI keeps
/// its own input, output and cache, so nothing is split by share.
private struct VolumeCards: View {
    let archive: UsageArchive
    let now: Date
    @State private var span: VolumeSpan = .week
    /// Input and output by default, whatever the app-wide counting: cache
    /// reads are most of every token, and a stack that includes them leaves
    /// input and output a sliver at the foot of each column.
    @State private var counting: TokenCounting = .billable
    @State private var focus: Date?
    @State private var source: CostSource?

    init(archive: UsageArchive, now: Date = Date()) {
        self.archive = archive
        self.now = now
    }

    private var calendar: Calendar { .current }
    private var today: Date { calendar.startOfDay(for: now) }

    var body: some View {
        let days = loadDays()
        let columns = chartColumns(days)
        let period = UsageSlice.folding(self.days(in: span, of: days))
        let focused = focus.flatMap { start in columns.first { $0.start == start } }
        let scope = focused ?? period
        let shown = narrowed(scope)
        let name = focused.map { title(of: $0.start) } ?? span.title
        // The period's ranking, so a CLI keeps its place in every column.
        let order = stackOrder(period)
        SettingsCard(L10n.t("By period", "各周期用量"), help: help) {
            VStack(alignment: .leading, spacing: Design.space4) {
                tiles(days)
                VStack(alignment: .leading, spacing: Design.space2) {
                    let visible = columns.map(narrowed)
                    chartHeader(visible)
                    VolumeChart(
                        columns: visible,
                        order: order,
                        counting: counting,
                        monthly: span == .year,
                        highlight: focus ?? (span == .today ? today : nil),
                        today: today,
                        title: title(of:),
                        onSelect: { start in
                            withAnimation(.easeOut(duration: 0.2)) { focus = focus == start ? nil : start }
                        })
                    legend(shown.mix)
                }
                Rule()
                sourceList(scope, name: name)
            }
        }
        SettingsCard(modelTitle(name)) {
            modelList(shown)
        }
    }

    private var help: String {
        L10n.t(
            "Today, the last 7 days and the last 30 days end today; the year starts on 1 January. Click a period to chart it, a column to read that day (that month, for the year), and a source to narrow the whole card to it. Colour is the source; solid is fresh input, half-tone is output, faint is cache. Fresh input has cache reads taken out, so a cache hit is not counted twice. Costs are estimates at list prices, not a bill.",
            "今天、近 7 天和近 30 天都算到今天，今年从 1 月 1 日算起。点一个周期看它的柱状图；点一根柱子只看那一天（今年是那个月）；点一个来源，整张卡片只看它。颜色是来源；实色是新输入，半透明是输出，淡色是缓存。新输入已去掉缓存读取，一次命中不会算两次。费用按公开价格估算，不是账单。")
    }

    // MARK: Data

    /// The year so far, reaching back further when 30 days cross New Year.
    private func loadDays() -> [UsageSlice] {
        let yearStart = calendar.dateInterval(of: .year, for: today)?.start ?? today
        let monthBack = calendar.date(byAdding: .day, value: -29, to: today) ?? today
        return archive.usageDays(from: min(yearStart, monthBack), through: today, calendar: calendar)
    }

    private func days(in span: VolumeSpan, of days: [UsageSlice]) -> ArraySlice<UsageSlice> {
        switch span {
        case .today: return days.suffix(1)
        case .week: return days.suffix(7)
        case .month: return days.suffix(30)
        case .year:
            let start = calendar.dateInterval(of: .year, for: today)?.start ?? today
            return days.drop { $0.start < start }
        }
    }

    /// Today charts the week it ends, so it is read against the days before.
    private func chartColumns(_ days: [UsageSlice]) -> [UsageSlice] {
        switch span {
        case .today, .week: Array(days.suffix(7))
        case .month: Array(days.suffix(30))
        case .year: UsageSlice.months(Array(self.days(in: .year, of: days)), calendar: calendar)
        }
    }

    private func narrowed(_ slice: UsageSlice) -> UsageSlice {
        source.map { slice.only($0) } ?? slice
    }

    private func stackOrder(_ period: UsageSlice) -> [CostSource] {
        let ranked = period.sources(counting).map(\.source)
        return ranked + CostSource.allCases.filter { !ranked.contains($0) }
    }

    // MARK: Periods

    private func tiles(_ days: [UsageSlice]) -> some View {
        HStack(spacing: Design.space2) {
            ForEach(VolumeSpan.allCases, id: \.self) { item in
                PeriodTile(
                    title: item.title,
                    mix: narrowed(UsageSlice.folding(self.days(in: item, of: days))).mix,
                    counting: counting,
                    color: source?.color ?? .primary,
                    selected: item == span)
                {
                    withAnimation(.easeOut(duration: 0.2)) {
                        span = item
                        focus = nil
                    }
                }
            }
        }
    }

    // MARK: Chart

    private func chartHeader(_ columns: [UsageSlice]) -> some View {
        let peak = columns.map { $0.mix.tokens(counting) }.max() ?? 0
        return HStack(alignment: .center, spacing: Design.space2) {
            Text(span == .year ? L10n.t("By month", "按月") : L10n.t("By day", "按天"))
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
            if peak > 0 {
                Text(L10n.t("peak \(QuotaFormat.compact(peak))", "峰值 \(QuotaFormat.compact(peak))"))
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.tertiary)
            }
            Spacer(minLength: Design.space2)
            GlassSegmented(
                options: [
                    (value: TokenCounting.billable, label: L10n.t("Input + output", "输入 + 输出")),
                    (value: TokenCounting.all, label: L10n.t("With cache", "含缓存")),
                ],
                selection: counting,
                onSelect: { value in withAnimation(.easeOut(duration: 0.2)) { counting = value } })
            .frame(width: 210)
        }
    }

    private func legend(_ mix: TokenMix) -> some View {
        HStack(spacing: Design.space4) {
            legendItem(L10n.t("Fresh input", "新输入"), mix.input, PartInk.input, counted: true)
            legendItem(L10n.t("Output", "输出"), mix.output, PartInk.output, counted: true)
            legendItem(L10n.t("Cache", "缓存"), mix.cache, PartInk.cache, counted: counting == .all)
                .help(L10n.t(
                    "Cache write \(QuotaFormat.compact(mix.cacheWrite)) · cache read \(QuotaFormat.compact(mix.cacheRead))",
                    "缓存写入 \(QuotaFormat.compact(mix.cacheWrite)) · 缓存读取 \(QuotaFormat.compact(mix.cacheRead))"))
            Spacer(minLength: 0)
            if let rate = mix.cacheHitRate {
                let percent = "\(Int((rate * 100).rounded()))%"
                Text(L10n.t("Cache hit \(percent)", "缓存命中 \(percent)"))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .help(L10n.t(
                        "How much of the prompt side came from cache: cache reads over fresh input plus cache reads.",
                        "输入侧有多少来自缓存：缓存读取 ÷（新输入 + 缓存读取）。"))
            }
        }
        .lineLimit(1)
    }

    private func legendItem(_ label: String, _ count: Int, _ strength: Double, counted: Bool) -> some View {
        HStack(spacing: 5) {
            PartInk.swatch(strength)
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            Text(QuotaFormat.compact(count))
                .font(.system(size: 11, weight: counted ? .semibold : .regular, design: .monospaced))
                .foregroundStyle(counted ? Color.primary : Color.secondary)
        }
    }

    // MARK: Sources

    private func sourceList(_ scope: UsageSlice, name: String) -> some View {
        let rows = scope.sources(counting)
        let peak = rows.map { $0.mix.tokens(counting) }.max() ?? 0
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: Design.space2) {
                Text(L10n.t("By source · \(name)", "按来源 · \(name)"))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                if focus != nil {
                    Button {
                        withAnimation(.easeOut(duration: 0.2)) { focus = nil }
                    } label: {
                        Label(span.title, systemImage: "arrow.uturn.backward")
                            .font(.system(size: 10))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help(L10n.t("Back to the whole period", "回到整个周期"))
                }
                Spacer(minLength: Design.space2)
                SourceColumns.header
            }
            .padding(.horizontal, 6)
            .padding(.bottom, 4)
            if rows.isEmpty {
                Text(L10n.t("No usage in this range.", "这段时间没有用量。"))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 4)
            }
            ForEach(rows, id: \.source) { row in
                SourceRow(
                    source: row.source,
                    mix: row.mix,
                    counting: counting,
                    peak: peak,
                    state: source == nil ? .normal : source == row.source ? .on : .off)
                {
                    withAnimation(.easeOut(duration: 0.2)) {
                        source = source == row.source ? nil : row.source
                    }
                }
            }
        }
    }

    // MARK: Models

    private func modelTitle(_ name: String) -> String {
        let scope = source.map { "\(name) · \($0.displayName)" } ?? name
        return L10n.t("Models · \(scope)", "模型 · \(scope)")
    }

    private func modelList(_ scope: UsageSlice) -> some View {
        let rows = Array(scope.models(counting).prefix(8))
        let total = scope.mix.tokens(counting)
        let peak = rows.first?.mix.tokens(counting) ?? 0
        return VStack(alignment: .leading, spacing: 6) {
            if rows.isEmpty {
                Text(L10n.t("No usage in this range.", "这段时间没有用量。"))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            ForEach(rows, id: \.key) { row in
                let count = row.mix.tokens(counting)
                HStack(spacing: Design.space2) {
                    Circle().fill(row.key.source.color).frame(width: 6, height: 6)
                    Text(displayName(row.key))
                        .font(.system(size: 12, design: .monospaced))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if source == nil {
                        Text(row.key.source.displayName)
                            .font(.system(size: 10))
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: Design.space2)
                    MixBar(segments: PartInk.segments(row.mix, row.key.source, counting), peak: peak)
                        .frame(width: 120)
                    Text(QuotaFormat.compact(count))
                        .font(.system(size: 12, design: .monospaced))
                        .frame(width: 56, alignment: .trailing)
                    Text(share(count, of: total))
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .frame(width: 36, alignment: .trailing)
                }
                .help(mixDetail(row.mix))
            }
        }
    }

    /// The source is named beside the row, so its prefix is not repeated.
    private func displayName(_ key: ModelKey) -> String {
        let prefix = key.source.rawValue + "/"
        return key.name.hasPrefix(prefix) ? String(key.name.dropFirst(prefix.count)) : key.name
    }

    // MARK: Labels

    /// "Today", "Yesterday", "Dec 14 Sun"; a month for the year's columns.
    private func title(of start: Date) -> String {
        if span == .year {
            let format = DateFormatter()
            format.locale = L10n.locale
            format.setLocalizedDateFormatFromTemplate("MMM")
            return format.string(from: start)
        }
        if calendar.isDate(start, inSameDayAs: today) { return L10n.t("Today", "今天") }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: today),
           calendar.isDate(start, inSameDayAs: yesterday)
        {
            return L10n.t("Yesterday", "昨天")
        }
        let format = DateFormatter()
        format.locale = L10n.locale
        format.setLocalizedDateFormatFromTemplate("MMMdEEE")
        return format.string(from: start)
    }
}

/// "Fresh input 40.9M · output 3.9M · cache write … · $595.58" — what a
/// bar or a row holds, for its tooltip.
private func mixDetail(_ mix: TokenMix) -> String {
    L10n.t(
        "Fresh input \(QuotaFormat.compact(mix.input)) · output \(QuotaFormat.compact(mix.output)) · cache write \(QuotaFormat.compact(mix.cacheWrite)) · cache read \(QuotaFormat.compact(mix.cacheRead)) · \(QuotaFormat.usd(mix.usd))",
        "新输入 \(QuotaFormat.compact(mix.input)) · 输出 \(QuotaFormat.compact(mix.output)) · 缓存写入 \(QuotaFormat.compact(mix.cacheWrite)) · 缓存读取 \(QuotaFormat.compact(mix.cacheRead)) · \(QuotaFormat.usd(mix.usd))")
}

/// A period as a tab: its total in the chosen counting, fresh input and
/// output under it, then the estimate.
private struct PeriodTile: View {
    let title: String
    let mix: TokenMix
    let counting: TokenCounting
    let color: Color
    let selected: Bool
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Design.radiusTile, style: .continuous)
        Button(action: action) {
            VStack(alignment: .leading, spacing: 5) {
                SectionLabel(text: title)
                BigFigure(count: mix.tokens(counting), size: 22, color: color)
                HStack(spacing: 6) {
                    part(L10n.t("in", "入"), mix.input)
                    part(L10n.t("out", "出"), mix.output)
                }
                .minimumScaleFactor(0.75)
                Text(QuotaFormat.usd(mix.usd))
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Design.space3)
            .padding(.vertical, Design.space2 + 2)
            .background(shape.fill(selected ? Design.surfaceStrong : hovering ? Design.surface : Color.clear))
            .overlay(shape.strokeBorder(Color.primary.opacity(selected ? 0.18 : 0.07), lineWidth: 1))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(mixDetail(mix))
    }

    private func part(_ label: String, _ count: Int) -> some View {
        HStack(spacing: 3) {
            Text(label)
                .foregroundStyle(.tertiary)
            Text(QuotaFormat.compact(count))
                .foregroundStyle(.secondary)
        }
        .font(.system(size: 10, design: .monospaced))
        .lineLimit(1)
    }
}

/// Stacked parts as one bar, its length its share of `peak`.
private struct MixBar: View {
    let segments: [(color: Color, tokens: Int)]
    let peak: Int

    var body: some View {
        GeometryReader { proxy in
            let scale = proxy.size.width / CGFloat(max(1, peak))
            ZStack(alignment: .leading) {
                Capsule().fill(Design.track.opacity(0.5))
                HStack(spacing: 0) {
                    ForEach(Array(segments.enumerated()), id: \.offset) { _, part in
                        part.color.frame(width: max(1, CGFloat(part.tokens) * scale))
                    }
                }
                .clipShape(Capsule())
            }
        }
        .frame(height: 6)
    }
}

/// The figure columns a source row lines up under.
private enum SourceColumns {
    static let amount: CGFloat = 58
    static let money: CGFloat = 64

    static var header: some View {
        HStack(spacing: Design.space2) {
            title(L10n.t("Input", "新输入"), PartInk.input, width: amount)
            title(L10n.t("Output", "输出"), PartInk.output, width: amount)
            title(L10n.t("Cache", "缓存"), PartInk.cache, width: amount)
            title(L10n.t("Est.", "估算"), nil, width: money)
        }
    }

    private static func title(_ text: String, _ strength: Double?, width: CGFloat) -> some View {
        HStack(spacing: 4) {
            if let strength { PartInk.swatch(strength) }
            Text(text).lineLimit(1)
        }
        .font(.system(size: 10, weight: .semibold))
        .foregroundStyle(.secondary)
        .frame(width: width, alignment: .trailing)
    }
}

/// One CLI in the chosen scope. Click it and the whole card shows it alone.
private struct SourceRow: View {
    enum State { case normal, on, off }

    let source: CostSource
    let mix: TokenMix
    let counting: TokenCounting
    let peak: Int
    let state: State
    let action: () -> Void

    @SwiftUI.State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: Design.space2) {
                Circle().fill(source.color).frame(width: 7, height: 7)
                Text(source.displayName)
                    .font(.system(size: 12, weight: state == .on ? .semibold : .medium))
                    .lineLimit(1)
                    .frame(width: 92, alignment: .leading)
                MixBar(segments: PartInk.segments(mix, source, counting), peak: peak)
                    .frame(maxWidth: .infinity)
                amount(mix.input, width: SourceColumns.amount, strong: true)
                amount(mix.output, width: SourceColumns.amount, strong: true)
                amount(mix.cache, width: SourceColumns.amount, strong: false)
                Text(QuotaFormat.usd(mix.usd))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .frame(width: SourceColumns.money, alignment: .trailing)
            }
            .padding(.vertical, 5)
            .padding(.horizontal, 6)
            .background(
                RoundedRectangle(cornerRadius: Design.radiusTile - 2, style: .continuous)
                    .fill(state == .on ? source.color.opacity(0.14) : hovering ? Design.surface : Color.clear))
            .opacity(state == .off ? 0.45 : 1)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(state == .on
            ? L10n.t("Show every source", "显示全部来源")
            : L10n.t("Only \(source.displayName)", "只看 \(source.displayName)"))
    }

    private func amount(_ count: Int, width: CGFloat, strong: Bool) -> some View {
        Text(QuotaFormat.compact(count))
            .font(.system(size: 12, design: .monospaced))
            .foregroundStyle(strong ? Color.primary : Color.secondary)
            .lineLimit(1)
            .frame(width: width, alignment: .trailing)
    }
}

/// The chosen period, one column a day (a month for the year), each CLI
/// stacked in its colour in the period's order.
private struct VolumeChart: View {
    let columns: [UsageSlice]
    let order: [CostSource]
    let counting: TokenCounting
    let monthly: Bool
    /// Drawn at full strength while the rest dim; nil draws them all.
    let highlight: Date?
    let today: Date
    let title: (Date) -> String
    let onSelect: (Date) -> Void

    private let barArea: CGFloat = 112

    var body: some View {
        let peak = max(1, columns.map { $0.mix.tokens(counting) }.max() ?? 1)
        HStack(alignment: .bottom, spacing: columns.count > 12 ? 3 : 10) {
            ForEach(Array(columns.enumerated()), id: \.element.id) { index, column in
                VolumeColumn(
                    segments: PartInk.segments(column, order: order, counting),
                    height: barArea * CGFloat(column.mix.tokens(counting)) / CGFloat(peak),
                    area: barArea,
                    dimmed: highlight.map { $0 != column.start } ?? false,
                    label: label(index, column.start),
                    detail: detail(column))
                {
                    onSelect(column.start)
                }
            }
        }
    }

    /// Every column on a week or a year; on 30 days, today and each week back.
    private func label(_ index: Int, _ start: Date) -> String {
        if monthly { return title(start) }
        if columns.count <= 12 {
            return Calendar.current.isDate(start, inSameDayAs: today) ? L10n.t("Today", "今天") : QuotaFormat.shortDay(start)
        }
        return (columns.count - 1 - index) % 7 == 0 ? QuotaFormat.shortDay(start) : ""
    }

    /// The day's total, then each CLI on its own line.
    private func detail(_ column: UsageSlice) -> String {
        var lines = ["\(title(column.start)) · \(mixDetail(column.mix))"]
        for item in column.sources(counting) {
            lines.append(L10n.t(
                "\(item.source.displayName): in \(QuotaFormat.compact(item.mix.input)) · out \(QuotaFormat.compact(item.mix.output))",
                "\(item.source.displayName)：入 \(QuotaFormat.compact(item.mix.input)) · 出 \(QuotaFormat.compact(item.mix.output))"))
        }
        return lines.joined(separator: "\n")
    }
}

private struct VolumeColumn: View {
    let segments: [(color: Color, tokens: Int)]
    let height: CGFloat
    let area: CGFloat
    let dimmed: Bool
    let label: String
    let detail: String
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 5) {
                ZStack(alignment: .bottom) {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(hovering ? Color.primary.opacity(0.06) : Color.clear)
                    bar
                        .frame(maxWidth: 26)
                }
                .frame(height: area)
                Text(label)
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize()
                    .frame(height: 11)
            }
            .frame(maxWidth: .infinity)
            .opacity(dimmed && !hovering ? 0.35 : 1)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(detail)
    }

    @ViewBuilder
    private var bar: some View {
        let total = segments.reduce(0) { $0 + $1.tokens }
        if total == 0 {
            Capsule().fill(Design.track).frame(height: 2)
        } else {
            let shown = max(3, height)
            VStack(spacing: 0) {
                ForEach(Array(segments.reversed().enumerated()), id: \.offset) { _, part in
                    part.color.frame(height: max(1, shown * CGFloat(part.tokens) / CGFloat(total)))
                }
            }
            .clipShape(UnevenRoundedRectangle(topLeadingRadius: 3, topTrailingRadius: 3, style: .continuous))
        }
    }
}

/// The resets coming up over the next seven days, by day: which window of
/// which provider starts again, at what time, and how much of it is used.
struct ResetCalendarCard: View {
    @ObservedObject var store: UsageStore
    /// The clock the week is counted from; fixed for off-screen renders.
    var now: Date?

    private var days: [ResetSchedule.Day] {
        let readings = store.enabled.compactMap { id in store.states[id]?.snapshot.map { (id, $0) } }
        return ResetSchedule.upcoming(readings, now: now ?? Date())
    }

    var body: some View {
        SettingsCard(L10n.t("Resets in the next 7 days", "接下来 7 天的额度重置")) {
            let days = days
            if days.isEmpty {
                Text(L10n.t("No limits reset in the next seven days.", "接下来 7 天没有额度重置。"))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: Design.space3) {
                    ForEach(days) { day in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(dayTitle(day.day))
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.secondary)
                            ForEach(day.entries) { entry in row(entry) }
                        }
                    }
                }
            }
        }
    }

    private func row(_ entry: ResetSchedule.Entry) -> some View {
        HStack(spacing: Design.space2) {
            Text(time(entry.at))
                .font(.system(size: 12, design: .monospaced))
                .frame(width: 64, alignment: .leading)
            ProviderGlyph(id: entry.provider, size: 14)
                .frame(width: 16)
            Text(entry.provider.displayName)
                .font(.system(size: 12, weight: .medium))
            Text(entry.window.title)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: Design.space2)
            if let used = entry.window.usedPercent {
                let shown = QuotaFormat.percent(store.meterMode.shownPercent(fromUsed: used))
                Text(store.meterMode == .remaining ? L10n.t("\(shown) left", "剩余 \(shown)") : L10n.t("\(shown) used", "已用 \(shown)"))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(Palette.figure(store.alertSettings.band(for: used), rest: .secondary))
            }
        }
    }

    private func dayTitle(_ day: Date) -> String {
        let calendar = Calendar.current
        let format = DateFormatter()
        format.locale = L10n.locale
        format.setLocalizedDateFormatFromTemplate("MMMdEEE")
        let date = format.string(from: day)
        let reference = now ?? Date()
        if calendar.isDate(day, inSameDayAs: reference) { return L10n.t("Today · \(date)", "今天 · \(date)") }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: reference), calendar.isDate(day, inSameDayAs: tomorrow) {
            return L10n.t("Tomorrow · \(date)", "明天 · \(date)")
        }
        return date
    }

    private func time(_ date: Date) -> String {
        let format = DateFormatter()
        switch store.experience.clockStyle {
        case .automatic: format.timeStyle = .short
        case .twelveHour: format.dateFormat = "h:mm a"
        case .twentyFourHour: format.dateFormat = "HH:mm"
        }
        return format.string(from: date)
    }
}
