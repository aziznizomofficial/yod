import PencilKit
import SwiftUI
import YodCore

struct StudyView: View {
    var deck: Int64
    @State private var made = Once<StudyModel>()
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.verticalSizeClass) private var height

    @State private var top = 0.0
    @State private var bottom = 0.0
    @State private var drag = 0.0
    @State private var isDrawing = false
    @State private var sheet: Sheet?
    /// The note that the question on screen is about to delete.
    @State private var deleting: Int64?
    @State private var gradeFeedback = 0
    @Namespace private var glass

    enum Sheet: Identifiable {
        case info(Int64), edit(Int64), due(Int64), options(Int64), customStudy(Int64)
        var id: String { "\(self)" }
    }

    private var model: StudyModel { made { StudyModel(app: app, deck: deck) } }

    var body: some View {
        screen
            .animation(.snappy(duration: 0.25), value: model.phase)
            .animation(.snappy(duration: 0.25), value: isDrawing)
            .task { await model.start() }
            .onAppear {
                configure()
                UIApplication.shared.isIdleTimerDisabled = app.settings.keepAwake
            }
            .onDisappear {
                UIApplication.shared.isIdleTimerDisabled = false
                model.close()
            }
            .onChange(of: layout) { configure() }
            .onChange(of: scenePhase) { _, phase in
                guard phase == .active else { return model.pause() }
                model.resume()
                Task { await model.rejoin() }
            }
            .onChange(of: model.editRequested) { _, wanted in
                if wanted, let id = model.item?.card.noteID { sheet = .edit(id) }
                model.editRequested = false
            }
            .onChange(of: model.item?.id) { isDrawing = false }
            .sheet(item: $sheet) { sheetView($0) }
            .confirmationDialog("Delete this note and all its cards?", isPresented: Binding { deleting != nil } set: { if !$0 { deleting = nil } },
                                titleVisibility: .visible, presenting: deleting) { note in
                Button("Delete note", role: .destructive) { model.delete(note: note) }
            }
            .sensoryFeedback(trigger: gradeFeedback) { _, _ in app.settings.haptics ? .impact(weight: .light) : nil }
            .persistentSystemOverlays(.hidden)
            .preferredColorScheme(barScheme) // the clock lies on the card too
            .background { keyboardShortcuts }
    }

    private var screen: some View {
        ZStack {
            background.ignoresSafeArea()
            if model.phase != .finished { card }
            if isDrawing { Whiteboard().ignoresSafeArea().transition(.opacity) }
            if model.phase == .finished {
                FinishedView(model: model, close: close) { sheet = .customStudy(model.deck) }
                    .transition(.opacity)
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if model.phase != .finished { topBar }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if model.phase == .studying { bottomBar }
        }
        .environment(\.colorScheme, barScheme)
        .overlay(alignment: .top) { note }
    }

    // MARK: Card

    private struct Layout: Equatable { var top, bottom: Double; var night: Bool; var scale: Double; var centered: Bool }
    private var layout: Layout {
        Layout(top: top, bottom: bottom, night: app.isNight, scale: app.settings.cardScale, centered: app.settings.centerCards)
    }

    private func configure() {
        model.page.configure(night: app.isNight, settings: app.settings, top: top, bottom: bottom)
    }

    private var background: Color { model.phase == .finished ? .black : model.page.background ?? Color(.systemBackground) }
    /// Bars follow the card: a template may be light even when the phone is dark.
    private var barScheme: ColorScheme {
        if model.phase == .finished { return .dark }
        guard model.page.background != nil else { return app.isNight ? .dark : .light }
        return model.page.backgroundIsDark ? .dark : .light
    }

    private var card: some View {
        CardWebView(page: model.page)
            .ignoresSafeArea()
            .offset(x: drag)
            .rotationEffect(.degrees(reduceMotion ? 0 : drag / 40), anchor: .bottom)
            .overlay { swipeHint }
            .gesture(SwipePan(isEnabled: app.settings.swipeToGrade && model.side == .answer && !isDrawing,
                              onChange: { drag = $0 }, onEnd: finishSwipe))
            .accessibilityElement(children: .contain)
            .accessibilityAction(named: "Show answer") { model.reveal() }
    }

    private static let swipeDistance = 110.0

    @ViewBuilder private var swipeHint: some View {
        let gesture = drag < 0 ? app.settings.swipeLeft : app.settings.swipeRight
        if abs(drag) > 12, gesture != .none {
            let strength = min(1, abs(drag) / Self.swipeDistance)
            let color = Rating.buttons.first { $0.title.lowercased() == gesture.rawValue }?.color ?? .accentColor
            Text(gesture.title)
                .font(.title2.bold())
                .foregroundStyle(strength >= 1 ? .white : color)
                .padding(.horizontal, 22).padding(.vertical, 12)
                .background(color.opacity(strength >= 1 ? 1 : 0.15), in: .capsule)
                .scaleEffect(0.85 + 0.15 * strength)
                .opacity(strength)
                .animation(.snappy(duration: 0.15), value: strength >= 1)
                .sensoryFeedback(trigger: strength >= 1) { _, reached in reached && app.settings.haptics ? .impact(weight: .medium) : nil }
                .allowsHitTesting(false)
        }
    }

    private func finishSwipe(_ distance: Double, _ velocity: Double) {
        let passed = abs(distance) > Self.swipeDistance || (abs(distance) > 40 && abs(velocity) > 900 && velocity * distance > 0)
        let gesture = distance < 0 ? app.settings.swipeLeft : app.settings.swipeRight
        guard passed, gesture != .none else {
            withAnimation(.spring(duration: 0.3, bounce: 0.3)) { drag = 0 }
            return
        }
        withAnimation(.easeIn(duration: 0.12)) { drag = distance < 0 ? -500 : 500 } completion: {
            model.perform(gesture)
            // The next card fades in at rest, so the throw never plays backwards.
            var still = Transaction()
            still.disablesAnimations = true
            withTransaction(still) { drag = 0 }
        }
    }

    // MARK: Top bar

    private var topBar: some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                Button("Close", systemImage: "xmark", action: close)
                    .labelStyle(.iconOnly)
                    .buttonStyle(BarButton())
                Spacer(minLength: 0)
                if let item = model.item, item.showsCounts { CountsPill(counts: item.counts, queue: item.queued.queue) }
                Spacer(minLength: 0)
                GlassEffectContainer(spacing: 0) {
                    HStack(spacing: 0) {
                        Button("Undo", systemImage: "arrow.uturn.backward") { model.undo() }
                            .labelStyle(.iconOnly)
                            .buttonStyle(BarButton(isPlain: true))
                            .disabled(model.undoTitle == nil)
                            .accessibilityHint(model.undoTitle ?? "")
                        menu
                    }
                    .glassEffect(.regular.interactive(), in: .capsule)
                }
            }
            HStack(spacing: 8) {
                ProgressView(value: model.progress)
                    .tint(Palette.accent)
                    .accessibilityHidden(true) // the numbers above say it
                    .animation(.snappy, value: model.progress)
                if model.item?.options.showTimer == true {
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        Text(Duration.seconds(model.clock), format: .time(pattern: .minuteSecond))
                            .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.horizontal, 6)
            if model.item?.flag != CardFlag.none || model.item?.isMarked == true { badges }
        }
        .dynamicTypeSize(...DynamicTypeSize.xLarge) // like the bars of iOS, which keep their size
        .padding(.horizontal, 14)
        .padding(.top, height == .compact ? 10 : 0) // sideways there is no status bar to keep a distance
        .padding(.bottom, 6)
        .onGeometryChange(for: Double.self) { $0.frame(in: .global).maxY } action: { top = $0 }
    }

    private var badges: some View {
        HStack(spacing: 8) {
            if let flag = model.item?.flag, flag != .none {
                Image(systemName: "flag.fill").foregroundStyle(flag.color).accessibilityLabel("\(flag.title) flag")
            }
            if model.item?.isMarked == true {
                Image(systemName: "star.fill").foregroundStyle(.yellow).accessibilityLabel("Marked")
            }
        }
        .font(.footnote)
        .transition(.scale.combined(with: .opacity))
    }

    private var menu: some View {
        Menu {
            if let item = model.item {
                ControlGroup {
                    Button("Edit", systemImage: "pencil") { sheet = .edit(item.card.noteID) }
                    Button(item.isMarked ? "Unmark" : "Mark", systemImage: item.isMarked ? "star.slash" : "star") { model.toggleMark(item) }
                    Button("Info", systemImage: "info.circle") { sheet = .info(item.id) }
                }
                Menu("Flag", systemImage: "flag") {
                    ForEach(CardFlag.allCases) { flag in
                        Button(flag.title, systemImage: item.flag == flag ? "checkmark" : flag == .none ? "flag.slash" : "flag.fill") {
                            model.setFlag(flag, card: item.id)
                        }.tint(flag.color)
                    }
                }
                Section {
                    if !item.card.questionSounds.isEmpty || !item.card.answerSounds.isEmpty {
                        Button("Replay audio", systemImage: "speaker.wave.2") { model.replay() }
                    }
                    let text = model.side == .question ? item.card.questionText : item.card.answerText
                    if AudioPlayer.canRead(text) {
                        Button("Read aloud", systemImage: "waveform") { model.readAloud() }
                    }
                    Button(model.audio.isRecording ? "Stop recording" : "Record my voice",
                           systemImage: model.audio.isRecording ? "stop.circle" : "mic") {
                        if model.audio.isRecording { model.audio.stopRecording() } else { Task { await model.audio.startRecording() } }
                    }
                    Button(isDrawing ? "Put the pen away" : "Write on the card", systemImage: "pencil.and.scribble") { isDrawing.toggle() }
                    if item.options.canAutoAdvance {
                        Button(model.isAutoAdvancing ? "Stop auto advance" : "Auto advance", systemImage: "forward") { model.toggleAutoAdvance() }
                    }
                }
                Section {
                    Menu("Bury until tomorrow", systemImage: "moon.zzz") {
                        Button("This card") { model.bury(item, wholeNote: false) }
                        Button("Whole note") { model.bury(item, wholeNote: true) }
                    }
                    Menu("Suspend", systemImage: "pause.circle") {
                        Button("This card") { model.suspend(item, wholeNote: false) }
                        Button("Whole note") { model.suspend(item, wholeNote: true) }
                    }
                    Button("Change due date…", systemImage: "calendar") { sheet = .due(item.id) }
                    Button("Start again as new", systemImage: "arrow.counterclockwise") { model.forget(card: item.id) }
                }
                Section {
                    Button("Deck options", systemImage: "slider.horizontal.3") {
                        sheet = .options(item.queued.card.originalDeckID != 0 ? item.queued.card.originalDeckID : item.queued.card.deckID)
                    }
                    Button("Delete note", systemImage: "trash", role: .destructive) { deleting = item.card.noteID }
                }
            }
        } label: {
            Image(systemName: "ellipsis").font(.body.weight(.semibold)).frame(width: 44, height: 44).contentShape(.rect)
        }
        .tint(.primary)
        .accessibilityLabel("More")
    }

    // MARK: Bottom bar

    private var bottomBar: some View {
        VStack(spacing: 10) {
            if model.audio.isRecording || model.audio.hasRecording { voiceBar }
            // One pane of glass, which parts into the answers.
            GlassEffectContainer(spacing: 6) {
                if model.side == .question {
                    Button { model.reveal() } label: {
                        Text("Show answer").font(.headline).foregroundStyle(Palette.accent)
                            .frame(maxWidth: .infinity, minHeight: height == .compact ? 46 : 60)
                            .contentShape(.rect(cornerRadius: 22))
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.tint(Palette.accent.opacity(0.14)).interactive(), in: .rect(cornerRadius: 22))
                    .glassEffectID(Rating.good, in: glass)
                } else {
                    AnswerBar(intervals: model.item?.intervals ?? [], buttons: app.settings.answerButtons, glass: glass) {
                        if model.grade($0) { gradeFeedback += 1 }
                    }
                }
            }
        }
        .animation(reduceMotion ? nil : .snappy(duration: 0.22), value: model.side)
        .padding(.horizontal, 14)
        .padding(.top, 6)
        .padding(.bottom, 6)
        .onGeometryChange(for: Double.self) { $0.frame(in: .global).minY } action: {
            bottom = max(0, (Browser.screenHeight ?? $0) - $0)
        }
    }

    private var voiceBar: some View {
        HStack {
            if model.audio.isRecording {
                Label("Recording", systemImage: "waveform").symbolEffect(.variableColor).foregroundStyle(.red)
                Spacer()
                Button("Stop") { model.audio.stopRecording() }.bold()
            } else {
                Button("Your voice", systemImage: "play.fill") { model.audio.playRecording() }
                Spacer()
                Button("Card", systemImage: "speaker.wave.2.fill") { model.replay() }
            }
        }
        .font(.subheadline)
        .padding(.horizontal, 18).padding(.vertical, 12)
        .glassEffect(.regular, in: .capsule)
    }

    @ViewBuilder private var note: some View {
        if let text = model.note {
            Text(text)
                .font(.subheadline.weight(.medium))
                .padding(.horizontal, 16).padding(.vertical, 10)
                .glassEffect(.regular, in: .capsule)
                .padding(.top, 72)
                .transition(.move(edge: .top).combined(with: .opacity))
                .id(text)
        }
    }

    // MARK: Sheets and keys

    private func sheetView(_ sheet: Sheet) -> some View {
        sheetContent(sheet).preferredColorScheme(app.isNight ? .dark : .light) // like the app, not like the card
    }

    @ViewBuilder private func sheetContent(_ sheet: Sheet) -> some View {
        switch sheet {
        case .info(let id): CardInfoView(card: id)
        case .edit(let id): NoteEditorView(mode: .edit(note: id)) { Task { await model.reload(keepSide: true) } }
        case .due(let id): DueDateView(count: 1) { model.setDue($0, card: id) }
        case .options(let id): DeckOptionsView(deck: id) { Task { await model.reload(keepSide: true) } }
        case .customStudy(let id): CustomStudyView(deck: id) { deck in Task { await model.switchDeck(to: deck) } }
        }
    }

    private func close() {
        model.close()
        app.study = nil
        dismiss()
        Task { await app.finishedStudying() }
    }

    /// For iPad and keyboards: the same keys as Anki on a computer.
    private var keyboardShortcuts: some View {
        Group {
            Button("Show answer or Good") { model.perform(.good) }.keyboardShortcut(.space, modifiers: [])
            ForEach(Array(Rating.buttons.enumerated()), id: \.offset) { i, rating in
                Button(rating.title) { model.grade(rating) }.keyboardShortcut(KeyEquivalent(Character("\(i + 1)")), modifiers: [])
            }
            Button("Replay audio") { model.replay() }.keyboardShortcut("r", modifiers: [])
            Button("Undo") { model.undo() }.keyboardShortcut("z", modifiers: .command)
            Button("Close", action: close).keyboardShortcut(.escape, modifiers: [])
        }
        .opacity(0)
        .accessibilityElement(children: .ignore) // hiding alone leaves the buttons in VoiceOver's reach
        .accessibilityHidden(true)
        // While typing an answer, letters and digits belong to the text box.
        .disabled(model.item?.card.typed != nil && model.side == .question)
    }
}

