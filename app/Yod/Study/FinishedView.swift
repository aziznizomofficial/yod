import SwiftUI
import YodCore

/// The end of a deck: what was done, and what could come next.
struct FinishedView: View {
    var model: StudyModel
    var close: () -> Void
    var customStudy: () -> Void
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var celebrates = false

    private var goal: Int { app.settings.dailyGoal }
    private var nextDeck: DeckNode? {
        app.decks.filter { $0.id != model.deck && $0.counts.total > 0 }.max { $0.counts.total < $1.counts.total }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 28) {
                GoalRing(value: app.activity.answered, goal: goal, lineWidth: 16)
                    .frame(width: 168, height: 168)
                    .padding(.top, 44)
                VStack(spacing: 6) {
                    Text(title).font(.title.bold()).multilineTextAlignment(.center)
                    Text(subtitle).font(.body).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
                if model.session.answered > 0 { sessionNumbers }
                actions
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 32)
            .frame(maxWidth: 520)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .overlay { if celebrates, !reduceMotion { Confetti().ignoresSafeArea().allowsHitTesting(false) } }
        .overlay(alignment: .topLeading) {
            Button("Close", systemImage: "xmark", action: close).labelStyle(.iconOnly).buttonStyle(BarButton()).padding(.leading, 14)
        }
        .onAppear { celebrates = model.session.answered > 0 && app.settings.celebrate }
        .sensoryFeedback(trigger: celebrates) { _, on in on && app.settings.haptics ? .success : nil }
    }

    private var title: String {
        if model.finish.secondsUntilLearning > 0 { return "Done for now" }
        return model.session.answered > 0 ? "Deck finished" : "Nothing due here"
    }

    private var subtitle: String {
        if model.finish.secondsUntilLearning > 0 {
            let wait = Duration.seconds(max(60, model.finish.secondsUntilLearning))
                .formatted(.units(allowed: [.hours, .minutes], width: .wide, maximumUnitCount: 1))
            return "A card you are still learning comes back in \(wait)."
        }
        let streak = app.activity.streak > 1 ? "\(app.activity.streak) days in a row." : ""
        if nextDeck != nil { return streak.nonEmpty ?? "One down." }
        return streak.isEmpty ? "Come back tomorrow for the next ones." : "\(streak) See you tomorrow."
    }

    private var sessionNumbers: some View {
        HStack(spacing: 0) {
            Figure(value: "\(model.session.answered)", label: "answers")
            Divider().frame(height: 36)
            Figure(value: model.session.accuracy.formatted(.percent.precision(.fractionLength(0))), label: "right")
            Divider().frame(height: 36)
            Figure(value: Duration.seconds(model.session.seconds).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .narrow, maximumUnitCount: 1)), label: "studied")
        }
        .padding(.vertical, 18)
        .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 24))
    }

    private var actions: some View {
        VStack(spacing: 12) {
            if let deck = nextDeck {
                Button { Task { await model.switchDeck(to: deck.id) } } label: {
                    VStack(spacing: 1) {
                        Text("Next: \(deck.name)").font(.headline).lineLimit(1)
                        Text("\(deck.counts.total) waiting").font(.caption).opacity(0.8)
                    }
                    .frame(maxWidth: .infinity, minHeight: 40)
                }
                .buttonStyle(.glassProminent)
            }
            if model.finish.hasBuried {
                Button { unbury() } label: { Label("Bring back buried cards", systemImage: "sunrise").frame(maxWidth: .infinity, minHeight: 32) }
                    .buttonStyle(.glass)
            }
            if !model.finish.isFiltered {
                Button(action: customStudy) { Label("Study more", systemImage: "plus.square.on.square").frame(maxWidth: .infinity, minHeight: 32) }
                    .buttonStyle(.glass)
            }
            if nextDeck == nil {
                Button(action: close) { Text("Done").font(.headline).frame(maxWidth: .infinity, minHeight: 34) }
                    .buttonStyle(.glassProminent)
            }
        }
        .controlSize(.large)
    }

    private func unbury() {
        let deck = model.deck
        Task {
            var request = Anki_Scheduler_UnburyDeckRequest()
            request.deckID = deck
            request.mode = .all
            await app.change { [request] in try $0.unburyDeck(request) }
            await model.start()
        }
    }
}

struct Figure: View {
    var value: String
    var label: String
    var color: Color = .primary
    var body: some View {
        VStack(spacing: 2) {
            Text(value).font(.title2.weight(.semibold).monospacedDigit()).fontDesign(.rounded).foregroundStyle(color)
                .contentTransition(.numericText())
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}

struct GoalRing: View {
    var value: Int
    var goal: Int
    var lineWidth = 12.0
    var showsNumbers = true

    var body: some View {
        let progress = goal > 0 ? min(1, Double(value) / Double(goal)) : 0
        ZStack {
            Circle().stroke(Palette.accent.opacity(0.16), lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: progress)
                .stroke(Palette.ring, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.spring(duration: 0.8), value: progress)
            if showsNumbers {
                VStack(spacing: 0) {
                    Text(value, format: .number)
                        .font(.system(size: 40, weight: .bold, design: .rounded).monospacedDigit())
                        .contentTransition(.numericText(value: Double(value)))
                    Text("of \(goal)").font(.footnote).foregroundStyle(.secondary)
                }
                .minimumScaleFactor(0.5)
                .padding(lineWidth * 1.6)
            }
        }
        .padding(lineWidth / 2)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Daily goal")
        .accessibilityValue("\(value) of \(goal) answers")
    }
}

/// A short burst from both lower corners.
struct Confetti: View {
    private struct Piece {
        var angle = 0.0, speed = 0.0, spin = 0.0, size = 0.0, hue = 0, fromLeft = false, delay = 0.0
    }
    @State private var start = Date.now
    @State private var isDone = false
    private let pieces: [Piece] = (0..<90).map { _ in
        Piece(angle: .random(in: 50...82), speed: .random(in: 620...1250), spin: .random(in: -9...9),
              size: .random(in: 6...11), hue: .random(in: 0..<5), fromLeft: .random(), delay: .random(in: 0...0.18))
    }
    private static let colors: [Color] = [Palette.accent, .purple, .yellow, .mint, .pink]

    var body: some View {
        if !isDone {
            TimelineView(.animation) { timeline in
                Canvas { context, size in
                    let elapsed = timeline.date.timeIntervalSince(start)
                    for piece in pieces {
                        let t = elapsed - piece.delay
                        guard t > 0 else { continue }
                        let angle = piece.angle * .pi / 180
                        let across = cos(angle) * piece.speed * t * 0.62
                        let x = piece.fromLeft ? across : size.width - across
                        let y = size.height - sin(angle) * piece.speed * t + 620 * t * t
                        var copy = context
                        copy.opacity = max(0, 1 - t / 2.4)
                        copy.translateBy(x: x, y: y)
                        copy.rotate(by: .radians(piece.spin * t))
                        copy.scaleBy(x: 1, y: abs(cos(piece.spin * t)))
                        let shape = Path(roundedRect: CGRect(x: -piece.size / 2, y: -piece.size / 4, width: piece.size, height: piece.size / 2), cornerRadius: 1.5)
                        copy.fill(shape, with: .color(Self.colors[piece.hue]))
                    }
                }
            }
            .task {
                try? await Task.sleep(for: .seconds(2.8))
                isDone = true
            }
        }
    }
}
