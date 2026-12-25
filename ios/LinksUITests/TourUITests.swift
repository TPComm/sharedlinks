import XCTest

/// The welcome tour (#10) and its share-sheet step (#9), as on a first launch. The other UI tests
/// launch with LINKS_UI_TESTS=1, which skips the tour, the tips and the notification prompt; this one
/// doesn't, and LINKS_RESET_ONBOARDING=1 makes its first launch a first launch every time.
@MainActor
final class TourUITests: XCTestCase {
    private var server: LinksServer!
    private let app = XCUIApplication()

    override func setUp() async throws {
        continueAfterFailure = false
        server = try LinksServer.fromEnvironment()
    }

    override func tearDown() async throws {
        await MainActor.run { app.quit() }
        try await super.tearDown()
    }

    func testTheTourShowsOnceAndComesBackFromTheProfile() throws {
        // A friend's link, so the gesture tips have a row in To Watch to sit on.
        let link = try server.add("https://links-e2e.invalid/\(UUID().uuidString.lowercased())", as: server.friend)
        let server = server!
        addTeardownBlock { try? server.delete(link.id, as: server.friend) }
        launch(firstRun: true)

        XCTAssert(waitForPage("Welcome to Links", timeout: 20), "no tour on the first launch")
        XCTAssert(app.staticTexts["One shared inbox for articles, videos, recipes, gift ideas and more. Share any link, react, and see who's seen it."].exists)
        XCTAssert(app.descendants(matching: .any)["trademarkNotice"].exists, "no trademark notice in the tour")
        app.buttons["tour.continue"].tap()

        // The share-sheet step: practise in a real share sheet, through the real Share Extension.
        XCTAssert(waitForPage("Add Links to Your Share Sheet"))
        app.buttons["tour.tryIt"].tap()
        let sheet = app.collectionViews["activityCollectionView"]
        XCTAssert(sheet.waitForExistence(timeout: 30), "no share sheet")
        if !sheet.cells["Links"].waitForExistence(timeout: 10) {
            // Not in the row of apps on this device: it's behind More, as the steps say.
            sheet.cells["More"].tap()
        }
        app.cells["Links"].firstMatch.tap()
        // Practice mode is the real compose screen (#54): a note field and Send, nothing sent.
        XCTAssert(app.descendants(matching: .any)["share.practiceIntro"].waitForExistence(timeout: 30),
                  "the Share Extension didn't open in practice mode")
        let note = app.textFields["share.note"]
        XCTAssert(note.exists, "no note field in practice mode")
        type("Practice note", into: note)
        app.buttons["share.send"].tap()
        // LINKS_HOLD_PRACTICE_CONFIRMATION keeps "That's It" up until it's tapped: on its own it's gone
        // after 1.8s, often before a slow runner's tap returns.
        let confirmation = app.staticTexts["That's It"]
        XCTAssert(confirmation.waitForExistence(timeout: 30), "practice Send didn't say it worked")
        confirmation.tap()
        XCTAssert(note.waitForNonExistence(timeout: 15), "the confirmation didn't close the practice sheet")
        // The extension told the app (App Group defaults), and the step ticked itself off.
        XCTAssert(waitForPage("Links Is in Your Share Sheet"), "the step didn't notice")
        app.buttons["tour.continue"].tap()

        XCTAssert(waitForPage("Your Inbox, Sorted"))
        app.buttons["tour.continue"].tap()

        XCTAssert(waitForPage("A Couple of Extras"))
        XCTAssertFalse(app.buttons["tour.skip"].exists, "Skip on the last page")
        app.buttons["tour.done"].tap()
        answerNotificationPrompt()
        // A new person has nothing to catch up on.
        let featureSkip = app.buttons["featureTour.skip"]
        XCTAssertFalse(featureSkip.waitForExistence(timeout: 5), "feature tours followed the welcome tour")

        // The inbox, with the gesture tips on the friend's link, one after another.
        XCTAssert(app.tabBars.buttons["Queue"].waitForExistence(timeout: 20))
        for tip in ["React to a Link", "Swipe Right to Mark Seen", "Touch and Hold for More"] {
            XCTAssert(app.staticTexts[tip].waitForExistence(timeout: 20), "no \"\(tip)\" tip")
            closeTip()
            XCTAssert(app.staticTexts[tip].waitForNonExistence(timeout: 20), "\"\(tip)\" stayed")
        }

        // Once is enough: neither the tour nor the tips come back on the next launch.
        app.quit()
        launch(firstRun: false)
        XCTAssert(app.tabBars.buttons["Queue"].waitForExistence(timeout: 20), "no inbox")
        XCTAssertFalse(app.staticTexts["Welcome to Links"].waitForExistence(timeout: 3), "the tour came back")
        XCTAssertFalse(featureSkip.exists, "feature tours came back")
        XCTAssertFalse(app.staticTexts["React to a Link"].exists, "a tip came back")

        // ...until it's asked for: What's New still has every page.
        app.buttons["account"].tap()
        scrolledTo(app.buttons["profile.whatsNew"]).tap()
        XCTAssert(waitForPage("Make Links Yours", timeout: 30), "What's New didn't start at the first feature")
        featureSkip.tap()
        XCTAssert(featureSkip.waitForNonExistence(timeout: 20))

        app.buttons["account"].tap()
        scrolledTo(app.buttons["Show Tour Again"]).tap()
        XCTAssert(waitForPage("Welcome to Links"), "Show Tour Again didn't")
        app.buttons["tour.skip"].tap()
        XCTAssert(app.staticTexts["Welcome to Links"].waitForNonExistence(timeout: 20), "Skip didn't close the tour")

        // Straight to the share-sheet step, which remembers it's done.
        app.buttons["account"].tap()
        scrolledTo(app.buttons["How to Share to Links"]).tap()
        XCTAssert(app.buttons["tour.tryAgain"].waitForExistence(timeout: 60), "How to Share to Links didn't")
        XCTAssert(app.staticTexts["Links Is in Your Share Sheet"].exists)
        app.buttons["tour.skip"].tap()
        XCTAssert(app.staticTexts["Links Is in Your Share Sheet"].waitForNonExistence(timeout: 20))
    }

