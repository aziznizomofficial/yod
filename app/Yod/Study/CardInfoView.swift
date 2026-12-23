import Charts
import SwiftUI
import YodCore

struct CardInfoView: View {
    var card: Int64
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var stats: Anki_Stats_CardStatsResponse?

    var body: some View {
        NavigationStack {
            List {
                if let stats {
                    if stats.hasFsrsRetrievability { memory(stats) }
                    schedule(stats)
                    if !stats.revlog.isEmpty { history(stats) }
                    about(stats)
                }
            }
            .overlay { if stats == nil { ProgressView() } }
            .navigationTitle("Card info")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done", systemImage: "checkmark") { dismiss() } } }
        }
        .halfSheet()
        .task {
            let card = card
            do { stats = try await app.engine.perform { try $0.cardStats(.init(card)) } } catch { app.show(error); dismiss() }
        }
    }

    private func memory(_ stats: Anki_Stats_CardStatsResponse) -> some View {
        Section("Memory") {
            FigureRow {
                Figure(value: Double(stats.fsrsRetrievability).formatted(.percent.precision(.fractionLength(0))), label: "chance to recall now", color: Palette.accent)
                Figure(value: Self.days(Double(stats.memoryState.stability)), label: "stability")
                Figure(value: (Double(stats.memoryState.difficulty - 1) / 9).formatted(.percent.precision(.fractionLength(0))), label: "difficulty")
            }
            .padding(.vertical, 6)
            forgettingCurve(stats)
        }
    }

    /// How recall is expected to fade from the last review on, with the wanted level as a line.
    private func forgettingCurve(_ stats: Anki_Stats_CardStatsResponse) -> some View {
        let stability = max(0.1, Double(stats.memoryState.stability))
        let decay = -Double(stats.fsrsParams.count == 21 ? stats.fsrsParams[20] : 0.5)
        let factor = pow(0.9, 1 / decay) - 1
        let last = stats.hasLatestReview ? Double(stats.latestReview) : Date.now.timeIntervalSince1970
        let now = max(0, (Date.now.timeIntervalSince1970 - last) / 86_400)
        let end = max(stability * 1.6, now * 1.25, 1)
        let recall = { (day: Double) -> Double in pow(1 + factor * day / stability, decay) }
        let curve: [CurvePoint] = (0..<60).map { i in
            let day = end * Double(i) / 59
            return CurvePoint(day: day, recall: recall(day))
        }
        let bottom = max(0, min(0.5, recall(end) - 0.05))
        return Chart {
            ForEach(curve) { point in
                LineMark(x: .value("Day", point.day), y: .value("Recall", point.recall)).foregroundStyle(Palette.accent)
            }
            if stats.hasDesiredRetention { goalLine(Double(stats.desiredRetention)) }
            nowLine(now)
        }
        .chartYScale(domain: bottom...1)
        .chartYAxis { AxisMarks(format: FloatingPointFormatStyle<Double>.Percent()) }
        .chartXAxis { AxisMarks { value in AxisValueLabel { if let day = value.as(Double.self) { Text("\(Int(day)) d") } } } }
        .frame(height: 150)
        .padding(.vertical, 8)
        .accessibilityLabel("Forgetting curve")
    }

    private struct CurvePoint: Identifiable { var day, recall: Double; var id: Double { day } }

    private func goalLine(_ share: Double) -> some ChartContent {
        RuleMark(y: .value("Goal", share)).lineStyle(StrokeStyle(lineWidth: 1.5, dash: [6, 4])).foregroundStyle(Color.secondary)
            .annotation(position: .top, alignment: .leading) {
                Text("goal \(share.formatted(.percent.precision(.fractionLength(0))))").font(.caption2).foregroundStyle(.secondary)
            }
    }

