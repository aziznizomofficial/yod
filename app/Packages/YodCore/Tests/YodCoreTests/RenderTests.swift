import Foundation
import Testing
@testable import YodCore

@Suite struct RenderTests {
    private func render(_ box: Sandbox, _ search: String = "") throws -> RenderedCard {
        let id = try #require(box.engine.searchCards(search).first)
        return try CardRenderer.render(box.engine, card: box.engine.getCard(.init(id)))
    }

    @Test func basicCard() throws {
        let box = try Sandbox()
        try box.add("Basic", ["كِتَابٌ", "kitob"])
        let card = try render(box)
        #expect(card.question.hasPrefix("<style>") && card.question.contains("كِتَابٌ"))
        #expect(card.answer.contains("<hr id=answer>") && card.answer.contains("kitob"))
        #expect(card.questionText == "كِتَابٌ")
        #expect(card.answerText == "kitob")
        #expect(card.typed == nil)
    }

    @Test func linesStayLinesInReadableText() throws {
        let box = try Sandbox()
        try box.add("Basic", ["<style>.a{color:red}</style>one<script>if (1<br) x = '<div>'</script> two", "<div>girl</div><div><b>بِنْتٌ</b> x</div>more<br><br>end [sound:a.mp3]"])
        let card = try render(box)
        #expect(card.questionText == "one two")
        #expect(card.answerText == "girl\nبِنْتٌ x\nmore\nend")
    }

    @Test func soundsBecomePlayButtons() throws {
        let box = try Sandbox()
        try box.add("Basic", ["hello [sound:a b.mp3]", "x [sound:two.mp3]"])
        let card = try render(box)
        #expect(card.questionSounds == [.file("a b.mp3")])
        // The back repeats the front with its button, but only plays what is new.
        #expect(card.answerSounds == [.file("two.mp3")])
        #expect(card.answer.contains("pycmd('play:q:0')") && card.answer.contains("pycmd('play:a:0')"))
        #expect(card.question.contains("pycmd('play:q:0')"))
        #expect(!card.question.contains("[anki:play"))
        #expect(card.questionText == "hello")
    }

    @Test func speechTagsKeepLanguage() throws {
        let box = try Sandbox()
        var type = try box.notetype("Basic")
        type.templates[0].config.qFormat = "{{Front}} {{tts ar_SA voices=Apple_Majed speed=0.8:Front}}"
        try box.engine.updateNotetype(type)
        try box.add("Basic", ["بيت", "uy"])
        let card = try render(box)
        #expect(card.questionSounds == [.speech(text: "بيت", language: "ar_SA", voices: ["Apple_Majed"], speed: 0.8)])
    }

    @Test func typedAnswersAreCompared() throws {
        let box = try Sandbox()
        try box.add("Basic (type in the answer)", ["house", "bayt"])
        let card = try render(box)
        #expect(card.typed?.expected == "bayt")
        #expect(card.question.contains("id=typeans"))
        #expect(!card.question.contains("[[type:"))
        let right = CardRenderer.answerHTML(box.engine, card, typed: "bayt")
        #expect(right.contains("typeGood") && !right.contains("typeBad"))
        let wrong = CardRenderer.answerHTML(box.engine, card, typed: "bait")
        #expect(wrong.contains("typeBad"))
        #expect(wrong.components(separatedBy: "<hr id=answer>").count == 2)
        #expect(!wrong.contains("[[type:"))
    }

    @Test func clozeCardsHideOneGap() throws {
        let box = try Sandbox()
        try box.add("Cloze", ["{{c1::Tashkent}} is in {{c2::Uzbekistan}}"])
        let ids = try box.engine.searchCards("")
        #expect(ids.count == 2)
        let first = try CardRenderer.render(box.engine, card: box.engine.getCard(.init(ids[0])))
        #expect(first.questionText.contains("[...]"))
        #expect(!first.questionText.contains("Tashkent") || !first.questionText.contains("Uzbekistan"))
    }

    @Test func previewsUnsavedNotes() throws {
        let box = try Sandbox()
        let type = try box.notetype("Basic (and reversed card)")
        var note = try box.engine.newNote(.init(type.id))
        note.fields = ["one", "two"]
        let back = try CardRenderer.preview(box.engine, note: note, notetype: type, ordinal: 1)
        #expect(back.questionText == "two")
    }

    @Test func mediaNamesAreEscapedForTheWebView() throws {
        let box = try Sandbox()
        try box.add("Basic", ["<img src=\"50% off #1.png\">", "x"])
        let html = try render(box).question
        let match = try #require(html.firstMatch(of: #/src="(.+?)"/#))
        #expect(!match.1.contains("#") && !match.1.contains(" "))
        // Anki leaves a bare "%" alone, which strict URL decoding rejects.
        #expect(String(match.1).decodingPercentLeniently == "50% off #1.png")
        #expect("caf%C3%A9%20100%.mp3".decodingPercentLeniently == "café 100%.mp3")
    }
}
