import SwiftUI
import YodCore

typealias DeckConfig = Anki_DeckConfig_DeckConfig
typealias Limits = Anki_DeckConfig_DeckConfigsForUpdate.CurrentDeck.Limits

/// The options of one deck: which preset it uses, the presets themselves, and the limits only this deck has.
@Observable
final class DeckOptionsModel {
    let app: AppModel
    let deck: Int64

    private(set) var isLoaded = false
    private(set) var name = ""
    private(set) var hasChildren = false
    var presets: [DeckConfig] = []
    var selected: Int64 = 1
    var limits = Limits()
    var fsrs = false
    var reschedule = false
    var newIgnoresReviewLimit = false
    var limitsStartFromTop = false
    private(set) var daysSinceOptimize = 0
    private(set) var useCounts: [Int64: Int] = [:]
    private(set) var removed: [Int64] = []

    private(set) var progress: String?
    private(set) var workload: [UInt32: Float] = [:]

    private var defaults = DeckConfig()
    private var saved: Choices?
    private var originals: [Int64: DeckConfig] = [:]
    private var originalChoice: Int64 = 1
    private var customizer = ""
    private var healthCheck = false
    private var schemaIsModified = false
    private var nextNew: Int64 = -1

    init(app: AppModel, deck: Int64) {
        self.app = app
        self.deck = deck
    }

    func load() async {
        guard !isLoaded else { return }
        let deck = deck
        do {
            let (info, children) = try await app.engine.perform {
                (try $0.getDeckConfigsForUpdate(.init(deck)), try $0.getDeckAndChildNames(.init(deck)).entries.count > 1)
            }
            name = info.currentDeck.name
            hasChildren = children
            presets = info.allConfig.map(\.config)
            useCounts = Dictionary(uniqueKeysWithValues: info.allConfig.map { ($0.config.id, Int($0.useCount)) })
            originals = Dictionary(uniqueKeysWithValues: presets.map { ($0.id, $0) })
            selected = presets.contains { $0.id == info.currentDeck.configID } ? info.currentDeck.configID : presets.first?.id ?? 1
            originalChoice = selected
            limits = info.currentDeck.limits
            defaults = info.defaults
            fsrs = info.fsrs
            healthCheck = info.fsrsHealthCheck
            newIgnoresReviewLimit = info.newCardsIgnoreReviewLimit
            limitsStartFromTop = info.applyAllParentLimits
            daysSinceOptimize = Int(info.daysSinceLastFsrsOptimize)
            customizer = info.cardStateCustomizer
            schemaIsModified = info.schemaModified
            saved = choices
            isLoaded = true
        } catch { app.show(error) }
    }

    /// Everything that can be changed here.
    private struct Choices: Equatable {
        var presets: [DeckConfig], removed: [Int64], selected: Int64, limits: Limits
        var fsrs: Bool, reschedule: Bool, newIgnoresReviewLimit: Bool, limitsStartFromTop: Bool
    }

    private var choices: Choices {
        .init(presets: presets, removed: removed, selected: selected, limits: limits,
              fsrs: fsrs, reschedule: reschedule, newIgnoresReviewLimit: newIgnoresReviewLimit, limitsStartFromTop: limitsStartFromTop)
    }

    var isChanged: Bool { saved.map { $0 != choices } ?? false }

    private var index: Int { presets.firstIndex { $0.id == selected } ?? 0 }
    var preset: DeckConfig {
        get { presets[safe: index] ?? defaults }
        set { if presets.indices.contains(index) { presets[index] = newValue } }
    }
    var config: DeckConfig.Config {
        get { preset.config }
        set { preset.config = newValue }
    }
    var isDefaultPreset: Bool { selected == 1 }
    /// Deleting a saved preset is one of the changes Anki cannot merge.
    var removalForcesFullSync: Bool { !schemaIsModified && selected > 0 }

    // MARK: Presets

