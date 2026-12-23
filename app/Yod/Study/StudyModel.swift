import SwiftUI
import YodCore

typealias Rating = Anki_Scheduler_CardAnswer.Rating

extension Rating {
    static let buttons: [Rating] = [.again, .hard, .good, .easy]
    var title: String {
        switch self {
        case .again: "Again"
        case .hard: "Hard"
        case .good, .UNRECOGNIZED: "Good"
        case .easy: "Easy"
        }
    }
    var color: Color {
        switch self {
        case .again: Palette.again
        case .hard: Palette.hard
        case .good, .UNRECOGNIZED: Palette.good
        case .easy: Palette.easy
        }
    }
    var textColor: Color {
        switch self {
        case .again: Palette.againText
        case .hard: Palette.hardText
        case .good, .UNRECOGNIZED: Palette.goodText
        case .easy: Palette.easyText
        }
    }
}

extension CardFlag {
    var color: Color {
        switch self {
        case .none: .secondary
        case .red: .red
        case .orange: .orange
        case .green: .green
        case .blue: .blue
        case .pink: .pink
        case .turquoise: .teal
        case .purple: .purple
        }
    }
    var title: String { self == .none ? "No flag" : "\(self)".capitalized }
}

/// One study session: which card is up, which side is showing, and what each answer does.
@Observable
final class StudyModel {
    enum Phase: Equatable { case loading, studying, finished }

    struct Finish: Equatable {
        var secondsUntilLearning = 0
        var hasBuried = false
        var moreReviews = false
        var moreNew = false
        var isFiltered = false
    }

    struct Session: Equatable {
        var answered = 0
        var passed = 0
        var seconds = 0.0
        var accuracy: Double { answered == 0 ? 0 : Double(passed) / Double(answered) }
    }

    let app: AppModel
    let page: CardPage
    let audio: AudioPlayer
    private(set) var deck: Int64

    private(set) var phase = Phase.loading
    private(set) var item: StudyItem?
    private(set) var side = CardPage.Side.question
    /// Every answer of this session, with the number of the step that Undo would take back.
    private var answers: [(step: UInt32, passed: Bool, seconds: Double)] = []
    var session: Session {
        Session(answered: answers.count, passed: answers.count(where: \.passed), seconds: answers.reduce(0) { $0 + $1.seconds })
    }
    private(set) var finish = Finish()
    /// What this session has reached, for one celebration.
    enum Milestone: Equatable { case goal, streak(Int) }
    private(set) var milestone: Milestone?
    /// How many answers of this session a milestone was looked for in.
    @ObservationIgnored private var counted = 0
    private(set) var undoTitle: String?
    private(set) var isAutoAdvancing = false
    private(set) var note: String?
    /// Time spent on this card. It stands still while the app is in the background.
    @ObservationIgnored private var stopwatch = Stopwatch()
    /// What the clock showed when the answer appeared, if it is meant to stop there.
    private var stoppedClock: Double?
    var clock: Double { min(stoppedClock ?? stopwatch.seconds, Double(item?.options.maxAnswerSeconds ?? 60)) }

    /// When the card or its side last changed. The second half of a double tap is not meant for what is there now.
    @ObservationIgnored private var changed = ContinuousClock.now
    @ObservationIgnored private var isBusy = false
    @ObservationIgnored private var isPaused = false
    @ObservationIgnored private var typed: String?
    /// The scheduling script that is running now.
    @ObservationIgnored private var script: UUID?
    @ObservationIgnored private var scriptFailed = false
    /// Waits on the finished screen for the next card that is still being learned.
    @ObservationIgnored private var comeback: Task<Void, Never>?
    @ObservationIgnored private var autoTimer: Task<Void, Never>?
    @ObservationIgnored private var noteTimer: Task<Void, Never>?

    init(app: AppModel, deck: Int64) {
        self.app = app
        self.deck = deck
        page = CardPage.next(engine: app.engine, media: app.files.media)
        audio = AudioPlayer(media: app.files.media, settings: app.settings)
        page.onTap = { [weak self] in self?.tapped($0) }
        page.onSubmitTyped = { [weak self] in self?.reveal() }
        page.onReload = { [weak self] in self?.redraw() }
        page.onPlay = { [weak self] side, index in
            guard let self, let track = tracks(side)[safe: index] else { return }
            audio.play([track])
        }
        audio.onTrack = { [weak self] in self?.page.markPlaying($0?.side ?? .question, $0?.index) }
        audio.onFinish = { [weak self] in self?.scheduleAutoAdvance() }
    }

    var progress: Double {
        guard let counts = item?.counts else { return phase == .finished ? 1 : 0 }
        return Double(session.answered) / Double(max(1, session.answered + counts.total))
    }

