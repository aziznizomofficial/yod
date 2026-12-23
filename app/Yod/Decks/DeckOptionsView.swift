import SwiftUI
import YodCore

struct DeckOptionsView: View {
    var deck: Int64
    var onSaved: () -> Void = {}
    @Environment(AppModel.self) private var app
    @State private var model: DeckOptionsModel?

    init(deck: Int64, onSaved: @escaping () -> Void = {}) {
        self.deck = deck
        self.onSaved = onSaved
    }

    var body: some View {
        NavigationStack {
            Group {
                if let model, model.isLoaded { OptionsForm(model: model, onSaved: onSaved) } else { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
            }
            .navigationTitle(model?.name.components(separatedBy: "::").last ?? "Options")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { CancelButton { model?.isChanged ?? false } } }
        }
        .interactiveDismissDisabled(model?.isChanged ?? false)
        .task {
            if model == nil { model = DeckOptionsModel(app: app, deck: deck) }
            await model?.load()
        }
    }
}

private struct OptionsForm: View {
    @Bindable var model: DeckOptionsModel
    var onSaved: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var naming: Naming?
    @State private var name = ""
    @State private var confirmsDelete = false
    @State private var limitScope = LimitScope.preset
    @State private var message: String?

    enum Naming: Identifiable { case add, copy, rename; var id: Self { self } }
    enum LimitScope: String, CaseIterable, Identifiable {
        case preset = "Preset", deck = "This deck", today = "Today"
        var id: Self { self }
    }

    var body: some View {
        Form {
            presetSection
            limitSection
            memorySection
            learningSection
            Section {
                NavigationLink { OrderForm(config: $model.config, fsrs: model.fsrs) } label: { Label("Order of cards", systemImage: "arrow.up.arrow.down") }
                NavigationLink { SiblingsForm(config: $model.config) } label: { Label("Related and difficult cards", systemImage: "square.on.square.dashed") }
                NavigationLink { TimingForm(config: $model.config) } label: { Label("Sound, timer, auto advance", systemImage: "timer") }
                NavigationLink { EasyDaysForm(config: $model.config) } label: { Label("Easy days", systemImage: "calendar.day.timeline.left") }
                NavigationLink { AdvancedForm(model: model) } label: { Label("Advanced", systemImage: "gearshape.2") }
            }
        }
        .toolbar {
            ToolbarItem(placement: .confirmationAction) { Button("Save", systemImage: "checkmark") { save(.normal) } }
        }
        .disabled(model.progress != nil)
        .overlay(alignment: .bottom) {
            if let progress = model.progress {
                HStack(spacing: 12) {
                    ProgressView()
                    Text(progress).font(.subheadline).monospacedDigit()
                    Button("Stop") { model.stop() }.font(.subheadline.bold())
                }
                .padding(.horizontal, 18).padding(.vertical, 12)
                .glassEffect(.regular, in: .capsule)
                .padding(.bottom, 24)
            }
        }
        .alert(naming == .rename ? "Rename preset" : "New preset", isPresented: isSet($naming), presenting: naming) { kind in
            TextField("Name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("OK") {
                switch kind {
                case .add: model.addPreset(name, copying: false)
                case .copy: model.addPreset(name, copying: true)
                case .rename: model.renamePreset(name)
                }
            }
        }
        .confirmationDialog("Delete the preset “\(model.preset.name)”?", isPresented: $confirmsDelete, titleVisibility: .visible) {
            Button("Delete preset", role: .destructive) { model.removePreset() }
        } message: {
            Text("Decks that use it switch to the preset you save here." + (model.removalForcesFullSync ? " The next sync has to replace the whole collection on AnkiWeb once." : ""))
        }
        .alert("Memory model", isPresented: isSet($message), presenting: message) { _ in } message: { Text($0) }
        .onAppear {
            if model.limits.hasNewToday && model.limits.newTodayActive || model.limits.hasReviewToday && model.limits.reviewTodayActive { limitScope = .today }
            else if model.limits.hasNew || model.limits.hasReview { limitScope = .deck }
        }
    }

