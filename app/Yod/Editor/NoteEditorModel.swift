import SwiftUI
import UniformTypeIdentifiers
import YodCore

/// A note being written or changed: its type, deck, fields and tags.
@Observable
final class NoteEditorModel {
    enum Mode: Equatable {
        case add(deck: Int64?, like: Anki_Notes_Note?)
        case edit(note: Int64)
    }

    let app: AppModel
    let page: EditorPage
    let mode: Mode
    /// Opened from the note that has the same first field. It does not lead back there.
    private let isTwin: Bool
    var isAdding: Bool { if case .add = mode { true } else { false } }

    private(set) var note = Anki_Notes_Note()
    private(set) var type = Anki_Notetypes_Notetype()
    private(set) var types: [Anki_Notetypes_NotetypeNameId] = []
    private(set) var deck: Int64 = 1
    private(set) var cards: [Int64] = []
    private(set) var isLoaded = false
    private(set) var isSaving = false
    /// Notes added since this screen opened, newest first.
    private(set) var added: [Added] = []
    /// Another note with the same first field, once somebody has asked to see it.
    var twin: Int64?

    struct Added: Identifiable, Equatable { var id: Int64; var title: String }

    @ObservationIgnored private var original = Anki_Notes_Note()
    @ObservationIgnored private var check: Task<Void, Never>?
    @ObservationIgnored private var night = false

    init(app: AppModel, mode: Mode, isTwin: Bool) {
        self.app = app
        self.mode = mode
        self.isTwin = isTwin
        page = EditorPage(engine: app.engine, media: app.files.media)
        page.onChange = { [weak self] in self?.changed($0, $1) }
        page.onPin = { [weak self] in self?.pin($0, $1) }
        page.onImage = { [weak self] index, type, data in
            Task { await self?.insertImage(data, type: UTType(mimeType: type), into: index) }
        }
        page.onRemoteImages = { [weak self] index in Task { await self?.keepRemoteImages(in: index) } }
        page.onTwin = { [weak self] in Task { await self?.findTwin() } }
        page.onReload = { [weak self] in Task { if let self, self.isLoaded { await self.show(focus: self.page.focused) } } }
    }

    // MARK: Loading

    private struct Loaded: Sendable {
        var note = Anki_Notes_Note(), type = Anki_Notetypes_Notetype()
        var types: [Anki_Notetypes_NotetypeNameId] = []
        var deck: Int64 = 1
        var cards: [Int64] = []
    }

    func load(night: Bool) async {
        guard !isLoaded else { return }
        self.night = night
        var draft: Draft?
        if case .add(_, nil) = mode { draft = Draft.all.last } // a copy of another note is not the unfinished one
        if let draft { draftID = draft.id }
        let mode = mode, unfinished = draft, lastType = UserDefaults.standard.object(forKey: "lastNotetype") as? Int64
        do {
            let loaded = try await app.engine.perform { engine in
                var out = Loaded()
                out.types = try engine.getNotetypeNames().entries
                switch mode {
                case .edit(let id):
                    out.note = try engine.getNote(.init(id))
                    out.type = try engine.getNotetype(.init(out.note.notetypeID))
                    out.cards = try engine.cardsOfNote(.init(id)).cids
                    if let card = try out.cards.first.map({ try engine.getCard(.init($0)) }) {
                        out.deck = card.homeDeck
                    }
                case .add(let wanted, let like):
                    let defaults = try engine.defaultsForAdding(.init())
                    // A deck keeps its own habit: the note type used there last wins over the one used last anywhere.
                    let exists = { [types = out.types] (id: Int64) in types.contains { $0.id == id } }
                    let type = if let given = unfinished?.type ?? like?.notetypeID, exists(given) { given }
                        else if let wanted, let used = try Self.usualType(in: wanted, engine) { used }
                        else if let lastType, exists(lastType) { lastType }
                        else { defaults.notetypeID }
                    out.type = try engine.getNotetype(.init(type))
                    out.note = try engine.newNote(.init(type))
                    out.deck = wanted ?? unfinished?.deck ?? defaults.deckID
                    if case .normal? = try? engine.getDeck(.init(out.deck)).kind {} else { out.deck = defaults.deckID }
                    // The note type may have lost fields since. What was written then goes into the last one.
                    let texts = unfinished?.fields ?? like?.fields ?? [], count = out.note.fields.count
                    for (i, text) in texts.enumerated() where !text.isEmpty {
                        if i < count { out.note.fields[i] = text } else { out.note.fields[count - 1] += "<br>" + text }
                    }
                    out.note.tags = unfinished?.tags ?? like?.tags ?? out.note.tags
                }
                return out
            }
            note = loaded.note
            original = loaded.note
            type = loaded.type
            types = loaded.types
            deck = loaded.deck
            cards = loaded.cards
            isLoaded = true
            await show(focus: isAdding ? firstEmpty : nil)
        } catch {
            app.show(error)
        }
    }