    // MARK: Moving through cards

    func start() async {
        phase = .loading
        app.session = self
        let deck = deck
        do {
            try await app.engine.perform { try $0.beginSession(in: deck) }
            try await loadNext()
            await Voices.shared.load()
        } catch {
            app.show(error)
            phase = .finished
        }
    }

    func switchDeck(to deck: Int64) async {
        self.deck = deck
        UserDefaults.standard.set(deck, forKey: "lastDeck")
        answers = []
        counted = 0
        item = nil
        await start()
    }

    private struct Next: Sendable {
        var item: StudyItem?
        var undo: String?
        var end: (info: Anki_Scheduler_CongratsInfoResponse, today: Activity)?
    }

    nonisolated private static func next(_ engine: Engine) throws -> Next {
        let item = try engine.nextStudyItem()
        return Next(item: item, undo: try engine.undoLabel(), end: item == nil ? (try engine.congratsInfo(), try engine.activity()) : nil)
    }

    private func loadNext() async throws { present(try await app.engine.perform(Self.next)) }

    private func present(_ next: Next, keepSide: Bool = false) {
        comeback?.cancel()
        undoTitle = next.undo
        guard let item = next.item else {
            self.item = nil
            autoTimer?.cancel()
            audio.stop()
            let info = next.end?.info ?? .init()
            finish = Finish(secondsUntilLearning: info.learnRemaining > 0 ? Int(info.secsUntilNextLearn) : 0,
                            hasBuried: info.haveSchedBuried || info.haveUserBuried,
                            moreReviews: info.reviewRemaining, moreNew: info.newRemaining, isFiltered: info.isFilteredDeck)
            milestone = next.end.flatMap { reached($0.today) }
            phase = .finished
            Task { await app.finishedStudying() }
            if info.learnRemaining > 0 {
                comeback = Task {
                    try? await Task.sleep(for: .seconds(info.secsUntilNextLearn + 1))
                    if !Task.isCancelled { await rejoin() }
                }
            }
            return
        }
        let old = keepSide && phase == .studying && item.id == self.item?.id ? self.item : nil
        self.item = item
        customize(item)
        phase = .studying
        if old?.card == item.card { return } // a flag or a mark: nothing on the card itself is new
        if old != nil, side == .answer {
            Task { await showAnswer(item) }
            return
        }
        side = .question
        changed = .now
        typed = nil
        audio.forgetRecording()
        page.showQuestion(item.card)
        stopwatch = Stopwatch(running: !isPaused)
        stoppedClock = nil
        playSounds()
    }

    private func reached(_ today: Activity) -> Milestone? {
        let new = session.answered - counted, goal = app.settings.dailyGoal
        counted = session.answered
        guard new > 0 else { return nil }
        if today.answered >= goal, today.answered - new < goal { return .goal }
        let isFirstToday = today.days[0, default: 0] <= new
        return isFirstToday && [7, 30, 50, 100, 200, 365, 500, 1000].contains(today.streak) ? .streak(today.streak) : nil
    }

    /// Run the scheduling script from Anki's deck options, if there is one, while the person looks at the card.
    private func customize(_ item: StudyItem) {
        script = nil
        guard !item.customScheduling.isEmpty else { return }
        let id = UUID()
        script = id
        Task {
            defer { if script == id { script = nil } }
            do {
                let key = UUID().uuidString
                guard let reply = try await page.runScheduling(item.customScheduling, statesWithContext: item.statesWithContext(), key: key) else { return }
                let new = try await app.engine.perform { try $0.item(item, customizedBy: reply, key: key) }
                if script == id { self.item = new }
            } catch where !scriptFailed {
                scriptFailed = true
                say("The custom scheduling script failed. This card is scheduled as usual.")
            } catch {}
        }
    }

    /// Give that script a moment, but never let it hold up an answer for long.
    private func waitForScript() async {
        let limit = ContinuousClock.now + .seconds(1)
        while script != nil, .now < limit { try? await Task.sleep(for: .milliseconds(10)) }
    }

    /// Go on after the app was away. A widget may have answered cards, a sync may have brought changes, or a new day
    /// may have begun. If the same card is still next, nothing on the screen moves.
    func rejoin() async {
        guard phase != .loading, !isBusy else { return }
        await app.sync.yieldToStudy()
        let deck = deck
        let next = try? await app.engine.perform { engine in
            try engine.select(deck: deck)
            return try Self.next(engine)
        }
        guard let next, !isBusy else { return }
        if let new = next.item, new.id == item?.id {
            item = new
            customize(new)
            undoTitle = next.undo
        } else if next.item != nil || item != nil { present(next) }
    }

