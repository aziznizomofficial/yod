import Foundation
import Testing
@testable import YodCore

@Suite struct StatsTests {
    @Test func daysAreGroupedForThePeriod() {
        let values = [0: [5], -1: [2], -7: [1], -30: [9]]
        let month = StatsReport.buckets(values, from: -29, to: 0, width: 1, alignEnd: true)
        #expect(month.count == 30 && month.last == .init(start: 0, end: 0, values: [5]) && month.reduce(0) { $0 + $1.total } == 8)
        let quarter = StatsReport.buckets(values, from: -90, to: 0, width: 1, alignEnd: true)
        #expect(quarter.count == 13 && quarter.last == .init(start: -6, end: 0, values: [7]))
        #expect(quarter.reduce(0) { $0 + $1.total } == 17)
        let ahead = StatsReport.buckets([0: [3], 6: [1], 7: [2]], from: 0, to: 90, width: 1, alignEnd: false)
        #expect(ahead[0] == .init(start: 0, end: 6, values: [4]) && ahead[1].total == 2)
    }

    @Test func histogramsKeepEveryCard() {
        #expect(StatsReport.lengths([1: 4, 3: 2, 30: 1, 9000: 1]).reduce(0) { $0 + $1.count } == 8)
        let recall = StatsReport.percentBins([100: 3, 95: 1, 0: 2], step: 10)
        #expect(recall.count == 10 && recall[9].count == 4 && recall[0].count == 2)
    }

    @Test func aStudiedCollectionGivesNumbers() throws {
        let box = try Sandbox()
        for i in 0..<6 { try box.add("Basic", ["w\(i)", "m"]) }
        try box.engine.setCurrentDeck(.init(box.engine.deck(named: "Test")))
        for _ in 0..<4 {
            let item = try #require(try box.engine.nextStudyItem())
            try box.engine.answerCard(item.queued.answer(.easy, milliseconds: 60_000))
        }
        let stats = try box.engine.stats(search: "", period: .month)
        #expect(stats.reviews.last?.total == 4 && stats.seconds.last?.total == 240 && stats.added.last?.total == 6)
        #expect(stats.cards == 6 && stats.parts.first { $0.kind == .young }?.count == 4)
        #expect(stats.buttons[0] == [0, 0, 0, 4] && stats.hours.reduce(0) { $0 + $1.total } == 4)
        #expect(stats.forecast.reduce(0) { $0 + $1.total } >= 4)
    }
}

@Suite struct TextTests {
    @Test func pastedListsBecomeRows() {
        let list = "1. كِتَابٌ – kitob\n2. بَيْتٌ — uy\n\n3. قَلَمٌ - qalam - ruchka"
        #expect(BulkText.guess(list) == .dash)
        #expect(BulkText.rows(list, separator: .dash, columns: 2) == [["كِتَابٌ", "kitob"], ["بَيْتٌ", "uy"], ["قَلَمٌ", "qalam - ruchka"]])
        #expect(BulkText.rows(list, separator: .dash, columns: 3)[2] == ["قَلَمٌ", "qalam", "ruchka"])
    }

    @Test func tabsWinOverPunctuation() {
        let list = "take off\tuchmoq, yechmoq\nput on\tkiymoq, taqmoq"
        #expect(BulkText.guess(list) == .tab)
        #expect(BulkText.rows(list, separator: .tab, columns: 2) == [["take off", "uchmoq, yechmoq"], ["put on", "kiymoq, taqmoq"]])
    }

    @Test func hyphenatedWordsStayWhole() {
        #expect(BulkText.rows("well-known = mashhur", separator: BulkText.guess("well-known = mashhur"), columns: 2) == [["well-known", "mashhur"]])
    }

    @Test func headwordsLoseVowelSigns() {
        #expect(Lookup.headword("كِتَابٌ") == "كتاب")
        #expect(Lookup.headword("ٱلرَّحْمَـٰنِ") == "الرحمن")
        #expect(Lookup.headword(" book!\nsecond line") == "book")
    }

    @Test func dictionaryAnswersAreRead() throws {
        let json = #"{"ar":[{"partOfSpeech":"Noun","language":"Arabic","definitions":[{"definition":"<a href=\"/x\">book</a>&nbsp;<ol><li>quote</li></ol>"},{"definition":""}]}]}"#
        #expect(try Lookup.parseMeanings(Data(json.utf8)) == [.init(language: "Arabic", partOfSpeech: "Noun", texts: ["book"])])
    }

    @Test func recordingsPreferMP3() throws {
        let json = #"{"query":{"pages":[{"title":"File:Ar-book.oga","videoinfo":[{"mime":"application/ogg","url":"https://u.org/a.oga","derivatives":[{"src":"https://u.org/a.mp3","type":"audio/mpeg"}]}]},{"title":"File:Logo.svg","videoinfo":[{"mime":"image/svg+xml","url":"https://u.org/l.svg"}]}]}}"#
        #expect(try Lookup.parseRecordings(Data(json.utf8)) == [.init(title: "Ar-book", url: URL(string: "https://u.org/a.mp3")!)])
    }

    @Test func sentencesNeedATranslation() throws {
        let json = #"{"data":[{"id":1,"text":"الكتاب علمي.","translations":[{"text":"The book is scientific."}]},{"id":2,"text":"x","translations":[]}]}"#
        #expect(try Lookup.parseSentences(Data(json.utf8)) == [.init(id: 1, text: "الكتاب علمي.", translation: "The book is scientific.")])
    }

    @Test func likelyLanguagesComeFirst() {
        let found = ["Asturian", "Spanish", "Chavacano", "Italian", "Spanish"]
        #expect(Lookup.order(found, likely: []) == ["Spanish", "Italian", "Asturian", "Chavacano"])
        #expect(Lookup.order(found, likely: ["Catalan", "Italian"]) == ["Italian", "Spanish", "Asturian", "Chavacano"])
    }

    @Test func meaningsKeepTheDictionarysOrder() throws {
        let json = #"{"es":[{"partOfSpeech":"Verb","language":"Spanish","definitions":[{"definition":"to go"}]},{"partOfSpeech":"Noun","language":"Spanish","definitions":[{"definition":"way"},{"definition":""}]}]}"#
        #expect(try Lookup.parseMeanings(Data(json.utf8)).map(\.texts) == [["to go"], ["way"]])
    }

    @Test func translationsComeInTheReadersLanguages() {
        #expect(["Spanish", "Arabic", "Uzbek", "English", "Klingonese"].map(Lookup.code) == ["spa", "ara", "uzb", "eng", nil])
        #expect(Lookup.targets(from: "eng", preferred: ["en-GB", "uz-UZ"], region: "GB") == ["uzb"])
        #expect(Lookup.targets(from: "eng", preferred: ["en-UZ"], region: "UZ") == ["uzb"])
        #expect(Lookup.targets(from: "ara", preferred: ["en-UZ", "uz-UZ"], region: "UZ") == ["eng", "uzb"])
        #expect(Lookup.targets(from: "deu", preferred: ["fr-FR"], region: nil) == ["fra", "eng"])
        #expect(Lookup.targets(from: "eng", preferred: ["en-US"], region: "US").isEmpty)
    }
}