    nonisolated private static func usualType(in deck: Int64, _ engine: Engine) throws -> Int64? {
        let search = try engine.searchText { $0.deck = (try? engine.getDeck(.init(deck)).name) ?? "" }
        guard let newest = try engine.searchNotes(search, column: "noteCrt", reverse: true).first else { return nil }
        return try engine.getNote(.init(newest)).notetypeID
    }

    private var firstEmpty: Int { note.fields.firstIndex(of: "") ?? 0 }

    /// Where meanings and sentences for this note went before.
    @ObservationIgnored private var lookupFields: [String: Int] = [:]

    private func show(focus: Int?) async {
        lookupFields = [:]
        // Names with spaces or accents are stored plainly in the note, but a web page needs them escaped.
        let html = note.fields
        let (escaped, plainPaste) = (try? await app.engine.perform { engine in
            (try html.map { try engine.encodeIriPaths(.init($0)).val }, try engine.getPreferences().editing.pasteStripsFormatting)
        }) ?? (html, false)
        let fields = type.fields.enumerated().map { i, field in
            EditorPage.Field(
                name: field.name, html: escaped[safe: i] ?? "", plain: field.config.plainText, rtl: field.config.rtl,
                size: field.config.fontSize, font: field.config.fontName, hint: field.config.description_p,
                sticky: field.config.sticky, canPin: isAdding)
        }
        page.load(fields, night: night, plainPaste: plainPaste, focus: focus)
        scheduleCheck() // and none of what was there before
    }

    func theme(night: Bool) {
        self.night = night
        page.theme(night: night)
    }

    // MARK: Editing

    private func changed(_ index: Int, _ html: String) {
        guard index < note.fields.count else { return }
        note.fields[index] = html
        if isAdding { saveDraft() }
        if index == 0 || type.config.kind == .cloze { scheduleCheck() }
    }

    var isChanged: Bool { note.fields != original.fields || note.tags != original.tags }
    var hasContent: Bool { note.fields.enumerated().contains { !$1.isEmpty && type.fields[safe: $0]?.config.sticky != true } }
    var isOcclusion: Bool { type.config.originalStockKind == .imageOcclusion }
    var isCloze: Bool { type.config.kind == .cloze }

    func setTags(_ tags: [String]) {
        note.tags = tags
        if isAdding { saveDraft() }
    }

    func setDeck(_ id: Int64) {
        deck = id
        guard !isAdding else { return saveDraft() }
        let cards = cards
        Task {
            await app.change("Moved") { engine in
                var request = Anki_Cards_SetDeckRequest()
                request.cardIds = cards
                request.deckID = id
                try engine.setDeck(request)
            }
        }
    }

    /// Switch the kind of note while writing. Text stays with the field of the same name, or else in order.
    func setType(_ id: Int64) async {
        guard id != type.id else { return }
        do {
            let (new, blank) = try await app.engine.perform { (try $0.getNotetype(.init(id)), try $0.newNote(.init(id))) }
            var fresh = blank
            var left: [String] = []
            for (field, text) in zip(type.fields, note.fields) where !text.isEmpty {
                if let same = new.fields.firstIndex(where: { $0.name == field.name }) { fresh.fields[same] = text } else { left.append(text) }
            }
            for text in left { if let gap = fresh.fields.firstIndex(of: "") { fresh.fields[gap] = text } }
            fresh.tags = note.tags
            note = fresh
            type = new
            UserDefaults.standard.set(id, forKey: "lastNotetype")
            await show(focus: isOcclusion ? nil : firstEmpty)
            if isOcclusion { page.blur() }
        } catch { app.show(error) }
    }

