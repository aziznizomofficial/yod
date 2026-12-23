import Charts
import SwiftUI
import YodCore

struct StatsView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dynamicTypeSize) private var textSize
    @State private var deck: Int64?
    @State private var period = StatsReport.Period.month
    @State private var report: StatsReport?
    @State private var sky: Sky?

    private struct Query: Equatable { var deck: Int64?; var period: StatsReport.Period; var changes: Int }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    filters
                    learned
                    if let report { charts(report) } else { ProgressView().padding(60) }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 24)
                .frame(maxWidth: 760)
                .frame(maxWidth: .infinity)
            }
            .background(Color(.systemGroupedBackground))
            .scrollEdgeEffectStyle(.hard, for: .top) // charts would show through the title
            .navigationTitle("Stats")
        }
        .task(id: Query(deck: deck, period: period, changes: app.changes)) { await load() }
    }

    private func load() async {
        let name = deck.flatMap(app.deck)?.fullName, period = period
        do {
            let (new, stars) = try await app.engine.perform { engine in
                let search = try name.map { name in try engine.searchText { $0.deck = name } } ?? ""
                return (try engine.stats(search: search, period: period), try engine.sky(search: search))
            }
            if !Task.isCancelled { withAnimation(.easeOut(duration: 0.25)) { (report, sky) = (new, stars) } }
        } catch { app.show(error) }
    }

    /// One row of filters for everything below it.
    private var filters: some View {
        let layout = textSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))
        return layout {
            Menu {
                Picker("Deck", selection: $deck) {
                    Text("All decks").tag(Int64?.none)
                    ForEach(app.allDecks.filter { $0.cards > 0 }) { Text($0.fullName.replacing("::", with: " › ")).tag(Int64?.some($0.id)) }
                }
            } label: {
                Label(deck.flatMap(app.deck)?.name ?? "All decks", systemImage: "rectangle.stack").lineLimit(1).font(.subheadline.weight(.medium))
                    .padding(.horizontal, 14).padding(.vertical, 6).frame(minHeight: 34).background(Color(.secondarySystemGroupedBackground), in: .capsule)
            }
            Picker("Period", selection: $period) { ForEach(StatsReport.Period.allCases) { Text($0.title).tag($0) } }.pickerStyle(.segmented)
        }
    }

    /// What all the studying has come to: a star for every card learned.
    private var learned: some View {
        ZStack(alignment: .bottomLeading) {
            Color(hex: 0x0B0914)
            if let sky {
                SkyView(sky: sky).transition(.opacity)
                VStack(alignment: .leading, spacing: 0) {
                    Text(sky.stars.count, format: .number).font(.system(size: 54, weight: .bold, design: .rounded)).foregroundStyle(.white)
                        .contentTransition(.numericText(value: Double(sky.stars.count))).minimumScaleFactor(0.5).lineLimit(1)
                    Text(sky.stars.isEmpty ? "Every card you learn becomes a star here." : sky.stars.count == 1 ? "card learned" : "cards learned, each one a star")
                        .font(.subheadline).foregroundStyle(.white.opacity(0.75))
                    if sky.new > 0 { Text("\(sky.new) more since this morning").font(.subheadline.weight(.semibold)).foregroundStyle(Palette.lilac).padding(.top, 2) }
                }
                .background { RoundedRectangle(cornerRadius: 30).fill(Color(hex: 0x0B0914).opacity(0.94)).padding(-18).blur(radius: 12) } // no star behind the words
                .padding(20)
            }
        }
        .frame(height: 236)
        .clipShape(.rect(cornerRadius: 22))
    }

    @ViewBuilder private func charts(_ report: StatsReport) -> some View {
        ChartCard("Every day") { YearMap(days: report.days, goal: app.settings.dailyGoal, activity: app.activity) }
        ChartCard("Cards") { CardStates(report: report) }
        BucketChart(title: "Reviews", unit: "review", buckets: report.reviews,
                    series: [("Learning", Palette.learning), ("Young", Palette.young), ("Mature", Palette.mature)])
        BucketChart(title: "Coming up", unit: "card", buckets: report.forecast, series: [("Due", Palette.accent)], isAhead: true,
                    note: report.overdue > 0 ? "\(report.overdue.formatted()) more are overdue. About \(report.dailyLoad.formatted()) a day in the long run."
                        : report.dailyLoad > 0 ? "About \(report.dailyLoad.formatted()) a day in the long run." : nil)
        BucketChart(title: "Time", unit: "minute", buckets: report.seconds, series: [("Time", Palette.accent)], isTime: true)
        ChartCard("Remembered", note: "Reviews answered with anything but Again. Mature cards have an interval of 21 days or more.") { RetentionTable(rows: report.retention) }
        ChartCard("Answers") { AnswerShares(buttons: report.buttons) }
        ChartCard("Time of day") { HoursChart(hours: report.hours) }
        if report.isFSRS {
            ChartCard("Chance to recall today", note: "You know about \(report.knownCards.named("card")) by heart right now. The average chance is \(report.averageRecall.formatted(.percent.precision(.fractionLength(0)))).") {
                Histogram(bins: report.recall, unit: "%")
            }
            ChartCard("Memory stability", note: "How long until the chance to recall falls to 90%, up to the time below each bar.") { Histogram(bins: report.intervals) }
            ChartCard("Difficulty", note: "On average \(Int(report.averageDifficulty.rounded()))%.") { Histogram(bins: report.difficulty, unit: "%") }
        } else {
            ChartCard("Intervals", note: "How far apart the reviews are, up to the time below each bar.") { Histogram(bins: report.intervals) }
            ChartCard("Ease", note: "On average \(Int(report.averageDifficulty.rounded()))%.") { Histogram(bins: report.difficulty, unit: "%") }
        }
        BucketChart(title: "Added", unit: "card", buckets: report.added, series: [("Added", Palette.accent)])
    }
}

