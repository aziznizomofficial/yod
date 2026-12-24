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

    /// In the list of decks that comes up from below.
    private func pick(deck name: String) {
        let search = app.searchFields["Find or create a deck"]
        wait(search)
        search.tap()
        search.typeText(name)
        wait(app.buttons[name].firstMatch)
        app.buttons[name].firstMatch.tap()
        sleep(1)
    }

    /// Scroll down until it can be tapped, which at a large text size may take a while.
    private func scroll(to element: XCUIElement) {
        // At the very edge of the screen a tap belongs to iOS.
        for _ in 0..<8 where !(element.exists && element.isHittable && element.frame.maxY < app.frame.maxY - 40) { app.swipeUp(velocity: .slow) }
    }

    private func wait(_ element: XCUIElement, _ seconds: Double = 20, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssert(element.waitForExistence(timeout: seconds), "missing: \(element)", file: file, line: line)
    }

    /// Pull down the sheet in front, which closes it unless there is something to lose.
    private func pullDown() {
        app.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.1)).press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.95)))
        sleep(1)
    }

    /// Leave a sheet with something unsaved, but take it back when Yod asks.
    private func hesitate(at sheet: XCUIElement, _ discard: String, line: UInt = #line) {
        pullDown()
        XCTAssert(sheet.exists, "a pull closed the sheet", line: line)
        sheet.buttons["Cancel"].tap()
        wait(app.buttons[discard], line: line)
        sleep(1)
        shot("asks-first")
        app.coordinate(withNormalizedOffset: .init(dx: 0.9, dy: 0.6)).tap()
        XCTAssert(app.buttons[discard].waitForNonExistence(timeout: 5), "still asking", line: line)
        XCTAssert(sheet.exists, "the sheet is gone", line: line)
    }

    /// Tap the words of a row, not its value. On an iPad the sheet is narrower than the screen.
    private func tapStart(of row: XCUIElement) {
        let edge = app.navigationBars.allElementsBoundByIndex.last?.frame.minX ?? 0
        app.coordinate(withNormalizedOffset: .zero).withOffset(.init(dx: edge + 90, dy: row.frame.midY)).tap()
    }

    /// The search field of Browse, which on an iPad hides behind a button.
    private func openSearch() -> XCUIElement {
        let field = app.searchFields.firstMatch
        if !field.waitForExistence(timeout: 3) { app.navigationBars["Browse"].buttons["Search"].tap() }
        wait(field)
        field.tap()
        return field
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
        let written = app.webViews.descendants(matching: .any).matching(NSPredicate(format: "label == 'perro' OR value == 'perro'")).firstMatch
        wait(written) // a slow machine takes a moment to write it
        endWebPages()
        shot("memory-note")
        XCTAssert(written.exists, "the note being written is gone")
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

    /// The day before, a notification comes, a quiet one if nobody was asked. On the last day the home screen says it.
    func testRunningOut() {
        launch("-expires", "\(86_400 + 40)")
        XCTAssertFalse(app.staticTexts["Yod opens until"].exists)
        XCUIDevice.shared.press(.home)
        let home = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let notice = home.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'needs a fresh copy by tomorrow'")).firstMatch
        if !notice.waitForExistence(timeout: 50) { // a quiet one shows itself only in the list, among the older ones
            home.coordinate(withNormalizedOffset: .init(dx: 0.3, dy: 0)).press(forDuration: 0.1, thenDragTo: home.coordinate(withNormalizedOffset: .init(dx: 0.3, dy: 0.9)))
            sleep(1)
            home.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.7)).press(forDuration: 0.05, thenDragTo: home.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.3)))
        }
        wait(notice)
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

        // A script on a card may ask something, and say something.
        page.buttons["Count"].tap()
        wait(app.alerts.staticTexts["Count the letters?"])
        app.alerts.buttons["OK"].tap()
        wait(app.alerts.staticTexts["How many?"])
        app.alerts.textFields.firstMatch.typeText("8")
        shot("card-asks")
        app.alerts.buttons["OK"].tap()
        wait(app.alerts.staticTexts["You wrote 78"])
        app.alerts.buttons["OK"].tap()
        XCTAssert(app.alerts.firstMatch.waitForNonExistence(timeout: 5))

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

    /// Two buttons, swipes that do something else, larger cards, dark colours, new cards first: a session follows the settings.
    func testStudyingMyWay() {
        launch()
        let settings = app.navigationBars["Settings"]
        app.buttons["Settings"].tap()
        wait(settings)
        func on(_ page: String, _ work: () -> Void) {
            scroll(to: app.buttons[page])
            app.buttons[page].tap()
            wait(app.navigationBars[page])
            work()
            app.navigationBars[page].buttons.firstMatch.tap()
            wait(settings)
        }
        func choose(_ row: String, _ value: String) {
            scroll(to: button(row))
            button(row).tap()
            wait(app.buttons[value].firstMatch)
            app.buttons[value].firstMatch.tap()
            sleep(1)
            XCTAssertEqual(button(row).label, "\(row), \(value)")
        }
        func flip(_ names: String...) {
            for name in names {
                let row = app.switches[name]
                scroll(to: row)
                let before = row.value as? String
                row.switches.firstMatch.tap()
                XCTAssertNotEqual(row.value as? String, before, "\(name) did not move")
            }
        }
        on("Answers and gestures") {
            choose("Answer buttons", "Again and Good")
            choose("Swipe left", "Suspend card")
            choose("Swipe right", "Easy")
            flip("Keep the screen on while studying")
            shot("my-gestures")
        }
        on("Card look") {
            sleep(1)
            app.sliders.firstMatch.adjust(toNormalizedSliderPosition: 0.75)
            sleep(1)
            shot("my-look")
            flip("Nicer look for plain cards", "Nicer look for plain cards")
        }
        on("Sound and speech") {
            flip("Play sound in silent mode", "Read aloud cards that have no sound")
            app.sliders.firstMatch.adjust(toNormalizedSliderPosition: 0.9)
            shot("my-sound")
        }
        on("Day and card order") {
            choose("The next day starts at", "05:00")
            choose("New cards", "Before reviews")
            shot("my-order")
        }
        choose("Appearance", "Dark")
        flip("Vibration")
        shot("my-settings")
        settings.buttons["Done"].tap()
        button("Continue").tap()
        let show = app.buttons["Show answer"], good = button("Good, next in")
        wait(show)
        shot("my-question")
        show.tap()
        wait(good)
        XCTAssertFalse(button("Hard, next in").exists || button("Easy, next in").exists)
        sleep(1)
        shot("my-answer")
        XCTAssertEqual(app.webViews.staticTexts["girl"].frame.midX, app.frame.midX, accuracy: 4, "large cards are not in the middle")
        app.webViews.firstMatch.swipeLeft(velocity: .fast)
        wait(app.staticTexts["Card suspended"])
        wait(show)
        show.tap()
        wait(good)
        app.webViews.firstMatch.swipeRight(velocity: .fast)
        wait(show)
        button("Left today").tap()
        wait(app.staticTexts["9 new"]) // one put away, one answered
        shot("my-session")
    }

    /// Larger or smaller, the text of a card has to break into lines that fit the screen, and so does a picture.
    func testSizesOfCards() {
        launch("-special")
        let show = app.buttons["Show answer"]
        for (name, position, size) in [("small", 0.0, "Size, 60%"), ("large", 1.0, "Size, 240%")] {
            app.buttons["Settings"].tap()
            scroll(to: app.buttons["Card look"])
            app.buttons["Card look"].tap()
            wait(app.sliders.firstMatch)
            for _ in 0..<3 where !app.staticTexts[size].exists { // a finger may miss the knob
                app.sliders.firstMatch.adjust(toNormalizedSliderPosition: position)
                sleep(1)
            }
            XCTAssert(app.staticTexts[size].exists, "the size is not \(size)")
            shot("look-\(name)")
            app.navigationBars["Card look"].buttons.firstMatch.tap()
            wait(app.navigationBars["Settings"])
            app.navigationBars["Settings"].buttons["Done"].tap()
            button("Medicine").tap()
            wait(show)
            sleep(1)
            shot("question-\(name)")
            func check(_ line: UInt = #line) {
                for part in app.webViews.staticTexts.allElementsBoundByIndex + app.webViews.images.allElementsBoundByIndex {
                    XCTAssert(part.frame.minX >= 0 && part.frame.maxX <= app.frame.maxX, "\(part) does not fit", line: line)
                }
            }
            check()
            show.tap()
            wait(button("Good, next in"))
            sleep(1)
            shot("answer-\(name)")
            check()
            for (way, side) in [(UIDeviceOrientation.landscapeLeft, "sideways"), (.portrait, "upright")] {
                XCUIDevice.shared.orientation = way
                sleep(2)
                shot("\(side)-\(name)")
                XCTAssertEqual(app.windows.firstMatch.frame.width > app.windows.firstMatch.frame.height, side == "sideways", "the phone did not turn")
                check()
            }
            button("Good, next in").tap()
            sleep(1)
            app.buttons["Close"].firstMatch.tap()
            wait(app.navigationBars["Study"])
        }
        // A template that is a whole web page brings a size of its own. The one chosen in Yod counts.
        let deck = app.staticTexts["Special cards"].firstMatch, text = app.webViews.staticTexts["The usual name in examples"]
        scroll(to: deck)
        deck.tap()
        wait(text)
        sleep(1)
        XCTAssertGreaterThan(text.frame.height, 100, "the front has a size of its own")
        show.tap()
        wait(button("Good, next in"))
        sleep(1)
        shot("own-viewport")
        XCTAssertGreaterThan(text.frame.height, 100, "the back has a size of its own")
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

    /// One card with a value that cannot be. The app opens all the same, says what helps, and that does help.
    func testOneSenselessCard() {
        launch("-senseless")
        wait(app.staticTexts["Some of the cards cannot be read. “Check the database” in Settings repairs that."])
        shot("senseless")
        app.buttons["Settings"].firstMatch.tap()
        scroll(to: app.buttons["Check and clean"])
        app.buttons["Check and clean"].tap()
        button("Check the database").tap()
        sleep(3)
        shot("senseless-repaired")
        app.navigationBars.buttons.firstMatch.tap()
        app.buttons["Done"].firstMatch.tap()
        open(tab: "Stats")
        wait(app.staticTexts["Every day"])
        XCTAssertFalse(app.staticTexts["Some of the cards cannot be read. “Check the database” in Settings repairs that."].exists)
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

    /// The editor says when a note is there already, and shows it without losing the new one.
    func testWritingTheSameNoteAgain() {
        launch()
        app.buttons["Add note"].tap()
        wait(field("Front"))
        field("Front").tap()
        app.typeText("Japan")
        let link = app.webViews.buttons["Show it"]
        wait(link)
        shot("known")
        link.tap()
        let other = app.navigationBars["Edit note"]
        wait(other)
        wait(app.webViews.staticTexts["Tokyo"])
        sleep(1)
        shot("other")
        let front = app.webViews.textViews.matching(NSPredicate(format: "label == 'Front'")).allElementsBoundByIndex.first { $0.isHittable }
        front?.tap()
        app.typeText(", the country")
        other.buttons["Save"].tap()
        wait(app.navigationBars["New note"])
        sleep(2)
        XCTAssertFalse(link.exists, "the other note says something else now")
        XCTAssert(app.webViews.staticTexts["Japan"].exists || field("Front").value as? String == "Japan", "the new note is gone")
        shot("changed")
    }

    /// A reminder needs a permission, and the number on the icon follows the cards that are due.
    func testReminding() {
        launch()
        app.buttons["Settings"].tap()
        wait(app.navigationBars["Settings"])
        let home = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        for name in ["Remind me every day", "Show due cards on the app icon"] {
            let row = app.switches[name]
            scroll(to: row)
            if row.value as? String == "1" { row.switches.firstMatch.tap(); sleep(1) } // allowed by an earlier walk
            XCTAssertEqual(row.value as? String, "0", name)
            row.switches.firstMatch.tap()
            let allow = home.alerts.buttons["Allow"]
            if allow.waitForExistence(timeout: 3) { allow.tap() }
            sleep(1)
            XCTAssertEqual(row.value as? String, "1", name)
        }
        wait(app.datePickers.firstMatch)
        shot("reminder")
        app.navigationBars["Settings"].buttons["Done"].tap()
        XCUIDevice.shared.press(.home)
        sleep(2)
        wait(home.icons.matching(NSPredicate(format: "label == 'Yod' AND value CONTAINS 'new items'")).firstMatch)
        shot("icon")
    }

    /// The tools above the keyboard, and what can be done with a note that is already there.
    func testToolsOfTheEditor() {
        launch()
        app.buttons["Add note"].tap()
        let new = app.navigationBars["New note"], front = field("Front")
        wait(front)
        front.tap()
        func more(_ name: String) {
            app.buttons["More tools"].tap()
            wait(app.buttons[name])
            app.buttons[name].tap()
        }
        /// What the field in use holds, as HTML.
        func holds(_ text: String, line: UInt = #line) {
            more("Edit this field as HTML")
            let match = app.webViews.textViews.matching(NSPredicate(format: "value LIKE %@", text)).firstMatch
            wait(match, 10, line: line)
            more("Back to normal editing")
            sleep(1)
        }
        app.typeText("area ")
        more("Formula")
        app.typeText("r^2")
        holds("area ?(r^2?)")
        shot("formula")
        new.buttons["More"].tap()
        app.buttons["Clear"].tap()
        front.tap()
        app.typeText("hello")
        app.buttons["Speak the text"].tap()
        wait(app.navigationBars["Speak the text"])
        wait(app.buttons["Insert"])
        shot("speech")
        app.buttons["Listen"].tap()
        sleep(2)
        app.buttons["Insert"].tap()
        wait(new)
        sleep(1)
        holds("hello[sound:speech-*.m4a]")

        field("Back").tap()
        more("Draw")
        wait(app.navigationBars["Draw"])
        sleep(1)
        app.coordinate(withNormalizedOffset: .init(dx: 0.3, dy: 0.3)).press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: .init(dx: 0.7, dy: 0.5)))
        shot("drawing")
        hesitate(at: app.navigationBars["Draw"], "Discard drawing")
        app.buttons["Use it"].tap()
        wait(new)
        sleep(1)
        holds("<img src=\"picture-*.png\">")
        new.buttons["Preview"].tap()
        wait(app.navigationBars["Card 1"])
        app.buttons["Front"].tap()
        sleep(1)
        shot("preview-front")
        app.buttons["Back"].firstMatch.tap()
        sleep(1)
        shot("preview-back")
        app.navigationBars["Card 1"].buttons["Close"].tap()
        new.buttons["Add"].tap()
        sleep(1)

        app.buttons["Basic"].firstMatch.tap()
        wait(app.buttons["Cloze"])
        app.buttons["Cloze"].tap()
        wait(field("Text"))
        field("Text").tap()
        app.typeText("Lima is in Peru")
        app.webViews.textViews["Text"].firstMatch.coordinate(withNormalizedOffset: .init(dx: 0.03, dy: 0.5)).doubleTap() // chooses "Lima"
        sleep(1)
        app.buttons["New gap"].tap()
        sleep(1)
        shot("gap")
        holds("{{c1::Lima}} is in Peru")
        new.buttons["Add"].tap()
        sleep(1)
        shot("added")

        new.buttons["More"].tap()
        wait(app.buttons["Added just now"])
        app.buttons["Added just now"].tap()
        wait(button("hello"))
        button("hello").tap()
        let edit = app.navigationBars["Edit note"]
        wait(edit)
        sleep(1)
        edit.buttons["More"].tap()
        app.buttons["Card info"].tap()
        wait(app.navigationBars["Card info"])
        shot("info")
        app.navigationBars["Card info"].buttons.firstMatch.tap()
        field("Front").tap()
        app.typeText("!")
        edit.buttons["Close"].tap()
        wait(app.buttons["Discard changes"])
        shot("discard")
        app.buttons["Discard changes"].tap()
        wait(new)
        new.buttons["More"].tap()
        app.buttons["Added just now"].tap()
        button("hello").tap()
        wait(edit)
        sleep(1)
        edit.buttons["More"].tap()
        app.buttons["Delete note"].tap()
        wait(app.staticTexts["Delete this note and its card?"])
        app.buttons["Delete note"].firstMatch.tap()
        wait(app.staticTexts["Note deleted"])
        shot("deleted")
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
        hesitate(at: app.navigationBars["Add many"], "Discard notes")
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

    func testAddingPictures() {
        app.resetAuthorizationStatus(for: .camera)
        launch()
        app.buttons["Add note"].tap()
        let new = app.navigationBars["New note"]
        wait(field("Front"))
        field("Front").tap()
        app.buttons["Photo"].tap()
        let photo = app.images.matching(NSPredicate(format: "label BEGINSWITH 'Photo,'")).firstMatch
        wait(photo, 30)
        sleep(1)
        photo.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.5)).tap() // the photo picker belongs to the system
        wait(new)
        wait(app.webViews.images.firstMatch)
        sleep(1)
        shot("picture")

        // Never allow the camera here: a simulator can use the one of the Mac.
        app.buttons["Camera"].tap()
        let refuse = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["Don’t Allow"]
        wait(refuse)
        refuse.tap()
        wait(app.staticTexts["Allow the camera in Settings › Apps › Yod."])
        shot("no-camera")
        new.buttons["Add"].tap()
        wait(app.staticTexts["Note added"])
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

        // One more box in the finished note makes one more card.
        app.navigationBars["New note"].buttons["Close"].tap()
        open(tab: "Browse")
        wait(app.cells.firstMatch)
        sleep(1)
        app.cells.firstMatch.tap()
        wait(app.buttons["Edit the picture"])
        shot("occlusion-note")
        let picturePage = app.navigationBars["Hide parts of a picture"]
        app.buttons["Edit the picture"].tap()
        wait(picturePage)
        sleep(4)
        button("Rectangle").tap()
        picturePage.buttons["Cancel"].tap() // choosing a tool changes nothing
        XCTAssert(picturePage.waitForNonExistence(timeout: 5))
        app.buttons["Edit the picture"].tap()
        wait(picturePage)
        sleep(4)
        button("Rectangle").tap()
        app.coordinate(withNormalizedOffset: .init(dx: 0.65, dy: 0.55))
            .press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: .init(dx: 0.9, dy: 0.75)))
        sleep(1)
        shot("occlusion-more")
        hesitate(at: picturePage, "Discard changes")
        save.tap()
        wait(app.navigationBars["Browse"])
        wait(app.staticTexts["Picture, part 1"])
        wait(app.staticTexts["Picture, part 2"])
        shot("occlusion-both")
    }

    func testBrowsing() {
        launch()
        open(tab: "Browse")
        sleep(2)
        shot("browse")
        openSearch().typeText("light\n")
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
        app.buttons["Previous card"].tap()
        XCTAssertFalse(app.buttons["Previous card"].isEnabled)
        add.tap()
        wait(app.buttons["Done"], 20)
        shot("import-done")
        app.buttons["Show the notes"].tap()
        wait(app.buttons["Remove filter Just imported"])
        sleep(1)
        shot("import-notes")
        open(tab: "Study")
        wait(app.navigationBars["Study"])
        scroll(to: app.staticTexts["Rivers"])
        wait(app.staticTexts["Rivers"])
    }

    /// A deck file that somebody taps in the Files app.
    /// A table from another app: how it is split, where its columns go, and what happens to a word that is there already.
    func testImportingText() {
        app.launchArguments = ["-demo", "-table"]
        app.launch()
        wait(app.navigationBars["Words"], 40)
        let word = app.staticTexts["perro"]
        wait(word)
        shot("table")
        func choose(_ row: String, _ value: String, line: UInt = #line) {
            scroll(to: button(row))
            button(row).tap()
            wait(app.buttons[value].firstMatch, line: line)
            app.buttons[value].firstMatch.tap()
            sleep(1)
        }
        choose("Columns are separated by", "Comma")
        wait(app.staticTexts["perro;dog;animals"])
        choose("Columns are separated by", "Semicolon")
        wait(word)
        scroll(to: app.switches["Contains HTML"])
        app.switches["Contains HTML"].switches.firstMatch.tap()
        app.swipeDown() // at the top already, this would close a sheet that has nothing to lose
        wait(app.staticTexts["<b>dog</b>"])
        shot("table-html")
        scroll(to: button("Deck"))
        button("Deck").tap()
        pick(deck: "Spanish travel")
        choose("From a column", "3: animals")
        choose("If the note exists", "Keep mine")
        shot("table-set")
        app.buttons["Add notes"].tap()
        wait(app.staticTexts["2 cards added"])
        shot("table-added")
        app.buttons["Show the notes"].tap()
        wait(app.staticTexts["2 cards"])
        sleep(1)
        shot("table-notes")
    }

    /// Every kind of file can be made and handed to another app, and the collection stays open.
    func testExporting() {
        launch()
        app.buttons["Settings"].tap()
        wait(app.navigationBars["Settings"])
        scroll(to: app.buttons["Export"])
        app.buttons["Export"].tap()
        wait(app.navigationBars["Export"])
        for (format, row) in [("Whole collection (.colpkg)", "For older versions of Anki"), ("Deck (.apkg)", "My learning progress"), ("Notes as text", "Tags"), ("Cards as text", "HTML and media links")] {
            if format != "Whole collection (.colpkg)" {
                button("Format").tap()
                wait(app.buttons[format])
                app.buttons[format].tap()
            }
            let option = app.switches[row]
            wait(option)
            let before = option.value as? String
            option.switches.firstMatch.tap()
            XCTAssertNotEqual(option.value as? String, before, "\(row) did not move")
            if format == "Deck (.apkg)" {
                button("Deck, ").tap()
                pick(deck: "Spanish travel")
            }
            shot("export-\(format.prefix(4))")
            app.buttons.matching(NSPredicate(format: "label == 'Export'")).allElementsBoundByIndex.first { $0.isHittable }?.tap()
            wait(app.otherElements["ActivityListView"])
            sleep(1)
            shot("shared-\(format.prefix(4))")
            app.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.3)).tap() // beside the sheet
            sleep(1)
        }
    }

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

    /// A link to a deck on GitHub, as it is in the address bar. And what comes of links that lead nowhere.
    func testOpeningALink() {
        launch()
        open(tab: "Discover")
        func get(_ link: String) {
            app.navigationBars["Discover"].buttons["Open"].tap()
            app.buttons["Open a link"].tap()
            let field = app.alerts.textFields.firstMatch
            wait(field)
            field.typeText(link)
            app.alerts.buttons["Get"].tap()
        }
        get("what is this")
        wait(app.staticTexts["That is not a web address."])
        sleep(5)
        get("example.com/words.apkg")
        sleep(4)
        shot("nothing-there")
        sleep(3)
        get("github.com/silicq/ordkort/blob/main/public/anki/ordkort-norsk-en-colors.apkg")
        wait(app.buttons["Add to my collection"], 40)
        sleep(1)
        shot("linked-deck")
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

    /// Decks that only AnkiWeb has, from its own pages into the collection. Needs the internet.
    func testGettingADeckFromAnkiWeb() throws {
        launch()
        open(tab: "Discover")
        let search = app.searchFields.firstMatch
        wait(search)
        search.tap()
        search.typeText("basic uzbek words\n")
        wait(app.navigationBars["AnkiWeb"])
        let deck = app.webViews.links["Basic Uzbek words"].firstMatch
        let limit = app.webViews.staticTexts.matching(NSPredicate(format: "label CONTAINS 'log in to perform more searches'")).firstMatch
        for _ in 0..<40 where !deck.exists && !limit.exists { sleep(1) }
        if limit.exists { throw XCTSkip("AnkiWeb wants an account after many searches from one place.") }
        wait(deck)
        sleep(1)
        shot("ankiweb-search")
        deck.tap()
        let download = app.webViews.buttons["Download"].firstMatch
        wait(download, 40)
        scroll(to: download)
        shot("ankiweb-deck")
        app.buttons["Open in Safari"].tap()
        XCTAssert(XCUIApplication(bundleIdentifier: "com.apple.mobilesafari").wait(for: .runningForeground, timeout: 15), "Safari did not open")
        app.activate()
        wait(download)
        download.tap()
        wait(app.buttons["Add to my collection"], 90)
        sleep(1)
        shot("ankiweb-import")
        app.buttons["Add to my collection"].tap()
        wait(button("Study "), 60)
        button("Study ").tap()
        wait(app.buttons["Show answer"])
        sleep(1)
        shot("ankiweb-studying")
    }

    /// A deck in the Files app, chosen from within Yod.
    func testChoosingAFile() {
        launch("-file")
        open(tab: "Discover")
        app.buttons["Open"].firstMatch.tap()
        wait(app.buttons["Open a file"])
        app.buttons["Open a file"].tap()
        sleep(4)
        app.coordinate(withNormalizedOffset: .init(dx: 0.695, dy: 0.945)).tap() // Browse. The name also belongs to Yod's own tab, below the picker.
        sleep(2)
        shot("choose-browse")
        for step in ["On My iPhone", "Yod,", "Rivers"] {
            let place = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", step)).firstMatch
            if place.waitForExistence(timeout: 4) { place.tap() }
            sleep(1)
        }
        shot("choose-file")
        if app.navigationBars.buttons["Open"].exists { app.navigationBars.buttons["Open"].tap() }
        wait(app.buttons["Add to my collection"], 20)
        shot("chosen-file")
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
        openSearch().typeText("deck:Arabic::Verbs is:new\n")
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

    func testSortingAndFiltering() {
        launch()
        open(tab: "Browse")
        wait(app.staticTexts["190 cards"])
        let bar = app.navigationBars["Browse"], first = app.cells.firstMatch.buttons.firstMatch
        func sort(_ choice: String) {
            bar.buttons["Sort"].tap()
            wait(app.buttons[choice])
            if choice == "Alphabetical" { shot("sort-menu") }
            app.buttons[choice].tap()
            sleep(1)
        }
        func filter(_ choices: String...) {
            bar.buttons["Filter"].tap()
            wait(app.navigationBars["Filter"])
            for choice in choices {
                scroll(to: app.buttons[choice])
                app.buttons[choice].tap()
            }
            app.navigationBars["Filter"].buttons["Done"].tap()
        }

        sort("Alphabetical")
        XCTAssert(first.label.hasPrefix("Ac,"), first.label)
        sort("Reverse order")
        XCTAssertFalse(first.label.hasPrefix("Ac,"), first.label)
        sort("Times forgotten")
        XCTAssert(first.label.contains("Forgotten "), first.label)
        shot("times-forgotten")
        sort("Interval")
        shot("interval")
        sort("Deck")
        shot("deck")
        sort("One row per note")
        wait(app.staticTexts.matching(NSPredicate(format: "label ENDSWITH ' notes'")).firstMatch)
        shot("notes")
        sort("One row per note")
        wait(app.staticTexts["190 cards"])

        bar.buttons["Select"].tap()
        bar.buttons["Select all"].tap()
        wait(app.staticTexts["190 selected"])
        bar.buttons["Select none"].tap()
        wait(app.staticTexts["0 selected"])
        XCTAssertFalse(bar.buttons["Actions"].isEnabled)
        bar.buttons["Done"].tap()

        filter("New", "Arabic › First words")
        wait(app.staticTexts["7 cards"])
        shot("filtered")
        app.buttons["Remove filter New"].tap()
        wait(app.staticTexts.matching(NSPredicate(format: "label ENDSWITH ' cards' AND label != '7 cards'")).firstMatch)
        app.buttons["Remove filter First words"].tap()
        wait(app.staticTexts["190 cards"])
        filter("Buried")
        wait(app.staticTexts["0 cards"])
        wait(app.staticTexts["Nothing matches this filter."])
        shot("no-buried")
        bar.buttons["Filter"].tap()
        wait(app.navigationBars["Filter"])
        app.navigationBars["Filter"].buttons["Clear"].tap()
        app.navigationBars["Filter"].buttons["Done"].tap()
        wait(app.staticTexts["190 cards"])
    }

    /// Everything in the menu of the study screen.
    func testActingOnACard() {
        launch("-open", "yod://study")
        let show = app.buttons["Show answer"], page = app.webViews.firstMatch
        wait(show)
        func card() -> String { page.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator: " ") }
        func menu(_ path: String...) {
            wait(show)
            sleep(1)
            app.buttons["More"].firstMatch.tap()
            for name in path {
                wait(app.buttons[name])
                app.buttons[name].tap()
            }
        }
        /// Do something that puts the card away, and take it back.
        func putAway(_ path: String..., line: UInt = #line) {
            wait(show, line: line)
            sleep(1)
            let before = card()
            app.buttons["More"].firstMatch.tap()
            for name in path {
                wait(app.buttons[name], line: line)
                app.buttons[name].tap()
            }
            if path == ["Change due date…"] { app.navigationBars["Due date"].buttons["Set"].tap() }
            if path == ["Delete note"] {
                wait(app.staticTexts["Delete this note and all its cards?"], line: line)
                app.buttons["Delete note"].firstMatch.tap()
            }
            sleep(2)
            XCTAssertNotEqual(card(), before, "the card is still there", line: line)
            app.buttons["Undo"].firstMatch.tap()
            sleep(2)
            XCTAssertEqual(card(), before, "the card did not come back", line: line)
        }
        menu("Mark")
        wait(app.images["Marked"])
        menu("Flag", "Green")
        wait(app.images["Green flag"])
        shot("marked")
        menu("Unmark")
        XCTAssert(app.images["Marked"].waitForNonExistence(timeout: 5))
        menu("Flag", "No flag")
        XCTAssert(app.images["Green flag"].waitForNonExistence(timeout: 5))

        putAway("Bury until tomorrow", "This card")
        putAway("Bury until tomorrow", "Whole note")
        putAway("Suspend", "This card")
        putAway("Suspend", "Whole note")
        putAway("Change due date…")
        putAway("Delete note")

        menu("Write on the card")
        wait(app.buttons["Undo stroke"])
        for y in [0.35, 0.55] {
            app.coordinate(withNormalizedOffset: .init(dx: 0.2, dy: y)).press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: .init(dx: 0.7, dy: y + 0.05)))
        }
        sleep(1)
        shot("two-strokes")
        app.buttons["Undo stroke"].tap()
        sleep(1)
        shot("one-stroke")
        app.buttons["Clear"].tap()
        sleep(1)
        shot("no-stroke")
        menu("Put the pen away")
        XCTAssert(app.buttons["Undo stroke"].waitForNonExistence(timeout: 5))

        menu("Edit")
        wait(app.navigationBars["Edit note"])
        app.navigationBars["Edit note"].buttons["Save"].tap()
        menu("Deck options")
        wait(app.navigationBars.buttons["Cancel"].firstMatch)
        app.navigationBars.buttons["Cancel"].firstMatch.tap()
        show.tap()
        wait(button("Good, next in"))
    }

    /// Files that no card uses, files that are missing, and cards with nothing on them.
    func testCheckingAndCleaning() {
        launch("-special")
        func check() {
            if app.navigationBars["Browse"].exists {
                app.buttons["Close"].firstMatch.tap() // the search
                open(tab: "Study")
            }
            wait(app.buttons["Settings"])
            app.buttons["Settings"].tap()
            wait(app.navigationBars["Settings"])
            scroll(to: app.buttons["Check and clean"])
            app.buttons["Check and clean"].tap()
            wait(app.navigationBars["Check and clean"])
        }
        func leave() {
            app.navigationBars["Check and clean"].buttons.firstMatch.tap()
            app.navigationBars["Settings"].buttons["Done"].tap()
        }
        /// Replace the first field of a note by some HTML.
        func rewrite(_ note: String, _ html: String) {
            if !app.navigationBars["Browse"].exists { open(tab: "Browse") }
            let search = app.searchFields.firstMatch
            wait(search)
            search.tap()
            if app.buttons["Clear text"].exists { app.buttons["Clear text"].tap() }
            search.typeText(note + "\n")
            sleep(1)
            app.cells.firstMatch.tap()
            let editor = app.navigationBars["Edit note"], field = app.webViews.textViews.firstMatch
            wait(editor)
            wait(field)
            field.tap()
            app.buttons["More tools"].tap()
            app.buttons["Edit this field as HTML"].tap()
            sleep(1)
            app.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 110) + html)
            editor.buttons["Save"].tap() // at once: the last letters may still be on their way
            XCTAssert(editor.waitForNonExistence(timeout: 10))
        }
        check()
        app.buttons["Check the database"].tap()
        wait(app.staticTexts["Added last review time to 154 cards."]) // the made-up reviews have a gap there
        app.buttons["Check the database"].tap()
        wait(app.staticTexts["Everything is in order."])
        app.buttons["Check pictures and sound"].tap()
        wait(app.staticTexts["Every file is used and none is missing."])
        app.buttons["Find empty cards"].tap()
        wait(app.staticTexts["There are none."])
        leave()

        rewrite("tone.wav", "<img src=gone.png>")
        rewrite("ventricle", "{{c1::Blood}} leaves the heart")
        app.searchFields.firstMatch.tap()
        app.buttons["Clear text"].tap()
        app.searchFields.firstMatch.typeText("\"leaves the heart\"\n")
        wait(app.cells.containing(NSPredicate(format: "label CONTAINS 'leaves the heart'")).firstMatch)
        shot("saved-at-once")
        check()
        app.buttons["Check pictures and sound"].tap()
        wait(app.staticTexts["1 file no card uses"])
        wait(app.staticTexts["1 missing file"])
        shot("media")
        app.buttons["Tag their notes “missing-media”"].tap()
        wait(app.staticTexts["1 note tagged"])
        app.buttons["Move them to the bin"].tap()
        wait(app.staticTexts["1 file moved to the bin"])
        app.buttons["Bring back files from the bin"].tap()
        wait(app.staticTexts["Files are back"])
        wait(app.buttons["Move them to the bin"])
        app.buttons["Move them to the bin"].tap()
        wait(app.buttons["Empty the bin"])
        app.buttons["Empty the bin"].tap()
        wait(app.staticTexts["Delete the files in the bin for good?"])
        app.buttons["Empty the bin"].firstMatch.tap()
        wait(app.staticTexts["Bin emptied"])
        XCTAssert(app.buttons["Empty the bin"].waitForNonExistence(timeout: 5))
        scroll(to: app.buttons["Find empty cards"])
        app.buttons["Find empty cards"].tap()
        wait(app.buttons["Delete 1 empty card"])
        shot("empty-card")
        app.buttons["Delete 1 empty card"].tap()
        wait(app.staticTexts["1 card deleted"])
        app.navigationBars["Check and clean"].buttons.firstMatch.tap()

        scroll(to: app.buttons["Tags"])
        app.buttons["Tags"].tap()
        let tag = app.buttons["missing-media"]
        wait(tag)
        tag.swipeLeft()
        app.buttons["Rename"].tap()
        let name = app.alerts["Rename tag"].textFields.firstMatch
        wait(name)
        name.tap()
        name.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 20) + "to fix")
        app.alerts["Rename tag"].buttons["Rename"].tap()
        wait(app.staticTexts["Tag renamed"])
        app.buttons["to_fix"].tap()
        wait(app.staticTexts["1 card"])
        wait(app.buttons["Remove filter #to_fix"])
        shot("tag")
    }

    /// A collection whose file is damaged does not look like an empty one, and a backup brings everything back.
    func testRecoveringFromDamage() {
        launch()
        openBackups()
        app.buttons["Back up now"].tap()
        wait(app.staticTexts["Backed up"])
        for damage in ["-broken", "-damaged"] { // does not open at all, and opens with holes in it
            app.launchArguments = ["-demo", damage]
            app.launch()
            wait(app.staticTexts["Your collection did not open"])
            wait(app.staticTexts["The file is damaged."])
            shot("trouble\(damage)")
            app.buttons["Restore my cards"].tap()
            wait(app.buttons["Start with an empty collection"])
            shot("choices\(damage)")
            app.buttons.matching(NSPredicate(format: "label CONTAINS ' at '")).firstMatch.tap()
            wait(app.buttons["Restore this backup"])
            shot("question\(damage)")
            app.buttons["Restore this backup"].tap()
            wait(app.navigationBars["Study"], 30)
            wait(button("Chemical elements"))
            shot("back\(damage)")
        }
        app.launchArguments = ["-demo", "-broken"]
        app.launch()
        wait(app.buttons["Try again"])
        app.buttons["Try again"].tap()
        sleep(2)
        wait(app.staticTexts["The file is damaged."])
        app.buttons["Restore my cards"].tap()
        app.buttons["Start with an empty collection"].tap()
        wait(app.buttons["Start empty"])
        app.buttons["Start empty"].tap()
        wait(app.navigationBars["Study"], 30)
        shot("empty")
    }

    /// Fields and cards of a note type: adding, moving, renaming and removing them, with the notes that use them.
    func testChangingANoteType() {
        launch()
        app.buttons["Settings"].tap()
        wait(app.navigationBars["Settings"])
        scroll(to: app.buttons["Note types"])
        app.buttons["Note types"].tap()
        let types = app.navigationBars["Note types"]
        wait(types)
        func answer(_ title: String, _ name: String, _ button: String) {
            let alert = app.alerts[title]
            wait(alert)
            let field = alert.textFields.firstMatch
            field.tap()
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 30) + name)
            alert.buttons[button].tap()
        }
        let word = app.navigationBars["Word"]
        button("Word, ").tap()
        wait(word)
        scroll(to: app.buttons["Add field"])
        app.buttons["Add field"].tap()
        answer("New field", "word", "Add")
        wait(app.staticTexts["There is a field with this name already."])
        app.buttons["Add field"].tap()
        answer("New field", "Root", "Add")
        wait(app.buttons["Root"])
        app.buttons["Root"].tap()
        wait(app.navigationBars["Root"])
        app.switches["Right to left"].switches.firstMatch.tap()
        app.textFields["Size"].tap()
        app.typeText("14")
        shot("field")
        pullDown()
        XCTAssert(app.navigationBars["Root"].exists, "a pull closed the sheet")
        app.navigationBars["Root"].buttons.firstMatch.tap()
        app.buttons["Root"].tap()
        XCTAssertEqual(app.textFields["Size"].value as? String, "14")
        app.navigationBars["Root"].buttons.firstMatch.tap()
        scroll(to: app.buttons["Add card"])
        app.buttons["Add card"].tap()
        wait(app.alerts["New card"])
        app.alerts["New card"].buttons["Add"].tap()
        shot("changed")
        pullDown()
        XCTAssert(word.exists, "a pull closed the sheet")
        word.buttons["Undo changes"].tap()
        XCTAssertFalse(app.buttons["Root"].exists)

        app.buttons["Add field"].tap()
        answer("New field", "Root", "Add")
        app.buttons["Add card"].tap()
        wait(app.alerts["New card"])
        app.alerts["New card"].buttons["Add"].tap()
        word.buttons["Save"].tap()
        wait(app.staticTexts["Note type saved"])
        wait(types)

        button("Word, ").swipeLeft()
        app.buttons["Copy"].tap()
        answer("Copy note type", "Verb", "Copy")
        wait(button("Verb, 0 notes"))
        types.buttons["Add"].tap()
        wait(app.buttons["Cloze (gaps)"])
        shot("add")
        app.buttons["Cloze (gaps)"].tap()
        sleep(1)
        shot("types")
        button("Verb, 0 notes").swipeLeft()
        app.buttons["Delete"].firstMatch.tap()
        wait(app.staticTexts["Delete “Verb” and its 0 notes?"])
        app.buttons["Delete"].firstMatch.tap()
        wait(app.staticTexts["Note type deleted"])
        XCTAssertFalse(button("Verb, 0 notes").exists)
    }

    /// The options of a deck, and the presets that decks share.
    func testChangingOptions() {
        launch()
        let deck = app.staticTexts["Spanish travel"].firstMatch, options = app.navigationBars["Spanish travel"]
        func open() {
            wait(deck)
            scroll(to: deck)
            deck.press(forDuration: 1.1)
            wait(app.buttons["Options"])
            app.buttons["Options"].firstMatch.tap()
            wait(options)
            sleep(1)
        }
        func save() {
            options.buttons["Save"].tap()
            wait(app.staticTexts["Options saved"])
        }
        func number(_ title: String, line: UInt = #line) -> XCUIElement {
            let field = app.textFields[title].firstMatch
            wait(field, line: line)
            return field
        }
        func manage(_ action: String) {
            app.buttons["Manage"].tap()
            wait(app.buttons[action])
            app.buttons[action].tap()
        }
        func answer(_ title: String, _ name: String) {
            let alert = app.alerts[title]
            wait(alert)
            let field = alert.textFields.firstMatch
            field.tap()
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 30) + name)
            alert.buttons["OK"].tap()
        }
        open()
        pullDown()
        XCTAssert(options.waitForNonExistence(timeout: 5), "nothing changed, so a pull closes the sheet")
        // What is not saved needs a question first, also from a page further in.
        open()
        number("New cards a day").tap()
        app.typeText("8")
        scroll(to: app.buttons["Easy days"])
        app.buttons["Easy days"].tap()
        wait(app.navigationBars["Easy days"])
        pullDown()
        XCTAssert(app.navigationBars["Easy days"].exists, "a pull closed the sheet")
        app.navigationBars["Easy days"].buttons.firstMatch.tap()
        wait(options)
        hesitate(at: options, "Discard changes")
        options.buttons["Cancel"].tap()
        wait(app.buttons["Discard changes"])
        app.buttons["Discard changes"].tap()
        open()
        XCTAssertEqual(number("New cards a day").value as? String, "20")
        // Typing replaces the old number, and it counts even when Save is the very next thing that is touched.
        number("New cards a day").tap()
        sleep(1)
        shot("number-chosen")
        app.typeText("7")
        save()
        open()
        XCTAssertEqual(number("New cards a day").value as? String, "7")

        manage("New preset")
        answer("New preset", "Travel")
        wait(app.staticTexts["Only this deck uses it."])
        XCTAssertEqual(number("New cards a day").value as? String, "20")
        manage("Rename")
        answer("Rename preset", "Journeys")
        wait(button("Preset, Journeys"))
        shot("new-preset")
        manage("Copy this preset")
        answer("New preset", "Short journeys")
        wait(button("Preset, Short journeys"))
        manage("Delete")
        wait(app.buttons["Delete preset"])
        shot("delete-preset")
        app.buttons["Delete preset"].tap()
        button("Preset, ").tap()
        wait(app.buttons["Journeys"])
        XCTAssertFalse(app.buttons["Short journeys"].exists)
        app.buttons["Journeys"].tap()
        app.buttons["Today"].tap()
        app.switches["New cards today"].switches.firstMatch.tap()
        number("New cards today").tap()
        app.typeText("3")
        shot("today")
        save()
        wait(button("Spanish travel, 3 new"))
        open()
        wait(button("Preset, Journeys"))
        XCTAssertEqual(number("New cards today").value as? String, "3")

        let sound = app.buttons["Sound, timer, auto advance"]
        app.swipeUp()
        scroll(to: sound)
        sound.tap()
        let most = number("Count at most, seconds")
        most.tap()
        app.typeText("45")
        app.navigationBars.buttons.firstMatch.tap()
        sound.tap()
        XCTAssertEqual(number("Count at most, seconds").value as? String, "45")
        shot("sound")
    }

    /// Every row on the pages behind a deck's options keeps what was chosen, and the timer runs while studying.
    func testEveryOptionOfADeck() {
        launch()
        let deck = app.staticTexts["Spanish travel"].firstMatch, options = app.navigationBars["Spanish travel"]
        struct Page { var link: String, title: String, picks: [(String, String)] = [], flips: [String] = [], numbers: [(String, String)] = [] }
        let pages = [
            Page(link: "Order of cards", title: "Order of cards", picks: [
                ("Gather", "Newest first"), ("Show", "As gathered"), ("Position of added cards", "Random"),
                ("New cards", "After reviews"), ("Cards being learned over days", "Before reviews")]),
            Page(link: "Related and difficult cards", title: "Related and difficult cards", picks: [("Then", "Only tag the note")],
                 flips: ["New cards", "Reviews", "Cards being learned over days"], numbers: [("Forgotten this many times", "5")]),
            Page(link: "Sound, timer, auto advance", title: "Sound and time",
                 flips: ["Play sound by itself", "Replay includes the front", "Show the timer", "Stop it when the answer shows", "Wait for the sound to end"],
                 numbers: [("Count at most, seconds", "45"), ("Front, seconds", "7"), ("Back, seconds", "9")]),
            Page(link: "Easy days", title: "Easy days", picks: [("Monday", "Fewer"), ("Sunday", "As few as possible")]),
            Page(link: "Advanced", title: "Advanced", flips: ["Own retention goal"], numbers: [("Longest interval, days", "365"), ("Past retention, percent", "88")]),
        ]
        var expected: [String: String] = [:]
        func open() {
            wait(deck)
            scroll(to: deck)
            deck.press(forDuration: 1.1)
            wait(app.buttons["Options"])
            app.buttons["Options"].firstMatch.tap()
            wait(options)
            sleep(1)
        }
        func visit(_ page: Page, _ work: () -> Void) {
            scroll(to: app.buttons[page.link])
            app.buttons[page.link].tap()
            wait(app.navigationBars[page.title])
            work()
            app.navigationBars[page.title].buttons.firstMatch.tap()
            wait(options)
        }
        open()
        for page in pages {
            visit(page) {
                for (row, value) in page.picks {
                    scroll(to: button("\(row), "))
                    button("\(row), ").tap()
                    wait(app.buttons[value].firstMatch)
                    app.buttons[value].firstMatch.tap()
                    wait(button("\(row), \(value)"))
                }
                for name in page.flips {
                    let row = app.switches[name]
                    scroll(to: row)
                    row.switches.firstMatch.tap()
                    expected[page.title + name] = row.value as? String
                }
                for (row, value) in page.numbers {
                    // A tap on the words is enough.
                    let field = app.textFields[row].firstMatch
                    scroll(to: field)
                    tapStart(of: field)
                    sleep(1)
                    app.typeText(value)
                }
                shot("chosen-\(page.title)")
            }
        }
        options.buttons["Save"].tap()
        wait(app.staticTexts["Options saved"])
        open()
        for page in pages {
            visit(page) {
                for (row, value) in page.picks { XCTAssert(button("\(row), \(value)").exists, "\(row) is not \(value)") }
                for name in page.flips { XCTAssertEqual(app.switches[name].value as? String, expected[page.title + name], name) }
                for (row, value) in page.numbers { XCTAssertEqual(app.textFields[row].firstMatch.value as? String, value, row) }
            }
        }
        options.buttons["Cancel"].tap()
        wait(deck)
        deck.tap()
        wait(app.buttons["Show answer"])
        sleep(2)
        shot("timer")
    }

    /// Without FSRS, a deck has other options.
    func testOptionsWithoutFSRS() {
        launch()
        let deck = app.staticTexts["Spanish travel"].firstMatch, options = app.navigationBars["Spanish travel"]
        let here = [("First interval, days", "2"), ("Easy interval, days", "6")]
        // The keyboard has the decimal separator of the region.
        let comma = Locale.current.decimalSeparator ?? "."
        let advanced = [("Shortest after forgetting, days", "2"), ("Starting ease", "2\(comma)3"), ("Easy bonus", "1\(comma)4"), ("Hard interval", "1\(comma)1"),
                        ("Interval modifier", "0\(comma)9"), ("New interval after forgetting", "0\(comma)2")]
        func open() {
            wait(deck)
            scroll(to: deck)
            deck.press(forDuration: 1.1)
            wait(app.buttons["Options"])
            app.buttons["Options"].firstMatch.tap()
            wait(options)
            sleep(1)
        }
        func type(_ rows: [(String, String)]) {
            for (row, value) in rows {
                let field = app.textFields[row].firstMatch
                scroll(to: field)
                tapStart(of: field)
                sleep(1)
                app.typeText(value)
            }
        }
        func check(_ rows: [(String, String)]) {
            for (row, value) in rows { XCTAssertEqual(app.textFields[row].firstMatch.value as? String, value, row) }
        }
        func openAdvanced() {
            scroll(to: app.buttons["Advanced"])
            app.buttons["Advanced"].tap()
            wait(app.navigationBars["Advanced"])
        }
        open()
        scroll(to: app.switches["FSRS"])
        app.switches["FSRS"].switches.firstMatch.tap()
        type(here)
        shot("plain-options")
        openAdvanced()
        type(advanced)
        shot("plain-advanced")
        app.navigationBars["Advanced"].buttons.firstMatch.tap()
        wait(options)
        options.buttons["Save"].tap()
        wait(app.staticTexts["Options saved"])
        open()
        scroll(to: app.textFields[here[1].0].firstMatch)
        XCTAssertEqual(app.switches["FSRS"].value as? String, "0")
        check(here)
        openAdvanced()
        check(advanced)
        app.navigationBars["Advanced"].buttons.firstMatch.tap()
        wait(options)
        options.buttons["Cancel"].tap()
        wait(deck)
        deck.tap()
        app.buttons["Show answer"].tap()
        wait(button("Good, next in"))
        sleep(1)
        shot("plain-answer")
    }

    /// Making, moving, filling and removing decks.
    func testManagingDecks() {
        launch()
        func choose(_ action: String, of deck: String) {
            let row = button(deck)
            scroll(to: row)
            row.press(forDuration: 1.1)
            wait(app.buttons[action])
            app.buttons[action].firstMatch.tap()
        }
        func more(_ action: String) {
            app.navigationBars["Study"].buttons["More"].tap()
            wait(app.buttons[action])
            app.buttons[action].tap()
        }
        func answer(_ title: String, _ name: String, _ button: String) {
            let alert = app.alerts[title]
            wait(alert)
            let field = alert.textFields.firstMatch
            field.tap()
            if let old = field.value as? String, old != "Name" { field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: old.count)) }
            field.typeText(name)
            alert.buttons[button].tap()
        }

        more("New deck")
        answer("New deck", "Astronomy", "Create")
        wait(app.staticTexts["Deck created"])
        choose("New deck inside", of: "Astronomy")
        answer("New deck in Astronomy", "Stars", "Create")
        wait(button("Stars, Empty"))
        choose("Rename or move", of: "Stars")
        shot("rename")
        answer("Rename deck", "Bright stars", "Rename")
        wait(app.staticTexts["Deck renamed"])
        wait(button("Bright stars, Empty"))
        more("Undo last change")
        wait(app.staticTexts["Undone: deck renamed"])
        wait(button("Stars, Empty"))
        choose("Delete", of: "Astronomy")
        wait(app.staticTexts["Delete “Astronomy” with its 0 cards?"])
        app.buttons["Delete deck"].tap()
        wait(app.staticTexts["Deck deleted"])
        XCTAssertFalse(button("Stars").exists)

        app.swipeDown(velocity: .fast)
        more("New filtered deck")
        // Anki suggests what is due and what is new in the deck that was studied last.
        wait(app.staticTexts["And also"])
        wait(app.staticTexts["Matching: 11 cards."])
        app.buttons["Remove this filter"].tap()
        wait(app.buttons["Add a second filter"])
        XCTAssertFalse(app.staticTexts["And also"].exists)
        app.buttons["Add a second filter"].tap()
        wait(app.staticTexts["And also"])
        app.buttons.matching(NSPredicate(format: "label == 'Marked'")).element(boundBy: 1).tap()
        shot("two-filters")
        app.buttons["Remove this filter"].tap()
        let name = app.textFields["Name"]
        name.tap()
        name.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 30) + "Before the test\n")
        let changes = app.switches["Answers change when cards are due"]
        scroll(to: changes)
        changes.switches.firstMatch.tap()
        wait(app.textFields["Again shows it after, seconds"])
        shot("cramming")
        app.navigationBars.buttons["Create"].firstMatch.tap()
        wait(app.staticTexts["Deck created"])
        choose("Send cards home", of: "Before the test")
        wait(app.staticTexts["Cards went home"])
        wait(button("Before the test, Empty"))
        choose("Rebuild", of: "Before the test")
        wait(app.staticTexts["Deck rebuilt"])
        shot("filtered")
        choose("Edit filter", of: "Before the test")
        wait(app.navigationBars["Edit filter"])
        app.buttons["Hard ones"].tap()
        wait(app.staticTexts["Matching: 0 cards."])
        app.navigationBars.buttons["Rebuild"].firstMatch.tap()
        sleep(1)
        shot("nothing-matches")
        hesitate(at: app.navigationBars["Edit filter"], "Discard changes")
        app.navigationBars["Edit filter"].buttons["Cancel"].tap()
        wait(app.buttons["Discard changes"])
        app.buttons["Discard changes"].tap()
        choose("Browse cards", of: "Before the test")
        wait(app.navigationBars["Browse"])
        wait(app.buttons["Remove filter Before the test"])
        shot("browse")
    }

    /// Everything that Browse offers for chosen cards does what it says.
    func testChangingManyCards() {
        launch()
        open(tab: "Browse")
        let search = app.searchFields.firstMatch, select = app.buttons["Select"]
        wait(search)
        func find(_ text: String, _ count: String) {
            search.tap()
            if app.buttons["Clear text"].exists { app.buttons["Clear text"].tap() }
            search.typeText(text + "\n")
            wait(app.staticTexts[count])
        }
        func choose(_ rows: Int, _ path: String...) {
            wait(select)
            select.tap()
            for row in 0..<rows { app.cells.element(boundBy: row).tap() }
            wait(app.staticTexts["\(rows) selected"])
            for name in ["Actions"] + path {
                wait(app.buttons[name])
                app.buttons[name].tap()
            }
        }
        func says(_ text: String) {
            wait(app.staticTexts[text])
            wait(select)
        }

        find("deck:Medicine*", "4 cards")
        choose(2, "Move to deck…")
        let deck = app.searchFields["Find or create a deck"]
        wait(deck)
        deck.tap()
        deck.typeText("capit")
        wait(app.buttons["World capitals"])
        app.buttons["World capitals"].tap()
        says("2 cards moved to World capitals")
        wait(app.staticTexts["2 cards"])

        find("deck:Mathematics", "3 cards")
        choose(2, "Add tags…")
        let tag = app.searchFields["Find or create a tag"]
        wait(tag)
        tag.tap()
        tag.typeText("algebra\n")
        wait(app.buttons["algebra"])
        app.navigationBars["Add tags"].buttons["Done"].tap()
        says("Tags added to 2 cards")
        find("tag:algebra", "2 cards")
        choose(1, "Remove tags…")
        wait(app.buttons["algebra"])
        app.buttons["algebra"].tap()
        app.navigationBars["Remove tags"].buttons["Done"].tap()
        says("Tags removed from 1 card")
        wait(app.staticTexts["1 card"])

        find("deck:Mathematics", "3 cards")
        choose(2, "Suspend")
        says("2 cards suspended")
        find("is:suspended", "2 cards")
        shot("suspended")
        choose(2, "Unsuspend")
        says("2 cards active again")
        wait(app.staticTexts["0 cards"])
        shot("nothing")

        find("deck:Mathematics is:new", "2 cards")
        choose(1, "Order of new cards", "Learn these last")
        says("1 new card comes last")
        choose(1, "Change due date…")
        wait(app.navigationBars["Due date"])
        shot("due-date")
        app.buttons["Set"].tap()
        says("Due date changed for 1 card")
        find("prop:due=1 deck:Mathematics", "1 card")
        choose(1, "Start again as new")
        says("1 card starts again as new")
        wait(app.staticTexts["0 cards"])

        find("Paris", "1 card")
        choose(1, "Find and replace…")
        wait(app.textFields["Find"])
        app.textFields["Find"].tap()
        app.typeText("paris")
        app.textFields["Replace with"].tap()
        app.typeText("Lutetia")
        shot("replace")
        app.buttons["Replace"].tap()
        says("1 note changed")
        find("Lutetia", "1 card")

        choose(1, "Change note type…")
        wait(button("Change to"))
        button("Change to").tap()
        wait(app.buttons["Basic (and reversed card)"])
        app.buttons["Basic (and reversed card)"].tap()
        sleep(1)
        shot("note-type")
        app.buttons["Change"].tap()
        says("Note type changed")
        wait(app.staticTexts["2 cards"])

        choose(2, "Export…")
        wait(app.navigationBars["Export"])
        shot("export")
        app.buttons["Export"].firstMatch.tap()
        wait(app.otherElements["ActivityListView"])
        shot("exported")
        app.terminate()
    }

    func testFindingTwins() {
        launch("-twice")
        app.buttons["Settings"].tap()
        let clean = app.buttons["Check and clean"], find = app.buttons["Find notes you have twice"]
        scroll(to: clean)
        clean.tap()
        wait(find)
        find.tap()
        wait(app.buttons["Show 2 notes"])
        shot("found")
        app.buttons["Show 2 notes"].tap()
        wait(app.staticTexts["2 notes"])
        wait(app.buttons["Remove filter Twice"])
        XCTAssert(button("Japan, Due").exists && button("Japan, New").exists)
        shot("twins")
        // One leads to the other, but not back again and again.
        button("Japan, New").tap()
        let link = app.webViews.buttons["Show it"]
        wait(link)
        link.tap()
        wait(app.webViews.staticTexts["Tokyo"])
        sleep(1)
        shot("the-other")
        // The page underneath may count too, but only its own.
        XCTAssertLessThan(app.webViews.buttons.matching(NSPredicate(format: "label == 'Show it'")).count, 2)
        for _ in 0..<2 {
            app.buttons.matching(NSPredicate(format: "label == 'Close'")).allElementsBoundByIndex.last { $0.isHittable }?.tap()
            sleep(1)
        }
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

    /// Needs a throwaway sync server with two accounts:
    ///
    ///     SYNC_USER1=demo:demo SYNC_USER2=demo2:demo SYNC_PORT=27701 python -m anki.syncserver
    ///     TEST_RUNNER_YOD_SYNC_SERVER=http://127.0.0.1:27701 xcodebuild test …
    func testSyncing() throws {
        guard let server = ProcessInfo.processInfo.environment["YOD_SYNC_SERVER"] else { throw XCTSkip("no server given") }
        signIn("demo", server)

        app.buttons["Settings"].tap()
        wait(app.navigationBars["Settings"])
        button("demo").tap()
        wait(app.navigationBars["Sync"])
        for row in ["Sync by itself", "Sync pictures and sound"] {
            let before = app.switches[row].value as? String
            app.switches[row].switches.firstMatch.tap()
            XCTAssertNotEqual(app.switches[row].value as? String, before, "\(row) did not move")
        }
        app.buttons["Sync now"].tap()
        sleep(2)
        shot("sync-page")
        app.buttons["Sign out"].tap()
        wait(app.staticTexts["Sign out? Your cards stay on this phone."])
        shot("sign-out")
        app.buttons.matching(NSPredicate(format: "label == 'Sign out'")).allElementsBoundByIndex.first { $0.isHittable }?.tap()
        wait(app.navigationBars["Sign in"])
        app.navigationBars["Sign in"].buttons.firstMatch.tap()
        wait(button("Sign in to AnkiWeb"))
        app.navigationBars["Settings"].buttons["Done"].tap()
        wait(button("Chemical elements"))
    }

    /// The collection on the phone is damaged, but there is a copy on AnkiWeb.
    func testGettingCardsBackFromAnkiWeb() throws {
        guard let server = ProcessInfo.processInfo.environment["YOD_SYNC_SERVER"] else { throw XCTSkip("no server given") }
        signIn("demo2", server) // two walks may run at the same time
        app.launchArguments = ["-demo", "-broken", "-signedin"]
        app.launch()
        wait(app.buttons["Restore my cards"])
        app.buttons["Restore my cards"].tap()
        app.buttons["Get them from AnkiWeb"].tap()
        wait(app.staticTexts["Get your cards from AnkiWeb?"])
        shot("from-ankiweb")
        app.buttons["Get them"].tap()
        wait(button("Chemical elements"), 40)
        sleep(1)
        shot("cards-are-back")
    }

    private func signIn(_ user: String, _ server: String) {
        launch()
        app.buttons["More"].tap()
        app.buttons["Sign in to sync"].tap()
        wait(app.navigationBars["Sign in"])
        app.switches["Use my own sync server"].switches.firstMatch.tap()
        let name = app.textFields["User name"]
        wait(name)
        name.tap()
        name.typeText(user)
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
        for _ in 0..<2 where !safari.buttons["Share"].firstMatch.waitForExistence(timeout: 2) {
            safari.buttons["More"].firstMatch.tap() // the first tap on a new phone only closes a tip
        }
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
        safari.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.1)).press(forDuration: 0.1, thenDragTo: safari.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.95)))
        sleep(1)
        shot("share-pulled")
        XCTAssert(safari.navigationBars["New note"].exists, "a pull closed the sheet")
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