    private func pin(_ index: Int, _ on: Bool) {
        guard index < type.fields.count else { return }
        type.fields[index].config.sticky = on
        let type = type
        Task { _ = try? await app.engine.perform { try $0.updateNotetype(type) } }
    }

    func scheduleCheck() {
        check?.cancel()
        let note = note
        check = Task {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, let state = try? await app.engine.perform({ try $0.noteFieldsCheck(note).state }), !Task.isCancelled else { return }
            page.warn(0, Self.message(state), duplicate: state == .duplicate && !isTwin)
        }
    }

    private static func message(_ state: Anki_Notes_NoteFieldsCheckResponse.State) -> String {
        switch state {
        case .duplicate: "You already have a note like this."
        case .notetypeNotCloze: "Gaps like {{c1::this}} only work with a Cloze note type."
        case .fieldNotCloze: "This field does not make cards from gaps."
        default: ""
        }
    }

    /// The newest other note of this type with the same first field.
    private func findTwin() async {
        let type = type.id, note = note
        page.blur()
        twin = try? await app.engine.perform { engine in
            try engine.searchNotes(engine.searchText {
                $0.dupe.notetypeID = type
                $0.dupe.firstField = note.fields.first ?? ""
            }).last { $0 != note.id }
        }
    }

    // MARK: Saving

    /// The note as Anki stores it: plain media names and no leftover markup in empty fields.
    private func stored() async -> Anki_Notes_Note {
        let note = note
        return (try? await app.engine.perform { engine in
            var copy = note
            copy.fields = try note.fields.map { try engine.decodeIriPaths(.init($0)).val }
            return copy
        }) ?? note
    }

    func add() async -> Bool {
        guard isAdding, !isSaving else { return false }
        isSaving = true
        defer { isSaving = false }
        await page.catchUp()
        let note = await stored(), deck = deck
        do {
            let state = try await app.engine.perform { try $0.noteFieldsCheck(note).state }
            if state == .empty {
                page.warn(0, "Write something here first.")
                page.focus(0)
                return false
            }
            if state == .missingCloze {
                page.warn(0, "Mark at least one gap: select a word, then tap […].")
                return false
            }
            let (id, title, canUndo) = try await app.engine.perform { engine in
                var request = Anki_Notes_AddNoteRequest()
                request.note = note
                request.deckID = deck
                var id: Int64 = 0
                let canUndo = try engine.asOneStep("Note added") { [request] in id = try $0.addNote(request).noteID }
                return (id, engine.plainText(note.fields.first ?? ""), canUndo)
            }
            app.toast = Toast(text: "Note added", undo: canUndo ? "Note added" : nil)
            added.insert(Added(id: id, title: title), at: 0)
            Draft.remove(draftID)
            UserDefaults.standard.set(type.id, forKey: "lastNotetype")
            var fresh = try await app.engine.perform { [type] in try $0.newNote(.init(type.id)) }
            for (i, field) in type.fields.enumerated() where field.config.sticky { fresh.fields[i] = self.note.fields[i] }
            fresh.tags = note.tags
            self.note = fresh
            original = fresh
            await show(focus: firstEmpty)
            await app.refresh()
            return true
        } catch {
            app.show(error)
            return false
        }
    }

    func save() async -> Bool {
        guard !isAdding, !isSaving else { return true }
        isSaving = true
        defer { isSaving = false }
        await page.catchUp()
        guard isChanged else { return true }
        let shown = self.note, note = await stored()
        let done = await app.change { engine in
            var request = Anki_Notes_UpdateNotesRequest()
            request.notes = [note]
            try engine.updateNotes(request)
        }
        if done { original = shown }
        return done
    }

    func delete() async -> Bool {
        let id = note.id
        return await app.change("Note deleted", symbol: "trash.fill") { try $0.remove(notes: [id]) }
    }

