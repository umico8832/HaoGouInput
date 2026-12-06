import AppKit
import SwiftUI

// 输入统计的只读快照，来自桥接层的 statisticsSnapshot。
struct StatisticsSnapshot {
    var today: Int?
    var total: Int?
    var installed: Date?
    var daily: [String: Int] = [:]
    var saveFailed = false

    init() {}

    init(_ values: [String: Any]) {
        today = (values["today"] as? NSNumber)?.intValue
        total = (values["total"] as? NSNumber)?.intValue
        installed = values["installedAt"] as? Date
        if let raw = values["daily"] as? [String: NSNumber] {
            daily = raw.mapValues(\.intValue)
        }
        saveFailed = (values["saveFailed"] as? NSNumber)?.boolValue ?? false
    }
}

enum StatisticsCalendar {
    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        return calendar
    }()

    static let dayFormat: DateFormatter = {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.calendar = calendar
        format.timeZone = .current
        format.dateFormat = "yyyy-MM-dd"
        return format
    }()

    static func key(_ date: Date) -> String { dayFormat.string(from: date) }

    // 取当天中午，逐日加减时不受夏令时切换影响。
    static func date(_ key: String) -> Date? {
        dayFormat.date(from: key).flatMap { calendar.date(bySettingHour: 12, minute: 0, second: 0, of: $0) }
    }

    // 两个日期之间的自然日数，首尾都算。
    static func days(from start: Date, to end: Date) -> Int {
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: start), to: calendar.startOfDay(for: end)).day ?? 0
        return max(1, days + 1)
    }

    static func longDate(_ date: Date) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return "\(parts.year ?? 0)年\(parts.month ?? 0)月\(parts.day ?? 0)日"
    }

    static func shortDate(_ key: String) -> String {
        let parts = key.split(separator: "-").compactMap { Int($0) }
        return parts.count == 3 ? "\(parts[1])月\(parts[2])日" : key
    }

    static func number(_ value: Int) -> String {
        NumberFormatter.localizedString(from: NSNumber(value: value), number: .decimal)
    }
}

extension StatisticsSnapshot {
    var todayKey: String { StatisticsCalendar.key(Date()) }

    var monthTotal: Int {
        let today = todayKey
        let prefix = String(today.prefix(8))
        return daily.lazy.filter { $0.key.hasPrefix(prefix) && $0.key <= today }.reduce(0) { $0 + $1.value }
    }

    // 本月已过天数里的日均，和悬停月份看到的当月日均一致。
    var monthAverage: Int { monthSummary(String(todayKey.prefix(7)))?.average ?? 0 }

    // 第一天有字数的日期。
    var firstRecordedKey: String? {
        let today = todayKey
        return daily.lazy.filter { $0.value > 0 && $0.key <= today }.map(\.key).min()
    }

    // 累计从安装那天算起；没有安装日期时从第一天有字数的日子算起。
    var countingSince: Date? {
        let first = firstRecordedKey.flatMap(StatisticsCalendar.date)
        guard let installed else { return first }
        return first.map { min($0, installed) } ?? installed
    }

    // 累计日均按自然日算，和本月日均一样包括没打字的日子。
    var totalAverage: Int? {
        guard let total, let since = countingSince else { return nil }
        return total / StatisticsCalendar.days(from: since, to: Date())
    }

    // 某月（yyyy-MM）的合计和日均。当月算到今天；第一个有记录的月从第一天有字数的日子算起。
    func monthSummary(_ month: String) -> (total: Int, average: Int)? {
        let today = todayKey
        guard let first = firstRecordedKey, month >= String(first.prefix(7)), month <= String(today.prefix(7)),
              let monthStart = StatisticsCalendar.date(month + "-01"),
              let monthEnd = StatisticsCalendar.calendar.date(byAdding: DateComponents(month: 1, day: -1), to: monthStart),
              let firstDay = StatisticsCalendar.date(first) else { return nil }
        let total = daily.lazy.filter { $0.key.hasPrefix(month + "-") && $0.key <= today }.reduce(0) { $0 + $1.value }
        let days = StatisticsCalendar.days(from: max(monthStart, firstDay), to: min(monthEnd, Date()))
        return (total, total / days)
    }

    // 今天之前的天数里最多的一天。
    var busiestDay: (key: String, count: Int)? {
        let today = todayKey
        return daily.lazy.filter { $0.value > 0 && $0.key <= today }.max { $0.value < $1.value || ($0.value == $1.value && $0.key > $1.key) }
            .map { ($0.key, $0.value) }
    }

