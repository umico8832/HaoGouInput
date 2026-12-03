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

    // 本月已过天数里的日均。
    var monthAverage: Int {
        let day = StatisticsCalendar.calendar.component(.day, from: Date())
        return monthTotal / max(1, day)
    }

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

    var busiestDay: (key: String, count: Int)? {
        let today = todayKey
        return daily.lazy.filter { $0.value > 0 && $0.key <= today }.max { $0.value < $1.value || ($0.value == $1.value && $0.key > $1.key) }
            .map { ($0.key, $0.value) }
    }

    var years: [Int] {
        let current = StatisticsCalendar.calendar.component(.year, from: Date())
        var earliest = current
        if let installed { earliest = min(earliest, StatisticsCalendar.calendar.component(.year, from: installed)) }
        for key in daily.keys { if let year = Int(key.prefix(4)) { earliest = min(earliest, year) } }
        earliest = max(earliest, current - 100)
        return Array((earliest...current).reversed())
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
                StatTile(title: "累计", value: stats.total,
                         caption: stats.installed.map { "自 \(StatisticsCalendar.longDate($0))" } ?? " ")
            }
            if stats.saveFailed {
                Label("字数暂未保存，请检查磁盘空间和数据目录权限。", systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(Color(nsColor: .systemOrange))
            } else if stats.total == nil {
                Text("切换到好狗输入法打几个字后，这里会显示统计。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            ActivityCard(model: model)
        }
        .onAppear { model.refreshStatistics() }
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
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardBackground()
    }
}

private struct ActivityCard: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        let stats = model.statistics
        let years = stats.years
        let year = years.contains(model.statisticsYear ?? 0) ? model.statisticsYear! : years[0]
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center) {
                Text("输入活动").font(.system(size: 13, weight: .semibold))
                Spacer()
                if years.count > 1 {
                    Picker("年份", selection: Binding(get: { year }, set: { model.statisticsYear = $0 })) {
                        ForEach(years, id: \.self) { Text(verbatim: "\($0) 年").tag($0) }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .fixedSize()
                } else {
                    Text(verbatim: "\(year) 年").font(.system(size: 12)).foregroundStyle(.secondary)
                }
            }
            ActivityHeatmap(model: model, year: year)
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
    }
}

// MARK: 热力图

private struct HeatmapDay {
    let key: String
    let column: Int
    let row: Int
    let month: Int
    let firstOfMonth: Bool
}

private struct HeatmapGrid {
    static let labelWidth: CGFloat = 22
    static let monthHeight: CGFloat = 18

    let days: [HeatmapDay]
    let columns: Int
    let step: CGFloat
    let box: CGFloat

    init(year: Int, width: CGFloat) {
        let calendar = StatisticsCalendar.calendar
        let first = calendar.date(from: DateComponents(year: year, month: 1, day: 1, hour: 12)) ?? Date()
        // 周一在第一行。
        let offset = (calendar.component(.weekday, from: first) + 5) % 7
        let count = calendar.range(of: .day, in: .year, for: first)?.count ?? 365
        var days: [HeatmapDay] = []
        for index in 0..<count {
            guard let date = calendar.date(byAdding: .day, value: index, to: first) else { continue }
            let parts = calendar.dateComponents([.month, .day], from: date)
            days.append(HeatmapDay(key: StatisticsCalendar.key(date), column: (offset + index) / 7, row: (offset + index) % 7,
                                   month: parts.month ?? 1, firstOfMonth: parts.day == 1))
        }
        self.days = days
        columns = (offset + count + 6) / 7
        step = max(6, min(16, (width - Self.labelWidth) / CGFloat(columns)))
        box = (step * 0.8).rounded(.down)
    }

    var height: CGFloat { Self.monthHeight + 7 * step }

    func rect(_ day: HeatmapDay) -> CGRect {
        CGRect(x: Self.labelWidth + CGFloat(day.column) * step, y: Self.monthHeight + CGFloat(day.row) * step, width: box, height: box)
    }

    func day(at point: CGPoint) -> HeatmapDay? {
        let column = Int(((point.x - Self.labelWidth) / step).rounded(.down))
        let row = Int(((point.y - Self.monthHeight) / step).rounded(.down))
        guard point.x >= Self.labelWidth, point.y >= Self.monthHeight, (0..<7).contains(row) else { return nil }
        return days.first { $0.column == column && $0.row == row }.flatMap { rect($0).insetBy(dx: -1, dy: -1).contains(point) ? $0 : nil }
    }
}