extension Browser {
    static var screenHeight: Double? {
        UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow?.bounds.height }.first.map(Double.init)
    }
}

// MARK: - Pieces

struct BarButton: ButtonStyle {
    var isPlain = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let label = configuration.label
            .font(.body.weight(.semibold))
            .foregroundStyle(.primary.opacity(isEnabled ? 1 : 0.3))
            .frame(width: 44, height: 44)
            .contentShape(.circle)
        if isPlain {
            label.opacity(configuration.isPressed ? 0.5 : 1)
        } else {
            label.glassEffect(.regular.interactive(), in: .circle)
        }
    }
}

/// New, learning and due left in this deck. The one the current card belongs to is underlined. A tap says what they mean.
struct CountsPill: View {
    var counts: Counts
    var queue: Anki_Scheduler_QueuedCards.Queue
    @State private var explains = false

    private var parts: [(count: Int, color: Color, isCurrent: Bool, name: String)] {
        [(counts.new, Palette.new, queue == .new, "new"), (counts.learning, Palette.learningText, queue == .learning, "still learning"),
         (counts.review, Palette.review, queue == .review, "to review")]
    }

    var body: some View {
        Button { explains = true } label: {
            HStack(spacing: 14) {
                ForEach(parts, id: \.name) { part in
                    Text(part.count, format: .number)
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                        .foregroundStyle(part.color)
                        .contentTransition(.numericText(value: Double(part.count)))
                        .animation(.snappy, value: part.count)
                        .overlay(alignment: .bottom) {
                            Capsule().fill(part.color).frame(height: 2).offset(y: 3).opacity(part.isCurrent ? 1 : 0)
                        }
                }
            }
            .padding(.horizontal, 16)
            .frame(height: 44)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .capsule)
        .accessibilityLabel("Left today: " + parts.map { "\($0.count) \($0.name)" }.joined(separator: ", "))
        .popover(isPresented: $explains) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Left in this deck today").font(.footnote).foregroundStyle(.secondary)
                ForEach(parts, id: \.name) { part in
                    HStack(spacing: 8) {
                        Circle().fill(part.color).frame(width: 8, height: 8)
                        Text("\(part.count) \(part.name)").monospacedDigit()
                    }
                }
            }
            .padding(18)
            .presentationCompactAdaptation(.popover)
        }
    }
}