    private func save(_ mode: Anki_DeckConfig_UpdateDeckConfigsMode) {
        Task {
            if await model.save(mode) {
                onSaved()
                dismiss()
            }
        }
    }

    // MARK: Sections

    private var presetSection: some View {
        Section {
            HStack {
                Picker("Preset", selection: $model.selected) { ForEach(model.presets, id: \.id) { Text($0.name).tag($0.id) } }
                Menu("Manage", systemImage: "ellipsis.circle") {
                    Button("New preset", systemImage: "plus") { name = ""; naming = .add }
                    Button("Copy this preset", systemImage: "plus.square.on.square") { name = model.preset.name + " copy"; naming = .copy }
                    Button("Rename", systemImage: "pencil") { name = model.preset.name; naming = .rename }
                    if model.hasChildren { Button("Save for all decks inside", systemImage: "arrow.down.to.line") { save(.applyToChildren) } }
                    Button("Delete", systemImage: "trash", role: .destructive) { confirmsDelete = true }.disabled(model.isDefaultPreset)
                }
                .labelStyle(.iconOnly)
            }
        } footer: {
            let others = (model.useCounts[model.selected] ?? 0) - 1
            Text(others > 0 ? "Shared with \(others) other \(others == 1 ? "deck" : "decks"). Changes apply there too." : "Only this deck uses it.")
        }
    }

    private var limitSection: some View {
        Section {
            Picker("Applies to", selection: $limitScope) { ForEach(LimitScope.allCases) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented)
            switch limitScope {
            case .preset:
                NumberRow("New cards a day", value: $model.config.newPerDay)
                NumberRow("Reviews a day", value: $model.config.reviewsPerDay)
            case .deck:
                OptionalNumberRow("New cards a day", value: $model.limits.ownNew, fallback: model.config.newPerDay)
                OptionalNumberRow("Reviews a day", value: $model.limits.ownReview, fallback: model.config.reviewsPerDay)
            case .today:
                OptionalNumberRow("New cards today", value: $model.limits.todayNew, fallback: model.limits.ownNew ?? model.config.newPerDay)
                OptionalNumberRow("Reviews today", value: $model.limits.todayReview, fallback: model.limits.ownReview ?? model.config.reviewsPerDay)
            }
            Toggle("New cards ignore the review limit", isOn: $model.newIgnoresReviewLimit)
            Toggle("Limits of the top deck also count", isOn: $model.limitsStartFromTop)
        } header: { Text("Daily limits") } footer: {
            Text("Every new card brings about ten reviews in the weeks after. The two switches apply to all decks.")
        }
    }

    @ViewBuilder private var memorySection: some View {
        Section {
            Toggle("FSRS", isOn: $model.fsrs)
            if model.fsrs {
                VStack(alignment: .leading, spacing: 8) {
                    LabeledContent("Remember") {
                        Text(Double(model.config.desiredRetention).formatted(.percent.precision(.fractionLength(0)))).font(.headline).monospacedDigit()
                    }
                    Slider(value: Binding(get: { Double(model.config.desiredRetention) }, set: { model.config.desiredRetention = Float(($0 * 100).rounded() / 100) }), in: 0.70...0.97)
                        .accessibilityLabel("Share of cards to remember")
                    Text(retentionNote).font(.footnote).foregroundStyle(.secondary)
                }
                if let plan = model.plan { NavigationLink { OutlookView(model: model, plan: plan) } label: { Label("Look ahead", systemImage: "chart.line.uptrend.xyaxis") } }
                Button("Learn from my reviews", systemImage: "wand.and.sparkles") { Task { message = await model.optimize() } }.unavailable(!model.canOptimize)
                if model.presets.count > 1 { Button("Save, and learn for all presets", systemImage: "square.stack.3d.up") { save(.computeAllParams) } }
                Toggle("Move cards to their new dates when saving", isOn: $model.reschedule)
            }
        } header: { Text("Scheduling") } footer: {
            Text(model.fsrs
                ? (model.canOptimize ? (model.daysSinceOptimize > 30 ? "It has been \(model.daysSinceOptimize) days since the schedule last learned from your reviews." : "Learning from your reviews once a month is enough.")
                                     : "Save this preset first, then it can learn from your reviews.")
                : "FSRS works out when you are about to forget each card. It needs fewer reviews for the same memory, and applies to all decks.")
        }
        .task(id: model.fsrs) { await model.loadWorkload() }
    }