    // 可整年查看的往年：今年以前有字数的年份，新的在前。
    var pastYears: [Int] {
        let current = StatisticsCalendar.calendar.component(.year, from: Date())
        let years = Set(daily.compactMap { $0.value > 0 ? Int($0.key.prefix(4)) : nil }).filter { $0 < current && $0 >= current - 100 }
        return years.sorted(by: >)
    }
}

// MARK: 页面

struct StatisticsPage: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        let stats = model.statistics
        PageScroll {
            HStack(spacing: 12) {
                StatTile(title: "今天", value: stats.today,
                         caption: stats.streak > 1 ? "已连续输入 \(stats.streak) 天" : " ")
                StatTile(title: "本月", value: stats.today == nil ? nil : stats.monthTotal,
                         caption: "日均 \(StatisticsCalendar.number(stats.monthAverage)) 字")
                StatTile(title: "累计", value: stats.total, caption: totalCaption(stats))
            }
            if stats.saveFailed {
                Label("字数暂未保存，请检查磁盘空间和数据目录权限。", systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(Color(nsColor: .systemOrange))
            } else if stats.total == nil {
                Text("还没有输入统计")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            ActivityCard(model: model)
        }
        .onAppear { model.refreshStatistics() }
    }

    // 卡片窄，起始日期只写到能看懂的程度：今年写月日，往年写年月。
    private func totalCaption(_ stats: StatisticsSnapshot) -> String {
        guard let since = stats.countingSince else { return " " }
        let calendar = StatisticsCalendar.calendar
        let parts = calendar.dateComponents([.year, .month, .day], from: since)
        let start = parts.year == calendar.component(.year, from: Date())
            ? "\(parts.month ?? 0)月\(parts.day ?? 0)日" : "\(parts.year ?? 0)年\(parts.month ?? 0)月"
        guard let average = stats.totalAverage else { return "自 " + start }
        return "日均 \(StatisticsCalendar.number(average)) 字 · 自 " + start
    }
}

extension StatisticsSnapshot {
    // 截至今天连续有输入的天数；今天还没输入时从昨天算起。
    var streak: Int {
        let calendar = StatisticsCalendar.calendar
        var date = Date()
        if (daily[StatisticsCalendar.key(date)] ?? 0) == 0 {
            date = calendar.date(byAdding: .day, value: -1, to: date) ?? date
        }
        var count = 0
        while (daily[StatisticsCalendar.key(date)] ?? 0) > 0 {
            count += 1
            guard let previous = calendar.date(byAdding: .day, value: -1, to: date) else { break }
            date = previous
        }
        return count
    }
}

private struct StatTile: View {
    let title: String
    let value: Int?
    let caption: String

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value.map(StatisticsCalendar.number) ?? "—")
                    .font(.system(size: 28, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                if value != nil {
                    Text("字").font(.system(size: 12)).foregroundStyle(.secondary)
                }
            }
            Text(caption)
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardBackground()
    }
}

private struct ActivityCard: View {
    @ObservedObject var model: SettingsModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let stats = model.statistics
        let years = stats.pastYears
        let range = model.statisticsYear.flatMap { years.contains($0) ? HeatmapRange.year($0) : nil } ?? .recent
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center) {
                Text("输入活动").font(.system(size: 13, weight: .semibold))
                Spacer()
                if years.isEmpty {
                    Text("最近一年").font(.system(size: 12)).foregroundStyle(.secondary)
                } else {
                    Picker("范围", selection: Binding(get: { model.statisticsYear.flatMap { years.contains($0) ? $0 : nil } ?? 0 },
                                                    set: { model.statisticsYear = $0 == 0 ? nil : $0 })) {
                        Text("最近一年").tag(0)
                        ForEach(years, id: \.self) { Text(verbatim: "\($0) 年").tag($0) }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .fixedSize()
                }
            }
            ActivityHeatmap(model: model, range: range)
            HStack(spacing: 6) {
                if let busiest = stats.busiestDay {
                    Text("最多的一天：\(StatisticsCalendar.shortDate(busiest.key)) · \(StatisticsCalendar.number(busiest.count)) 字")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                HeatmapLegend()
            }
        }
        .padding(16)
        .cardBackground()
        // 出场动画挂在卡片上，直接离屏渲染热力图（探针截图）时不会触发。
        .onAppear { if !reduceMotion { model.revealHeatmap() } }
        .onChange(of: range) { if !reduceMotion { model.revealHeatmap() } }
    }
}