enum HeatmapColor {
    static let empty = Color.primary.opacity(0.08)
    static let future = Color.primary.opacity(0.03)
    static let levels: [Color] = [0.3, 0.5, 0.72, 1].map { Color(nsColor: .systemBlue).opacity($0) }

    static func color(_ count: Int?, maximum: Int, future: Bool) -> Color {
        if future { return Self.future }
        guard let count, count > 0 else { return empty }
        let value = Double(count) / Double(max(1, maximum))
        return levels[value > 0.75 ? 3 : value > 0.4 ? 2 : value > 0.15 ? 1 : 0]
    }
}

private struct ActivityHeatmap: View {
    @ObservedObject var model: SettingsModel
    let year: Int

    var body: some View {
        GeometryReader { geometry in
            let grid = HeatmapGrid(year: year, width: geometry.size.width)
            let stats = model.statistics
            let today = stats.todayKey
            let maximum = grid.days.filter { $0.key <= today }.compactMap { stats.daily[$0.key] }.max() ?? 1
            ZStack(alignment: .topLeading) {
                Canvas { context, _ in
                    for day in grid.days {
                        let rect = grid.rect(day)
                        let radius = max(1.5, grid.box * 0.22)
                        let color = HeatmapColor.color(stats.daily[day.key], maximum: maximum, future: day.key > today)
                        context.fill(Path(roundedRect: rect, cornerRadius: radius), with: .color(color))
                        if day.key == today || day.key == model.hoveredDay {
                            context.stroke(Path(roundedRect: rect.insetBy(dx: -1, dy: -1), cornerRadius: radius + 1),
                                           with: .color(.primary.opacity(day.key == model.hoveredDay ? 0.85 : 0.4)), lineWidth: 1)
                        }
                        if day.firstOfMonth {
                            context.draw(Text("\(day.month)月").font(.system(size: 10)).foregroundColor(.secondary),
                                         at: CGPoint(x: rect.minX, y: 0), anchor: .topLeading)
                        }
                    }
                    for (row, title) in [(0, "一"), (2, "三"), (4, "五")] {
                        context.draw(Text(title).font(.system(size: 10)).foregroundColor(.secondary),
                                     at: CGPoint(x: 0, y: HeatmapGrid.monthHeight + CGFloat(row) * grid.step + grid.box / 2), anchor: .leading)
                    }
                }
                if let key = model.hoveredDay, let day = grid.days.first(where: { $0.key == key }) {
                    HeatmapTooltip(text: tooltip(key, stats: stats, today: today))
                        .fixedSize()
                        .alignmentGuide(.leading) { size in
                            let x = grid.rect(day).midX - size.width / 2
                            return -min(max(0, x), geometry.size.width - size.width)
                        }
                        .alignmentGuide(.top) { size in
                            let above = grid.rect(day).minY - size.height - 6
                            return -(above >= 0 ? above : grid.rect(day).maxY + 6)
                        }
                        .allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let point): model.hoveredDay = grid.day(at: point)?.key
                case .ended: model.hoveredDay = nil
                }
            }
            .accessibilityElement()
            .accessibilityLabel("每日输入活动")
        }
        .frame(height: HeatmapGrid(year: year, width: model.heatmapWidth).height)
        .background(GeometryReader { geometry in
            Color.clear
                .onAppear { model.heatmapWidth = geometry.size.width }
                .onChange(of: geometry.size.width) { _, width in model.heatmapWidth = width }
        })
    }

    private func tooltip(_ key: String, stats: StatisticsSnapshot, today: String) -> String {
        let parts = key.split(separator: "-").compactMap { Int($0) }
        let date = parts.count == 3 ? "\(parts[1])月\(parts[2])日" : key
        if key > today { return date + " · 尚未到达" }
        if let count = stats.daily[key] { return date + " · 输入 \(StatisticsCalendar.number(count)) 字" }
        return date + " · 暂无记录"
    }
}

private struct HeatmapTooltip: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .medium))
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Color.primary.opacity(0.12)))
            .shadow(color: .black.opacity(0.25), radius: 6, y: 2)
    }
}

private struct HeatmapLegend: View {
    var body: some View {
        HStack(spacing: 3) {
            Text("少").padding(.trailing, 2)
            ForEach(0..<5) { level in
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(level == 0 ? HeatmapColor.empty : HeatmapColor.levels[level - 1])
                    .frame(width: 10, height: 10)
            }
            Text("多").padding(.leading, 2)
        }
        .font(.system(size: 10))
        .foregroundStyle(.secondary)
    }
}