    /// Read the queue again after something outside an answer changed it.
    func reload(keepSide: Bool = false) async {
        while isBusy { try? await Task.sleep(for: .milliseconds(20)) }
        let deck = deck
        do {
            let next = try await app.engine.perform { engine in
                try engine.select(deck: deck) // an editor may have left another one behind
                return try Self.next(engine)
            }
            present(next, keepSide: keepSide)
        } catch { app.show(error) }
    }

    private func redraw() {
        guard let item else { return }
        page.showQuestion(item.card)
        if side == .answer { Task { await showAnswer(item) } }
    }

    private func showAnswer(_ item: StudyItem) async {
        let typed = typed
        // Comparing a typed answer needs the engine; every other card is ready as it is.
        let html = item.card.typed == nil && !item.card.answer.contains("[[type:") ? item.card.answer
            : try? await app.engine.perform { CardRenderer.answerHTML($0, item.card, typed: typed) }
        page.showAnswer(html ?? item.card.answer, of: item.card)
    }

    func reveal() {
        guard phase == .studying, side == .question, !isBusy, changed.duration(to: .now) > .milliseconds(150), let item else { return }
        isBusy = true
        Task {
            if item.card.typed != nil { typed = await page.typedAnswer() }
            side = .answer
            changed = .now
            if item.options.stopTimerOnAnswer { stoppedClock = stopwatch.seconds }
            await showAnswer(item)
            playSounds()
            isBusy = false
        }
    }

    /// False when the answer was not taken. Nobody can read an answer and judge it within a third of a second.
    @discardableResult func grade(_ rating: Rating) -> Bool {
        guard phase == .studying, side == .answer, !isBusy, changed.duration(to: .now) > .milliseconds(350), let item else { return false }
        isBusy = true
        autoTimer?.cancel()
        audio.stop()
        let seconds = min(stopwatch.seconds, Double(item.options.maxAnswerSeconds))
        let now = Date.now
        Task {
            defer { isBusy = false }
            do {
                await waitForScript()
                let answer = (self.item ?? item).queued.answer(rating, milliseconds: UInt32(seconds * 1000), at: now)
                let (step, next) = try await app.engine.perform { engine in
                    try engine.answerCard(answer)
                    return (try engine.getUndoStatus().lastStep, try Self.next(engine))
                }
                answers.append((step, rating != .again, seconds))
                if answer.newState.isLeech { say("You keep forgetting this one. It is tagged “leech”.") }
                present(next)
            } catch {
                app.show(error)
                isBusy = false
                await reload()
            }
        }
        return true
    }

    func undo() {
        guard !isBusy, undoTitle != nil else { return }
        isBusy = true
        audio.stop()
        Task {
            defer { isBusy = false }
            do {
                let (undone, next) = try await app.engine.perform { (try $0.undo(), try Self.next($0)) }
                answers.removeAll { $0.step == undone.counter }
                say("Undone: \(undone.operation.midSentence)")
                present(next)
            } catch {
                app.show(error)
            }
        }
    }

    // MARK: What a tap or a swipe does

    private func tapped(_ point: CGPoint) {
        if side == .question, item?.card.typed == nil { reveal() }
    }

    func perform(_ gesture: Settings.Gesture) {
        let ratings: [Settings.Gesture: Rating] = [.again: .again, .hard: .hard, .good: .good, .easy: .easy]
        if let rating = ratings[gesture] {
            if side == .question { reveal() } else { grade(rating) }
            return
        }
        guard let item else { return }
        switch gesture {
        case .undo: undo()
        case .bury: bury(item, wholeNote: false)
        case .suspend: suspend(item, wholeNote: false)
        case .mark: toggleMark(item)
        case .replay: replay()
        case .edit: editRequested = true
        case .none, .again, .hard, .good, .easy: break
        }
    }
    var editRequested = false

    // MARK: Things to do with the card

    /// Change the current card, then move on to whatever the queue says is next.
    private func act(_ message: String?, keepSide: Bool = false, _ work: @escaping @Sendable (Engine) throws -> Void) {
        guard !isBusy else { return }
        isBusy = true
        Task {
            defer { isBusy = false }
            do {
                let next = try await app.engine.perform { engine in
                    try work(engine)
                    return try Self.next(engine)
                }
                if let message { say(message) }
                present(next, keepSide: keepSide)
            } catch {
                app.show(error)
            }
        }
    }

    // A menu or a question may stay open while the next card comes, so each of these says which card it is about.

    func bury(_ item: StudyItem, wholeNote: Bool) { putAway(item, wholeNote: wholeNote, .buryUser, "put off until tomorrow") }
    func suspend(_ item: StudyItem, wholeNote: Bool) { putAway(item, wholeNote: wholeNote, .suspend, "suspended") }