// MARK: 热力图

// 热力图默认显示最近一年（本周加前 52 周），也可以整年查看往年。
enum HeatmapRange: Hashable {
    case recent
    case year(Int)
}

struct HeatmapDay {
    let key: String
    let column: Int
    let row: Int
}

struct HeatmapMonth {
    let key: String
    let title: String
    let column: Int
}

// 格子铺满卡片宽度，周一在第一行，今天以后不画。月份标签在格子下方。
struct HeatmapGrid {
    static let labelGap: CGFloat = 6
    static let labelHeight: CGFloat = 13
    static let labelFont = NSFont.systemFont(ofSize: 10)

    let days: [HeatmapDay]
    let labels: [(month: HeatmapMonth, rect: CGRect)]
    let columns: Int
    let cell: CGFloat
    let gap: CGFloat
    private let offset: Int

    init(range: HeatmapRange, width: CGFloat, now: Date = Date()) {
        let calendar = StatisticsCalendar.calendar
        let today = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: now) ?? now
        let first: Date, lastKey: String
        switch range {
        case .recent:
            let weekStart = calendar.date(byAdding: .day, value: -Self.weekday(today), to: today) ?? today
            first = calendar.date(byAdding: .day, value: -52 * 7, to: weekStart) ?? weekStart
            lastKey = StatisticsCalendar.key(today)
        case .year(let year):
            first = calendar.date(from: DateComponents(year: year, month: 1, day: 1, hour: 12)) ?? today
            lastKey = min(StatisticsCalendar.key(today), String(format: "%04d-12-31", year))
        }
        offset = Self.weekday(first)
        var days: [HeatmapDay] = []
        var months: [HeatmapMonth] = []
        var date = first
        while StatisticsCalendar.key(date) <= lastKey {
            let parts = calendar.dateComponents([.year, .month, .day], from: date)
            let index = offset + days.count
            if parts.day == 1 || days.isEmpty {
                months.append(HeatmapMonth(key: String(format: "%04d-%02d", parts.year ?? 0, parts.month ?? 0),
                                           title: "\(parts.month ?? 0)月", column: index / 7))
            }
            days.append(HeatmapDay(key: StatisticsCalendar.key(date), column: index / 7, row: index % 7))
            guard let next = calendar.date(byAdding: .day, value: 1, to: date) else { break }
            date = next
        }
        self.days = days
        columns = max(1, (offset + days.count + 6) / 7)
        // 间距约为格子边长的 27%，和 Codex 桌面端的比例一致；设置窗口里格子小，间距在 2 到 3pt 之间取。
        gap = min(3, max(2, Self.snap(width / (CGFloat(columns) * 1.27 - 0.27) * 0.27)))
        cell = max(4, (width - CGFloat(columns - 1) * gap) / CGFloat(columns))

        // 标签挤不下时，先舍弃开头不满一个月的那段，最右边的往左让到卡片内，仍放不下就不画。
        let top = Self.snap(7 * cell + 6 * gap) + Self.labelGap
        let stride = cell + gap
        var labels: [(month: HeatmapMonth, rect: CGRect)] = []
        for (index, month) in months.enumerated() {
            let size = (month.title as NSString).size(withAttributes: [.font: Self.labelFont])
            var rect = CGRect(x: Self.snap(CGFloat(month.column) * stride), y: top, width: ceil(size.width), height: Self.labelHeight)
            rect.origin.x = min(rect.minX, max(0, width - rect.width))
            if let previous = labels.last, previous.rect.maxX + 4 > rect.minX {
                guard index == 1, !first.isFirstOfMonth(calendar) else { continue }
                labels.removeLast()
            }
            labels.append((month, rect))
        }
        self.labels = labels
    }

    static func weekday(_ date: Date) -> Int { (StatisticsCalendar.calendar.component(.weekday, from: date) + 5) % 7 }

    // 对齐到 2 倍屏的像素，格子边缘清楚。
    static func snap(_ value: CGFloat) -> CGFloat { (value * 2).rounded() / 2 }

    var gridHeight: CGFloat { Self.snap(7 * cell + 6 * gap) }
    var height: CGFloat { gridHeight + Self.labelGap + Self.labelHeight }

    func rect(_ day: HeatmapDay) -> CGRect {
        let stride = cell + gap
        let x = Self.snap(CGFloat(day.column) * stride), y = Self.snap(CGFloat(day.row) * stride)
        return CGRect(x: x, y: y, width: Self.snap(CGFloat(day.column) * stride + cell) - x,
                      height: Self.snap(CGFloat(day.row) * stride + cell) - y)
    }

    func day(at point: CGPoint) -> HeatmapDay? {
        let stride = cell + gap
        guard point.x >= 0, point.y >= 0, point.y < gridHeight else { return nil }
        let index = Int(point.x / stride) * 7 + Int(point.y / stride) - offset
        guard days.indices.contains(index) else { return nil }
        let day = days[index]
        return rect(day).insetBy(dx: -gap / 2, dy: -gap / 2).contains(point) ? day : nil
    }

    func month(at point: CGPoint) -> HeatmapMonth? {
        labels.first { $0.rect.insetBy(dx: -3, dy: -3).contains(point) }?.month
    }
}

