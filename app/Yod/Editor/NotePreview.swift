import SwiftUI
import YodCore

/// How the cards of a note will look, before it is saved.
struct NotePreview: View {
    var note: Anki_Notes_Note
    var type: Anki_Notetypes_Notetype
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @State private var ordinals: [UInt32] = [0]
    @State private var ordinal: UInt32 = 0
    @State private var page: CardPage?
    @State private var card: RenderedCard?
    @State private var showsAnswer = true
    @State private var problem: String?

    var body: some View {
        NavigationStack {
            ZStack {
                (page?.background ?? Color(.systemBackground)).ignoresSafeArea()
                if let problem {
                    ContentUnavailableView("No card yet", systemImage: "eye.slash", description: Text(problem))
                } else if let page { CardWebView(page: page).ignoresSafeArea(edges: .bottom) }
            }
            .navigationTitle(name(ordinal))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark") { dismiss() } }
                if ordinals.count > 1 {
                    ToolbarItem(placement: .primaryAction) {
                        Picker("Card", selection: $ordinal) { ForEach(ordinals, id: \.self) { Text(name($0)).tag($0) } }.pickerStyle(.menu)
                    }
                }
                ToolbarItem(placement: .bottomBar) {
                    Picker("Side", selection: $showsAnswer) { Text("Front").tag(false); Text("Back").tag(true) }.pickerStyle(.segmented).frame(maxWidth: 260)
                }
            }
        }
        .task {
            let page = CardPage(engine: app.engine, media: app.files.media)
            page.configure(night: scheme == .dark, centered: app.settings.centerCards, scale: app.settings.cardScale, top: 0, bottom: 60)
            self.page = page
            if type.config.kind == .cloze {
                let note = note
                let gaps = (try? await app.engine.perform { try $0.clozeNumbersInNote(note).numbers }) ?? []
                ordinals = gaps.isEmpty ? [0] : gaps.sorted().map { $0 - 1 }
            } else {
                ordinals = type.templates.indices.map(UInt32.init)
            }
            ordinal = ordinals[0]
            await render()
        }
        .onChange(of: ordinal) { Task { await render() } }
        .onChange(of: showsAnswer) { show() }
    }

    private func name(_ ordinal: UInt32) -> String {
        type.config.kind == .cloze ? "Gap \(ordinal + 1)" : type.templates[safe: Int(ordinal)]?.name ?? "Card"
    }

    private func render() async {
        let note = note, type = type, ordinal = ordinal
        do {
            card = try await app.engine.perform { try CardRenderer.preview($0, note: note, notetype: type, ordinal: ordinal) }
            problem = nil
            show()
        } catch { problem = error.localizedDescription }
    }

    private func show() {
        guard let page, let card else { return }
        page.showQuestion(card)
        guard showsAnswer else { return }
        Task {
            let html = try? await app.engine.perform { CardRenderer.answerHTML($0, card, typed: nil) }
            page.showAnswer(html ?? card.answer, of: card)
        }
    }
}
