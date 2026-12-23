import SwiftUI
import WidgetKit

/// Today's goal, the streak and what is waiting.
struct TodayWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "Today", provider: TodayProvider()) { TodayWidgetView(now: $0.snapshot) }
            .configurationDisplayName("Today")
            .description("Your daily goal, your streak and the cards that are waiting.")
            .supportedFamilies([.systemSmall, .systemMedium, .accessoryCircular, .accessoryRectangular, .accessoryInline])
    }
}

struct TodayEntry: TimelineEntry {
    var date: Date
    var snapshot: Snapshot
}

struct TodayProvider: TimelineProvider {
    func placeholder(in context: Context) -> TodayEntry { TodayEntry(date: .now, snapshot: .example) }
    func getSnapshot(in context: Context, completion: @escaping (TodayEntry) -> Void) {
        completion(TodayEntry(date: .now, snapshot: context.isPreview ? .example : SharedStore.load()?.asOf(.now) ?? Snapshot()))
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<TodayEntry>) -> Void) {
        let snapshot = SharedStore.load() ?? Snapshot()
        var entries = [TodayEntry(date: .now, snapshot: snapshot.asOf(.now))]
        if snapshot.dayEnds > .now { entries.append(TodayEntry(date: snapshot.dayEnds, snapshot: snapshot.asOf(snapshot.dayEnds))) }
        completion(Timeline(entries: entries, policy: .after(max(snapshot.dayEnds, .now).addingTimeInterval(3600))))
    }
}

struct TodayWidgetView: View {
    var now: Snapshot
    @Environment(\.widgetFamily) private var family

    var body: some View {
        content
            .containerBackground(for: .widget) { Color("WidgetBackground") }
            .widgetURL(URL(string: "yod://study"))
    }

    @ViewBuilder private var content: some View {
        switch family {
        case .accessoryCircular:
            Gauge(value: now.progress) { Image(systemName: "star.fill") } currentValueLabel: { Text(now.due, format: .number.notation(.compactName)) }
                .gaugeStyle(.accessoryCircularCapacity)
                .accessibilityLabel("\(now.due) cards due")
        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 3) {
                Text(due).font(.headline).widgetAccentable()
                Text(streak).font(.caption)
                ProgressView(value: now.progress).tint(.primary)
            }
        case .accessoryInline:
            Text(now.due == 0 ? "Done for today" : due)
        case .systemMedium: medium
        default: small
        }
    }

    private var due: String { now.due == 1 ? "1 card due" : now.due == 0 ? "Done for today" : "\(now.due.formatted()) cards due" }
    private var streak: String { now.streak == 0 ? "\(now.answered) of \(now.goal) today" : "\(now.streak)-day streak, \(now.answered) of \(now.goal)" }

    private var small: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                WidgetRing(progress: now.progress).frame(width: 46, height: 46)
                Spacer()
                flame
            }
            Spacer(minLength: 6)
            if now.due == 0 {
                Text("All done").font(.title2.bold())
                Text("Nothing waiting").font(.subheadline).foregroundStyle(.secondary)
            } else {
                Text(now.due, format: .number).font(.system(size: 38, weight: .bold, design: .rounded)).contentTransition(.numericText()).minimumScaleFactor(0.6).lineLimit(1)
                Text(now.due == 1 ? "card due" : "cards due").font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(due). \(streak)")
    }

    private var flame: some View {
        HStack(spacing: 3) {
            Image(systemName: "flame.fill").foregroundStyle(now.streak > 0 ? AnyShapeStyle(Palette.streak) : AnyShapeStyle(.tertiary))
            Text(now.streak, format: .number).font(.subheadline.bold().monospacedDigit()).contentTransition(.numericText())
        }
    }

    private var medium: some View {
        HStack(spacing: 18) {
            small.frame(width: 118)
            VStack(alignment: .leading, spacing: 0) {
                if now.waiting.isEmpty {
                    Text("See you tomorrow").font(.headline)
                    Text("Every deck is finished.").font(.subheadline).foregroundStyle(.secondary)
                } else {
                    ForEach(now.waiting.prefix(3)) { deck in
                        Link(destination: URL(string: "yod://study/\(deck.id)")!) {
                            HStack {
                                Text(deck.shortName).font(.subheadline.weight(.medium)).lineLimit(1)
                                Spacer(minLength: 6)
                                Text(deck.due, format: .number).font(.subheadline.weight(.semibold).monospacedDigit()).foregroundStyle(Palette.accent).widgetAccentable()
                            }
                            .frame(maxHeight: .infinity)
                        }
                        if deck.id != now.waiting.prefix(3).last?.id { Divider() }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct WidgetRing: View {
    var progress: Double
    var body: some View {
        ZStack {
            Circle().stroke(Palette.accent.opacity(0.2), lineWidth: 6)
            Circle().trim(from: 0, to: progress).stroke(Palette.accent, style: .init(lineWidth: 6, lineCap: .round)).rotationEffect(.degrees(-90)).widgetAccentable()
            if progress >= 1 { Image(systemName: "checkmark").font(.system(size: 15, weight: .bold)).foregroundStyle(Palette.accent) }
        }
        .padding(3)
    }
}

#Preview(as: .systemSmall) { TodayWidget() } timeline: { TodayEntry(date: .now, snapshot: .example) }
#Preview(as: .systemMedium) { TodayWidget() } timeline: { TodayEntry(date: .now, snapshot: .example) }