    private func putAway(_ item: StudyItem, wholeNote: Bool, _ mode: Anki_Scheduler_BuryOrSuspendCardsRequest.Mode, _ done: String) {
        act("\(wholeNote ? "Note" : "Card") \(done)") {
            try $0.buryOrSuspend(cards: wholeNote ? [] : [item.id], notes: wholeNote ? [item.card.noteID] : [], mode)
        }
    }

    func forget(card: Int64) { act("Card starts again as new") { try $0.forget(cards: [card]) } }
    func setDue(_ days: String, card: Int64) { act("Due date changed") { try $0.setDue(cards: [card], days: days) } }
    func delete(note: Int64) { act("Note deleted") { try $0.remove(notes: [note]) } }
    func setFlag(_ flag: CardFlag, card: Int64) { act(nil, keepSide: true) { try $0.setFlag(flag, cards: [card]) } }
    func toggleMark(_ item: StudyItem) { act(nil, keepSide: true) { try $0.setMarked(!item.isMarked, note: item.card.noteID) } }

    // MARK: Sound

    private func tracks(_ side: CardPage.Side) -> [AudioPlayer.Track] {
        let sounds = side == .question ? item?.card.questionSounds : item?.card.answerSounds
        return (sounds ?? []).enumerated().map { .init(sound: $0.element, side: side, index: $0.offset) }
    }

    func replay() {
        let both = side == .answer && item?.options.replayQuestionWithAnswer == true
        let tracks = (both ? tracks(.question) : []) + tracks(side)
        tracks.isEmpty ? readAloud() : audio.play(tracks)
    }

    /// What starts by itself when a side appears.
    private func playSounds() {
        guard let item else { return }
        let tracks = tracks(side)
        if item.options.autoplay, !tracks.isEmpty {
            audio.play(tracks)
        } else if app.settings.readAloud, tracks.isEmpty {
            readAloud()
        } else {
            audio.stop()
            scheduleAutoAdvance()
        }
    }

    func readAloud() {
        guard let card = item?.card else { return }
        audio.read(side == .question ? card.questionText : card.answerText)
    }

    // MARK: Auto advance

    func toggleAutoAdvance() {
        isAutoAdvancing.toggle()
        isAutoAdvancing ? scheduleAutoAdvance() : autoTimer?.cancel()
    }

    private func scheduleAutoAdvance() {
        autoTimer?.cancel()
        guard isAutoAdvancing, !isPaused, phase == .studying, let options = item?.options else { return }
        let seconds = side == .question ? options.secondsToShowQuestion : options.secondsToShowAnswer
        guard seconds > 0 else { return }
        let side = side, id = item?.id
        autoTimer = Task {
            // Under a menu, a sheet or a question the card waits, and then gets its whole time again.
            var seen = 0.0
            while seen < seconds, !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(200))
                seen = page.isCovered ? 0 : seen + 0.2
            }
            guard !Task.isCancelled, isAutoAdvancing, self.side == side, let item, item.id == id else { return }
            if side == .question {
                options.questionAction == .showAnswer ? reveal() : say("Time is up")
            } else {
                switch options.answerAction {
                case .buryCard, .UNRECOGNIZED: bury(item, wholeNote: false)
                case .answerAgain: grade(.again)
                case .answerGood: grade(.good)
                case .answerHard: grade(.hard)
                case .showReminder: say("Time is up")
                }
            }
        }
    }

    // MARK: Leaving

    /// Nothing moves on while nobody is looking.
    func pause() {
        isPaused = true
        stopwatch.pause()
        autoTimer?.cancel()
    }

    func resume() {
        isPaused = false
        guard phase == .studying else { return }
        stopwatch.resume()
        if !audio.isPlaying { scheduleAutoAdvance() }
    }

    func close() {
        if app.session === self { app.session = nil }
        comeback?.cancel()
        autoTimer?.cancel()
        audio.end()
    }

    private func say(_ text: String) {
        note = text
        noteTimer?.cancel()
        noteTimer = Task {
            try? await Task.sleep(for: .seconds(2.2))
            if !Task.isCancelled { note = nil }
        }
    }
}

struct Stopwatch {
    // Not the time of day, which jumps when the phone corrects it.
    private var started: ContinuousClock.Instant?
    private var banked = Duration.zero

    init(running: Bool = false) { started = running ? .now : nil }

    var seconds: Double { (banked + (started.map { .now - $0 } ?? .zero)) / .seconds(1) }
    mutating func pause() {
        if let started { banked += .now - started }
        started = nil
    }
    mutating func resume() { if started == nil { started = .now } }
}
