import AppIntents
import SwiftUI
import WidgetKit

/// Cards on the Home Screen: turn one over, answer it, and the next one appears.
struct StudyWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "Study", intent: StudyWidgetSettings.self, provider: StudyProvider()) { StudyWidgetView(entry: $0) }
            .configurationDisplayName("Study")
            .description("Study right here. Your answers count exactly as they do in the app.")
            .supportedFamilies([.systemMedium, .systemLarge])
    }
}

struct StudyEntry: TimelineEntry {
    var date: Date
    var card: Snapshot.Card?
    var isOpen = false
    /// Nil before Yod has run once.
    var due: Int?
    var deck: Int64?
}

struct StudyProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> StudyEntry { StudyEntry(date: .now, card: Snapshot.example.cards[0], due: 67) }
    func snapshot(for settings: StudyWidgetSettings, in context: Context) async -> StudyEntry {
        context.isPreview ? placeholder(in: context) : entry(settings)
    }
    func timeline(for settings: StudyWidgetSettings, in context: Context) async -> Timeline<StudyEntry> {
        // The app reloads the widget after every change, so there is nothing to plan ahead.
        Timeline(entries: [entry(settings)], policy: .after(.now.addingTimeInterval(4 * 3600)))
    }

    private func entry(_ settings: StudyWidgetSettings) -> StudyEntry {
        let snapshot = SharedStore.load(), chosen = settings.deck.map { Int64($0.id) }
        let card = snapshot?.cards[chosen ?? Snapshot.automatic]
        let flip = card.flatMap { SharedStore.flips[$0.id] }
        if let card, flip == nil { SharedStore.flips[card.id] = .init() } // starts the clock for this card
        return StudyEntry(date: .now, card: card, isOpen: flip?.isOpen == true,
                          due: chosen == nil ? snapshot?.due : snapshot?.decks.first { $0.id == chosen }?.due, deck: chosen)
    }
}

struct StudyWidgetView: View {
    var entry: StudyEntry
    @Environment(\.widgetFamily) private var family
    private var isLarge: Bool { family == .systemLarge }

    var body: some View {
        Group {
            if let card = entry.card { studying(card) } else { waiting }
        }
        .containerBackground(for: .widget) { Color("WidgetBackground") }
        .widgetURL(URL(string: "yod://study" + ((entry.card?.deck ?? entry.deck).map { "/\($0)" } ?? "")))
    }

    // MARK: A card

    private func studying(_ card: Snapshot.Card) -> some View {
        VStack(spacing: isLarge ? 12 : 6) {
            HStack(spacing: 8) {
                Text(card.deckName).font(.caption.weight(.semibold)).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                Text(card.due, format: .number).font(.caption.weight(.semibold).monospacedDigit()).foregroundStyle(Palette.accent).contentTransition(.numericText())
                if !card.isBlank {
                    Button(intent: HearCardIntent(card: card.id, isAnswer: entry.isOpen)) { Image(systemName: "speaker.wave.2.fill").font(.caption).foregroundStyle(Palette.accent) }
                        .buttonStyle(.plain).accessibilityLabel("Play sound")
                }
            }
            sides(card).frame(maxWidth: .infinity, maxHeight: .infinity)
            if card.isBlank { EmptyView() } else if entry.isOpen { answers(card) } else {
                Button(intent: FlipCardIntent(card: card.id)) {
                    Text("Show answer").font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity).padding(.vertical, isLarge ? 11 : 8)
                        .foregroundStyle(Palette.accent).background(Palette.accent.opacity(0.14), in: .capsule)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func sides(_ card: Snapshot.Card) -> some View {
        VStack(spacing: isLarge ? 12 : 4) {
            if let picture = card.picture, let image = Self.image(picture), isLarge || (card.front.isEmpty && !entry.isOpen) {
                Image(uiImage: image).resizable().scaledToFit().clipShape(.rect(cornerRadius: 10))
            }
            if !card.front.isEmpty {
                Text(card.front)
                    .font(.system(size: size(card.front) * (entry.isOpen ? 0.72 : 1), weight: .semibold))
                    .foregroundStyle(entry.isOpen ? .secondary : .primary)
            } else if card.isBlank {
                Text("Tap to study this card in Yod.").font(.subheadline).foregroundStyle(.secondary)
            } else if card.picture == nil { Text("This card has no text.").font(.subheadline).foregroundStyle(.secondary) }
            if entry.isOpen { back(card.back.split(separator: "\n", maxSplits: 1).map(String.init)).transition(.push(from: .bottom)) }
        }
        .multilineTextAlignment(.center)
        .minimumScaleFactor(0.45)
        .id(card.id)
        .transition(.push(from: .trailing))
        .invalidatableContent()
    }

    /// The first line is the answer itself. Examples and remarks below it take less room.
    @ViewBuilder private func back(_ lines: [String]) -> some View {
        if let answer = lines.first { Text(answer).font(.system(size: size(answer), weight: .semibold)) }
        if lines.count > 1 { Text(lines[1]).font(isLarge ? .body : .footnote).foregroundStyle(.secondary).lineLimit(isLarge ? 6 : 2) }
    }

    /// Single words are large, sentences are smaller.
    private func size(_ text: String) -> Double {
        let base = text.count < 14 ? 30.0 : text.count < 40 ? 22 : text.count < 90 ? 17 : 14
        return isLarge ? base * 1.35 : base
    }

    private func answers(_ card: Snapshot.Card) -> some View {
        HStack(spacing: 7) {
            ForEach(Grade.allCases, id: \.self) { grade in
                let color = [Palette.again, Palette.hard, Palette.good, Palette.easy][grade.index]
                let text = [Palette.againText, Palette.hardText, Palette.goodText, Palette.easyText][grade.index]
                Button(intent: GradeCardIntent(card: card.id, deck: card.deck, grade: grade)) {
                    VStack(spacing: 0) {
                        Text(grade.title).font(.footnote.weight(.bold)).foregroundStyle(text)
                        if card.intervals.indices.contains(grade.index) { Text(card.intervals[grade.index]).font(.caption2.weight(.medium)).foregroundStyle(.primary.opacity(0.7)) }
                    }
                    .lineLimit(1).minimumScaleFactor(0.7)
                    .frame(maxWidth: .infinity).padding(.vertical, isLarge ? 7 : 4)
                    .background(color.opacity(grade == .good ? 0.26 : 0.14), in: .rect(cornerRadius: 12))
                }
                .buttonStyle(.plain)
            }
        }
    }

    private static func image(_ name: String) -> UIImage? {
        SharedStore.folder.flatMap { UIImage(contentsOfFile: $0.appending(path: name).path(percentEncoded: false)) }
    }

    // MARK: Nothing to show

    private var waiting: some View {
        VStack(spacing: 8) {
            Image(systemName: entry.due == 0 ? "checkmark.circle.fill" : "rectangle.on.rectangle.angled").font(.largeTitle).foregroundStyle(Palette.accent)
            Text(entry.due == nil ? "Open Yod once to begin" : entry.due == 0 ? "Done for today" : "Tap to load the next card").font(.headline)
            if entry.due == 0 { Text("New cards appear here when they are due.").font(.footnote).foregroundStyle(.secondary) }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

#Preview(as: .systemMedium) { StudyWidget() } timeline: {
    StudyEntry(date: .now, card: Snapshot.example.cards[0], due: 67)
    StudyEntry(date: .now, card: Snapshot.example.cards[0], isOpen: true, due: 67)
    StudyEntry(date: .now, due: 0)
}
