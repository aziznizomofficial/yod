import Charts
import SwiftUI
import YodCore

/// What a number of new cards a day means for the months ahead. FSRS plays every day with the person's own cards.
struct OutlookView: View {
    let model: DeckOptionsModel
    private let saved: StudyPlan
    @State private var plan: StudyPlan
    @State private var span = Span.year
    @State private var before: Outlook?
    @State private var after: Outlook?
    @State private var picked: Int?
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss

    enum Span: Int, CaseIterable, Identifiable {
        case quarter = 91, year = 365, three = 1095, ten = 3650
        var id: Self { self }
        var title: String { switch self { case .quarter: "3 months"; case .year: "1 year"; case .three: "3 years"; case .ten: "10 years" } }
        /// Days behind one point of the line.
        var step: Int { switch self { case .quarter: 3; case .year: 7; case .three: 21; case .ten: 70 } }
    }

    init(model: DeckOptionsModel, plan: StudyPlan) {
        self.model = model
        saved = plan
        _plan = State(initialValue: plan)
    }

    private struct Query: Equatable { var plan: StudyPlan; var span: Span }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                controls
                if let after { answer(after) } else { ProgressView().padding(60) }
                Text("FSRS plays through every day with your own cards and the way you have answered so far. Real life will differ a little.")
                    .font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 6)
            }
            .padding(16)
            .frame(maxWidth: 760)
            .frame(maxWidth: .infinity)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Look ahead")
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Use this plan", systemImage: "checkmark") { model.use(plan); dismiss() }.disabled(plan == saved)
            }
        }
        .task(id: Query(plan: plan, span: span)) { await look() }
    }

    private func look() async {
        // A slider sends many values; wait until it rests.
        if after != nil { try? await Task.sleep(for: .milliseconds(180)) }
        guard !Task.isCancelled else { return }
        let plan = plan, saved = saved, days = span.rawValue
        do {
            let (new, old) = try await app.engine.perform { engine in
                let new = try engine.outlook(plan, days: days)
                return (new, plan == saved ? new : try engine.outlook(saved, days: days))
            }
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.25)) { (after, before) = (new, old) }
        } catch { app.show(error) }
    }

    // MARK: Controls

    private var controls: some View {
        VStack(alignment: .leading, spacing: 16) {
            slider("New cards a day", value: Binding(get: { Double(plan.newPerDay) }, set: { plan.newPerDay = UInt32($0) }), in: 0...Double(max(100, saved.newPerDay * 2)), step: 1, text: plan.newPerDay.formatted())
            slider("Remember", value: Binding(get: { Double(plan.retention) }, set: { plan.retention = Float(($0 * 100).rounded() / 100) }), in: 0.70...0.97, step: 0.01,
                   text: Double(plan.retention).formatted(.percent.precision(.fractionLength(0))))
            Picker("Time", selection: $span) { ForEach(Span.allCases) { Text($0.title).tag($0) } }.pickerStyle(.segmented)
        }
        .padding(18)
        .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 22))
    }

    private func slider(_ title: String, value: Binding<Double>, in range: ClosedRange<Double>, step: Double, text: String) -> some View {
        VStack(spacing: 4) {
            LabeledContent(title) { Text(text).font(.headline).monospacedDigit().foregroundStyle(.primary).contentTransition(.numericText()) }
            Slider(value: value, in: range, step: step).accessibilityLabel(title).accessibilityValue(text)
        }
    }

    // MARK: Answer

    @ViewBuilder private func answer(_ outlook: Outlook) -> some View {
        let points = Outlook.smooth(outlook.minutes, over: span.step)
        HStack(spacing: 0) {
            Figure(value: duration(average(outlook.minutes)), label: "a day on average")
            Divider().frame(height: 34)
            Figure(value: duration(points.max() ?? 0), label: "a day at the peak")
            Divider().frame(height: 34)
            Figure(value: Int(outlook.known.last ?? 0).formatted(.number.notation(.compactName)), label: "known in \(span.title)")
        }
        .padding(.vertical, 16)
        .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 22))

        ChartCard("Time every day", headline: headline(outlook), note: finish(outlook)) {
            lines(points, before: plan == saved ? nil : before.map { Outlook.smooth($0.minutes, over: span.step) }, unit: "min")
            if plan != saved { legend }
        }
        ChartCard("Cards you know by heart") {
            lines(Outlook.smooth(outlook.known, over: span.step), before: plan == saved ? nil : before.map { Outlook.smooth($0.known, over: span.step) }, unit: "cards")
            if plan != saved { legend }
        }
    }

    private func lines(_ points: [Double], before: [Double]?, unit: String) -> some View {
        Chart {
            if let before {
                ForEach(Array(before.enumerated()), id: \.offset) { i, value in
                    LineMark(x: .value("Day", day(i)), y: .value(unit, value), series: .value("Plan", "Now"))
                        .foregroundStyle(Color.secondary).lineStyle(.init(lineWidth: 2, dash: [4, 4]))
                }
            }
            ForEach(Array(points.enumerated()), id: \.offset) { i, value in
                AreaMark(x: .value("Day", day(i)), y: .value(unit, value), series: .value("Plan", "This plan"))
                    .foregroundStyle(LinearGradient(colors: [Palette.accent.opacity(0.22), Palette.accent.opacity(0.02)], startPoint: .top, endPoint: .bottom))
                LineMark(x: .value("Day", day(i)), y: .value(unit, value), series: .value("Plan", "This plan"))
                    .foregroundStyle(Palette.accent).lineStyle(.init(lineWidth: 2, lineCap: .round, lineJoin: .round))
            }
            if let picked, points.indices.contains(picked) {
                RuleMark(x: .value("Day", day(picked))).foregroundStyle(.secondary.opacity(0.5)).lineStyle(.init(lineWidth: 1))
                PointMark(x: .value("Day", day(picked)), y: .value(unit, points[picked])).foregroundStyle(Palette.accent).symbolSize(70)
            }
        }
        .chartXSelection(value: Binding<Date?>(get: { nil }, set: { date in
            picked = date.map { max(0, Int($0.timeIntervalSinceNow / 86_400)) / span.step }
        }))
        .chartXAxis {
            AxisMarks(values: [0, points.count / 2, points.count - 1].map(day)) { value in
                AxisValueLabel(anchor: value.index == 0 ? .topLeading : value.index == 2 ? .topTrailing : .top) {
                    if let date = value.as(Date.self) { Text(value.index == 0 ? "today" : date.formatted(.dateTime.month(.abbreviated).year())) }
                }
            }
        }
        .chartYAxis { AxisMarks(values: .automatic(desiredCount: 3)) { AxisGridLine(stroke: .init(lineWidth: 0.5)); AxisValueLabel() } }
        .frame(height: 170)
        .animation(nil, value: picked)
        .sensoryFeedback(trigger: picked) { _, new in new == nil || !app.settings.haptics ? nil : .selection }
    }

    private var legend: some View {
        HStack(spacing: 14) {
            Label { Text("This plan") } icon: { Capsule().fill(Palette.accent).frame(width: 14, height: 3) }
            Label { Text("Now") } icon: { HStack(spacing: 2) { ForEach(0..<3, id: \.self) { _ in Capsule().fill(.secondary).frame(width: 4, height: 2) } } }
        }
        .font(.caption).foregroundStyle(.secondary).accessibilityHidden(true)
    }

    private func headline(_ outlook: Outlook) -> String {
        let step = span.step
        guard let picked, picked * step < outlook.minutes.count else { return "Touch the line to see a date" }
        let days = picked * step..<min(outlook.minutes.count, (picked + 1) * step)
        let cards = Int(average(Array(outlook.answers[days])).rounded())
        return "\(day(picked).formatted(date: .abbreviated, time: .omitted)): \(duration(average(Array(outlook.minutes[days])))), \(cards.formatted()) answers a day"
    }

    private func finish(_ outlook: Outlook) -> String {
        if plan.newPerDay == 0 { return "Without new cards, reviews slowly fade out." }
        guard let last = outlook.lastNewDay else { return "New cards last longer than \(span.title)." }
        return "The last new card comes on \(Calendar.current.date(byAdding: .day, value: last, to: .now)?.formatted(date: .long, time: .omitted) ?? ""). After that the work goes down."
    }

    private func day(_ point: Int) -> Date { Calendar.current.date(byAdding: .day, value: point * span.step, to: Calendar.current.startOfDay(for: .now)) ?? .now }
    private func average(_ values: [Double]) -> Double { values.isEmpty ? 0 : values.reduce(0, +) / Double(values.count) }
    private func duration(_ minutes: Double) -> String {
        let units: Set<Duration.UnitsFormatStyle.Unit> = minutes >= 90 ? [.hours, .minutes] : minutes >= 1 ? [.minutes] : [.seconds]
        return Duration.seconds((minutes * 60).rounded()).formatted(.units(allowed: units, width: .narrow))
    }
}
