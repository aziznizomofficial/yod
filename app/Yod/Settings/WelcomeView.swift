import SwiftUI

/// The first start.
struct WelcomeView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var signsIn = false

    private var cards: Int { app.decks.reduce(0) { $0 + $1.cards } }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 34) {
                    VStack(spacing: 14) {
                        Image("Logo").resizable().frame(width: 92, height: 92).clipShape(.rect(cornerRadius: 22)).accessibilityHidden(true)
                        Text(cards > 0 ? "Your cards are here" : "Welcome to Yod").font(.largeTitle.bold()).multilineTextAlignment(.center)
                        Text(cards > 0 ? "\(cards.formatted()) cards with all their progress, ready to study offline." : "Learn anything by heart, a few minutes a day.")
                            .font(.title3).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    }
                    .padding(.top, 48)
                    VStack(alignment: .leading, spacing: 24) {
                        point("brain.head.profile", "Shows each card just before you forget it", "The timing comes from Anki itself, which millions of people learn with.")
                        point("arrow.triangle.2.circlepath", "One collection everywhere", "Syncs with AnkiWeb, so Anki on your computer and other phones stays in step.")
                        point("square.and.arrow.down.on.square", "Thousands of ready-made decks", "Languages, medicine, geography, code. Look inside before you add one.")
                    }
                }
                .padding(.horizontal, 28)
                .frame(maxWidth: 560)
                .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
            .safeAreaBar(edge: .bottom) {
                VStack(spacing: 0) {
                    if app.sync.account == nil {
                        BigButton(cards > 0 ? "Sign in to keep syncing" : "Bring my cards from AnkiWeb") { signsIn = true }
                        Button(cards > 0 ? "Not now" : "Start fresh") { close() }.font(.headline).padding(.vertical, 10)
                    } else { BigButton("Start") { close() } }
                }
                .padding(.bottom, 6)
            }
            .navigationDestination(isPresented: $signsIn) { AccountView(isSheet: false) }
        }
        .interactiveDismissDisabled()
        .onChange(of: app.sync.account) { _, account in if account != nil { signsIn = false } }
    }

    private func close() {
        app.settings.welcomed = true
        dismiss()
    }

    private func point(_ symbol: String, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 16) {
            Image(systemName: symbol).font(.title2).foregroundStyle(Palette.accent).frame(width: 34)
            VStack(alignment: .leading, spacing: 3) { Text(title).font(.headline); Text(text).font(.subheadline).foregroundStyle(.secondary) }
        }
        .accessibilityElement(children: .combine)
    }
}