    func addPreset(_ name: String, copying: Bool) {
        var new = copying ? preset : defaults
        // Negative numbers mark presets Anki has not seen yet; it gives them a real id when saving.
        new.id = nextNew
        nextNew -= 1
        new.name = unique(name)
        new.mtimeSecs = 0
        new.usn = 0
        presets.append(new)
        presets.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        selected = new.id
    }

    func renamePreset(_ name: String) { if name != preset.name { preset.name = unique(name) } }

    func removePreset() {
        guard !isDefaultPreset else { return }
        if selected > 0 {
            removed.append(selected)
            schemaIsModified = true
        }
        presets.removeAll { $0.id == selected }
        selected = presets.contains { $0.id == originalChoice } ? originalChoice : presets.first?.id ?? 1
    }

    private func unique(_ name: String) -> String {
        let clean = name.trimmingCharacters(in: .whitespaces)
        var candidate = clean.isEmpty ? "Preset" : clean, number = 2
        while presets.contains(where: { $0.name == candidate }) {
            candidate = "\(clean) \(number)"
            number += 1
        }
        return candidate
    }

    // MARK: Saving

    private func request(_ mode: Anki_DeckConfig_UpdateDeckConfigsMode) -> Anki_DeckConfig_UpdateDeckConfigsRequest {
        var request = Anki_DeckConfig_UpdateDeckConfigsRequest()
        request.targetDeckID = deck
        request.mode = mode
        // The preset of this deck has to come last, even when it did not change.
        request.configs = presets.filter { $0.id != selected && ($0.id < 0 || originals[$0.id] != $0) } + [preset]
        for i in request.configs.indices where request.configs[i].id < 0 { request.configs[i].id = 0 }
        request.removedConfigIds = removed
        // A limit left over from an earlier day would otherwise be set again for today.
        request.limits = limits
        if !limits.newTodayActive { request.limits.clearNewToday() }
        if !limits.reviewTodayActive { request.limits.clearReviewToday() }
        request.fsrs = fsrs
        request.fsrsReschedule = reschedule
        request.fsrsHealthCheck = healthCheck
        request.newCardsIgnoreReviewLimit = newIgnoresReviewLimit
        request.applyAllParentLimits = limitsStartFromTop
        request.cardStateCustomizer = customizer
        return request
    }

    func save(_ mode: Anki_DeckConfig_UpdateDeckConfigsMode = .normal) async -> Bool {
        let request = request(mode)
        progress = mode == .computeAllParams ? "Learning from your reviews…" : nil
        defer { progress = nil }
        let ticker = follow()
        defer { ticker.cancel() }
        return await app.change("Options saved") { try $0.updateDeckConfigs(request) }
    }

    // MARK: Looking ahead

    /// The options as they are on the screen, for the simulator. New presets have no cards yet, so there is no plan.
    var plan: StudyPlan? {
        guard fsrs, originals[selected]?.name == preset.name else { return nil }
        var plan = StudyPlan(config, search: presetSearch, newIgnoresReviewLimit: newIgnoresReviewLimit)
        plan.newPerDay = limits.ownNew ?? plan.newPerDay
        plan.reviewsPerDay = limits.ownReview ?? plan.reviewsPerDay
        return plan
    }

    func use(_ plan: StudyPlan) {
        if limits.ownNew != nil { limits.ownNew = plan.newPerDay } else { config.newPerDay = plan.newPerDay }
        if limits.hasDesiredRetention { limits.desiredRetention = plan.retention } else { config.desiredRetention = plan.retention }
    }

    // MARK: FSRS

