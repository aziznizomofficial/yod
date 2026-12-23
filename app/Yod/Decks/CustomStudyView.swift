import SwiftUI
import YodCore

/// Study beyond today's limits, or go over chosen cards in a temporary deck.
struct CustomStudyView: View {
    var deck: Int64
    var onReady: (Int64) -> Void
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss

    enum Kind: String, CaseIterable, Identifiable {
        case moreNew, moreReviews, forgotten, ahead, preview, cram
        var id: Self { self }
        var title: String {
            switch self {
            case .moreNew: "More new cards today"
            case .moreReviews: "More reviews today"
            case .forgotten: "Cards I forgot lately"
            case .ahead: "Review ahead"
            case .preview: "Look through new cards"
            case .cram: "Everything, by tag"
            }
        }
        var symbol: String {
            switch self {
            case .moreNew: "sparkles"
            case .moreReviews: "arrow.clockwise"
            case .forgotten: "arrow.uturn.left"
            case .ahead: "calendar"
            case .preview: "eye"
            case .cram: "tag"
            }
        }
    }

    @State private var kind = Kind.moreNew
    @State private var amount = 10
    @State private var defaults: Anki_Scheduler_CustomStudyDefaultsResponse?
    @State private var tags: Set<String> = []
    @State private var isWorking = false

    var body: some View {
        NavigationStack {
            Form {
                Picker("Study", selection: $kind) {
                    ForEach(Kind.allCases) { Label($0.title, systemImage: $0.symbol).tag($0) }
                }
                .pickerStyle(.inline)
                .labelsHidden()
                Section {
                    Stepper(value: $amount, in: 1...9999) {
                        LabeledContent(amountTitle) {
                            TextField("Amount", value: $amount, format: .number).keyboardType(.numberPad).multilineTextAlignment(.trailing)
                        }
                    }
                } footer: { Text(footer) }
                if kind == .cram, let defaults, !defaults.tags.isEmpty {
                    Section("Only these tags (none means all)") {
                        ForEach(defaults.tags, id: \.name) { tag in
                            Button {
                                if tags.remove(tag.name) == nil { tags.insert(tag.name) }
                            } label: {
                                HStack {
                                    Text(tag.name).foregroundStyle(Color.primary)
                                    Spacer()
                                    if tags.contains(tag.name) { Image(systemName: "checkmark").foregroundStyle(.tint) }
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Study more")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", systemImage: "xmark") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Start", systemImage: "play.fill") { Task { await start() } }.disabled(isWorking)
                }
            }
        }
        .task {
            var request = Anki_Scheduler_CustomStudyDefaultsRequest()
            request.deckID = deck
            defaults = try? await app.engine.perform { [request] in try $0.customStudyDefaults(request) }
            if let defaults, defaults.availableNew + defaults.availableNewInChildren == 0 { kind = .ahead }
            setAmount()
        }
        .onChange(of: kind) { setAmount() }
    }

    private func setAmount() {
        amount = switch kind {
        case .moreNew: max(10, Int(defaults?.extendNew ?? 10))
        case .moreReviews: max(20, Int(defaults?.extendReview ?? 20))
        case .forgotten, .ahead, .preview: 1
        case .cram: 100
        }
    }

    private var amountTitle: String {
        switch kind {
        case .moreNew, .moreReviews, .cram: "Cards"
        case .forgotten: "In the last days"
        case .ahead: "Due in the next days"
        case .preview: "Added in the last days"
        }
    }

    private var footer: String {
        guard let defaults else { return " " }
        return switch kind {
        case .moreNew: "Left in this deck: \(Int(defaults.availableNew + defaults.availableNewInChildren).named("new card"))."
        case .moreReviews: "Waiting beyond today's limit: \(Int(defaults.availableReview + defaults.availableReviewInChildren).named("review"))."
        case .preview: "Looking through cards does not change when they are due."
        case .cram: "Goes over the cards in random order without changing when they are due."
        case .forgotten, .ahead: "Makes a temporary deck called “Custom Study Session”. The cards go home when it is done."
        }
    }

    private func start() async {
        isWorking = true
        defer { isWorking = false }
        amount = min(max(1, amount), 9999) // the text box takes anything
        var request = Anki_Scheduler_CustomStudyRequest()
        request.deckID = deck
        switch kind {
        case .moreNew: request.newLimitDelta = Int32(amount)
        case .moreReviews: request.reviewLimitDelta = Int32(amount)
        case .forgotten: request.forgotDays = UInt32(amount)
        case .ahead: request.reviewAheadDays = UInt32(amount)
        case .preview: request.previewDays = UInt32(amount)
        case .cram:
            request.cram.kind = .all
            request.cram.cardLimit = UInt32(amount)
            request.cram.tagsToInclude = tags.sorted()
        }
        let opensSession = kind != .moreNew && kind != .moreReviews
        do {
            let target = try await app.engine.perform { [request, deck] engine in
                try engine.customStudy(request)
                // The session deck becomes the current one.
                return opensSession ? try engine.getCurrentDeck().id : deck
            }
            await app.refresh()
            dismiss()
            onReady(target)
        } catch {
            app.show(error)
        }
    }
}