    private var retentionNote: String {
        let change = model.workloadChange.flatMap { abs($0 - 1) < 0.01 ? nil : "About \($0.formatted(.number.precision(.fractionLength(2))))× the work of now. " } ?? ""
        let advice = switch model.config.desiredRetention {
        case ..<0.8: "You will forget often, so more time goes into learning cards again."
        case 0.95...: "The last few percent cost a lot of reviews."
        default: "A good balance for most people is 85 to 90%."
        }
        return change + advice
    }

    private var learningSection: some View {
        Section {
            StepsRow("Learning steps", minutes: $model.config.learnSteps)
            if !model.fsrs {
                NumberRow("First interval", value: $model.config.graduatingIntervalGood, unit: "days")
                NumberRow("Easy interval", value: $model.config.graduatingIntervalEasy, unit: "days")
            }
            StepsRow("After forgetting", minutes: $model.config.relearnSteps)
        } header: { Text("Learning") } footer: {
            Text("Waiting times within a day, like 1m 10m. " + (model.fsrs ? "With FSRS, keep them shorter than a day." : "Use s, m, h or d."))
        }
    }
}

// MARK: - Pages

private struct OrderForm: View {
    @Binding var config: DeckConfig.Config
    var fsrs: Bool

    var body: some View {
        Form {
            Section("New cards") {
                Picker("Gather", selection: $config.newCardGatherPriority) {
                    Text("Deck by deck").tag(DeckConfig.Config.NewCardGatherPriority.deck)
                    Text("Deck by deck, random notes").tag(DeckConfig.Config.NewCardGatherPriority.deckThenRandomNotes)
                    Text("Oldest first").tag(DeckConfig.Config.NewCardGatherPriority.lowestPosition)
                    Text("Newest first").tag(DeckConfig.Config.NewCardGatherPriority.highestPosition)
                    Text("Random notes").tag(DeckConfig.Config.NewCardGatherPriority.randomNotes)
                    Text("Random cards").tag(DeckConfig.Config.NewCardGatherPriority.randomCards)
                }
                Picker("Show", selection: $config.newCardSortOrder) {
                    Text("By card type").tag(DeckConfig.Config.NewCardSortOrder.template)
                    Text("As gathered").tag(DeckConfig.Config.NewCardSortOrder.noSort)
                    Text("By card type, then random").tag(DeckConfig.Config.NewCardSortOrder.templateThenRandom)
                    Text("Random note, then card type").tag(DeckConfig.Config.NewCardSortOrder.randomNoteThenTemplate)
                    Text("Random").tag(DeckConfig.Config.NewCardSortOrder.randomCard)
                }
                Picker("Position of added cards", selection: $config.newCardInsertOrder) {
                    Text("In order").tag(DeckConfig.Config.NewCardInsertOrder.due)
                    Text("Random").tag(DeckConfig.Config.NewCardInsertOrder.random)
                }
            }
            Section("Mixing") {
                mix("New cards", $config.newMix)
                mix("Cards being learned over days", $config.interdayLearningMix)
            }
            Section {
                Picker("Reviews", selection: $config.reviewOrder) {
                    ForEach(orders, id: \.0) { Text($0.1).tag($0.0) }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } header: { Text("Reviews") } footer: { Text("The deck you open decides the order, not the decks inside it.") }
        }
        .navigationTitle("Order of cards")
    }

    private func mix(_ title: String, _ value: Binding<DeckConfig.Config.ReviewMix>) -> some View {
        Picker(title, selection: value) {
            Text("Mixed with reviews").tag(DeckConfig.Config.ReviewMix.mixWithReviews)
            Text("After reviews").tag(DeckConfig.Config.ReviewMix.afterReviews)
            Text("Before reviews").tag(DeckConfig.Config.ReviewMix.beforeReviews)
        }
    }

    private var orders: [(DeckConfig.Config.ReviewCardOrder, String)] {
        [(.day, "Due date, then random"), (.dayThenDeck, "Due date, then deck"), (.deckThenDay, "Deck, then due date"),
         (.intervalsAscending, "Shortest interval first"), (.intervalsDescending, "Longest interval first"),
         (.easeDescending, "Easiest first"), (.easeAscending, "Hardest first"),
         (.retrievabilityAscending, "Most likely forgotten first"), (.retrievabilityDescending, "Best remembered first"),
         (.relativeOverdueness, "Most overdue first"), (.random, "Random"), (.added, "Oldest cards first"), (.reverseAdded, "Newest cards first")]
    }
}

private struct SiblingsForm: View {
    @Binding var config: DeckConfig.Config
    var body: some View {
        Form {
            Section {
                Toggle("New cards", isOn: $config.buryNew)
                Toggle("Reviews", isOn: $config.buryReviews)
                Toggle("Cards being learned over days", isOn: $config.buryInterdayLearning)
            } header: { Text("Keep for tomorrow") } footer: {
                Text("After one card of a note, its other cards, such as the reverse side, wait until the next day.")
            }
            Section {
                NumberRow("Forgotten this many times", value: $config.leechThreshold, in: 1...99)
                Picker("Then", selection: $config.leechAction) {
                    Text("Tag and pause the card").tag(DeckConfig.Config.LeechAction.suspend)
                    Text("Only tag the note").tag(DeckConfig.Config.LeechAction.tagOnly)
                }
            } header: { Text("Cards I keep forgetting") } footer: { Text("They get the tag “leech”. Writing such a card in another way helps more than repeating it.") }
        }
        .navigationTitle("Related and difficult cards")
    }
}

private struct TimingForm: View {
    @Binding var config: DeckConfig.Config
    var body: some View {
        Form {
            Section("Sound") {
                Toggle("Play sound by itself", isOn: Binding(get: { !config.disableAutoplay }, set: { config.disableAutoplay = !$0 }))
                Toggle("Replay includes the front", isOn: Binding(get: { !config.skipQuestionWhenReplayingAnswer }, set: { config.skipQuestionWhenReplayingAnswer = !$0 }))
            }
            Section {
                Toggle("Show the timer", isOn: $config.showTimer)
                Toggle("Stop it when the answer shows", isOn: $config.stopTimerOnAnswer)
                NumberRow("Count at most", value: $config.capAnswerTimeToSecs, in: 5...7200, unit: "seconds")
            } header: { Text("Timer") } footer: { Text("Longer answers count as this many seconds, for the times you put the phone down.") }
            Section {
                DecimalRow("Front, seconds", value: $config.secondsToShowQuestion)
                Picker("Then", selection: $config.questionAction) {
                    Text("Show the answer").tag(DeckConfig.Config.QuestionAction.showAnswer)
                    Text("Remind me").tag(DeckConfig.Config.QuestionAction.showReminder)
                }
                DecimalRow("Back, seconds", value: $config.secondsToShowAnswer)
                Picker("Then", selection: $config.answerAction) {
                    Text("Put the card off").tag(DeckConfig.Config.AnswerAction.buryCard)
                    Text("Again").tag(DeckConfig.Config.AnswerAction.answerAgain)
                    Text("Hard").tag(DeckConfig.Config.AnswerAction.answerHard)
                    Text("Good").tag(DeckConfig.Config.AnswerAction.answerGood)
                    Text("Remind me").tag(DeckConfig.Config.AnswerAction.showReminder)
                }
                Toggle("Wait for the sound to end", isOn: $config.waitForAudio)
            } header: { Text("Auto advance") } footer: { Text("Start it from the menu while studying. Zero seconds means wait for you.") }
        }
        .navigationTitle("Sound and time")
    }
}

private struct EasyDaysForm: View {
    @Binding var config: DeckConfig.Config
    private var days: [Float] { config.easyDaysPercentages.count == 7 ? config.easyDaysPercentages : Array(repeating: 1, count: 7) }

