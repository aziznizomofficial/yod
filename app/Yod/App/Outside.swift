import AVFoundation
import UIKit
import UserNotifications
import WidgetKit
import YodCore

/// Yod outside its own screens: the Home Screen, the Lock Screen, Siri, and notes sent from other apps.
extension AppModel {
    // MARK: Telling the outside

    /// Hand today's numbers to the widgets, the badge and the reminders.
    func publish() async {
        let due = due
        let decks = allDecks.filter { !$0.isFiltered || $0.counts.total > 0 }.map {
            Snapshot.Deck(id: $0.id, name: $0.fullName.replacing("::", with: " › "), new: $0.counts.new, learning: $0.counts.learning, review: $0.counts.review)
        }
        // Widgets list the top decks first; the pickers show all of them.
        let top = Set(self.decks.map(\.id))
        let ordered = decks.filter { top.contains($0.id) }.sorted { $0.due > $1.due } + decks.filter { !top.contains($0.id) }
        var new = Snapshot(new: due.new, learning: due.learning, review: due.review,
                           answered: activity.answered, goal: settings.dailyGoal, streak: activity.streak, week: activity.week, decks: ordered)
        new.dayEnds = (try? await engine.perform { try $0.dayEnds() }) ?? new.dayEnds
        new.cards = await widgetCards()
        snapshot = new
        SharedStore.save(new)
        WidgetCenter.shared.reloadAllTimelines()
        try? await UNUserNotificationCenter.current().setBadgeCount(settings.badge ? due.learning + due.review : 0)
    }

    /// The next card for every deck that a Study widget on the Home Screen shows.
    private func widgetCards() async -> [Int64: Snapshot.Card] {
        let chosen = await withCheckedContinuation { (done: CheckedContinuation<[Int64], Never>) in
            WidgetCenter.shared.getCurrentConfigurations { result in
                let widgets = (try? result.get()) ?? []
                done.resume(returning: widgets.filter { $0.kind == "Study" }.map { $0.widgetConfigurationIntent(of: StudyWidgetSettings.self)?.deck.map { Int64($0.id) } ?? Snapshot.automatic })
            }
        }
        var cards: [Int64: Snapshot.Card] = [:]
        for key in Set(chosen) {
            guard let deck = key == Snapshot.automatic ? suggestedDeck?.id : key, self.deck(deck) != nil,
                  let card = try? await engine.perform({ try $0.nextCard(in: deck) }) else { continue }
            var copy = Snapshot.Card(id: card.id, deck: deck, deckName: self.deck(deck)?.name ?? card.deckName, front: card.front, back: card.back,
                                     intervals: card.intervals, new: card.counts.new, learning: card.counts.learning, review: card.counts.review)
            copy.picture = card.picture.flatMap { shrink($0, as: "widget-\(card.id).jpg") }
            cards[key] = copy
        }
        removeOldPictures(keeping: Set(cards.values.compactMap(\.picture)))
        let shown = Set(cards.values.map(\.id)), flips = SharedStore.flips
        if !flips.keys.allSatisfy(shown.contains) { SharedStore.flips = flips.filter { shown.contains($0.key) } }
        return cards
    }

    /// Widgets may only use little memory, so they get a small copy.
    private func shrink(_ name: String, as copy: String) -> String? {
        guard let target = SharedStore.folder?.appending(path: copy) else { return nil }
        if FileManager.default.fileExists(atPath: target.path(percentEncoded: false)) { return copy }
        guard let image = UIImage(contentsOfFile: files.media.appending(path: name).path(percentEncoded: false)) else { return nil }
        let scale = min(1, 420 / max(image.size.width, image.size.height))
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let data = UIGraphicsImageRenderer(size: size, format: format).jpegData(withCompressionQuality: 0.8) { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
        return (try? data.write(to: target, options: .atomic)) == nil ? nil : copy
    }

    private func removeOldPictures(keeping names: Set<String>) {
        guard let folder = SharedStore.folder else { return }
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []
        where name.hasPrefix("widget-") && !names.contains(name) { try? FileManager.default.removeItem(at: folder.appending(path: name)) }
    }

    // MARK: Doing what the outside asks

    /// An answer given on the Home Screen. iOS starts the app in the background for it.
    func answerOnWidget(card: Int64, deck: Int64, _ grade: Grade) async {
        await open()
        guard phase == .ready else { return }
        // Nobody stares at a widget for an hour: time with a card counts up to 20 seconds.
        let looked = SharedStore.flips[card].map { -$0.date.timeIntervalSinceNow } ?? 0
        let time = UInt32(min(20, max(1, looked)) * 1000)
        let rating: Rating = [.again, .hard, .good, .easy][grade.index]
        do {
            let counted = try await engine.perform { try $0.answer(card: card, in: deck, rating, milliseconds: time) }
            if counted {
                UserDefaults.standard.set(deck, forKey: "lastDeck")
                SharedStore.flips[card] = nil // it may be back in a minute, and then with its question
            }
            await refresh()
            await publish() // before iOS puts the app back to sleep
            await session?.rejoin()
            guard counted, settings.autoSync, session == nil else { return }
            sync.syncSoon(after: .seconds(8), media: false)
            Refresher.finishInBackground { try? await Task.sleep(for: .seconds(15)) } // long enough for that sync
        } catch { show(error) }
    }

    /// Play the card's own sound, or let the phone read it.
    func hear(card id: Int64, isAnswer: Bool) async {
        await open()
        guard let card = try? await engine.perform({ try CardRenderer.render($0, card: $0.getCard(.init(id))) }) else { return }
        let sounds = isAnswer && !card.answerSounds.isEmpty ? card.answerSounds : card.questionSounds
        let player = widgetPlayer ?? AudioPlayer(media: files.media, settings: settings)
        widgetPlayer = player
        if sounds.isEmpty { player.read(isAnswer ? card.answerText : card.questionText) } else {
            player.play(sounds.enumerated().map { .init(sound: $0.element, side: .question, index: $0.offset) })
        }
        for _ in 0..<60 where player.isPlaying { try? await Task.sleep(for: .milliseconds(250)) }
        player.end()
    }

    /// Turn what was sent from other apps into notes. Each one leaves the inbox only after it is safely added.
    func collectSharedNotes() async {
        let waiting = SharedNote.waiting()
        guard phase == .ready, !waiting.isEmpty else { return }
        var added = 0
        for (note, folder) in waiting {
            do {
                try await engine.perform { engine in
                    var fields = note.fields
                    for name in note.pictures {
                        let stored = try engine.addMedia(Data(contentsOf: folder.appending(path: name)), name: name)
                        fields[0] += (fields[0].isEmpty ? "" : "<br>") + "<img src=\"\(stored)\">"
                    }
                    let known = try engine.deckNames(includeFiltered: false).map(\.id)
                    let deck = note.deck.flatMap { known.contains($0) ? $0 : nil } ?? known.first { $0 == (try? engine.getCurrentDeck().id) } ?? 1
                    try engine.addNote(fields, type: engine.plainNotetype(), deck: deck, tags: note.tags)
                }
                try? FileManager.default.removeItem(at: folder)
                added += 1
            } catch { show(error) }
        }
        guard added > 0 else { return }
        await refresh()
        toast = Toast(text: added == 1 ? "1 shared note added" : "\(added) shared notes added", symbol: "tray.and.arrow.down.fill")
    }
}