    var params: [Float] { config.fsrsParams6 }
    var retention: Float { limits.hasDesiredRetention ? limits.desiredRetention : config.desiredRetention }
    private var presetSearch: String { "preset:\"\(preset.name.replacing("\\", with: "\\\\").replacing("\"", with: "\\\""))\" -is:suspended" }
    private var search: String { config.paramSearch.isEmpty ? presetSearch : config.paramSearch }
    /// The engine finds cards through the saved assignments, so a preset has to be saved before it can learn from them.
    var canOptimize: Bool { selected == originalChoice && removed.isEmpty && selected > 0 && originals[selected]?.name == preset.name }

    func optimize() async -> String? {
        var request = Anki_Scheduler_ComputeFsrsParamsRequest()
        request.search = search
        request.currentParams = params
        request.ignoreRevlogsBeforeMs = Self.milliseconds(config.ignoreRevlogsBeforeDate)
        // Only steps that fit into one day count.
        var minutes: Float = 0
        request.numOfRelearningSteps = UInt32(config.relearnSteps.prefix { minutes += $0; return minutes < 1440 }.count)
        progress = "Learning from your reviews…"
        defer { progress = nil }
        let ticker = follow()
        defer { ticker.cancel() }
        do {
            let result = try await app.engine.perform { [request] in try $0.computeFsrsParams(request) }
            guard result.fsrsItems > 0 else { return "There are not enough reviews to learn from yet. Try again after a few hundred." }
            let same = !params.isEmpty && zip(params, result.params).allSatisfy { abs($0 - $1) < 0.00005 }
            if result.params.isEmpty || same { return "The schedule already fits your memory as well as it can." }
            config.fsrsParams6 = result.params
            return "Done. Learned from \(result.fsrsItems.formatted()) reviews."
        } catch {
            app.show(error)
            return nil
        }
    }

    func stop() { Task { try? await app.engine.performNow { try $0.setWantsAbort() } } }

    private func follow() -> Task<Void, Never> {
        Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled, progress != nil, let latest = try? await app.engine.performNow({ try $0.latestProgress() }) else { continue }
                switch latest.value {
                case .computeParams(let step) where step.total > 0:
                    let share = Double(step.current) / Double(step.total)
                    progress = "Learning from \(step.reviews.formatted()) reviews: \(share.formatted(.percent.precision(.fractionLength(0))))"
                case .computeMemory(let step) where step.totalCards > 0:
                    progress = "Updating cards: \(step.currentCards.formatted()) of \(step.totalCards.formatted())"
                default: break
                }
            }
        }
    }

    /// How much more or less work each retention level means, compared with the one saved now.
    func loadWorkload() async {
        guard workload.isEmpty, fsrs else { return }
        var request = Anki_DeckConfig_GetRetentionWorkloadRequest()
        request.w = params.isEmpty ? defaults.config.fsrsParams6 : params
        request.search = search
        workload = (try? await app.engine.perform { [request] in try $0.getRetentionWorkload(request).costs }) ?? [:]
    }

    var workloadChange: Double? {
        let before = originals[originalChoice]?.config.desiredRetention ?? retention
        guard let old = workload[UInt32((before * 100).rounded())], let new = workload[UInt32((retention * 100).rounded())], old > 0 else { return nil }
        return Double(new / old)
    }

    private static func milliseconds(_ date: String) -> Int64 {
        guard let day = try? Date(date, strategy: .iso8601.year().month().day()) else { return 0 }
        return Int64(day.timeIntervalSince1970 * 1000)
    }
}

/// Learning steps as people write them: "1m 10m 2d".
enum Steps {
    static func text(_ minutes: [Float]) -> String {
        minutes.map { value in
            let seconds = Int((value * 60).rounded())
            if seconds % 86_400 == 0, seconds > 0 { return "\(seconds / 86_400)d" }
            if seconds % 3600 == 0, seconds > 0 { return "\(seconds / 3600)h" }
            if seconds % 60 == 0 { return "\(seconds / 60)m" }
            return "\(seconds)s"
        }.joined(separator: " ")
    }

    /// nil when something in the text is not a step.
    static func minutes(_ text: String) -> [Float]? {
        var out: [Float] = []
        for word in text.lowercased().split(whereSeparator: { $0 == " " || $0 == "," }) {
            let unit: Float = switch word.last {
            case "s": 1.0 / 60
            case "h": 60
            case "d": 1440
            default: 1
            }
            let digits = word.last?.isLetter == true ? word.dropLast() : word
            guard "smhd".contains(word.last ?? " ") || word.last?.isNumber == true, let value = Float(digits), value > 0 else { return nil }
            out.append(value * unit)
        }
        return out
    }
}