// MARK: - Frame

struct ChartCard<Content: View>: View {
    var title: String
    var headline: String?
    var note: String?
    @ViewBuilder var content: Content

    init(_ title: String, headline: String? = nil, note: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.headline = headline
        self.note = note
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                if let headline { Text(headline).font(.subheadline).foregroundStyle(.secondary).contentTransition(.numericText()) }
            }
            content
            if let note { Text(note).font(.footnote).foregroundStyle(.secondary) }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 22))
    }
}

private struct Legend: View {
    var items: [(String, Color)]
    var body: some View {
        HStack(spacing: 14) {
            ForEach(items, id: \.0) { name, color in
                HStack(spacing: 5) {
                    RoundedRectangle(cornerRadius: 3).fill(color).frame(width: 10, height: 10)
                    Text(name).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .accessibilityHidden(true)
    }
}

private struct NothingYet: View {
    var body: some View {
        Text("Nothing here yet.").font(.subheadline).foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 90)
    }
}

// MARK: - Charts

/// Bars over time. Touch one and the line under the title says what it holds.
private struct BucketChart: View {
    var title: String
    var unit: String
    var buckets: [StatsReport.Bucket]
    var series: [(name: String, color: Color)]
    var isAhead = false
    /// The buckets hold seconds. The chart shows minutes.
    var isTime = false
    var note: String?
    @Environment(AppModel.self) private var app
    @State private var touched: Double?

    private var picked: StatsReport.Bucket? { touched.flatMap { day in buckets.first { Double($0.start) - 0.5 <= day && day < Double($0.end) + 0.5 } } }
    private var total: Int { buckets.reduce(0) { $0 + $1.total } }
    private var scale: Double { isTime ? 60 : 1 }

    var body: some View {
        ChartCard(title, headline: headline, note: note) {
            if total == 0 { NothingYet() } else {
                chart
                if series.count > 1 { Legend(items: series) }
            }
        }
        .sensoryFeedback(.selection, trigger: picked?.start)
    }

    private var headline: String {
        if let picked {
            let day = picked.start == picked.end ? name(picked.start) : "\(name(picked.start)) – \(name(picked.end))"
            let parts = series.count > 1 && picked.total > 0
                ? " (" + zip(series, picked.values).filter { $1 > 0 }.map { "\($1.formatted()) \($0.name.lowercased())" }.joined(separator: ", ") + ")" : ""
            return "\(day): \(amount(picked.total))\(parts)"
        }
        let days = max(1, (buckets.last?.end ?? 0) - (buckets.first?.start ?? 0) + 1)
        let average = isTime ? amount(total / days) : (Double(total) / Double(days)).formatted(.number.precision(.fractionLength(0...(total < days * 10 ? 1 : 0))))
        return "\(amount(total)), \(average) a day"
    }

    private func amount(_ value: Int) -> String {
        guard isTime else { return value.named(unit) }
        let units: Set<Duration.UnitsFormatStyle.Unit> = value < 60 ? [.seconds] : [.hours, .minutes]
        return Duration.seconds(value).formatted(.units(allowed: units, width: .abbreviated, fractionalPart: .hide(rounded: .toNearestOrAwayFromZero)))
    }

    private var chart: some View {
        Chart(buckets) { bucket in
            let width = Double(bucket.end - bucket.start + 1), gap = width * 0.14
            let steps = Self.stack(bucket.values)
            ForEach(steps.indices, id: \.self) { i in
                if steps[i].high > steps[i].low {
                    RectangleMark(
                        xStart: .value("From", Double(bucket.start) - 0.5 + gap), xEnd: .value("To", Double(bucket.end) + 0.5 - gap),
                        yStart: .value(unit, Double(steps[i].low) / scale), yEnd: .value(unit, Double(steps[i].high) / scale))
                    .foregroundStyle(series[i].color)
                    .cornerRadius(steps[i].isTop ? 3 : 0)
                    .opacity(picked == nil || picked == bucket ? 1 : 0.35)
                    .accessibilityLabel("\(name(bucket.start)), \(series[i].name)")
                    .accessibilityValue(amount(steps[i].high - steps[i].low))
                }
            }
        }
        .chartXScale(domain: Double(buckets.first?.start ?? 0) - 0.5...Double(buckets.last?.end ?? 0) + 0.5)
        .chartXSelection(value: $touched)
        .chartXAxis {
            AxisMarks(values: ticks) { value in
                AxisValueLabel(anchor: value.index == 0 ? .topLeading : value.index == ticks.count - 1 ? .topTrailing : .top) {
                    if let day = value.as(Double.self) { Text(name(Int(day))) }
                }
            }
        }
        .chartYAxis {
            AxisMarks(values: .automatic(desiredCount: 3)) { value in
                AxisGridLine(stroke: .init(lineWidth: 0.5))
                AxisValueLabel { if let number = value.as(Double.self) { Text(number.formatted() + (isTime ? "m" : "")) } }
            }
        }
        .frame(height: 170)
    }

    private var ticks: [Double] {
        guard let first = buckets.first?.start, let last = buckets.last?.end else { return [] }
        return [Double(first), (Double(first + last) / 2).rounded(), Double(last)]
    }

    private func name(_ day: Int) -> String { day == 0 ? "today" : app.activity.name(of: day) }

    private static func stack(_ values: [Int]) -> [(low: Int, high: Int, isTop: Bool)] {
        var sum = 0
        let top = values.lastIndex { $0 > 0 }
        return values.enumerated().map { i, value in
            defer { sum += value }
            return (sum, sum + value, i == top)
        }
    }

}

extension Activity {
    /// "27 Dec", or month and year for a day that is far away.
    fileprivate func name(of day: Int) -> String {
        date(day).formatted(abs(day) > 300 ? .dateTime.month(.abbreviated).year() : .dateTime.day().month(.abbreviated))
    }
}

/// A year of study days, one square each. One hue: the more answers, the stronger.
private struct YearMap: View {
    var days: [Int: Int]
    var goal: Int
    var activity: Activity
    @State private var picked: Int?
    private let size = 13.0, gap = 3.0, weeks = 53

    /// Column and row of a day, with weeks starting where the person's calendar starts them.
    private var today: Int {
        let calendar = Calendar.current
        return (calendar.component(.weekday, from: activity.today) - calendar.firstWeekday + 7) % 7
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ScrollView(.horizontal) {
                Canvas { context, _ in draw(context) }
                    .frame(width: Double(weeks) * (size + gap), height: 7 * (size + gap) + 16)
                    .contentShape(.rect)
                    .onTapGesture { point in
                        let offset = (Int(point.x / (size + gap)) - weeks + 1) * 7 + Int((point.y - 16) / (size + gap)) - today
                        picked = offset <= 0 && offset != picked && point.y > 16 ? offset : nil
                    }
            }
            .scrollIndicators(.hidden)
            .defaultScrollAnchor(.trailing)
            Text(caption).font(.footnote).foregroundStyle(.secondary).contentTransition(.numericText())
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(caption)
        .sensoryFeedback(.selection, trigger: picked)
    }

    private var caption: String {
        if let picked { return "\(activity.name(of: picked)): \(days[picked, default: 0].named("answer"))" }
        let studied = days.filter { $0.key > -365 && $0.value > 0 }.count
        return studied == 0 ? "Each square is a day. Study to fill it." : "Studied on \(studied) of the last 365 days"
    }

    private func draw(_ context: GraphicsContext) {
        var lastMonth = -1
        for week in 0..<weeks {
            for row in 0..<7 {
                let offset = (week - weeks + 1) * 7 + row - today
                guard offset <= 0 else { continue }
                let x = Double(week) * (size + gap), y = Double(row) * (size + gap) + 16
                let square = Path(roundedRect: CGRect(x: x, y: y, width: size, height: size), cornerRadius: 3.5)
                context.fill(square, with: .color(color(days[offset, default: 0])))
                if picked == offset { context.stroke(square, with: .color(.primary), lineWidth: 1.5) }
                if row == 0 {
                    let date = activity.date(offset)
                    let month = Calendar.current.component(.month, from: date)
                    if month != lastMonth, week < weeks - 2 {
                        if lastMonth != -1 || week == 0 {
                            context.draw(Text(date, format: .dateTime.month(.abbreviated)).font(.system(size: 10)).foregroundStyle(.secondary), at: CGPoint(x: x, y: 5), anchor: .leading)
                        }
                        lastMonth = month
                    }
                }
            }
        }
    }

    private func color(_ count: Int) -> Color {
        guard count > 0 else { return Color(.tertiarySystemFill) }
        let share = Double(count) / Double(max(1, goal))
        return Palette.accent.opacity(share < 0.34 ? 0.3 : share < 0.67 ? 0.5 : share < 1 ? 0.75 : 1)
    }
}

/// The whole collection as one bar, from new to mature.
private struct CardStates: View {
    var report: StatsReport
    private static let names: [StatsReport.Part.Kind: (String, Color)] = [
        .new: ("New", Palette.new), .learning: ("Learning", Palette.learning), .young: ("Young", Palette.young),
        .mature: ("Mature", Palette.mature), .inactive: ("Suspended or buried", Palette.inactive),
    ]

    var body: some View {
        let parts = report.parts.filter { $0.count > 0 }
        if parts.isEmpty { NothingYet() } else {
            GeometryReader { space in
                let room = space.size.width - Double(parts.count - 1) * 2
                HStack(spacing: 2) {
                    ForEach(parts) { part in
                        RoundedRectangle(cornerRadius: 4).fill(Self.names[part.kind]!.1)
                            .frame(width: max(4, room * Double(part.count) / Double(report.cards)))
                    }
                }
            }
            .frame(height: 24)
            .clipShape(.rect(cornerRadius: 6))
            .accessibilityHidden(true)
            VStack(spacing: 7) {
                ForEach(parts) { part in
                    let (name, color) = Self.names[part.kind]!
                    HStack(spacing: 8) {
                        RoundedRectangle(cornerRadius: 3).fill(color).frame(width: 10, height: 10)
                        Text(name)
                        Spacer()
                        Text((Double(part.count) / Double(report.cards)).formatted(.percent.precision(.fractionLength(0...1)))).foregroundStyle(.secondary)
                        Text(part.count, format: .number).monospacedDigit().frame(minWidth: 58, alignment: .trailing)
                    }
                    .font(.subheadline)
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }
}

private struct RetentionTable: View {
    var rows: [StatsReport.Retention]
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        let hasRoom = !textSize.isAccessibilitySize
        Grid(alignment: .trailing, horizontalSpacing: hasRoom ? 14 : 8, verticalSpacing: 9) {
            GridRow {
                Text("").gridColumnAlignment(.leading)
                Text("Young"); Text("Mature"); Text("All")
                if hasRoom { Text("Reviews") }
            }
            .font(.caption).foregroundStyle(.secondary)
            ForEach(rows) { row in
                GridRow {
                    Text(row.title).foregroundStyle(row.all.total == 0 ? .secondary : .primary)
                    share(row.young); share(row.mature); share(row.all).bold()
                    if hasRoom { Text(row.all.total, format: .number).foregroundStyle(.secondary) }
                }
            }
        }
        .font(.subheadline.monospacedDigit())
        .frame(maxWidth: .infinity)
        .lineLimit(1)
        .minimumScaleFactor(0.75)
    }
    private func share(_ value: (passed: Int, total: Int)) -> Text {
        value.total == 0 ? Text("–").foregroundStyle(.tertiary) : Text((Double(value.passed) / Double(value.total)).formatted(.percent.precision(.fractionLength(0))))
    }
}

private struct AnswerShares: View {
    var buttons: [[Int]]
    private let titles = ["Learning", "Young", "Mature"]
    var body: some View {
        if buttons.joined().allSatisfy({ $0 == 0 }) { NothingYet() } else {
            VStack(spacing: 12) {
                ForEach(Array(zip(titles, buttons)), id: \.0) { title, counts in
                    let total = counts.reduce(0, +)
                    if total > 0 { row(title, counts, total) }
                }
                Legend(items: Rating.buttons.map { ($0.title, $0.color) }).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func row(_ title: String, _ counts: [Int], _ total: Int) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(title).font(.subheadline)
                Spacer()
                Text(total.named("answer")).font(.caption).foregroundStyle(.secondary)
            }
            GeometryReader { space in
                let used = counts.count { $0 > 0 }
                let room = space.size.width - Double(max(0, used - 1)) * 2
                HStack(spacing: 2) {
                    ForEach(counts.indices, id: \.self) { i in
                        if counts[i] > 0 {
                            let width = max(4, room * Double(counts[i]) / Double(total))
                            RoundedRectangle(cornerRadius: 4).fill(Rating.buttons[i].color).frame(width: width)
                                .overlay(alignment: .leading) {
                                    if width > 44 {
                                        Text((Double(counts[i]) / Double(total)).formatted(.percent.precision(.fractionLength(0))))
                                            .font(.caption2.weight(.semibold)).foregroundStyle(.white).padding(.leading, 7)
                                    }
                                }
                        }
                    }
                }
            }
            .frame(height: 24)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(zip(Rating.buttons, counts).map { "\($0.title) \($1)" }.joined(separator: ", "))
    }
}

/// How much and how well, hour by hour. Two charts, because the two measures have different scales.
private struct HoursChart: View {
    var hours: [StatsReport.Hour]
    @State private var touched: Double?
    @Environment(\.dynamicTypeSize) private var textSize
    private var picked: StatsReport.Hour? { touched.flatMap { hour in hours.first { $0.hour == Int(hour.rounded()) } } }

    var body: some View {
        let used = hours.filter { $0.total > 0 }
        if used.isEmpty { NothingYet() } else {
            Text(headline(used)).font(.subheadline).foregroundStyle(.secondary).contentTransition(.numericText())
            Chart(hours) { hour in
                RectangleMark(xStart: .value("Hour", Double(hour.hour) - 0.36), xEnd: .value("Hour", Double(hour.hour) + 0.36),
                              yStart: .value("Reviews", 0), yEnd: .value("Reviews", hour.total))
                .foregroundStyle(Palette.accent).cornerRadius(3)
                .opacity(picked == nil || picked == hour ? 1 : 0.35)
                .accessibilityLabel("\(hour.hour):00")
                .accessibilityValue(hour.total.named("review"))
            }
            .chartXScale(domain: -0.5...23.5)
            .chartXSelection(value: $touched)
            .chartXAxis(.hidden)
            .chartYAxis { AxisMarks(values: .automatic(desiredCount: 2)) { AxisGridLine(stroke: .init(lineWidth: 0.5)); AxisValueLabel() } }
            .frame(height: 100)
            Chart(used.filter { $0.total >= 5 }) { hour in
                LineMark(x: .value("Hour", Double(hour.hour)), y: .value("Remembered", Double(hour.correct) / Double(hour.total)))
                    .foregroundStyle(Palette.accent).lineStyle(.init(lineWidth: 2, lineCap: .round, lineJoin: .round))
                    .accessibilityHidden(true)
                PointMark(x: .value("Hour", Double(hour.hour)), y: .value("Remembered", Double(hour.correct) / Double(hour.total)))
                    .foregroundStyle(Palette.accent).symbolSize(28)
                    .accessibilityLabel("\(hour.hour):00")
                    .accessibilityValue("\((Double(hour.correct) / Double(hour.total)).formatted(.percent.precision(.fractionLength(0)))) remembered")
            }
            .chartXScale(domain: -0.5...23.5)
            .chartYScale(domain: 0...1)
            .chartXSelection(value: $touched)
            .chartXAxis { AxisMarks(values: textSize.isAccessibilitySize ? [6.0, 18] : [0.0, 6, 12, 18, 23]) { value in AxisValueLabel(anchor: value.as(Double.self) == 0 ? .topLeading : value.as(Double.self) == 23 ? .topTrailing : .top) { if let hour = value.as(Double.self) { Text(String(format: "%02d:00", Int(hour))) } } } }
            .chartYAxis { AxisMarks(values: textSize.isAccessibilitySize ? [0, 0.8] : [0, 0.5, 1]) { AxisGridLine(stroke: .init(lineWidth: 0.5)); AxisValueLabel(format: FloatingPointFormatStyle<Double>.Percent()) } }
            .frame(height: 96)
        }
    }

    private func headline(_ used: [StatsReport.Hour]) -> String {
        if let picked {
            return String(format: "%02d:00", picked.hour) + ": \(picked.total.named("review"))" + (picked.total > 0 ? ", \((Double(picked.correct) / Double(picked.total)).formatted(.percent.precision(.fractionLength(0)))) remembered" : "")
        }
        let best = used.filter { $0.total >= 20 }.max { Double($0.correct) / Double($0.total) < Double($1.correct) / Double($1.total) }
        return best.map { "You remember best around \(String(format: "%02d:00", $0.hour))" } ?? "Reviews above, share remembered below"
    }
}

private struct Histogram: View {
    var bins: [StatsReport.Bin]
    var unit = ""
    @State private var touched: String?

    var body: some View {
        if bins.allSatisfy({ $0.count == 0 }) { NothingYet() } else {
            if let bin = bins.first(where: { $0.label == touched }) {
                Text("\(bin.label)\(unit): \(bin.count.named("card"))").font(.subheadline).foregroundStyle(.secondary)
            }
            Chart(bins) { bin in
                BarMark(x: .value("Range", bin.label), y: .value("Cards", bin.count), width: .ratio(0.72))
                    .foregroundStyle(Palette.accent).cornerRadius(3)
                    .opacity(touched == nil || touched == bin.label ? 1 : 0.35)
            }
            .chartXSelection(value: $touched)
            .chartXAxis { AxisMarks { value in AxisValueLabel { if let bin = bins[safe: value.index] { Text(bin.short + (value.index == 0 ? unit : "")).font(.caption2) } } } }
            .chartYAxis { AxisMarks(values: .automatic(desiredCount: 3)) { AxisGridLine(stroke: .init(lineWidth: 0.5)); AxisValueLabel() } }
            .frame(height: 160)
        }
    }
}
