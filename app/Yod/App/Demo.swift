#if DEBUG
import UIKit
import YodCore

/// A made-up collection for tests and screenshots, used when the app is started with `-demo`. It lives in the
/// temporary folder and is new at every start, so it never meets the real one.
nonisolated enum Demo {
    static let isOn = CommandLine.arguments.contains("-demo")
    static let files = CollectionFiles(folder: URL.temporaryDirectory.appending(path: "Demo", directoryHint: .isDirectory))
    static var defaults: UserDefaults {
        let store = UserDefaults(suiteName: "demo")!
        store.removePersistentDomain(forName: "demo")
        store.set(!CommandLine.arguments.contains("-welcome"), forKey: "welcomed")
        store.set(40, forKey: "dailyGoal")
        return store
    }

    static func clear() {
        try? FileManager.default.removeItem(at: files.folder)
        Keychain.save(nil)
    }

    static func fill(_ engine: Engine) throws {
        if CommandLine.arguments.contains("-empty") { return }
        let words = try wordType(engine)
        let basic = try engine.getNotetypeIdByName(.init("Basic")).ntid, cloze = try engine.getNotetypeIdByName(.init("Cloze")).ntid
        func add(_ deck: String, _ type: Int64, _ notes: [[String]], tags: [String] = []) throws -> [Int64] {
            let deck = try engine.deck(named: deck)
            return try notes.map { try engine.addNote($0, type: type, deck: deck, tags: tags) }
        }

        let arabic = try add("Arabic::First words", words, [
            ["كِتَابٌ", "book", "هٰذَا كِتَابٌ جَدِيدٌ"], ["بَيْتٌ", "house", "اَلْبَيْتُ كَبِيرٌ"], ["بَابٌ", "door", "اِفْتَحِ الْبَابَ"],
            ["قَلَمٌ", "pen", "أَيْنَ قَلَمِي؟"], ["شَمْسٌ", "sun", "طَلَعَتِ الشَّمْسُ"], ["قَمَرٌ", "moon", "اَلْقَمَرُ جَمِيلٌ"],
            ["مَاءٌ", "water", "أُرِيدُ مَاءً"], ["خُبْزٌ", "bread", "اَلْخُبْزُ سَاخِنٌ"], ["وَلَدٌ", "boy", "وَلَدٌ صَغِيرٌ"],
            ["بِنْتٌ", "girl", "بِنْتٌ ذَكِيَّةٌ"], ["مَدْرَسَةٌ", "school", "أَذْهَبُ إِلَى الْمَدْرَسَةِ"], ["طَرِيقٌ", "road", "اَلطَّرِيقُ طَوِيلٌ"],
            ["نُورٌ", "light", "نُورٌ عَلَىٰ نُورٍ"], ["يَوْمٌ", "day", "يَوْمٌ سَعِيدٌ"], ["لَيْلٌ", "night", "لَيْلٌ هَادِئٌ"], ["قَلْبٌ", "heart", "قَلْبٌ طَيِّبٌ"],
        ], tags: ["nouns"])
        _ = try add("Arabic::Verbs", words, [["كَتَبَ", "to write", "كَتَبَ رِسَالَةً"], ["قَرَأَ", "to read", "قَرَأَ الْكِتَابَ"], ["ذَهَبَ", "to go", "ذَهَبَ إِلَى الْبَيْتِ"], ["جَلَسَ", "to sit", "جَلَسَ مَعَنَا"]], tags: ["verbs"])
        let spanish = try add("Spanish travel", basic, [
            ["¿Dónde está la estación?", "Where is the station?"], ["La cuenta, por favor", "The bill, please"], ["¿Cuánto cuesta?", "How much is it?"],
            ["Tengo una reserva", "I have a reservation"], ["¿Habla inglés?", "Do you speak English?"], ["Estoy perdido", "I am lost"],
            ["Un billete de ida y vuelta", "A return ticket"], ["¿A qué hora sale el tren?", "What time does the train leave?"], ["Buenas noches", "Good night"],
        ], tags: ["travel"])
        let heart = try engine.addMedia(drawing(), name: "heart-diagram.png")
        let anatomy = try add("Medicine::Heart", cloze, [
            ["Blood leaves the left ventricle through the {{c1::aorta}} and returns to the right atrium through the {{c2::venae cavae}}.", "<img src=\"\(heart)\">"],
            ["The {{c1::mitral::valve}} valve lies between the left atrium and the left ventricle.", ""],
            ["The {{c1::sinoatrial node}} sets the rhythm of the heart.", ""],
        ], tags: ["anatomy"])
        let maths = try add("Mathematics", basic, [
            [#"What is \(\displaystyle\int_0^{\infty} e^{-x^2}\,dx\)?"#, #"\[\frac{\sqrt{\pi}}{2}\]"#],
            [#"State Euler's identity."#, #"\[e^{i\pi} + 1 = 0\]"#],
            [#"Derivative of \(\sin x\)"#, #"\(\cos x\)"#],
        ])
        let capitals = try add("World capitals", basic, [
            "France Paris", "Japan Tokyo", "Kenya Nairobi", "Norway Oslo", "Peru Lima", "Egypt Cairo", "Canada Ottawa", "Turkey Ankara", "Spain Madrid", "Italy Rome",
            "Chile Santiago", "Cuba Havana", "Ghana Accra", "Iran Tehran", "Iraq Baghdad", "Jordan Amman", "Laos Vientiane", "Malta Valletta", "Nepal Kathmandu", "Oman Muscat",
        ].map { $0.split(separator: " ").map(String.init) }, tags: ["geography"])

        // Months of reviews for the charts. They all belong to one deck, so the others keep their cards for today.
        var random = SystemRandomNumberGenerator()
        let cards = try engine.searchCards("nid:" + capitals.map(String.init).joined(separator: ","))
        for day in stride(from: 110, through: 0, by: -1) where day < 9 || Int.random(in: 0..<7, using: &random) > 0 {
            for n in 0..<(day == 0 ? 23 : Int.random(in: 8...34, using: &random)) {
                let luck = Int.random(in: 0..<100, using: &random)
                var answer = Anki_Scheduler_CardAnswer()
                answer.cardID = cards.randomElement()!
                let own = try engine.getSchedulingStates(.init(answer.cardID))
                answer.currentState = own.current
                (answer.rating, answer.newState) = luck < 11 ? (.again, own.again) : luck < 20 ? (.hard, own.hard) : luck < 90 ? (.good, own.good) : (.easy, own.easy)
                let morning = Calendar.current.date(byAdding: .day, value: -day, to: Calendar.current.startOfDay(for: .now))!
                let hour = day == 0 ? 0.1 : [7.5, 8, 8.5, 13, 20, 21, 21.5].randomElement()!
                answer.answeredAtMillis = Int64(morning.addingTimeInterval(hour * 3600 + Double(n) * 9).timeIntervalSince1970 * 1000)
                answer.millisecondsTaken = UInt32.random(in: 2200...9800, using: &random)
                try engine.answerCard(answer)
            }
        }
        // Some cards are due today, some are in the middle of being learned.
        func ids(_ notes: some Sequence<Int64>) throws -> [Int64] { try engine.searchCards("nid:" + notes.map(String.init).joined(separator: ",")) }
        try engine.setDue(cards: ids(arabic.prefix(9)), days: "0")
        try engine.setDue(cards: ids(spanish.prefix(5)), days: "0")
        try engine.setDue(cards: ids(maths.prefix(1)), days: "0")
        try engine.setDue(cards: ids(anatomy.suffix(1)), days: "0")
        try engine.setFlag(.orange, cards: Array(ids(arabic.prefix(1))))
        try engine.setMarked(true, note: spanish[1])
        try engine.select(deck: engine.deck(named: "Arabic"))
        if CommandLine.arguments.contains("-import") { try makePackage(engine) }
    }

    /// A deck file to import, made from a deck that is then deleted again.
    static let package = URL.temporaryDirectory.appending(path: "Rivers.apkg")
    private static func makePackage(_ engine: Engine) throws {
        let basic = try engine.getNotetypeIdByName(.init("Basic")).ntid, deck = try engine.deck(named: "Rivers")
        for (river, length) in [("Nile", "6,650 km"), ("Amazon", "6,400 km"), ("Yangtze", "6,300 km"), ("Danube", "2,850 km"), ("Amu Darya", "2,540 km")] {
            try engine.addNote(["How long is the \(river)?", length], type: basic, deck: deck)
        }
        try? FileManager.default.removeItem(at: package)
        var options = ExportOptions()
        options.deck = deck
        _ = try engine.export(options, to: package, collection: files)
        var request = Anki_Decks_DeckIds()
        request.dids = [deck]
        _ = try engine.removeDecks(request)
    }

    /// A note type with large words, the way people style their own.
    private static func wordType(_ engine: Engine) throws -> Int64 {
        var type = try engine.getNotetype(engine.getNotetypeIdByName(.init("Basic")))
        type.id = 0
        type.name = "Word"
        type.fields[0].name = "Word"
        type.fields[1].name = "Meaning"
        var example = type.fields[1]
        example.name = "Example"
        example.clearOrd()
        type.fields.append(example)
        type.templates[0].config.qFormat = "<div class=word>{{Word}}</div>"
        type.templates[0].config.aFormat = "<div class=word>{{Word}}</div><hr id=answer><div class=meaning>{{Meaning}}</div><div class=example>{{Example}}</div>"
        type.config.css = """
        .card { font-family: -apple-system, sans-serif; text-align: center; color: #1c1c1e; background: #fbfaf7; }
        .nightMode.card { color: #f5f3ee; background: #17161c; }
        .word { font-size: 64px; line-height: 1.7; }
        .meaning { font-size: 30px; font-weight: 600; }
        .example { font-size: 24px; margin-top: 18px; opacity: .55; line-height: 1.8; }
        hr { border: 0; height: 1px; background: currentColor; opacity: .15; margin: 10px 60px 26px; }
        """
        return try engine.addNotetype(type).id
    }

    private static func drawing() -> Data {
        let size = CGSize(width: 900, height: 560)
        return UIGraphicsImageRenderer(size: size).pngData { context in
            UIColor(red: 0.99, green: 0.95, blue: 0.95, alpha: 1).setFill()
            context.fill(CGRect(origin: .zero, size: size))
            let heart = UIImage(systemName: "heart.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 330, weight: .light))!
                .withTintColor(UIColor(red: 0.84, green: 0.23, blue: 0.27, alpha: 1))
            heart.draw(at: CGPoint(x: (size.width - heart.size.width) / 2, y: (size.height - heart.size.height) / 2))
        }
    }
}
#endif
