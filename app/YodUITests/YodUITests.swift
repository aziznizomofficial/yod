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

    private func wait(_ element: XCUIElement, _ seconds: Double = 20, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssert(element.waitForExistence(timeout: seconds), "missing: \(element)", file: file, line: line)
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

    // MARK: Notes

    func testAddingANote() {
        launch()
        app.buttons["Add note"].tap()
        wait(app.navigationBars["New note"])
        let front = app.webViews.textViews["Front"].exists ? app.webViews.textViews["Front"] : app.webViews.otherElements["Front"].firstMatch
        wait(front)
        front.tap()
        app.typeText("perro")
        shot("editor")
        let back = app.webViews.textViews["Back"].exists ? app.webViews.textViews["Back"] : app.webViews.otherElements["Back"].firstMatch
        back.tap()
        app.typeText("dog")
        app.navigationBars["New note"].buttons["Add"].tap()
        sleep(2)
        shot("editor-added")
    }

    func testBrowsing() {
        launch()
        app.tabBars.buttons["Browse"].tap()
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
        wait(app.staticTexts["Rivers"])
    }

    func testLookingAhead() {
        launch()
        app.staticTexts["Spanish travel"].firstMatch.press(forDuration: 1.1)
        app.buttons["Options"].firstMatch.tap()
        let look = app.buttons["Look ahead"]
        for _ in 0..<5 where !look.isHittable { app.swipeUp(velocity: .slow) }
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
        app.tabBars.buttons["Stats"].tap()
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
        app.tabBars.buttons["Discover"].tap()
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
        for row in ["Answers and gestures", "Card look", "Sound and speech", "Day and order", "Note types", "Tags", "Backups", "Check and clean", "About Yod"] {
            let button = app.buttons[row]
            for _ in 0..<4 where !button.isHittable { app.swipeUp(velocity: .slow) }
            wait(button)
            button.tap()
            wait(app.navigationBars[row])
            sleep(1)
            shot("settings-\(row)")
            app.navigationBars[row].buttons.firstMatch.tap()
            wait(app.navigationBars["Settings"])
        }
    }

    func testDeckActions() {
        launch()
        let deck = app.staticTexts["Spanish travel"].firstMatch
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
        app.tabBars.buttons["Browse"].tap()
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
        app.tabBars.buttons["Stats"].tap()
        sleep(3)
        shot("dark-stats")
        app.tabBars.buttons["Discover"].tap()
        sleep(2)
        shot("dark-discover")
        app.tabBars.buttons["Browse"].tap()
        sleep(2)
        shot("dark-browse")
    }
}