    func testSkippingTheTourLeavesNoFeatureTours() throws {
        // A friend's link, so a gesture tip shows once nothing else is in the way.
        let link = try server.add("https://links-e2e.invalid/\(UUID().uuidString.lowercased())", as: server.friend)
        let server = server!
        addTeardownBlock { try? server.delete(link.id, as: server.friend) }
        launch(firstRun: true)

        XCTAssert(waitForPage("Welcome to Links", timeout: 20), "no tour on the first launch")
        app.buttons["tour.skip"].tap()
        answerNotificationPrompt()
        XCTAssertFalse(app.buttons["featureTour.skip"].waitForExistence(timeout: 5),
                       "feature tours followed the skipped welcome tour")
    }

    // MARK: Helpers

    /// Allows notifications if asked. A gesture tip means the app is past asking: an earlier
    /// test may already have answered for this Simulator.
    private func answerNotificationPrompt() {
        let allow = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.buttons["Allow"]
        let tip = app.staticTexts["React to a Link"]
        let deadline = ContinuousClock.now + .seconds(180)
        repeat {
            if allow.exists {
                allow.tap()
                XCTAssert(allow.waitForNonExistence(timeout: 20), "the notification prompt stayed")
                return
            }
            if tip.exists { return }
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.25))
        } while ContinuousClock.now < deadline
        XCTFail("neither the notification prompt nor a tip appeared")
    }

    private func launch(firstRun: Bool) {
        app.launchEnvironment = [
            "LINKS_TEST_NOTIFICATION_TIMEOUT_SECONDS": "150",
            "LINKS_SERVER_URL": server.url.absoluteString,
            "LINKS_DEV_TOKEN": server.me,
        ]
        if firstRun { app.launchEnvironment["LINKS_RESET_ONBOARDING"] = "1" }
        app.launchEnvironment["LINKS_HOLD_PRACTICE_CONFIRMATION"] = "1"
        app.prepareToQuit()
        app.launch()
    }

    /// The pages either side of the current one are laid out too, so a page counts once its title
    /// can be tapped. CI's Simulator can take 10s or more per tap and page turn, so waits are long;
    /// they cost nothing when the page is already there.
    /// The profile's list makes rows only as they scroll in, so the lower ones need a swipe.
    @discardableResult
    private func scrolledTo(_ element: XCUIElement) -> XCUIElement {
        for _ in 0..<5 where !(element.exists && element.isHittable) {
            app.swipeUp()
        }
        return element
    }

    private func waitForPage(_ title: String, timeout: TimeInterval = 20) -> Bool {
        let shown = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true AND isHittable == true"),
                                              object: app.staticTexts[title])
        return XCTWaiter.wait(for: [shown], timeout: timeout) == .completed
    }

    /// A popover tip's close button.
    private func closeTip() {
        let close = app.popovers.buttons["Close"].firstMatch
        XCTAssert(close.waitForExistence(timeout: 20), "no close button on the tip")
        close.tap()
    }
}