    // MARK: Draft

    /// What was typed but not added yet survives closing the screen or the app. A note that arrives from elsewhere does
    /// not push out an unfinished one: each has its own draft, and the screen for new notes opens with the latest.
    struct Draft: Codable, Identifiable {
        var id: UUID
        var type: Int64
        var deck: Int64
        var fields: [String]
        var tags: [String]

        static var all: [Draft] {
            get { UserDefaults.standard.data(forKey: "drafts").flatMap { try? JSONDecoder().decode([Draft].self, from: $0) } ?? [] }
            set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: "drafts") }
        }
        static func remove(_ id: UUID) { all.removeAll { $0.id == id } }
    }
    @ObservationIgnored private var draftID = UUID()

    private func saveDraft() {
        let others = Draft.all.filter { $0.id != draftID }
        Draft.all = hasContent ? others + [Draft(id: draftID, type: type.id, deck: deck, fields: note.fields, tags: note.tags)] : others
    }

    func clear() async {
        Draft.remove(draftID)
        for i in note.fields.indices where type.fields[safe: i]?.config.sticky != true { note.fields[i] = "" }
        note.tags = []
        await show(focus: 0)
        scheduleCheck()
    }

    // MARK: Looking words up

    /// What the dictionary says belongs beside the word, not into it: a field that is still empty, and from then on
    /// new lines in the same one.
    func add(_ found: LookupView.Insertion) async {
        let word = note.fields.firstIndex { !$0.isEmpty } ?? 0
        func place(_ kind: String, named names: Regex<Substring>? = nil) -> Int {
            let gaps = note.fields.indices.filter { $0 > word && note.fields[$0].isEmpty }
            let fitting = names.flatMap { names in gaps.first { type.fields[$0].name.firstMatch(of: names) != nil } }
            let place = lookupFields[kind] ?? fitting ?? gaps.first ?? note.fields.lastIndex { !$0.isEmpty } ?? word
            lookupFields[kind] = place
            return place
        }
        switch found {
        case .meaning(let text): page.append(text.htmlEscaped, to: place("meaning"))
        case .sentence(let text): page.append(text.htmlEscaped, to: place("sentence", named: #/(?i)example|sentence|misol|gap/#))
        case .audio(let file): if let html = await store(file) { page.append(html, to: word) }
        }
    }

    // MARK: Media

    func insertImage(_ data: Data, type: UTType? = nil, into index: Int? = nil) async {
        let index = index ?? page.focused ?? 0
        guard let image = MediaMaker.image(data, type: type) else { return app.show(MediaMaker.unreadable) }
        await insert(image, into: index)
    }

    func insert(_ file: MediaMaker.File, into index: Int? = nil) async {
        let index = index ?? page.focused ?? 0
        if let html = await store(file) { page.insert(html, into: index) }
    }

    /// Put a file into the collection. The result is what a field needs to show or play it.
    private func store(_ file: MediaMaker.File) async -> String? {
        do {
            return try await app.engine.perform { engine in
                let name = try engine.addMedia(file.data, name: file.name)
                return file.isImage ? try engine.encodeIriPaths(.init("<img src=\"\(name)\">")).val : "[sound:\(name)]"
            }
        } catch {
            app.show(error)
            return nil
        }
    }

    /// Pictures pasted from a web page are copied into the collection, so the card also works offline.
    private func keepRemoteImages(in index: Int) async {
        guard let html = note.fields[safe: index] else { return }
        var new = html
        for match in html.matches(of: #/<img[^>]+src="(https?:[^"]+)"/#) {
            let address = String(match.1)
            guard let url = URL(string: address.replacing("&amp;", with: "&")),
                  let (data, response) = try? await URLSession.shared.data(from: url),
                  let image = MediaMaker.image(data, type: response.mimeType.flatMap { UTType(mimeType: $0) }),
                  let name = try? await app.engine.perform({ try $0.addMedia(image.data, name: image.name) }) else { continue }
            new = new.replacing(address, with: name)
        }
        guard new != html, note.fields[safe: index] == html else { return }
        page.set(index, new)
        changed(index, new)
    }
}