    var body: some View {
        Form {
            Section {
                ForEach(0..<7, id: \.self) { i in
                    Picker(Self.name(i), selection: Binding(get: { Self.level(days[i]) }, set: { new in
                        var copy = days
                        copy[i] = new
                        config.easyDaysPercentages = copy
                    })) {
                        Text("Normal").tag(Float(1))
                        Text("Fewer").tag(Float(0.5))
                        Text("As few as possible").tag(Float(0))
                    }
                }
            } footer: { Text("Reviews move to the days around an easy day. The switch to new dates happens as cards are answered.") }
        }
        .navigationTitle("Easy days")
    }

    private static func level(_ value: Float) -> Float { value > 0.75 ? 1 : value > 0.25 ? 0.5 : 0 }
    /// Anki counts from Monday.
    private static func name(_ i: Int) -> String { Calendar.current.weekdaySymbols[(i + 1) % 7] }
}

private struct AdvancedForm: View {
    @Bindable var model: DeckOptionsModel
    @State private var paramsText = ""

    var body: some View {
        Form {
            Section("Intervals") {
                NumberRow("Longest interval", value: $model.config.maximumReviewInterval, in: 1...36_500, unit: "days")
                if !model.fsrs {
                    NumberRow("Shortest after forgetting", value: $model.config.minimumLapseInterval, in: 1...9999, unit: "days")
                    DecimalRow("Starting ease", value: $model.config.initialEase)
                    DecimalRow("Easy bonus", value: $model.config.easyMultiplier)
                    DecimalRow("Hard interval", value: $model.config.hardMultiplier)
                    DecimalRow("Interval modifier", value: $model.config.intervalMultiplier)
                    DecimalRow("New interval after forgetting", value: $model.config.lapseMultiplier)
                }
            }
            if model.fsrs {
                Section {
                    TextField("Default values", text: $paramsText, axis: .vertical).font(.caption.monospaced()).lineLimit(3...8)
                        .keyboardType(.numbersAndPunctuation)
                        .onSubmit(apply)
                    if !model.params.isEmpty { Button("Use the default values") { model.config.fsrsParams6 = []; paramsText = "" } }
                } header: { Text("FSRS parameters") } footer: { Text("Worked out by “Learn from my reviews”. There is no need to change them by hand.") }
                Section("This deck only") {
                    Toggle("Own retention goal", isOn: Binding(get: { model.limits.hasDesiredRetention }, set: { on in
                        if on { model.limits.desiredRetention = model.config.desiredRetention } else { model.limits.clearDesiredRetention() }
                    }))
                    if model.limits.hasDesiredRetention {
                        DecimalRow("Remember, percent", value: Binding(get: { model.limits.desiredRetention * 100 }, set: { model.limits.desiredRetention = min(0.99, max(0.7, $0 / 100)) }))
                    }
                }
                Section {
                    DecimalRow("Past retention, percent", value: Binding(get: { model.config.historicalRetention * 100 }, set: { model.config.historicalRetention = min(0.99, max(0.5, $0 / 100)) }))
                } footer: { Text("Fills in for cards whose old reviews are missing.") }
            }
        }
        .navigationTitle("Advanced")
        .onAppear { paramsText = model.params.map { String(format: "%.4f", $0) }.joined(separator: ", ") }
        .onDisappear(perform: apply)
    }

