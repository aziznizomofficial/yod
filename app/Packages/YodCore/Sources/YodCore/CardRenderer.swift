import Foundation

/// One playable item on a card side: a media file, or text for the phone's own voice.
public enum CardSound: Sendable, Equatable {
    case file(String)
    case speech(text: String, language: String, voices: [String], speed: Float)
}

/// A card made ready for the web view, the same way Anki desktop prepares it.
public struct RenderedCard: Sendable, Equatable {
    public var cardID: Int64 = 0
    public var noteID: Int64 = 0
    public var ordinal: UInt32 = 0
    public var question = ""
    public var answer = ""
    public var questionSounds: [CardSound] = []
    public var answerSounds: [CardSound] = []
    public var typed: TypedAnswer?
    /// Text of each side without markup, for read-aloud and accessibility.
    public var questionText = ""
    public var answerText = ""
    /// A picture with boxes over some parts, which Anki calls image occlusion. A script draws the boxes, so outside of
    /// the card the picture alone would give the answer away.
    public var hidesParts: Bool { question.contains("id=\"image-occlusion-container\"") }

    /// Swap in other CSS. The engine only knows the saved style, but a template editor shows the one being written.
    public mutating func restyle(css: String) {
        for side in [\RenderedCard.question, \RenderedCard.answer] {
            guard let end = self[keyPath: side].range(of: "</style>") else { continue }
            self[keyPath: side].replaceSubrange(..<end.upperBound, with: "<style>\(css)</style>")
        }
    }

    /// The expected answer of a `{{type:Field}}` card.
    public struct TypedAnswer: Sendable, Equatable {
        public var expected: String
        public var combining = true
        public var ignoreCase = false
        public var font: String
        public var size: UInt32
    }
}