    private func nowLine(_ day: Double) -> some ChartContent {
        RuleMark(x: .value("Now", day)).lineStyle(StrokeStyle(lineWidth: 1.5, dash: [6, 4])).foregroundStyle(Color.secondary)
            .annotation(position: .top, alignment: .center, overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))) {
                Text("now").font(.caption2).foregroundStyle(.secondary)
            }
    }

    private func schedule(_ stats: Anki_Stats_CardStatsResponse) -> some View {
        Section("Schedule") {
            if stats.hasDueDate { row("Due", Self.date(stats.dueDate)) }
            if stats.hasDuePosition { row("Position in new cards", stats.duePosition.formatted()) }
            if stats.interval > 0 { row("Interval", Self.days(Double(stats.interval))) }
            if !stats.fsrsEnabled, stats.ease > 0 { row("Ease", (Double(stats.ease) / 1000).formatted(.percent)) }
            row("Reviews", stats.reviews.formatted())
            row("Forgotten", stats.lapses.formatted())
            if stats.reviews > 0 { row("Average time", "\(Double(stats.averageSecs).formatted(.number.precision(.fractionLength(1)))) s") }
        }
    }

    private func history(_ stats: Anki_Stats_CardStatsResponse) -> some View {
        Section("History") {
            ForEach(Array(stats.revlog.enumerated()), id: \.offset) { _, entry in
                HStack(spacing: 12) {
                    let rating = Rating.buttons[safe: Int(entry.buttonChosen) - 1]
                    Circle().fill(rating?.color ?? .gray).frame(width: 9, height: 9)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(rating?.title ?? "Rescheduled")
                        Text(Self.date(entry.time, time: true)).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if entry.interval > 0 { Text(Self.span(Double(entry.interval))).foregroundStyle(.secondary).monospacedDigit() }
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func about(_ stats: Anki_Stats_CardStatsResponse) -> some View {
        Section("About") {
            row("Deck", stats.deck.replacing("::", with: " › "))
            if stats.hasOriginalDeck { row("Home deck", stats.originalDeck.replacing("::", with: " › ")) }
            row("Options", stats.preset)
            row("Note type", stats.notetype)
            row("Card type", stats.cardType)
            row("Added", Self.date(stats.added))
            if stats.hasFirstReview { row("First review", Self.date(stats.firstReview)) }
        }
    }

    private func row(_ title: String, _ value: String) -> some View {
        LabeledContent(title) { Text(value).textSelection(.enabled) }
    }

    private static func date(_ seconds: Int64, time: Bool = false) -> String {
        Date(timeIntervalSince1970: TimeInterval(seconds)).formatted(date: .abbreviated, time: time ? .shortened : .omitted)
    }
    static func days(_ days: Double) -> String { span(days * 86_400) }
    static func span(_ seconds: Double) -> String {
        switch seconds {
        case ..<3600: "\(Int((seconds / 60).rounded(.up))) min"
        case ..<86_400: "\((seconds / 3600).formatted(.number.precision(.fractionLength(0...1)))) h"
        case ..<(86_400 * 30): "\((seconds / 86_400).formatted(.number.precision(.fractionLength(0)))) d"
        case ..<(86_400 * 365): "\((seconds / 86_400 / 30.4).formatted(.number.precision(.fractionLength(0...1)))) mo"
        default: "\((seconds / 86_400 / 365).formatted(.number.precision(.fractionLength(0...1)))) y"
        }
    }
}

struct DueDateView: View {
    var count: Int
    var apply: (String) -> Void
    @Environment(\.scenePhase) private var phase
    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var app
    @State private var chosen: Date?
    @State private var changesInterval = false

    private var date: Date { chosen ?? app.activity.date(1) }
    private var days: Int { date.daysFromToday(now: app.activity.today) }

    var body: some View {
        NavigationStack {
            Form {
                DatePicker("Due", selection: Binding(get: { date }, set: { chosen = $0 }), in: app.activity.today..., displayedComponents: .date)
                    .datePickerStyle(.graphical)
                Toggle("Also set the interval to \(max(1, days)) \(max(1, days) == 1 ? "day" : "days")", isOn: $changesInterval)
            }
            .navigationTitle(count == 1 ? "Due date" : "Due date for \(count) cards")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", systemImage: "xmark") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Set", systemImage: "checkmark") {
                        apply("\(days)\(changesInterval ? "!" : "")")
                        dismiss()
                    }
                }
            }
        }
        .presentationDetents([.large])
        .task(id: phase) { if phase == .active, app.activity.isOver { await app.refresh() } } // a new day began while this session was open
    }
}
