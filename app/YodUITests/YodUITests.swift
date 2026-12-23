import XCTest

/// Walks through the app like a person, with a made-up collection, and keeps a picture of every screen.
@MainActor
final class YodUITests: XCTestCase {
    private let app = XCUIApplication()

    override func setUp() async throws { continueAfterFailure = false }

    private func launch(_ extra: String...) {
        app.launchArguments = ["-demo"] + extra
        app.launch()
        XCTAssert(app.navigationBars["Study"].waitForExistence(timeout: 40), "the home screen never came")
    }

    /// The tabs are at the bottom of an iPhone and at the top of an iPad.
    private func open(tab name: String) {
        let bottom = app.tabBars.buttons[name]
        (bottom.exists ? bottom : app.buttons[name].firstMatch).tap()
    }

    /// Say what was on the screen when a step failed.
    nonisolated override func record(_ issue: XCTIssue) {
        nonisolated(unsafe) let test = self
        if issue.severity == .error { MainActor.assumeIsolated { test.keepEvidence() } } else { print("warning: \(issue.compactDescription)") }
        super.record(issue)
    }

    private func keepEvidence() {
        shot("failure")
        let elements = XCTAttachment(string: app.debugDescription)
        elements.name = "elements"
        elements.lifetime = .keepAlways
        add(elements)
    }

    private func shot(_ name: String) {
        let picture = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        picture.name = name
        picture.lifetime = .keepAlways
        add(picture)
    }

    private func button(_ start: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", start)).firstMatch
    }

    /// A field of the note editor, which is a web page.
    private func field(_ name: String) -> XCUIElement {
        app.webViews.descendants(matching: .any).matching(NSPredicate(format: "label == %@", name)).firstMatch
    }

    /// Scroll down until it can be tapped, which at a large text size may take a while.
    private func scroll(to element: XCUIElement) {
        // At the very edge of the screen a tap belongs to iOS.
        for _ in 0..<8 where !(element.exists && element.isHittable && element.frame.maxY < app.frame.maxY - 40) { app.swipeUp(velocity: .slow) }
    }

    private func wait(_ element: XCUIElement, _ seconds: Double = 20, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssert(element.waitForExistence(timeout: seconds), "missing: \(element)", file: file, line: line)
    }

    // MARK: Things that went wrong once

    /// The second tap of a double tap must not answer the card that the first one turns over. And a message offers Undo
    /// only for what it is about.
    func testImpatientTaps() {
        launch("-open", "yod://study")
        let show = app.buttons["Show answer"], good = button("Good, next in"), undo = app.buttons.matching(NSPredicate(format: "label == 'Undo'"))
        wait(show)
        for x in [0.15, 0.62, 0.9] {
            sleep(1)
            show.coordinate(withNormalizedOffset: .init(dx: x, dy: 0.5)).doubleTap()
            sleep(1)
            XCTAssert(good.exists, "a double tap at \(x) answered the card")
            XCTAssertFalse(undo.firstMatch.isEnabled, "nothing was answered yet")
            app.buttons["Close"].firstMatch.tap()
            button("Continue").tap()
            wait(show)
        }
        show.tap()
        wait(good)
        sleep(1)
        good.tap()
        wait(show)

        let before = undo.count
        app.buttons["More"].firstMatch.tap()
        app.buttons["Deck options"].tap()
        wait(app.navigationBars.buttons["Save"])
        app.navigationBars.buttons["Save"].tap()
        wait(app.staticTexts["Options saved"])
        shot("options-unchanged")
        XCTAssertEqual(undo.count, before, "saving the same options again is nothing to undo")
        sleep(4)
        XCTAssertFalse(app.staticTexts["Options saved"].exists)
        undo.firstMatch.tap()
        wait(app.staticTexts["Undone: answer card"])
    }

    /// Each message goes away by itself, also when it took the place of another one.
    func testMessages() {
        launch()
        for text in ["uno", "dos"] {
            if text == "uno" { app.buttons["Add note"].tap() }
            wait(field("Front"))
            sleep(1)
            app.typeText(text)
            app.navigationBars["New note"].buttons["Add"].tap()
            wait(app.staticTexts["Note added"])
        }
        app.buttons["Undo"].firstMatch.tap()
        wait(app.staticTexts["Undone: note added"])
        shot("message-undone")
        sleep(4)
        XCTAssertFalse(app.staticTexts["Undone: note added"].exists, "the message stayed")
    }

    /// When memory is short, iOS ends the processes of web pages. The card, and the note being written, come back.
    func testShortMemory() {
        func endWebPages() {
            CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(), CFNotificationName("yod.end-web-pages" as CFString), nil, nil, true)
            sleep(4)
        }
        launch("-open", "yod://study")
        wait(app.buttons["Show answer"])
        sleep(1)
        let card = app.webViews.staticTexts.firstMatch.label
        endWebPages()
        shot("memory-card")
        XCTAssertEqual(app.webViews.staticTexts.firstMatch.label, card)
        app.buttons["Close"].firstMatch.tap()