public enum CardRenderer {
    // Computed, because a Regex may not be shared between threads.
    private static var typePattern: Regex<(Substring, Substring)> { #/\[\[type:(.+?)\]\]/# }
    private static var playPattern: Regex<(Substring, Substring, Substring)> { #/\[anki:play:(\w):(\d+)\]/# }

    public static func render(_ engine: Engine, card: Anki_Cards_Card) throws -> RenderedCard {
        var request = Anki_CardRendering_RenderExistingCardRequest()
        request.cardID = card.id
        request.partialRender = true
        let note = try engine.getNote(.init(card.noteID))
        let notetype = try engine.getNotetype(.init(note.notetypeID))
        return try finish(engine, engine.renderExistingCard(request), note: note, notetype: notetype,
                          ordinal: card.templateIdx, cardID: card.id)
    }

    /// Render a note that may not be saved yet, for previews while adding, editing or changing a template.
    public static func preview(_ engine: Engine, note: Anki_Notes_Note, notetype: Anki_Notetypes_Notetype,
                               ordinal: UInt32) throws -> RenderedCard {
        var request = Anki_CardRendering_RenderUncommittedCardRequest()
        request.note = note
        request.cardOrd = ordinal
        let cloze = notetype.config.kind == .cloze
        guard let template = cloze ? notetype.templates.first : notetype.templates[safe: Int(ordinal)] else {
            throw EngineError(kind: .notFoundError, message: "This note type has no such card.")
        }
        request.template = template
        request.fillEmpty = true
        request.partialRender = true
        return try finish(engine, engine.renderUncommittedCard(request), note: note, notetype: notetype,
                          ordinal: ordinal, cardID: 0)
    }

    private static func finish(_ engine: Engine, _ output: Anki_CardRendering_RenderCardResponse, note: Anki_Notes_Note,
                               notetype: Anki_Notetypes_Notetype, ordinal: UInt32, cardID: Int64) throws -> RenderedCard {
        var card = RenderedCard()
        card.cardID = cardID
        card.noteID = note.id
        card.ordinal = ordinal

        let style = "<style>\(output.css)</style>"
        let question = try side(engine, output.questionNodes, svg: output.latexSvg, front: nil)
        let answer = try side(engine, output.answerNodes, svg: output.latexSvg, front: question.text)
        card.questionSounds = question.sounds
        card.answerSounds = answer.sounds
        card.questionText = readable(engine, question.html)
        // {{FrontSide}} repeats the question; only what comes after the divider is new on the back.
        let divider = answer.html.firstRange(of: #/<hr[^>]*id=["']?answer["']?[^>]*>/#)
        card.answerText = readable(engine, divider.map { String(answer.html[$0.upperBound...]) } ?? answer.html)

        var questionHTML = question.html
        if let match = questionHTML.firstMatch(of: typePattern) {
            let setup = typedAnswer(engine, pattern: String(match.1), note: note, notetype: notetype, ordinal: ordinal)
            card.typed = setup.answer
            let box = setup.answer.map {
                """
                <center><input type=text id=typeans autocomplete=off autocorrect=off autocapitalize=off \
                spellcheck=false enterkeyhint=done onkeypress="_typeAnsPress();" \
                style="font-family: '\($0.font)'; font-size: \($0.size)px;"></center>
                """
            }
            questionHTML = questionHTML.replacing(typePattern) { _ in box ?? setup.warning }
        }
        card.question = style + playButtons(questionHTML)
        card.answer = style + playButtons(answer.html)
        return card
    }

    /// `front` is the finished front when this is the back: its sounds are already play buttons, so {{FrontSide}}
    /// shows them again without the back playing them again.
    private static func side(_ engine: Engine, _ nodes: [Anki_CardRendering_RenderedTemplateNode], svg: Bool,
                             front: String?) throws -> (text: String, html: String, sounds: [CardSound]) {
        let html = nodes.map { node in
            switch node.value {
            case .text(let text): text
            case .replacement(let field): field.fieldName == "FrontSide" ? front ?? field.currentText : field.currentText
            case nil: ""
            }
        }.joined()

        var latex = Anki_CardRendering_ExtractLatexRequest()
        latex.text = html
        latex.svg = svg
        var av = Anki_CardRendering_ExtractAvTagsRequest()
        av.text = html.contains("[latex]") || html.contains("[$") ? try engine.extractLatex(latex).text : html
        av.questionSide = front == nil
        let split = try engine.extractAvTags(av)
        let sounds: [CardSound] = split.avTags.compactMap { tag in
            switch tag.value {
            case .soundOrVideo(let name): .file(name)
            case .tts(let tts): .speech(text: tts.fieldText, language: tts.lang, voices: tts.voices, speed: tts.speed)
            case nil: nil
            }
        }
        return (split.text, try engine.encodeIriPaths(.init(split.text)).val, sounds)
    }

    private static func playButtons(_ html: String) -> String {
        html.replacing(playPattern) { match in
            """
            <a class="replay-button soundLink" href=# draggable="false" aria-label="Play" \
            onclick="pycmd('play:\(match.1):\(match.2)'); return false;"><svg class="playImage" viewBox="0 0 64 64">\
            <circle cx="32" cy="32" r="29" /><path d="M56.502,32.301l-37.502,20.101l0.329,-40.804l37.173,20.703Z" /></svg></a>
            """
        }
    }

    /// The words of a side without those on its buttons, for reading aloud and for the widget. What starts a new line on
    /// the card does so here too.
    private static func readable(_ engine: Engine, _ html: String) -> String {
        html.replacing(#/(?is)<(style|script|button)\b.*?</\1>/#, with: "").replacing(playPattern, with: " ").replacing(typePattern, with: " ")
            .split(separator: #/(?i)</?(?:br|hr|div|p|li|ul|ol|table|tr|h[1-6]|blockquote|section)\b[^>]*>/#)
            .map { engine.plainText(String($0)).trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }.joined(separator: "\n")
    }

    // MARK: Type-in answers

    private static func typedAnswer(_ engine: Engine, pattern: String, note: Anki_Notes_Note,
                                    notetype: Anki_Notetypes_Notetype, ordinal: UInt32)
        -> (answer: RenderedCard.TypedAnswer?, warning: String) {
        // "cloze:nc:Field": everything before the last colon is a modifier.
        var parts = pattern.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        let field = parts.removeLast()
        guard let index = notetype.fields.firstIndex(where: { $0.name == field }), index < note.fields.count else {
            return (nil, "Type answer: unknown field \(field)")
        }
        var expected = note.fields[index]
        if parts.contains("cloze") {
            var request = Anki_CardRendering_ExtractClozeForTypingRequest()
            request.text = expected
            request.ordinal = ordinal + 1
            expected = (try? engine.extractClozeForTyping(request).val) ?? ""
        }
        guard !expected.isEmpty else { return (nil, "") }
        let config = notetype.fields[index].config
        return (.init(expected: expected, combining: !parts.contains("nc"), ignoreCase: parts.contains("ci"),
                      font: config.fontName, size: config.fontSize), "")
    }

    /// The answer side with the typed text compared against the expected answer.
    public static func answerHTML(_ engine: Engine, _ card: RenderedCard, typed: String?) -> String {
        guard card.answer.contains(typePattern) else { return card.answer }
        guard let setup = card.typed else { return card.answer.replacing(typePattern, with: "") }
        var request = Anki_CardRendering_CompareAnswerRequest()
        request.expected = setup.expected
        request.provided = typed ?? ""
        request.combining = setup.combining
        request.ignoreCase = setup.ignoreCase
        let compared = (try? engine.compareAnswer(request).val) ?? ""
        let block = "<div style=\"font-family: '\(setup.font)'; font-size: \(setup.size)px\">\(compared)</div>"
        // Keep the divider above the comparison when the template repeats the front side.
        let divider = "<hr id=answer>"
        let hadDivider = card.answer.contains(divider)
        return card.answer.replacing(divider, with: "")
            .replacing(typePattern) { _ in hadDivider ? divider + block : block }
    }
}

extension Array {
    public subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
