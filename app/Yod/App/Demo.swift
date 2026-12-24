#if DEBUG
import SQLite3
import UIKit
import WebKit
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
        store.set(CommandLine.arguments.contains("-goal") ? 17 : 20, forKey: "dailyGoal")
        if CommandLine.arguments.contains("-dark") { store.set("dark", forKey: "appearance") }
        return store
    }

    /// `-open yod://study` starts right there.
    static var place: URL? {
        CommandLine.arguments.firstIndex(of: "-open").flatMap { CommandLine.arguments[safe: $0 + 1] }.flatMap(URL.init)
    }

    /// What iOS does when memory is short: every web page loses its process. A walk asks for it from outside the app.
    @MainActor private static let webViews = NSHashTable<WKWebView>.weakObjects()
    @MainActor static func watch(_ webView: WKWebView) {
        webView.isInspectable = true
        webViews.add(webView)
        guard isOn, webViews.count == 1 else { return }
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), nil, { _, _, _, _, _ in
            DispatchQueue.main.async { for view in Demo.webViews.allObjects { view.perform(NSSelectorFromString("_killWebContentProcess")) } }
        }, "yod.end-web-pages" as CFString, nil, .deliverImmediately)
    }

    /// `-sideways` turns the app on its side, which a simulator without a window does for nobody.
    @MainActor static func turn() {
        guard CommandLine.arguments.contains("-sideways") else { return }
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: .landscapeRight)) { print("not turned:", $0) }
        }
    }

    /// `-copied` leaves a formatted list on the clipboard.
    @MainActor static func copy() {
        guard CommandLine.arguments.contains("-copied") else { return }
        UIPasteboard.general.setItems([["public.html": Data("<ul><li>uno</li><li><b>dos</b></li></ul>".utf8), "public.utf8-plain-text": "uno dos"]])
    }

    static func clear() {
        try? FileManager.default.removeItem(at: files.folder)
        if !CommandLine.arguments.contains("-signedin") { Keychain.save(nil) } // stays signed in from the last start
        for key in ["drafts", "lastDeck", "lastNotetype", "lookupLanguage", "browseSort", "browseReversed", "browseNotes"] { UserDefaults.standard.removeObject(forKey: key) }
        if CommandLine.arguments.contains("-broken") { // a file that is no collection
            try? FileManager.default.createDirectory(at: files.folder, withIntermediateDirectories: true)
            try? Data(repeating: 0x55, count: 100_000).write(to: files.collection)
        }
    }

    /// `-transfer <folder>` copies the collection in a folder of the Mac to where deploy/install.sh would put it.
    static func deliver(to transfer: URL) throws {
        guard let source = UserDefaults.standard.string(forKey: "transfer") else { return }
        try? FileManager.default.createDirectory(at: transfer, withIntermediateDirectories: true)
        for name in ["collection.media", "collection.anki2"] {
            let target = transfer.appending(path: name)
            try? FileManager.default.removeItem(at: target)
            try FileManager.default.copyItem(at: URL(filePath: source).appending(path: name), to: target)
        }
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
            "Austria Vienna", "Belgium Brussels", "Bolivia Sucre", "Colombia Bogotá", "Croatia Zagreb", "Denmark Copenhagen", "Estonia Tallinn", "Finland Helsinki", "Georgia Tbilisi",
            "Greece Athens", "Hungary Budapest", "Iceland Reykjavík", "India Delhi", "Ireland Dublin", "Latvia Riga", "Lebanon Beirut", "Libya Tripoli", "Mongolia Ulaanbaatar",
            "Morocco Rabat", "Poland Warsaw", "Portugal Lisbon", "Romania Bucharest", "Rwanda Kigali", "Senegal Dakar", "Serbia Belgrade", "Sweden Stockholm", "Tunisia Tunis",
            "Uganda Kampala", "Ukraine Kyiv", "Uzbekistan Tashkent", "Yemen Sanaa", "Zambia Lusaka",
        ].map { $0.split(separator: " ").map(String.init) }, tags: ["geography"])

        let elements = try add("Chemical elements", basic, stride(from: 0, to: symbols.count, by: 2).map { [symbols[$0], symbols[$0 + 1]] }, tags: ["chemistry"])
        try writeHistory(engine, of: engine.searchCards("nid:" + (capitals + elements).map(String.init).joined(separator: ",")))

        // Some cards are due today, some are in the middle of being learned.
        func ids(_ notes: some Sequence<Int64>) throws -> [Int64] { try engine.searchCards("nid:" + notes.map(String.init).joined(separator: ",")) }
        try engine.setDue(cards: ids(arabic.prefix(9)), days: "0")
        try engine.setDue(cards: ids(spanish.prefix(5)), days: "0")
        try engine.setDue(cards: ids(maths.prefix(1)), days: "0")
        try engine.setDue(cards: ids(anatomy.suffix(1)), days: "0")
        try engine.setFlag(.orange, cards: Array(ids(arabic.prefix(1))))
        try engine.setMarked(true, note: spanish[1])
        try engine.select(deck: engine.deck(named: "Arabic"))
        if !Set(CommandLine.arguments).isDisjoint(with: ["-import", "-file"]) { try makePackage(engine) }
        if CommandLine.arguments.contains("-table") { try Data("perro;<b>dog</b>;animals\nJapan;Japón;places\nsilla;chair;home\n".utf8).write(to: table) }
        if CommandLine.arguments.contains("-special") { try addSpecialCards(engine) }
        if CommandLine.arguments.contains("-twice") { _ = try add("Spanish travel", basic, [["Japan", "Japón"]]) }
        if CommandLine.arguments.contains("-outdated") { try engine.setConfig("schedVer", to: 1) }
        if CommandLine.arguments.contains("-senseless") { // a card that comes back in minus five days
            try engine.close()
            var database: OpaquePointer?
            sqlite3_open(files.collection.path(percentEncoded: false), &database)
            sqlite3_exec(database, "UPDATE cards SET ivl = -5 WHERE id = (SELECT max(id) FROM cards)", nil, nil, nil)
            sqlite3_close(database)
            try engine.open(files)
        }
        if CommandLine.arguments.contains("-damaged") { // still opens, but most of what is inside is gone
            try engine.close()
            let file = try FileHandle(forUpdating: files.collection), size = try file.seekToEnd()
            try file.seek(toOffset: size / 3)
            try file.write(contentsOf: Data(repeating: 0x55, count: Int(size / 3)))
            try file.close()
            try engine.open(files)
        }
    }

    /// `-special` adds cards that do more than show text: a link, a hint, a question of its own, a sound and a typed answer. Their deck goes on by
    /// itself after three seconds when asked to, in the middle of the sound, and a script changes the interval of Easy.
    private static func addSpecialCards(_ engine: Engine) throws {
        var type = try engine.getNotetype(engine.getNotetypeIdByName(.init("Basic")))
        type.id = 0
        type.name = "With hint"
        var hint = type.fields[1]
        hint.name = "Hint"
        hint.clearOrd()
        type.fields.append(hint)
        // Some authors paste a whole web page, with a size of its own.
        type.templates[0].config.qFormat = "<meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">{{Front}}<br><br>{{hint:Hint}}"
        // And some write scripts that ask something.
        type.templates[0].config.aFormat += "<br><br><button onclick=\"if (confirm('Count the letters?')) alert('You wrote ' + prompt('How many?', '7'))\">Count</button>"
        let hinted = try engine.addNotetype(type).id, typed = try engine.getNotetypeIdByName(.init("Basic (type in the answer)")).ntid
        let deck = try engine.deck(named: "Special cards"), sound = try engine.addMedia(tone(), name: "tone.wav")
        _ = try engine.addNote(["The usual name in examples", "Example", "It has seven letters"], type: hinted, deck: deck)
        _ = try engine.addNote(["Which note is this? [sound:\(sound)]", "A"], type: engine.getNotetypeIdByName(.init("Basic")).ntid, deck: deck)
        _ = try engine.addNote(["The capital of France<br><a href=\"https://example.com/\">A page about it</a>", "Paris"], type: typed, deck: deck)

        let current = try engine.getDeckConfigsForUpdate(.init(deck))
        var preset = current.allConfig[0].config, request = Anki_DeckConfig_UpdateDeckConfigsRequest()
        preset.id = 0
        preset.name = "Special cards"
        preset.config.secondsToShowQuestion = 3
        preset.config.waitForAudio = false
        request.targetDeckID = deck
        request.configs = [preset]
        request.limits = current.currentDeck.limits
        request.fsrs = current.fsrs
        request.cardStateCustomizer = "if (states.easy.normal?.review) states.easy.normal.review.scheduledDays = 20;"
        try engine.updateDeckConfigs(request)
    }

    /// Twenty seconds of a quiet 440 hertz tone.
    private static func tone() -> Data {
        var file = Data("RIFF".utf8), length = 20 * 8000
        func number(_ value: UInt32, bytes: Int = 4) { for i in 0..<bytes { file.append(UInt8(truncatingIfNeeded: value >> (8 * UInt32(i)))) } }
        number(UInt32(36 + length))
        file.append(Data("WAVEfmt ".utf8))
        number(16)
        for value: UInt32 in [1, 1] { number(value, bytes: 2) } // plain samples, one channel
        for value: UInt32 in [8000, 8000] { number(value) } // samples and bytes a second
        for value: UInt32 in [1, 8] { number(value, bytes: 2) } // bytes and bits a sample
        file.append(Data("data".utf8))
        number(UInt32(length))
        for n in 0..<length { file.append(UInt8(128 + 24 * sin(Double(n) / 8000 * 440 * 2 * Double.pi))) }
        return file
    }

    /// Tells a walk that a sound file has really started.
    static func heard() {
        guard isOn else { return }
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(), CFNotificationName("yod.sound" as CFString), nil, nil, true)
    }

    /// Four months of studying, written straight into the review log: every card comes back a little later each time, and
    /// now and then one is forgotten. FSRS then works out from the log how well each card is known.
    private static func writeHistory(_ engine: Engine, of cards: [Int64]) throws {
        try engine.setDue(cards: cards, days: "1")
        let decks = try engine.getDeckConfigsForUpdate(.init(engine.deck(named: "World capitals")))
        try engine.close()
        var random = Dice(), answers = [Int: Int](), database: OpaquePointer?
        var log = "BEGIN;"
        // At one in the morning the study day is still that of the day before.
        let midnight = Calendar.current.startOfDay(for: .now.addingTimeInterval(-4 * 3600)), pauses: Set = [30, 37, 38, 51, 60, 73, 74, 75, 92, 104]
        for (n, card) in cards.enumerated() {
            var day = 118 - n * 112 / cards.count, interval = 0, reviews = 0, lapses = 0
            while day >= 0 {
                if pauses.contains(day) { day -= 1; continue }
                let luck = Int.random(in: 0..<100, using: &random), forgets = interval > 0 && luck < (interval < 21 ? 12 : 8)
                let next = forgets ? 1 : interval == 0 ? Int.random(in: 1...3, using: &random) : max(interval + 1, Int(Double(interval) * .random(in: 1.7...2.8, using: &random)))
                let start = day == 0 ? max(Date.now.addingTimeInterval(-900), midnight.addingTimeInterval(4 * 3600)) : midnight.addingTimeInterval([7.4, 8, 12.5, 18, 21][(day * 7 + day / 3) % 5] * 3600 - Double(day) * 86_400)
                let time = Int64((start.timeIntervalSince1970 + Double(answers[day, default: 0]) * 9) * 1000)
                let button = forgets ? 1 : luck < 22 ? 2 : luck < 90 ? 3 : 4
                log += "INSERT INTO revlog VALUES(\(time),\(card),-1,\(button),\(next),\(interval == 0 ? -600 : interval),2500,\(Int.random(in: 2200...9800, using: &random)),\(interval == 0 ? 0 : 1));"
                answers[day, default: 0] += 1
                (reviews, lapses, interval, day) = (reviews + 1, lapses + (forgets ? 1 : 0), next, day - next)
            }
            log += "UPDATE cards SET reps = \(reviews), lapses = \(lapses) WHERE id = \(card);"
        }
        sqlite3_open(files.collection.path(percentEncoded: false), &database)
        let result = sqlite3_exec(database, log + "COMMIT;", nil, nil, nil)
        sqlite3_close(database)
        assert(result == SQLITE_OK)
        try engine.open(files)

        var request = Anki_DeckConfig_UpdateDeckConfigsRequest()
        request.targetDeckID = try engine.deck(named: "World capitals")
        request.configs = [decks.allConfig[0].config]
        request.limits = decks.currentDeck.limits
        request.fsrs = true
        request.fsrsReschedule = true
        try engine.updateDeckConfigs(request)
    }

    private static let symbols = """
        H Hydrogen He Helium Li Lithium Be Beryllium B Boron C Carbon N Nitrogen O Oxygen F Fluorine Ne Neon Na Sodium Mg Magnesium Al Aluminium Si Silicon \
        P Phosphorus S Sulfur Cl Chlorine Ar Argon K Potassium Ca Calcium Sc Scandium Ti Titanium V Vanadium Cr Chromium Mn Manganese Fe Iron Co Cobalt \
        Ni Nickel Cu Copper Zn Zinc Ga Gallium Ge Germanium As Arsenic Se Selenium Br Bromine Kr Krypton Rb Rubidium Sr Strontium Y Yttrium Zr Zirconium \
        Nb Niobium Mo Molybdenum Tc Technetium Ru Ruthenium Rh Rhodium Pd Palladium Ag Silver Cd Cadmium In Indium Sn Tin Sb Antimony Te Tellurium I Iodine \
        Xe Xenon Cs Caesium Ba Barium La Lanthanum Ce Cerium Pr Praseodymium Nd Neodymium Pm Promethium Sm Samarium Eu Europium Gd Gadolinium Tb Terbium \
        Dy Dysprosium Ho Holmium Er Erbium Tm Thulium Yb Ytterbium Lu Lutetium Hf Hafnium Ta Tantalum W Tungsten Re Rhenium Os Osmium Ir Iridium Pt Platinum \
        Au Gold Hg Mercury Tl Thallium Pb Lead Bi Bismuth Po Polonium At Astatine Rn Radon Fr Francium Ra Radium Ac Actinium Th Thorium Pa Protactinium \
        U Uranium Np Neptunium Pu Plutonium Am Americium Cm Curium Bk Berkelium Cf Californium Es Einsteinium Fm Fermium Md Mendelevium No Nobelium
        """.split(separator: " ").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// The same numbers at every start, so that pictures can be compared.
    private struct Dice: RandomNumberGenerator {
        private var state: UInt64 = 26
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    /// A deck file to import, made from a deck that is then deleted again.
    /// With `-import` the app opens it by itself, with `-file` it waits in the Files app.
    static let package = (CommandLine.arguments.contains("-file") ? URL.documentsDirectory : .temporaryDirectory).appending(path: "Rivers.apkg")
    /// `-table` opens a table with one word that is in the collection already.
    static let table = URL.temporaryDirectory.appending(path: "Words.csv")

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
        type.templates[0].config.aFormat = "<div class=word>{{Word}}</div><hr id=answer>\n<div class=meaning>{{Meaning}}</div>\n<div class=example>{{Example}}</div>"
        type.config.css = """
        .card { font-family: -apple-system, sans-serif; text-align: center; color: #1c1c1e; background: #fbfaf7; }
        .nightMode.card { color: #f5f3ee; background: #17161c; }
        .word { font-family: "Geeza Pro", -apple-system; font-size: 60px; line-height: 1.7; }
        .meaning { font-size: 30px; font-weight: 600; }
        .example { font-family: "Geeza Pro", -apple-system; font-size: 24px; margin-top: 18px; opacity: .55; line-height: 1.8; }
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