private extension Date {
    func isFirstOfMonth(_ calendar: Calendar) -> Bool { calendar.component(.day, from: self) == 1 }
}

// 分档照 Codex 桌面端：以显示范围内有字数日子的 95 百分位为满档，比值过 3/4、1/2、1/4 依次为第 4、3、2 档。
struct HeatmapScale {
    let full: Double

    init(_ counts: [Int]) {
        let sorted = counts.filter { $0 > 0 }.sorted()
        guard !sorted.isEmpty else { full = 0; return }
        let rank = 0.95 * Double(sorted.count - 1)
        let lower = Int(rank.rounded(.down)), upper = Int(rank.rounded(.up))
        full = Double(sorted[lower]) + Double(sorted[upper] - sorted[lower]) * (rank - Double(lower))
    }

    func level(_ count: Int?) -> Int {
        guard let count, count > 0, full > 0 else { return 0 }
        let ratio = Double(count) / full
        return ratio > 0.75 ? 4 : ratio > 0.5 ? 3 : ratio > 0.25 ? 2 : 1
    }
}

// 实心四档蓝取自 Codex 桌面端，深色下越亮越多，浅色下越深越多。空格子按本页卡片底色调过，两种外观下都看得见。
enum HeatmapColor {
    private static let light: [UInt32] = [0xEBEBEB, 0xCCE6FF, 0x66B5FF, 0x0285FF, 0x004F99]
    private static let dark: [UInt32] = [0x393939, 0x013566, 0x004F99, 0x0285FF, 0x66B5FF]

    static func fill(_ level: Int, _ scheme: ColorScheme) -> Color {
        let value = (scheme == .dark ? dark : light)[min(max(level, 0), 4)]
        return Color(.sRGB, red: Double(value >> 16 & 0xFF) / 255, green: Double(value >> 8 & 0xFF) / 255,
                     blue: Double(value & 0xFF) / 255)
    }
}

// 出场动画：格子从 0.7 倍放大并淡入，按列、按行依次错开。
enum HeatmapReveal {
    static let duration = 0.52
    static let columnDelay = 0.008
    static let rowDelay = 0.012
    static let total = duration + 52 * columnDelay + 6 * rowDelay

    // 缓动取 cubic-bezier(.22, 1, .36, 1)，即 easeOutQuint。
    static func progress(_ elapsed: TimeInterval, column: Int, row: Int) -> Double {
        let time = (elapsed - Double(column) * columnDelay - Double(row) * rowDelay) / duration
        return 1 - pow(1 - min(1, max(0, time)), 5)
    }
}

struct ActivityHeatmap: View {
    @ObservedObject var model: SettingsModel
    let range: HeatmapRange
    @Environment(\.colorScheme) private var scheme
    private static let outlineSpace: CGFloat = 3

