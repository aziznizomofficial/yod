import SwiftUI
import YodCore

/// The end of a deck: your own night sky, what was done, and what could come next.
struct FinishedView: View {
    var model: StudyModel
    var close: () -> Void
    var customStudy: () -> Void
    @Environment(AppModel.self) private var app
    @State private var sky: Sky?
    @State private var isReady = false

    private var goal: Int { app.settings.dailyGoal }
    private var streak: Int { app.activity.streak }
    private var nextDeck: DeckNode? {
        app.decks.filter { $0.id != model.deck && $0.counts.total > 0 }.max { $0.counts.total < $1.counts.total }
    }
    private var celebrates: Bool { model.milestone != nil && app.settings.celebrate }

    var body: some View {
        ScrollView {
            VStack(spacing: 26) {
                GoalRing(value: app.activity.answered, goal: goal, lineWidth: 16).frame(width: 168, height: 168)
                VStack(spacing: 6) {
                    Text(title).font(.title.bold())
                    Text(subtitle).foregroundStyle(.secondary)
                }
                .multilineTextAlignment(.center)
                if model.session.answered > 0 { numbers }
                if let sky, !sky.stars.isEmpty {
                    Text(sky.stars.count == 1 ? "Your first star. Every card you learn adds one." : "\(sky.stars.count.formatted()) stars, one for every card you have learned")
                        .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
            }
            .background { RoundedRectangle(cornerRadius: 70).fill(.black.opacity(0.88)).padding(-22).blur(radius: 26) } // stars behind words are hard to read
            .padding(.horizontal, 24)
            .padding(.vertical, 20)
            .frame(maxWidth: 520)
            .frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(.center, for: .alignment)
        .scrollBounceBehavior(.basedOnSize)
        .safeAreaInset(edge: .top, spacing: 0) {
            Button("Close", systemImage: "xmark", action: close).labelStyle(.iconOnly).buttonStyle(BarButton())
                .dynamicTypeSize(...DynamicTypeSize.xLarge)
                .padding(.leading, 14)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .safeAreaBar(edge: .bottom) {
            // The second half of a double tap on the last answer lands here, and is not meant for these.
            actions.allowsHitTesting(isReady).padding(.horizontal, 14).padding(.vertical, 6).frame(maxWidth: 548)
        }
        .task {
            try? await Task.sleep(for: .milliseconds(400))
            isReady = true
        }
        .background { night.ignoresSafeArea() }
        .task(id: app.changes) {
            guard let new = try? await app.engine.perform({ try $0.sky() }) else { return }
            withAnimation(.easeOut(duration: 0.8)) { sky = new }
        }
        .sensoryFeedback(trigger: sky == nil) { _, _ in app.settings.haptics ? (celebrates ? .success : .impact(weight: .light)) : nil }
    }

    private var night: some View {
        ZStack {
            Color.black
            if let sky { SkyView(sky: sky, origin: celebrates ? UnitPoint(x: 0.5, y: 0.3) : nil).transition(.opacity) }
            LinearGradient(stops: [.init(color: .black, location: 0.06), .init(color: .clear, location: 0.1)], startPoint: .top, endPoint: .bottom) // no star behind the clock
        }
    }

    private var title: String {
        switch model.milestone {
        case .goal: "Goal reached"
        case .streak(let days): "\(days) days in a row"
        case nil: model.finish.secondsUntilLearning > 0 ? "Done for now" : model.session.answered > 0 ? "Deck finished" : "Nothing due here"
        }
    }

    private var subtitle: String {
        if model.finish.secondsUntilLearning > 0 {
            let wait = Duration.seconds(max(60, model.finish.secondsUntilLearning))
                .formatted(.units(allowed: [.hours, .minutes], width: .wide, maximumUnitCount: 1))
            return "A card you are still learning comes back in \(wait)."
        }
        let left = goal - app.activity.answered
        if left > 0, model.session.answered > 0 || nextDeck != nil { return "\(left) more \(left == 1 ? "answer" : "answers") to reach today's goal." }
        if case .streak = model.milestone { return nextDeck == nil ? "See you tomorrow." : "Your goal for today is reached." }
        let days = streak > 1 ? "\(streak) days in a row." : nil
        return [days, nextDeck == nil ? "See you tomorrow." : nil].compactMap(\.self).joined(separator: " ").nonEmpty ?? "Well done."
    }

    private var numbers: some View {
        FigureRow {
            Figure(value: "\(model.session.answered)", label: model.session.answered == 1 ? "answer" : "answers")
            Figure(value: model.session.accuracy.formatted(.percent.precision(.fractionLength(0))), label: "right")
            if let new = sky?.new, new > 0 {
                Figure(value: "+\(new)", label: new == 1 ? "star today" : "stars today", color: Palette.lilac)
            } else {
                Figure(value: Duration.seconds(model.session.seconds).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .narrow, maximumUnitCount: 1)), label: "studied")
            }
        }
    }

    private var actions: some View {
        VStack(spacing: 10) {
            if model.finish.hasBuried {
                Button { unbury() } label: { Label("Bring back buried cards", systemImage: "sunrise").frame(maxWidth: .infinity, minHeight: 32) }
                    .buttonStyle(.glass)
            }
            if !model.finish.isFiltered {
                Button(action: customStudy) { Label("Study more", systemImage: "plus.square.on.square").frame(maxWidth: .infinity, minHeight: 32) }
                    .buttonStyle(.glass)
            }
            // Where "Show answer" was a moment ago, so the thumb is already there.
            if let deck = nextDeck {
                Button { Task { await model.switchDeck(to: deck.id) } } label: {
                    VStack(spacing: 1) {
                        Text("Next: \(deck.name)").font(.headline).lineLimit(1)
                        Text(deck.counts.total == 1 ? "1 card" : "\(deck.counts.total) cards").font(.footnote)
                    }
                    .frame(maxWidth: .infinity, minHeight: 46)
                }
                .prominent()
            } else {
                Button(action: close) { Text("Done").font(.headline).frame(maxWidth: .infinity, minHeight: 46) }.prominent()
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
                .lineLimit(1)
            Text(label).font(.caption).foregroundStyle(.secondary)
                .lineLimit(2).multilineTextAlignment(.center)
        }
        .minimumScaleFactor(0.7)
        .padding(.horizontal, 6)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}

/// Up to three figures side by side. The numbers stay level when one label needs a second line.
struct FigureRow<Content: View>: View {
    @ViewBuilder var figures: Content
    var body: some View {
        Group(subviews: figures) { figures in
            HStack(alignment: .top, spacing: 0) {
                ForEach(figures) { figure in
                    if figure.id != figures.first?.id { Divider().frame(height: 34).padding(.top, 5) }
                    figure
                }
            }
        }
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
            ZStack {
                end(Palette.violet)
                Circle().trim(from: 0, to: progress).stroke(Palette.ring, lineWidth: lineWidth)
                end(Palette.violet.mix(with: Palette.lilac, by: progress, in: .device)).rotationEffect(.degrees(360 * progress))
            }
            .opacity(progress > 0 ? 1 : 0)
            .rotationEffect(.degrees(-90))
            .animation(.spring(duration: 0.8), value: progress)
            if showsNumbers {
                VStack(spacing: 0) {
                    Text(value, format: .number)
                        .font(.system(size: 40, weight: .bold, design: .rounded).monospacedDigit())
                        .contentTransition(.numericText(value: Double(value)))
                    Text("goal \(goal)").font(.footnote).foregroundStyle(.secondary)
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

    /// The round end of the line, on its right edge.
    private func end(_ color: Color) -> some View {
        Circle().fill(color).frame(width: lineWidth, height: lineWidth).offset(x: lineWidth / 2).frame(maxWidth: .infinity, alignment: .trailing)
    }
}