struct AnswerBar: View {
    var intervals: [String]
    var buttons: Settings.AnswerButtons
    var glass: Namespace.ID
    var grade: (Rating) -> Void
    @Environment(\.verticalSizeClass) private var height

    var body: some View {
        HStack(spacing: 6) {
            ForEach(buttons == .four ? Rating.buttons : [.again, .good], id: \.self) { rating in
                let interval = intervals[safe: rating.rawValue]
                Button { grade(rating) } label: {
                    VStack(spacing: 1) {
                        Text(rating.title).font(.body.weight(.bold)).foregroundStyle(rating.textColor)
                        if let interval {
                            Text(interval).font(.footnote.weight(.medium).monospacedDigit()).foregroundStyle(.primary.opacity(0.7))
                        }
                    }
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .padding(.vertical, 4)
                    .frame(maxWidth: .infinity, minHeight: height == .compact ? 46 : 60)
                    .contentShape(.rect(cornerRadius: 22))
                }
                .buttonStyle(.plain)
                // Good is right most of the time, so it stands out a little.
                .glassEffect(.regular.tint(rating.color.opacity(rating == .good ? 0.26 : 0.14)).interactive(), in: .rect(cornerRadius: 22))
                .glassEffectID(rating, in: glass)
                .accessibilityLabel(interval.map { "\(rating.title), next in \($0)" } ?? rating.title)
            }
        }
    }
}