    var body: some View {
        GeometryReader { geometry in
            let grid = HeatmapGrid(range: range, width: geometry.size.width)
            let stats = model.statistics
            let today = stats.todayKey
            let scale = HeatmapScale(grid.days.compactMap { stats.daily[$0.key] })
            ZStack(alignment: .topLeading) {
                TimelineView(.animation(paused: model.heatmapRevealStart == nil)) { timeline in
                    Canvas { context, _ in
                        context.translateBy(x: Self.outlineSpace, y: Self.outlineSpace)
                        let start = model.heatmapRevealStart
                        let radius = max(1.5, grid.cell * 0.32)
                        for day in grid.days {
                            let progress = start.map { HeatmapReveal.progress(timeline.date.timeIntervalSince($0), column: day.column, row: day.row) } ?? 1
                            guard progress > 0 else { continue }
                            var rect = grid.rect(day)
                            if progress < 1 {
                                let inset = rect.width * (1 - (0.7 + 0.3 * progress)) / 2
                                rect = rect.insetBy(dx: inset, dy: inset)
                            }
                            var cell = context
                            cell.opacity = progress
                            cell.fill(RoundedRectangle(cornerRadius: radius, style: .continuous).path(in: rect),
                                      with: .color(HeatmapColor.fill(scale.level(stats.daily[day.key]), scheme)))
                            if progress == 1, day.key == today || day.key == model.hoveredDay {
                                context.stroke(RoundedRectangle(cornerRadius: radius + 1.5, style: .continuous).path(in: rect.insetBy(dx: -1.5, dy: -1.5)),
                                               with: .color(.primary.opacity(day.key == model.hoveredDay ? 0.85 : 0.45)), lineWidth: 1)
                            }
                        }
                        for label in grid.labels {
                            let hovered = label.month.key == model.hoveredMonth
                            context.draw(Text(label.month.title).font(.system(size: 10))
                                            .foregroundStyle(hovered ? HierarchicalShapeStyle.primary : .tertiary),
                                         at: label.rect.origin, anchor: .topLeading)
                        }
                    }
                    // 今天和悬停的描边画在格子外，画布四周多留一点，贴边格子的描边不被裁掉。
                    .padding(-Self.outlineSpace)
                }
                if let tooltip = tooltip(grid, stats: stats) {
                    HeatmapTooltip(title: tooltip.title, detail: tooltip.detail)
                        .fixedSize()
                        .alignmentGuide(.leading) { size in
                            -min(max(0, tooltip.anchor.midX - size.width / 2), geometry.size.width - size.width)
                        }
                        .alignmentGuide(.top) { size in
                            let above = tooltip.anchor.minY - size.height - 6
                            return -(above >= 0 ? above : tooltip.anchor.maxY + 6)
                        }
                        .allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                var day: String?, month: String?
                if case .active(let point) = phase {
                    day = grid.day(at: point)?.key
                    month = day == nil ? grid.month(at: point)?.key : nil
                }
                if model.hoveredDay != day { model.hoveredDay = day }
                if model.hoveredMonth != month { model.hoveredMonth = month }
            }
            .accessibilityElement()
            .accessibilityLabel("每日输入活动")
        }
        .frame(height: HeatmapGrid(range: range, width: model.heatmapWidth).height)
        .background(GeometryReader { geometry in
            Color.clear
                .onAppear { model.heatmapWidth = geometry.size.width }
                .onChange(of: geometry.size.width) { _, width in model.heatmapWidth = width }
        })
    }

    private func tooltip(_ grid: HeatmapGrid, stats: StatisticsSnapshot) -> (title: String, detail: String, anchor: CGRect)? {
        if let key = model.hoveredDay, let day = grid.days.first(where: { $0.key == key }), let date = StatisticsCalendar.date(key) {
            let weekday = ["周日", "周一", "周二", "周三", "周四", "周五", "周六"][StatisticsCalendar.calendar.component(.weekday, from: date) - 1]
            let detail = stats.daily[key].map { "\(StatisticsCalendar.number($0)) 字" } ?? "暂无记录"
            return ("\(StatisticsCalendar.shortDate(key)) \(weekday)", detail, grid.rect(day))
        }
        if let key = model.hoveredMonth, let label = grid.labels.first(where: { $0.month.key == key }) {
            let parts = key.split(separator: "-")
            let detail = stats.monthSummary(key).map {
                "共 \(StatisticsCalendar.number($0.total)) 字 · 日均 \(StatisticsCalendar.number($0.average)) 字"
            } ?? "暂无记录"
            return ("\(parts[0])年\(Int(parts[1]) ?? 0)月", detail, label.rect)
        }
        return nil
    }
}

// 深色气泡，两行：日期或月份，字数。
private struct HeatmapTooltip: View {
    let title: String
    let detail: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.system(size: 11, weight: .semibold))
            Text(detail).font(.system(size: 11)).foregroundStyle(.white.opacity(0.72)).monospacedDigit()
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color(white: 0.12).opacity(0.96)))
        .shadow(color: .black.opacity(0.22), radius: 6, y: 2)
    }
}

private struct HeatmapLegend: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 3) {
            Text("少").padding(.trailing, 2)
            ForEach(0..<5) { level in
                RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                    .fill(HeatmapColor.fill(level, scheme))
                    .frame(width: 10, height: 10)
            }
            Text("多").padding(.leading, 2)
        }
        .font(.system(size: 10))
        .foregroundStyle(.secondary)
    }
}