    private func apply() {
        let values = paramsText.split { ", \n".contains($0) }.map { Float($0) }
        guard !values.contains(nil), [0, 17, 19, 21].contains(values.count) else { return }
        let new = values.compactMap { $0 }
        // Text shows four digits. Only take it over when it was really changed.
        if new.count != model.params.count || zip(new, model.params).contains(where: { abs($0 - $1) > 0.0001 }) { model.config.fsrsParams6 = new }
    }
}

// MARK: - Rows

extension View {
    /// A tap anywhere in the row puts the cursor into its field.
    fileprivate func focuses(_ field: FocusState<Bool>.Binding) -> some View {
        contentShape(.rect).onTapGesture { field.wrappedValue = true }
    }
}

struct NumberRow: View {
    var title: String
    @Binding var value: UInt32
    var range: ClosedRange<UInt32>
    var unit: String?
    @FocusState private var isFocused: Bool

    init(_ title: String, value: Binding<UInt32>, in range: ClosedRange<UInt32> = 0...9999, unit: String? = nil) {
        self.title = title
        _value = value
        self.range = range
        self.unit = unit
    }

    var body: some View {
        HStack(spacing: 5) {
            Text(title).accessibilityHidden(true)
            Spacer(minLength: 8)
            TextField(title, value: Binding(get: { value }, set: { value = min(range.upperBound, max(range.lowerBound, $0)) }), format: .number.grouping(.never))
                .keyboardType(.numberPad).multilineTextAlignment(.trailing).frame(maxWidth: 70).foregroundStyle(Palette.accent)
                .focused($isFocused)
                .accessibilityLabel(unit.map { "\(title), \($0)" } ?? title)
            if let unit { Text(unit).foregroundStyle(.secondary).accessibilityHidden(true) }
        }
        .focuses($isFocused)
    }
}

struct DecimalRow: View {
    var title: String
    @Binding var value: Float
    @FocusState private var isFocused: Bool
    init(_ title: String, value: Binding<Float>) {
        self.title = title
        _value = value
    }
    var body: some View {
        LabeledContent {
            TextField(title, value: Binding(get: { Double(value) }, set: { value = Float(max(0, $0)) }), format: .number.precision(.fractionLength(0...2)))
                .keyboardType(.decimalPad).multilineTextAlignment(.trailing).frame(maxWidth: 90).foregroundStyle(Palette.accent)
                .focused($isFocused)
                .accessibilityLabel(title)
        } label: { Text(title).accessibilityHidden(true) }
        .focuses($isFocused)
    }
}

private struct OptionalNumberRow: View {
    var title: String
    @Binding var value: UInt32?
    var fallback: UInt32
    init(_ title: String, value: Binding<UInt32?>, fallback: UInt32) {
        self.title = title
        _value = value
        self.fallback = fallback
    }
    var body: some View {
        HStack {
            Toggle(isOn: Binding(get: { value != nil }, set: { value = $0 ? fallback : nil })) { Text(title) }.fixedSize(horizontal: false, vertical: true)
            if let current = value {
                TextField(title, value: Binding(get: { current }, set: { value = min(9999, $0) }), format: .number.grouping(.never))
                    .keyboardType(.numberPad).multilineTextAlignment(.trailing).frame(width: 64).foregroundStyle(Palette.accent)
                    .accessibilityLabel(title)
            }
        }
    }
}

private struct StepsRow: View {
    var title: String
    @Binding var minutes: [Float]
    @State private var text = ""
    @FocusState private var isFocused: Bool
    init(_ title: String, minutes: Binding<[Float]>) {
        self.title = title
        _minutes = minutes
    }
    var body: some View {
        LabeledContent {
            TextField("None", text: $text)
                .multilineTextAlignment(.trailing).autocorrectionDisabled().textInputAutocapitalization(.never)
                .foregroundStyle(Steps.minutes(text) == nil ? Color.red : Palette.accent)
                .focused($isFocused)
                .accessibilityLabel(title)
        } label: { Text(title).accessibilityHidden(true) }
        .focuses($isFocused)
        .onAppear { text = Steps.text(minutes) }
        .onChange(of: text) { if let new = Steps.minutes(text), new != minutes { minutes = new } }
        .onChange(of: minutes) { if !isFocused { text = Steps.text(minutes) } }
        .onChange(of: isFocused) { if !isFocused { text = Steps.text(minutes) } }
    }
}

/// Anki's optional limits as real optionals. Setting today's limit also marks it as today's.
extension Limits {
    var ownNew: UInt32? {
        get { hasNew ? new : nil }
        set { if let newValue { new = newValue } else { clearNew() } }
    }
    var ownReview: UInt32? {
        get { hasReview ? review : nil }
        set { if let newValue { review = newValue } else { clearReview() } }
    }
    var todayNew: UInt32? {
        get { hasNewToday && newTodayActive ? newToday : nil }
        set {
            if let newValue { newToday = newValue } else { clearNewToday() }
            newTodayActive = newValue != nil
        }
    }
    var todayReview: UInt32? {
        get { hasReviewToday && reviewTodayActive ? reviewToday : nil }
        set {
            if let newValue { reviewToday = newValue } else { clearReviewToday() }
            reviewTodayActive = newValue != nil
        }
    }
}