/// A horizontal pan that leaves vertical scrolling and wide content inside the card alone.
struct SwipePan: UIGestureRecognizerRepresentable {
    var isEnabled: Bool
    var onChange: (Double) -> Void
    var onEnd: (Double, Double) -> Void

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? UIPanGestureRecognizer else { return true }
            let velocity = pan.velocity(in: pan.view)
            return abs(velocity.x) > abs(velocity.y) * 1.4
        }
        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            other.view is UIScrollView && other is UIPanGestureRecognizer
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.delegate = context.coordinator
        pan.maximumNumberOfTouches = 1
        return pan
    }

    func updateUIGestureRecognizer(_ pan: UIPanGestureRecognizer, context: Context) { pan.isEnabled = isEnabled }

    func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
        let x = Double(pan.translation(in: pan.view?.window).x)
        switch pan.state {
        case .changed: onChange(x)
        case .ended: onEnd(x, Double(pan.velocity(in: pan.view?.window).x))
        case .cancelled, .failed: onEnd(0, 0)
        default: break
        }
    }
}

/// Paper over the card, for practising handwriting. Works with a finger or a Pencil.
struct Whiteboard: View {
    @State private var made = Once<PKCanvasView>()
    private var canvas: PKCanvasView { made { PKCanvasView() } }

    var body: some View {
        Canvas(view: canvas)
            .overlay(alignment: .trailing) {
                VStack(spacing: 10) {
                    Button("Undo stroke", systemImage: "arrow.uturn.backward") { canvas.undoManager?.undo() }
                    Button("Clear", systemImage: "eraser") { canvas.drawing = PKDrawing() }
                }
                .labelStyle(.iconOnly)
                .buttonStyle(BarButton())
                .padding(14)
            }
    }

    private struct Canvas: UIViewRepresentable {
        let view: PKCanvasView
        @Environment(\.colorScheme) private var scheme

        func makeUIView(context: Context) -> PKCanvasView {
            view.backgroundColor = .clear
            view.isOpaque = false
            view.drawingPolicy = .anyInput
            view.isScrollEnabled = false
            return view
        }
        func updateUIView(_ view: PKCanvasView, context: Context) {
            // PencilKit flips ink with the interface style by itself; pin it to the card's.
            view.overrideUserInterfaceStyle = scheme == .dark ? .dark : .light
            view.tool = PKInkingTool(.pen, color: .black, width: 6)
        }
    }
}
