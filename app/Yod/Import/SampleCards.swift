import SwiftUI
import YodCore

/// Leaf through the cards of a deck that is not in the collection yet. Tap to turn a card over.
struct SampleCards: View {
    var sample: DeckSample
    @Environment(AppModel.self) private var app
    @Environment(\.colorScheme) private var scheme
    @State private var page: CardPage?
    @State private var player: AudioPlayer?
    @State private var index = 0
    @State private var card: RenderedCard?
    @State private var isAnswer = false

    var body: some View {
        VStack(spacing: 10) {
            ZStack {
                page?.background ?? Color(.secondarySystemGroupedBackground)
                if let page { CardWebView(page: page) }
            }
            .frame(height: 300)
            .clipShape(.rect(cornerRadius: 22))
            .overlay { RoundedRectangle(cornerRadius: 22).strokeBorder(.separator, lineWidth: 0.5) }
            .accessibilityElement()
            .accessibilityLabel(isAnswer ? "Back: \(card?.answerText ?? "")" : "Front: \(card?.questionText ?? "")")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { flip() }
            HStack {
                Button("Previous card", systemImage: "chevron.left") { move(-1) }.disabled(index == 0)
                Spacer()
                Text(isAnswer ? "Back" : "Front").foregroundStyle(.secondary)
                Text("\((index + 1).formatted()) of \(sample.cards.count.formatted())").monospacedDigit()
                Spacer()
                Button("Next card", systemImage: "chevron.right") { move(1) }.disabled(index >= sample.cards.count - 1)
            }
            .font(.subheadline)
            .labelStyle(.iconOnly)
            .buttonStyle(.glass)
            .padding([.horizontal, .bottom], 10) // room for the buttons' shadows
        }
        .task {
            guard page == nil else { return }
            let page = CardPage(engine: sample.engine, media: sample.files.media)
            page.configure(night: scheme == .dark, centered: app.settings.centerCards, scale: app.settings.cardScale * 0.9, top: 8, bottom: 8)
            page.onTap = { _ in flip() }
            page.onPlay = { side, i in
                guard let sound = (side == .question ? card?.questionSounds : card?.answerSounds)?[safe: i] else { return }
                player?.play([.init(sound: sound, side: side, index: i)])
            }
            self.page = page
            player = AudioPlayer(media: sample.files.media, settings: app.settings)
            await show()
        }
        .onChange(of: scheme) {
            page?.configure(night: scheme == .dark, centered: app.settings.centerCards, scale: app.settings.cardScale * 0.9, top: 8, bottom: 8)
            Task { await show() }
        }
        .onDisappear { player?.end() }
        .sensoryFeedback(.selection, trigger: isAnswer)
    }

    private func move(_ step: Int) {
        index = min(max(0, index + step), sample.cards.count - 1)
        Task { await show() }
    }

    private func show() async {
        guard let id = sample.cards[safe: index] else { return }
        player?.stop()
        isAnswer = false
        card = try? await sample.engine.perform { try CardRenderer.render($0, card: $0.getCard(.init(id))) }
        if let card { page?.showQuestion(card) }
    }

    private func flip() {
        guard let card else { return }
        player?.stop()
        isAnswer.toggle()
        if isAnswer { page?.showAnswer(CardRenderer.answerHTML(sample.engine, card, typed: nil), of: card) } else { page?.showQuestion(card) }
    }
}