        app.buttons["Add note"].tap()
        wait(field("Front"))
        sleep(1)
        app.typeText("perro")
        endWebPages()
        shot("memory-note")
        XCTAssert(app.webViews.staticTexts["perro"].exists || field("Front").value as? String == "perro", "the note being written is gone")
        app.typeText("s") // and the keyboard is still there for it
        sleep(1)
        shot("memory-typed")
    }

    /// An unfinished note is what the editor opens with, whichever deck it is opened from, and a copy of another note
    /// does not push it out.
    func testUnfinishedNotes() {
        launch()
        app.buttons["Add note"].tap()
        wait(field("Front"))
        sleep(1)
        app.typeText("perro")
        app.navigationBars["New note"].buttons["Close"].tap()

        open(tab: "Browse")
        let row = app.cells.firstMatch
        wait(row)
        row.tap()
        wait(app.navigationBars.buttons["More"].firstMatch)
        sleep(1)
        app.navigationBars.buttons["More"].firstMatch.tap()
        app.buttons["Copy to a new note"].tap()
        wait(app.navigationBars["New note"])
        sleep(2)
        shot("copy")
        app.typeText("!")
        app.navigationBars["New note"].buttons["Close"].tap()
        sleep(1)

        for expected in ["copy", "unfinished"] {
            open(tab: "Study")
            wait(app.buttons["Add note"])
            app.buttons["Add note"].tap()
            wait(app.navigationBars["New note"])
            sleep(2)
            shot("draft-\(expected)")
            if expected == "copy" { app.navigationBars["New note"].buttons["Add"].tap(); sleep(1) }
            app.navigationBars["New note"].buttons["Close"].tap()
            sleep(1)
        }
    }

    // MARK: The seven days of a free signature

    /// The day before, a quiet notification comes without anyone having been asked. On the last day the home screen says it.
    func testRunningOut() {
        launch("-expires", "\(86_400 + 40)")
        XCTAssertFalse(app.staticTexts["Yod opens until"].exists)
        XCUIDevice.shared.press(.home)
        sleep(45)
        let home = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        home.coordinate(withNormalizedOffset: .init(dx: 0.3, dy: 0)).press(forDuration: 0.1, thenDragTo: home.coordinate(withNormalizedOffset: .init(dx: 0.3, dy: 0.9)))
        sleep(1) // quiet ones are further down, among the older notifications
        home.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.7)).press(forDuration: 0.05, thenDragTo: home.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.3)))
        wait(home.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'needs a fresh copy by tomorrow'")).firstMatch)
        shot("renew-notification")
        XCUIDevice.shared.press(.home)

        launch("-expires", "\(20 * 3600)")
        wait(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Yod opens until'")).firstMatch)
        shot("renew-home")
    }

    // MARK: Studying

    func testStudying() {
        launch()
        shot("home")
        button("Continue").tap()
        let show = app.buttons["Show answer"]
        wait(show)
        sleep(1)
        shot("question")
        button("Left today").tap()
        wait(app.staticTexts["Left in this deck today"])
        sleep(1)
        shot("counts")
        app.webViews.firstMatch.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.8)).tap() // closes it
        XCTAssert(app.staticTexts["Left in this deck today"].waitForNonExistence(timeout: 5))
        wait(show)
        show.tap()
        wait(button("Good, next in"))
        sleep(1)
        shot("answer")
        for grade in ["Good", "Again", "Easy", "Hard"] {
            if show.exists { show.tap() }
            button("\(grade), next in").tap()
            wait(show)
        }
        app.buttons["Undo"].firstMatch.tap()
        sleep(1)
        shot("undone")

        // Swiping answers too.
        wait(show)
        show.tap()
        wait(button("Good, next in"))
        app.webViews.firstMatch.swipeRight(velocity: .fast)
        wait(show)

        app.buttons["More"].firstMatch.tap()
        wait(app.buttons["Info"])
        shot("study-menu")
        app.buttons["Info"].tap()
        wait(app.navigationBars.firstMatch)
        sleep(1)
        shot("card-info")
        app.navigationBars.buttons.firstMatch.tap()

        wait(app.buttons["Close"].firstMatch)
        app.buttons["Close"].firstMatch.tap()
        wait(app.navigationBars["Study"])
    }

    /// Cards may hold links, hints, sounds and a field to type into, and a collection may bring its own scheduling script.
    func testSpecialCards() {
        launch("-special")
        let deck = app.staticTexts["Special cards"].firstMatch, show = app.buttons["Show answer"], easy = button("Easy, next in"), page = app.webViews.firstMatch
        scroll(to: deck)
        deck.tap()
        wait(show)

        // A hint is a link that stays on the page.
        wait(page.links["Hint"])
        sleep(1)
        page.links["Hint"].tap()
        wait(page.staticTexts["It has seven letters"])
        XCTAssertFalse(easy.exists, "tapping a hint turned the card over")
        shot("hint")
        show.tap()
        wait(easy)
        XCTAssertEqual(easy.label, "Easy, next in 20d", "the scheduling script was not asked")

        // A sound plays by itself, and again from its button.
        func sound() -> XCTDarwinNotificationExpectation { XCTDarwinNotificationExpectation(notificationName: "yod.sound") }
        let first = sound()
        button("Good, next in").tap()
        wait(for: [first], timeout: 10)
        sleep(2)
        let again = sound()
        shot("sound")
        page.links.firstMatch.tap()
        wait(for: [again], timeout: 10)
        XCTAssertFalse(easy.exists, "the play button turned the card over")

        // Going on by itself waits while something lies on top of the card.
        app.buttons["More"].firstMatch.tap()
        app.buttons["Auto advance"].tap()
        app.buttons["More"].firstMatch.tap()
        app.buttons["Info"].tap()
        wait(app.navigationBars.firstMatch)
        sleep(6)
        app.navigationBars.buttons.firstMatch.tap()
        wait(show, 2)
        wait(easy, 7) // the sound goes on for longer, and this deck does not wait for it
        app.buttons["More"].firstMatch.tap()
        app.buttons["Stop auto advance"].tap()

        // Return in the field shows the answer, with what was typed compared to it. Last comes a link that leads to a web page.
        // (In the simulator that page cannot be closed again, in no app.)
        easy.tap()
        wait(show)
        page.textFields.firstMatch.tap()
        app.typeText("Pariss\n")
        wait(easy)
        sleep(1)
        shot("typed")
        wait(page.links["A page about it"])
        page.links["A page about it"].tap()
        wait(app.otherElements["TopBrowserBar"])
        sleep(2)
        shot("link-open")
    }

    func testFinishingADeck() {
        launch()
        app.staticTexts["Mathematics"].firstMatch.tap()
        let show = app.buttons["Show answer"]
        wait(show)
        sleep(1)
        shot("maths")
        for _ in 0..<12 where show.waitForExistence(timeout: 3) {
            show.tap()
            wait(button("Easy, next in"))
            button("Easy, next in").tap()
        }
        sleep(2)
        shot("finished")
        XCTAssertFalse(show.exists)
    }

    /// The answer that reaches the daily goal is celebrated, and the way on is where the thumb already is.
    func testReachingTheGoal() {
        launch("-goal")
        app.staticTexts["Mathematics"].firstMatch.tap()
        let show = app.buttons["Show answer"], easy = button("Easy, next in")
        wait(show)
        let place = show.frame
        for _ in 0..<12 where show.waitForExistence(timeout: 3) {
            show.tap()
            wait(easy)
            easy.tap()
        }
        wait(app.staticTexts["Goal reached"])
        shot("goal-1")
        sleep(3)
        shot("goal-2")
        let next = button("Next: ")
        XCTAssert(next.frame.contains(CGPoint(x: place.midX, y: place.midY)), "the button for the next deck is somewhere else")
        next.tap()
        wait(show)
    }

    /// Yod speaks English. On a phone set to another language the texts that come from Anki do as well.
    func testAnotherLanguage() {
        launch("-AppleLanguages", "(uz)", "-AppleLocale", "uz_UZ")
        button("Continue").tap()
        let show = app.buttons["Show answer"]
        wait(show)
        show.tap()
        button("Good, next in").tap()
        wait(show)
        app.buttons["Undo"].firstMatch.tap()
        wait(app.staticTexts["Undone: answer card"])
    }

    // MARK: Notes

    func testAddingANote() {
        launch()
        app.buttons["Add note"].tap()
        wait(app.navigationBars["New note"])
        let front = field("Front")
        wait(front)
        front.tap()
        app.typeText("perro")
        shot("editor")
        let back = field("Back")
        back.tap()
        app.typeText("dog")
        app.buttons["Format"].tap()
        wait(app.buttons["Underline"])
        shot("editor-format")
        app.buttons["Bold"].tap()
        app.typeText("!")
        app.buttons["More tools"].tap()
        app.buttons["Edit this field as HTML"].tap()
        sleep(1)
        shot("editor-html")
        XCTAssert(app.webViews.textViews.matching(NSPredicate(format: "value == %@", "dog<b>!</b>")).firstMatch.waitForExistence(timeout: 5))
        app.buttons["More tools"].tap()
        app.buttons["Back to normal editing"].tap()
        app.navigationBars["New note"].buttons["Add"].tap()
        sleep(2)
        shot("editor-added")
    }

    func testAddingMany() {
        launch()
        app.buttons["Add note"].tap()
        wait(app.navigationBars["New note"])
        app.navigationBars["New note"].buttons["More"].tap()
        wait(app.buttons["Add many at once"])
        app.buttons["Add many at once"].tap()
        wait(app.navigationBars["Add many"])
        let list = app.textViews.firstMatch.exists ? app.textViews.firstMatch : app.textFields.firstMatch
        list.tap()
        list.typeText("mesa - table\nsilla - chair\nventana - window")
        wait(button("Add 3"))
        shot("many")
        app.buttons["Done"].firstMatch.tap()
        sleep(1)
        shot("many-list")
        // What is left out or changed by hand stays that way when the text is read again.
        scroll(to: app.buttons["Included"].firstMatch)
        app.buttons["Included"].firstMatch.tap()
        wait(button("Add 2"))
        app.cells.containing(.textField, identifier: nil).element(boundBy: 0).swipeUp()
        app.switches.matching(NSPredicate(format: "label BEGINSWITH 'Swap'")).firstMatch.switches.firstMatch.tap()
        wait(button("Add 2"))
        sleep(1)
        shot("many-swapped")
        app.buttons["Left out"].firstMatch.tap()
        button("Add 3").tap()
        wait(app.staticTexts["3 notes added"])
        shot("many-added")
    }

    /// Needs the internet.
    func testLookingUpAWord() {
        launch()
        app.buttons["Add note"].tap()
        wait(app.navigationBars["New note"])
        let front = field("Front")
        wait(front)
        front.tap()
        app.typeText("ventana")
        app.buttons["Look up"].tap()
        wait(app.navigationBars["Look up"])
        let add = app.cells.buttons["Add"].firstMatch
        wait(add, 40)
        sleep(4)
        shot("lookup")
        add.tap()
        sleep(1)
        shot("lookup-added")
        app.swipeUp()
        sleep(1)
        shot("lookup-more")
        app.navigationBars["Look up"].buttons["Done"].tap()
        sleep(1)
        shot("lookup-done")
    }

    func testHidingPartsOfAPicture() {
        launch()
        app.buttons["Add note"].tap()
        wait(app.navigationBars["New note"])
        app.buttons["Basic"].firstMatch.tap()
        wait(app.buttons["Image Occlusion"])
        app.buttons["Image Occlusion"].tap()
        wait(app.buttons["Choose a picture"])
        shot("occlusion-start")
        app.buttons["Choose a picture"].tap()
        let picture = app.images.matching(NSPredicate(format: "label BEGINSWITH 'Photo,'")).firstMatch
        wait(picture, 30)
        sleep(1)
        picture.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.5)).tap() // the photo picker belongs to the system
        wait(app.navigationBars["Hide parts of a picture"])
        sleep(4)
        let save = app.navigationBars["Hide parts of a picture"].buttons["Save"]
        save.tap()
        wait(app.staticTexts["First draw a box over each part to hide."])
        app.coordinate(withNormalizedOffset: .init(dx: 0.3, dy: 0.55))
            .press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: .init(dx: 0.6, dy: 0.7)))
        sleep(1)
        shot("occlusion-drawn")
        save.tap()
        wait(app.staticTexts["Note added"])
        sleep(1)
        shot("occlusion-saved")
    }

    func testBrowsing() {
        launch()
        open(tab: "Browse")
        sleep(2)
        shot("browse")
        let search = app.searchFields.firstMatch
        wait(search)
        search.tap()
        search.typeText("light\n")
        sleep(1)
        shot("browse-search")
        app.cells.firstMatch.tap()
        sleep(2)
        shot("browse-note")
    }

    // MARK: The other tabs

    func testImportingADeck() {
        app.launchArguments = ["-demo", "-import"]
        app.launch()
        let add = app.buttons["Add to my collection"]
        wait(add, 40)
        sleep(1)
        shot("import")
        app.buttons["Next card"].tap()
        sleep(1)
        shot("import-next")
        add.tap()
        wait(app.buttons["Done"], 20)
        shot("import-done")
        app.buttons["Done"].tap()
        wait(app.navigationBars["Study"])
        scroll(to: app.staticTexts["Rivers"])
        wait(app.staticTexts["Rivers"])
    }

    /// A deck file that somebody taps in the Files app.
    func testOpeningAFile() {
        launch("-file")
        let files = XCUIApplication(bundleIdentifier: "com.apple.DocumentsApp")
        files.launch()
        for step in ["Browse", "On My iPhone", "Yod,", "Rivers"] {
            let place = files.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", step)).firstMatch
            if place.waitForExistence(timeout: 4) { place.tap() }
            sleep(1)
        }
        shot("files")
        wait(app.buttons["Add to my collection"], 20)
        shot("file-opened")
    }

    /// The same screens with the phone on its side.
    func testTurningThePhone() {
        launch("-sideways")
        sleep(2)
        shot("side-home")
        XCTAssert(app.windows.firstMatch.frame.width > app.windows.firstMatch.frame.height, "the app stayed upright")
        button("Continue").tap()
        wait(app.buttons["Show answer"])
        sleep(1)
        shot("side-question")
        app.buttons["Show answer"].tap()
        sleep(1)
        shot("side-answer")
        app.buttons["Close"].firstMatch.tap()
        sleep(1)
        app.buttons["Add note"].tap()
        wait(app.navigationBars["New note"])
        sleep(2)
        shot("side-editor")
        app.navigationBars["New note"].buttons["Close"].tap()
        sleep(1)
        open(tab: "Stats")
        sleep(2)
        shot("side-stats")
    }

    /// Needs the internet.
    func testGettingASeries() {
        launch()
        open(tab: "Discover")
        let search = app.searchFields.firstMatch
        wait(search)
        search.tap()
        search.typeText("maryam\n")
        button("Quran memorisation").tap()
        wait(app.buttons["Get all"])
        sleep(1)
        shot("series")
        app.buttons["Get all"].tap()
        sleep(1)
        shot("series-loading")
        wait(app.buttons["Add to my collection"], 90)
        sleep(1)
        shot("series-inside")
        app.buttons["Add to my collection"].tap()
        wait(app.buttons["Done"], 60)
        shot("series-added")
        app.buttons["Done"].tap()
        open(tab: "Study")
        let deck = app.staticTexts["Quran memorisation by surah"].firstMatch
        scroll(to: deck)
        wait(deck)
        sleep(1)
        shot("series-home")
    }

    /// Needs the internet.
    func testGettingADeck() {
        launch()
        open(tab: "Discover")
        let search = app.searchFields.firstMatch
        wait(search)
        search.tap()
        search.typeText("quran\n")
        sleep(1)
        shot("get-search")
        app.staticTexts["Quran memorisation by surah"].tap()
        wait(app.buttons["Get"].firstMatch)
        shot("get-deck")
        app.buttons["Get"].firstMatch.tap()
        wait(app.buttons["Add to my collection"], 90)
        sleep(1)
        shot("get-look-inside")
        app.buttons["Add to my collection"].tap()
        wait(button("Study "), 60)
        shot("get-done")
        button("Study ").tap()
        wait(app.buttons["Show answer"])
        sleep(1)
        shot("get-studying")
        app.buttons["Show answer"].tap()
        sleep(1)
        shot("get-answer")
    }

    func testGoingBackToABackup() {
        launch()
        openBackups()
        app.buttons["Back up now"].tap()
        wait(app.staticTexts["Backed up"])
        app.navigationBars["Backups"].buttons.firstMatch.tap()
        app.navigationBars["Settings"].buttons["Done"].tap()

        let deck = app.staticTexts["Chemical elements"].firstMatch
        wait(deck)
        deck.press(forDuration: 1.1)
        app.buttons["Delete"].firstMatch.tap()
        wait(app.buttons["Delete deck"])
        shot("backup-delete-deck")
        app.buttons["Delete deck"].firstMatch.tap()
        XCTAssert(deck.waitForNonExistence(timeout: 8))

        openBackups()
        app.buttons.matching(NSPredicate(format: "label CONTAINS '2026' OR label CONTAINS '20'")).element(boundBy: 0).tap()
        wait(app.buttons["Restore this backup"])
        shot("backup-restore")
        app.buttons["Restore this backup"].firstMatch.tap()
        wait(app.staticTexts["Backup restored"], 30)
        app.navigationBars["Backups"].buttons.firstMatch.tap()
        app.navigationBars["Settings"].buttons["Done"].tap()
        wait(deck)
        shot("backup-restored")
    }

    private func openBackups() {
        app.buttons["Settings"].tap()
        wait(app.navigationBars["Settings"])
        scroll(to: app.buttons["Backups"])
        app.buttons["Backups"].tap()
        wait(app.navigationBars["Backups"])
    }

    func testChangingACardsLook() {
        launch()
        app.buttons["Settings"].tap()
        wait(app.navigationBars["Settings"])
        scroll(to: app.buttons["Note types"])
        app.buttons["Note types"].tap()
        button("Word").tap()
        wait(app.navigationBars["Word"])
        shot("type")
        app.buttons["Card 1"].tap()
        sleep(2)
        shot("type-front")
        app.buttons["Back"].firstMatch.tap()
        sleep(1)
        shot("type-back")
    }

    func testStudyingMore() {
        launch()
        app.buttons["More"].tap()
        app.buttons["New filtered deck"].tap()
        sleep(1)
        shot("filtered")
        app.navigationBars.buttons["Create"].firstMatch.tap()
        sleep(2)
        shot("filtered-made")
    }

    func testLookingAhead() {
        launch()
        scroll(to: app.staticTexts["Spanish travel"].firstMatch)
        app.staticTexts["Spanish travel"].firstMatch.press(forDuration: 1.1)
        app.buttons["Options"].firstMatch.tap()
        let look = app.buttons["Look ahead"]
        scroll(to: look)
        wait(look)
        look.tap()
        wait(app.navigationBars["Look ahead"])
        sleep(2)
        shot("outlook")
        app.sliders["New cards a day"].adjust(toNormalizedSliderPosition: 0.6)
        sleep(2)
        shot("outlook-changed")
        app.buttons["Use this plan"].tap()
        wait(app.navigationBars["Spanish travel"])
        shot("outlook-used")
    }

    func testStats() {
        launch()
        open(tab: "Stats")
        sleep(3)
        shot("stats-1")
        for page in 2...6 {
            app.swipeUp(velocity: .slow)
            sleep(1)
            shot("stats-\(page)")
        }
    }

    func testDiscover() {
        launch()
        open(tab: "Discover")
        sleep(2)
        shot("discover")
        app.swipeUp()
        sleep(1)
        shot("discover-more")
        app.swipeDown()
        app.swipeDown()
        let search = app.searchFields.firstMatch
        wait(search)
        search.tap()
        search.typeText("spanish\n")
        sleep(1)
        shot("discover-search")
        app.staticTexts["Spanish driving theory test"].tap()
        sleep(2)
        shot("discover-deck")
    }

    func testSettings() {
        launch()
        app.buttons["Settings"].tap()
        wait(app.navigationBars["Settings"])
        shot("settings")
        for row in ["Answers and gestures", "Card look", "Sound and speech", "Day and card order", "Writing and search", "Note types", "Tags", "Backups", "Check and clean", "About Yod"] {
            let button = app.buttons[row]
            scroll(to: button)
            wait(button)
            button.tap()
            wait(app.navigationBars[row])
            sleep(1)
            shot("settings-\(row)")
            app.navigationBars[row].buttons.firstMatch.tap()
            wait(app.navigationBars["Settings"])
        }
    }

    /// What can be done with chosen cards all at once.
    func testActingOnCards() {
        launch()
        open(tab: "Browse")
        let search = app.searchFields.firstMatch
        wait(search)
        search.tap()
        search.typeText("deck:Arabic::Verbs is:new\n")
        wait(app.staticTexts["4 cards"])
        func act(on rows: Range<Int>, _ path: String..., says text: String) {
            app.buttons["Select"].tap()
            for row in rows { app.cells.element(boundBy: row).tap() }
            wait(app.staticTexts["\(rows.count) selected"])
            for name in ["Actions"] + path {
                wait(app.buttons[name])
                app.buttons[name].tap()
            }
            wait(app.staticTexts[text])
            wait(app.buttons["Select"])
        }
        act(on: 1..<3, "Order of new cards", "Learn these first", says: "2 new cards come first")
        shot("in-line")
        app.buttons["Undo"].tap()
        wait(app.staticTexts["Undone: learn first"])
        act(on: 0..<1, "Flag", "Red", says: "1 card flagged")
        act(on: 0..<3, "Grade now", "Easy", says: "3 cards graded Easy")
        wait(app.staticTexts["1 card"]) // the others are no longer new
        shot("graded")
    }

    func testFindingTwins() {
        launch("-twice")
        app.buttons["Settings"].tap()
        let page = app.buttons["Check and clean"], find = app.buttons["Find notes you have twice"]
        scroll(to: page)
        page.tap()
        wait(find)
        find.tap()
        wait(app.buttons["Show 2 notes"])
        shot("found")
        app.buttons["Show 2 notes"].tap()
        wait(app.staticTexts["2 notes"])
        wait(app.buttons["Remove filter Twice"])
        XCTAssert(button("Japan, Due").exists && button("Japan, New").exists)
        shot("twins")
        button("Japan, New").swipeLeft()
        app.buttons["Delete"].firstMatch.tap()
        wait(app.staticTexts["Delete this note and all its cards?"])
        app.buttons["Delete"].firstMatch.tap()
        wait(app.staticTexts["1 note"])
    }

    /// An account that was not used for years still follows Anki's first scheduler.
    func testUpdatingAnOldCollection() {
        launch("-outdated")
        let ask = app.alerts["Update your collection?"], start = button("Continue")
        wait(ask)
        shot("outdated")
        ask.buttons["Not now"].tap()
        wait(start)
        start.tap()
        wait(ask)
        ask.buttons["Update"].tap()
        wait(app.staticTexts["Your collection is up to date"])
        sleep(1)
        shot("updated")
        start.tap()
        wait(app.buttons["Show answer"])
    }

    /// A switch has to do what it says, not only move.
    func testSwitches() {
        launch("-copied")
        app.buttons["Settings"].tap()
        wait(app.navigationBars["Settings"])
        for (page, names) in [("Answers and gestures", ["Show the next date on each button", "Show how many cards are left"]), ("Writing and search", ["Paste without formatting"])] {
            scroll(to: app.buttons[page])
            app.buttons[page].tap()
            for name in names {
                let row = app.switches[name]
                wait(row)
                let before = row.value as? String
                row.switches.firstMatch.tap()
                XCTAssertNotEqual(row.value as? String, before, "\(name) did not move")
            }
            app.navigationBars[page].buttons.firstMatch.tap()
            wait(app.navigationBars["Settings"])
        }
        app.navigationBars["Settings"].buttons["Done"].tap()

        button("Continue").tap()
        let show = app.buttons["Show answer"]
        wait(show)
        XCTAssertFalse(button("Left today").exists, "it still says how many cards are left")
        show.tap()
        wait(app.buttons["Good"]) // and no longer "Good, next in 10m"
        sleep(1)
        shot("quiet")
        app.buttons["Close"].firstMatch.tap()

        wait(app.buttons["Add note"])
        app.buttons["Add note"].tap()
        let front = app.webViews.textViews["Front"].firstMatch
        wait(front)
        front.tap()
        front.press(forDuration: 1.2)
        wait(app.menuItems["Paste"])
        app.menuItems["Paste"].tap()
        sleep(1)
        app.buttons["More tools"].tap()
        app.buttons["Edit this field as HTML"].tap()
        let html = app.webViews.textViews.matching(NSPredicate(format: "value CONTAINS 'dos'")).firstMatch
        wait(html)
        XCTAssertEqual((html.value as? String)?.replacing("\n", with: ""), "<div>uno</div><div>dos</div>")
        shot("pasted")
    }

    func testDeckActions() {
        launch()
        let deck = app.staticTexts["Spanish travel"].firstMatch
        scroll(to: deck)
        for (action, title) in [("Options", nil), ("Study more", "Study more"), ("Export", "Export")] as [(String, String?)] {
            deck.press(forDuration: 1.1)
            wait(app.buttons[action])
            if action == "Options" { shot("deck-menu") }
            app.buttons[action].firstMatch.tap()
            if let title { wait(app.navigationBars[title]) }
            sleep(2)
            shot("deck-\(action)")
            if action == "Options" { app.swipeUp(); sleep(1); shot("deck-Options-2") }
            app.navigationBars.buttons.firstMatch.tap()
            sleep(1)
        }
    }

    /// Bring a whole collection along from a computer, the way deploy/install.sh does it. Needs one to bring:
    ///
    ///     TEST_RUNNER_YOD_COLLECTION=<folder with collection.anki2 and collection.media> tools/walk.sh testBringingACollection
    func testBringingACollection() throws {
        guard let folder = ProcessInfo.processInfo.environment["YOD_COLLECTION"] else { throw XCTSkip("no collection given") }
        launch("-empty", "-transfer", folder)
        shot("empty")
        XCUIDevice.shared.press(.home)
        sleep(5) // nothing is taken while files may still be arriving
        app.activate()
        wait(app.staticTexts["Your cards are here"], 60)
        shot("arrived")
        app.buttons["Not now"].tap()
        let study = button("Continue")
        wait(study)
        sleep(2)
        shot("home")
        study.tap()
        for number in 1...3 {
            let show = app.buttons["Show answer"]
            wait(show)
            sleep(1)
            shot("question-\(number)")
            show.tap()
            wait(button("Good, next in"))
            sleep(1)
            shot("answer-\(number)")
            button("Good, next in").tap()
        }
        app.buttons["Close"].firstMatch.tap()
        for tab in ["Stats", "Browse"] { // Browse last: its search field folds the other tabs away
            open(tab: tab)
            sleep(4)
            shot(tab.lowercased())
        }
        let search = app.searchFields.firstMatch
        wait(search)
        search.tap()
        search.typeText("kitob")
        sleep(3)
        shot("search")
    }

    /// Needs a throwaway sync server with the account demo/demo:
    ///
    ///     SYNC_USER1=demo:demo SYNC_PORT=27701 python -m anki.syncserver
    ///     TEST_RUNNER_YOD_SYNC_SERVER=http://127.0.0.1:27701 xcodebuild test …
    func testSyncing() throws {
        guard let server = ProcessInfo.processInfo.environment["YOD_SYNC_SERVER"] else { throw XCTSkip("no server given") }
        launch()
        app.buttons["More"].tap()
        app.buttons["Sign in to sync"].tap()
        wait(app.navigationBars["Sign in"])
        app.switches["Use my own sync server"].switches.firstMatch.tap()
        let name = app.textFields["User name"]
        wait(name)
        name.tap()
        name.typeText("demo")
        app.secureTextFields["Password"].tap()
        app.secureTextFields["Password"].typeText("wrong")
        let address = app.textFields["https://sync.example.com"]
        address.tap()
        address.typeText(server)
        app.buttons["Sign in"].firstMatch.tap()
        sleep(2)
        shot("sync-wrong-password")
        app.secureTextFields["Password"].tap()
        app.secureTextFields["Password"].typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 8) + "demo\n")
        // The demo collection is new, so one copy has to take the place of the other. That is never done unasked.
        let answer = app.alerts.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Send' OR label BEGINSWITH 'Keep this phone'")).firstMatch
        wait(answer, 30)
        shot("sync-question")
        answer.tap()
        wait(app.navigationBars["Study"], 30)
        app.buttons["More"].tap()
        wait(app.buttons["Sync now"])
        shot("sync-menu")
        app.buttons["Sync now"].tap()
        sleep(3)
        shot("synced")
        XCTAssertFalse(app.images["exclamationmark.icloud"].exists)
    }

    // MARK: Outside the app

    /// Put the study widget on the Home Screen, then turn a card over and answer it there.
    func testWidget() {
        launch()
        sleep(2)
        XCUIDevice.shared.press(.home)
        let home = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let show = home.buttons["Show answer"]
        if !show.waitForExistence(timeout: 2) {
            home.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.7)).press(forDuration: 2)
            wait(home.buttons["Edit"])
            home.buttons["Edit"].tap()
            wait(home.buttons["Add Widget"])
            home.buttons["Add Widget"].tap()
            let search = home.searchFields.firstMatch
            wait(search)
            search.tap()
            search.typeText("Yod")
            sleep(2)
            shot("widget-search")
            home.cells.matching(NSPredicate(format: "label CONTAINS 'Yod'")).firstMatch.tap()
            sleep(2)
            shot("widget-today")
            for _ in 0..<2 { home.swipeLeft(); sleep(1) }
            shot("widget-choice")
            home.buttons.matching(NSPredicate(format: "label CONTAINS 'Add Widget'")).firstMatch.tap()
            sleep(2)
            if home.buttons["Done"].exists { home.buttons["Done"].tap() }
            sleep(2)
        }
        shot("widget")
        wait(show)
        show.tap()
        sleep(2)
        shot("widget-answer")
        home.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Good'")).firstMatch.tap()
        wait(show)
        sleep(1)
        shot("widget-next")
    }

    /// Text shared from another app becomes a note.
    /// Needs the internet, so it is not among the walks that run on GitHub.
    func testSharing() {
        launch()
        let safari = XCUIApplication(bundleIdentifier: "com.apple.mobilesafari")
        safari.open(URL(string: "https://example.com")!)
        sleep(5)
        shot("safari")
        safari.buttons["More"].firstMatch.tap()
        wait(safari.buttons["Share"].firstMatch)
        safari.buttons["Share"].firstMatch.tap()
        sleep(3)
        shot("share-sheet")
        safari.cells["Yod"].firstMatch.tap()
        let back = safari.textFields["Back"].firstMatch
        wait(back, 30)
        shot("share-form")
        back.tap()
        back.typeText("A page for examples")
        safari.navigationBars["New note"].buttons["Add"].tap()
        sleep(1)
        app.activate()
        wait(app.staticTexts["1 shared note added"], 15)
        shot("share-added")
        open(tab: "Browse")
        wait(app.staticTexts["Example Domain"].firstMatch)
        shot("share-found")
    }

    func testStartingEmpty() {
        launch("-empty", "-welcome")
        sleep(1)
        shot("welcome")
        button("Start").tap()
        sleep(1)
        shot("empty")
    }

    /// Apple's own check of labels, contrast and text sizes, on every main screen.
    func testAccessibility() throws {
        launch()
        var found: [String] = []
        func check(_ screen: String) throws {
            sleep(1)
            // The keyboard and the words it suggests just above are Apple's.
            let keys = app.keyboards.firstMatch, end = keys.exists ? keys.frame.minY - 50 : .infinity
            // Left out: touch sizes, because it takes the bars of a chart for buttons, and text without an element, which it
            // sees under the edge of a bar.
            try app.performAccessibilityAudit(for: [.contrast, .dynamicType, .sufficientElementDescription, .textClipped]) { issue in
                let frame = issue.element?.frame ?? .zero
                if frame.minY < end { found.append("\(screen): \(issue.compactDescription), \(issue.element?.label ?? "?") \(frame)") }
                return true
            }
        }
        try check("Study")
        button("Continue").tap()
        wait(app.buttons["Show answer"])
        try check("Question")
        app.buttons["Show answer"].tap()
        try check("Answer")
        app.buttons["Close"].firstMatch.tap()
        wait(app.navigationBars["Study"])
        app.buttons["Add note"].tap()
        wait(app.navigationBars["New note"])
        try check("New note")
        app.navigationBars["New note"].buttons.firstMatch.tap()
        for tab in ["Discover", "Stats"] {
            open(tab: tab)
            sleep(2)
            try check(tab)
            if tab == "Stats" { for n in 2...5 { app.swipeUp(); try check("Stats \(n)") } }
        }
        launch()
        app.buttons["Settings"].tap()
        wait(app.navigationBars["Settings"])
        try check("Settings")
        for row in ["Answers and gestures", "Card look", "Sound and speech"] {
            app.buttons[row].tap()
            wait(app.navigationBars[row])
            try check(row)
            app.navigationBars[row].buttons.firstMatch.tap()
            wait(app.navigationBars["Settings"])
        }
        app.navigationBars["Settings"].buttons["Done"].tap()
        open(tab: "Browse")
        sleep(2)
        try check("Browse")
        XCTAssertEqual(found, [])
    }

    func testDark() {
        launch("-dark") // the app's own setting, because some simulators ignore the system's
        shot("dark-home")
        button("Continue").tap()
        wait(app.buttons["Show answer"])
        app.buttons["Show answer"].tap()
        sleep(1)
        shot("dark-answer")
        app.buttons["Close"].firstMatch.tap()
        wait(app.navigationBars["Study"])
        open(tab: "Stats")
        sleep(3)
        shot("dark-stats")
        open(tab: "Discover")
        sleep(2)
        shot("dark-discover")
        open(tab: "Browse")
        sleep(2)
        shot("dark-browse")
    }
}
