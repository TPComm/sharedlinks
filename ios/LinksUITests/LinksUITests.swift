import CoreFoundation
import XCTest

/// End to end: the real app in a Simulator against a real server (ios/scripts/ui-tests.sh).
/// Every test shares that server, so each seeds its own links (unique URLs) and deletes them after.
@MainActor
final class LinksUITests: XCTestCase {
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

    // MARK: Inbox

    func testDailyCatchUpClearsQueueSourceFilter() throws {
        let name = "Catch-Up \(shortID())"
        let me = try server.state(as: server.me).me
        let chat = try server.startChat(name: name, members: [me], as: server.friend)
        leaveAfterwards(chat.id)
        let youtube = try server.add("https://youtu.be/\(shortID())", to: chat.id, as: server.friend)
        let web = try server.add(uniqueURL(), to: chat.id, as: server.friend)
        let catchUp = URL(string: "sharedlinks://test-daily-catch-up")!

        launch(opening: [catchUp])
        pickChat(name)
        waitForRow(youtube, in: "toWatch")
        let webRow = waitForRow(web, in: "toWatch")
        let options = app.buttons["queue.options"]
        let unfiltered = try XCTUnwrap(options.value as? String)
        XCTAssertTrue(unfiltered.hasSuffix(", All Sources"), unfiltered)
        options.tap()
        app.buttons["YouTube"].tap()
        XCTAssert(webRow.waitForNonExistence(timeout: 5))

        app.openInApp(catchUp)
        waitFor(app.buttons["chatPicker"], labelContaining: "All Chats")
        waitFor(options, value: unfiltered, timeout: 10)
    }

    func testQueueSortsAndFiltersBySource() throws {
        let name = "Queue \(shortID())"
        let me = try server.state(as: server.me).me
        let chat = try server.startChat(name: name, members: [me], as: server.friend)
        leaveAfterwards(chat.id)
        let older = try server.add(uniqueURL(), to: chat.id, as: server.friend)
        let youtube = try server.add("https://youtu.be/\(shortID())", to: chat.id, as: server.friend)
        let newer = try server.add(uniqueURL(), to: chat.id, as: server.friend)

        launch()
        pickChat(name)
        let olderRow = waitForRow(older, in: "toWatch")
        let newerRow = waitForRow(newer, in: "toWatch")
        let youtubeRow = waitForRow(youtube, in: "toWatch")
        let options = app.buttons["queue.options"]
        assertLargeTitle("Queue", above: options)
        XCTAssertLessThan(newerRow.frame.minY, olderRow.frame.minY, "Newest should be first by default")

        options.tap()
        app.buttons["Oldest First"].tap()
        XCTAssertLessThan(olderRow.frame.minY, newerRow.frame.minY, "Oldest should now be first")

        options.tap()
        XCTAssertFalse(app.buttons["TikTok"].exists, "The menu offers only sources in this chat's queue")
        app.buttons["YouTube"].tap()
        XCTAssert(olderRow.waitForNonExistence(timeout: 5))
        XCTAssertFalse(newerRow.exists)
        XCTAssert(youtubeRow.exists)

        options.tap()
        app.buttons["All Sources"].tap()
        XCTAssert(olderRow.waitForExistence(timeout: 5))
        XCTAssert(newerRow.exists)

        app.quit()
        launch()
        pickChat(name)
        XCTAssert(olderRow.waitForExistence(timeout: 5))
        XCTAssert(newerRow.waitForExistence(timeout: 5))
        XCTAssertLessThan(olderRow.frame.minY, newerRow.frame.minY, "Sort order should survive relaunch")
        options.tap()
        app.buttons["Newest First"].tap()

        options.tap()
        app.buttons["YouTube"].tap()
        app.buttons["swipeQueue.open"].tap()
        XCTAssert(app.descendants(matching: .any)["swipeQueue.card.\(youtube.id)"].waitForExistence(timeout: 10))
        app.scrollViews["swipeQueue"].swipeUp()
        let done = app.buttons["swipeQueue.done"]
        XCTAssert(done.waitForExistence(timeout: 10), "Swipe Through included another source")
        XCTAssert(app.staticTexts["Done With This Source"].exists)
        done.tap()
        XCTAssert(app.buttons["Show All Sources"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["swipeQueue.open"].exists)
        app.buttons["Show All Sources"].tap()
        XCTAssert(olderRow.waitForExistence(timeout: 5))
        XCTAssert(newerRow.exists)
    }

    func testWrappedShowsTopSenderAndShare() throws {
        let meID = try server.state(as: server.me).me
        let chat = try server.startChat(name: "Wrapped \(shortID())", members: [meID], as: server.friend)
        leaveAfterwards(chat.id)
        let link = try server.add(uniqueURL(), to: chat.id, as: server.friend)
        deleteAfterwards(link.id)
        try server.react(link.id, emoji: "❤️", as: server.me)
        launch()
        app.buttons["account"].tap()
        scrolledTo(app.buttons["profile.wrapped"]).tap()
        let sender = app.staticTexts["Friend"]
        XCTAssert(sender.waitForExistence(timeout: 20))
        XCTAssert(app.staticTexts["Seen rate"].exists)
        scrolledTo(app.buttons["wrapped.share"])
        XCTAssert(app.buttons["wrapped.share"].exists)
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "Wrapped seeded card"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testSeenStartsWithTheLinkWhenNoThrowbackIsEligible() throws {
        let meID = try server.state(as: server.me).me
        let name = "Throwback \(shortID())"
        let chat = try server.startChat(name: name, members: [meID], as: server.friend)
        leaveAfterwards(chat.id)
        let link = try server.add(uniqueURL(), to: chat.id, as: server.friend)
        deleteAfterwards(link.id)
        try server.setSeen(link.id, true, as: server.me)

        launch(environment: ["LINKS_THROWBACK_MIN_AGE": "0"])
        pickChat(name)
        app.tabBars.buttons["Seen"].tap()
        waitForRow(link, in: "watched")
        XCTAssertFalse(app.otherElements["throwback.card"].exists)
        let firstRow = app.collectionViews["links.watched"].cells.firstMatch
        XCTAssert(firstRow.buttons["link.\(link.id)"].exists, "an empty row precedes the seen link")
    }

    func testThrowbackAppearsWhenTheFirstFavoriteBecomesOldEnough() throws {
        let meID = try server.state(as: server.me).me
        let name = "Throwback \(shortID())"
        let chat = try server.startChat(name: name, members: [meID], as: server.friend)
        leaveAfterwards(chat.id)
        let link = try server.add(uniqueURL(), to: chat.id, as: server.friend)
        deleteAfterwards(link.id)
        try server.setSeen(link.id, true, as: server.me)
        try server.react(link.id, emoji: "❤️", as: server.me)
        try server.react(link.id, emoji: "❤️", as: server.friend)

        let clockName = "com.tpcomm.links.throwback.\(UUID().uuidString)"
        launch(environment: ["LINKS_THROWBACK_MIN_AGE": "1", "LINKS_THROWBACK_TEST_CLOCK": clockName,
                             "LINKS_THROWBACK_TEST_NOW": String(link.addedAt)])
        pickChat(name)
        app.tabBars.buttons["Seen"].tap()
        waitForRow(link, in: "watched")
        let card = app.otherElements["throwback.card"]
        XCTAssertFalse(card.exists, "the link should initially be too recent")

        // Setup can take arbitrarily long: only advance time once the initial state is on screen.
        // The clock isn't observed by SwiftUI, so the real minute timeline must discover eligibility.
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                             CFNotificationName(rawValue: clockName as CFString), nil, nil, true)
        XCTAssert(card.waitForExistence(timeout: 125), "the first Throwback never appeared as it aged")
        XCTAssert(card.buttons["throwback.open"].label.contains("Friend"))
    }

    func testThrowbackOpensThePageWithoutChangingSeenStatus() throws {
        let meID = try server.state(as: server.me).me
        let name = "Throwback \(shortID())"
        let chat = try server.startChat(name: name, members: [meID], as: server.friend)
        leaveAfterwards(chat.id)
        let link = try server.add(uniqueURL(), to: chat.id, as: server.friend)
        deleteAfterwards(link.id)
        try server.setSeen(link.id, true, as: server.me)
        try server.react(link.id, emoji: "❤️", as: server.me)
        try server.react(link.id, emoji: "❤️", as: server.friend)

        launch(environment: ["LINKS_THROWBACK_MIN_AGE": "0"])
        pickChat(name)
        app.tabBars.buttons["Seen"].tap()
        waitForRow(link, in: "watched")
        let card = app.otherElements["throwback.card"]
        XCTAssert(card.waitForExistence(timeout: 5))
        let heading = card.staticTexts["THROWBACK"]
        XCTAssert(heading.exists, "the Throwback heading is missing")
        XCTAssertGreaterThan(heading.frame.width, 40, "the Throwback heading has no visible width")
        XCTAssertFalse(app.buttons["throwback.another"].exists)
        app.buttons["throwback.open"].tap()
        XCTAssert(page(link).waitForExistence(timeout: 5))
        let state = try server.state(as: server.me)
        XCTAssertNotNil(state.link(link.id)?.seen[meID], "opening the throwback changed seen status")
    }

    func testSignedInLaunchShowsTheInbox() throws {
        launch()
        XCTAssert(app.navigationBars["Queue"].exists)
        for tab in ["Queue", "Seen", "Sent", "Favorites", "Search"] {
            XCTAssert(app.tabBars.buttons[tab].exists, "no \(tab) tab")
        }
        XCTAssert(app.buttons["newLink"].exists)
        XCTAssertFalse(app.buttons["signIn"].exists)
    }

    func testNewLinkWithoutChatsOffersAnInviteAndDisablesSend() throws {
        let token = try XCTUnwrap(ProcessInfo.processInfo.environment["LINKS_NO_CHATS_TOKEN"])
        XCTAssertTrue(try server.state(as: token).groups.isEmpty)
        launch(as: token)
        XCTAssertTrue(app.staticTexts["No Chats Yet"].waitForExistence(timeout: 10))
        app.buttons["newLink"].tap()
        let text = app.textFields["addLink.text"]
        XCTAssertTrue(text.waitForExistence(timeout: 10))
        type("https://example.com", into: text)
        XCTAssertEqual(text.value as? String, "https://example.com")
        XCTAssertFalse(app.buttons["addLink.send"].isEnabled)
        XCTAssertTrue(app.staticTexts["addLink.needsChat"].exists)
        app.buttons["addLink.invite"].tap()
        XCTAssertTrue(app.navigationBars["Add Friend"].waitForExistence(timeout: 10))
    }

    func testFriendsLinkShowsUpInToWatchWithItsNote() throws {
        // No "Friend" in the note, so the check for the sender's name below can't pass through it.
        let note = "Watch this \(shortID())"
        let link = try seed(by: server.friend, note: note)
        launch()
        let row = waitForRow(link, in: "toWatch")
        XCTAssert(row.label.contains(note), row.label)
        XCTAssert(row.label.contains("Friend"), row.label)
        XCTAssert(row.label.contains("Unseen"), row.label)
    }

    func testAppIconSettingsShowsDefaultAndColorfulIcons() {
        launch()
        app.buttons["account"].tap()
        scrolledTo(app.buttons["profile.appIcon"]).tap()

        XCTAssertTrue(app.navigationBars["App Icon"].waitForExistence(timeout: 10))
        let defaultIcon = app.buttons["appIcon.default"]
        let colorfulIcon = app.buttons["appIcon.colorful"]
        XCTAssertTrue(defaultIcon.exists)
        XCTAssertTrue(defaultIcon.isSelected)
        XCTAssertTrue(colorfulIcon.exists)
        XCTAssertFalse(colorfulIcon.isSelected)
    }

    func testLongPressOpenStillMarksItWatched() throws {
        let link = try seed(by: server.friend)
        launch()
        app.buttons["account"].tap()
        let browser = scrolledTo(app.buttons["profile.openLinksIn"])
        browser.tap()
        app.buttons["Default browser"].tap()
        app.navigationBars["Profile"].buttons["Done"].tap()
        app.quit()
        launch()

        let row = waitForRow(link, in: "toWatch")
        // The fast path: straight out to the link (Safari, for these .invalid URLs), marking it watched.
        let me = try server.state(as: server.me).me
        menu(on: row, item: "Open in Browser").tap()
        try server.eventually(timeout: 20, "seen by me") { try server.state(as: server.friend).link(link.id)?.seen[me] }
        XCTAssert(safari.wait(for: .runningForeground, timeout: safariLaunch), "the link didn't open")

        // Back in the app it has left To Watch, and Watched has it (not an empty list: #7).
        app.activate()
        XCTAssert(row.waitForNonExistence(timeout: 10), "still in To Watch")
        app.tabBars.buttons["Seen"].tap()
        XCTAssert(self.row(link, in: "watched").waitForExistence(timeout: 5), "not in Watched")

        app.buttons["account"].tap()
        scrolledTo(browser).tap()
        app.buttons["In-app browser"].tap()
        app.navigationBars["Profile"].buttons["Done"].tap()
    }

    func testMarkingWatchedMovesItToWatchedAndTellsTheServer() throws {
        let link = try seed(by: server.friend)
        launch()
        let row = waitForRow(link, in: "toWatch")
        let seen = app.collectionViews["links.toWatch"].buttons["Seen"]
        swipe(row, revealing: seen, leading: true)
        seen.tap()
        XCTAssert(row.waitForNonExistence(timeout: 5), "still in To Watch")

        app.tabBars.buttons["Seen"].tap()
        let watched = self.row(link, in: "watched")
        XCTAssert(watched.waitForExistence(timeout: 5))
        XCTAssertFalse(watched.label.contains("Unseen"), watched.label)

        let me = try server.state(as: server.me).me
        try server.eventually("seen by me") { try server.state(as: server.friend).link(link.id)?.seen[me] }
    }

    func testSwipingThroughTheQueueMarksEachLinkLeftBehindSeen() throws {
        // Only this test's links in the Queue, so they're its first two cards (oldest first).
        let me = try server.state(as: server.me).me
        for link in try server.state(as: server.me).links where link.addedBy != me && link.seen[me] == nil {
            try server.setSeen(link.id, true, as: server.me)
        }
        let first = try seed(by: server.friend, note: "First \(shortID())")
        let second = try seed(by: server.friend, note: "Second \(shortID())")
        launch()
        waitForRow(second, in: "toWatch")
        app.buttons["swipeQueue.open"].tap()

        let progress = app.staticTexts["swipeQueue.progress"]
        XCTAssert(app.descendants(matching: .any)["swipeQueue.card.\(first.id)"].waitForExistence(timeout: 10))
        XCTAssertEqual(progress.label, "1 of 2")
        XCTAssert(app.staticTexts[first.note].exists)
        XCTAssert(app.buttons["swipeQueue.openLink"].firstMatch.exists)
        XCTAssert(app.buttons["swipeQueue.comments"].firstMatch.exists)
        app.scrollViews["swipeQueue"].swipeUp()
        waitFor(progress, labelContaining: "2 of 2")
        try server.eventually(timeout: 20, "first seen by me") { try server.state(as: server.friend).link(first.id)?.seen[me] }

        app.buttons["swipeQueue.close"].tap()
        XCTAssert(row(first, in: "toWatch").waitForNonExistence(timeout: 10), "first still in the Queue")
        XCTAssert(row(second, in: "toWatch").exists, "closing marked the card it was on")
        XCTAssertNil(try server.state(as: server.friend).link(second.id)?.seen[me])
        app.tabBars.buttons["Seen"].tap()
        XCTAssert(row(first, in: "watched").waitForExistence(timeout: 5), "first not in Seen")
    }

    func testSwipingPastTheLastLinkShowsAllCaughtUpAndMarksIt() throws {
        let me = try server.state(as: server.me).me
        for link in try server.state(as: server.me).links where link.addedBy != me && link.seen[me] == nil {
            try server.setSeen(link.id, true, as: server.me)
        }
        let only = try seed(by: server.friend)
        launch()
        waitForRow(only, in: "toWatch")
        app.buttons["swipeQueue.open"].tap()
        XCTAssert(app.descendants(matching: .any)["swipeQueue.card.\(only.id)"].waitForExistence(timeout: 10))
        app.scrollViews["swipeQueue"].swipeUp()
        let done = app.buttons["swipeQueue.done"]
        XCTAssert(done.waitForExistence(timeout: 10), "no end card")
        XCTAssert(app.staticTexts["All Caught Up"].exists)
        try server.eventually(timeout: 20, "seen by me") { try server.state(as: server.friend).link(only.id)?.seen[me] }
        done.tap()
        XCTAssert(row(only, in: "toWatch").waitForNonExistence(timeout: 10), "still in the Queue")
        XCTAssertFalse(app.buttons["swipeQueue.open"].exists, "Swipe Through offered on an empty Queue")
    }

    func testReportingAPersonFromSwipeQueueCommentsShowsToast() throws {
        let api = server!
        let me = try api.state(as: api.me).me
        let name = "Swipe Queue Report \(shortID())"
        let chat = try api.startChat(name: name, members: [me], as: api.friend)
        leaveAfterwards(chat.id)
        let link = try api.add(uniqueURL(), to: chat.id, as: api.friend)
        let comment = try api.addComment(link.id, body: "A comment from the sender", as: api.friend)
        launch()
        pickChat(name)
        waitForRow(link, in: "toWatch")
        app.buttons["swipeQueue.open"].tap()
        app.buttons["swipeQueue.comments"].firstMatch.tap()

        let done = app.buttons["swipeQueue.comments.done"]
        XCTAssert(done.waitForExistence(timeout: 5))
        let person = app.buttons["comment.person.\(comment.id)"]
        XCTAssert(person.waitForExistence(timeout: 10))
        XCTAssert(person.isHittable)
        person.tap()

        let report = app.buttons["personSheet.report"]
        XCTAssert(report.waitForExistence(timeout: 5))
        report.tap()
        app.buttons["Harassment or Bullying"].tap()

        let toast = app.staticTexts.matching(identifier: "toast.swipeQueueComments.message")
            .matching(NSPredicate(format: "label == %@", "Reported Friend")).firstMatch
        XCTAssert(toast.waitForExistence(timeout: 5))
        XCTAssert(done.isHittable)
    }

    func testBlockingTheLinkSenderClosesSwipeQueueComments() throws {
        let api = server!
        let me = try api.state(as: api.me).me
        let friend = try api.state(as: api.friend).me
        let name = "Swipe Queue Moderation \(shortID())"
        let chat = try api.startChat(name: name, members: [me], as: api.friend)
        leaveAfterwards(chat.id)
        addTeardownBlock { try? api.unblock(friend, as: api.me) }
        let link = try api.add(uniqueURL(), to: chat.id, as: api.friend)
        let comment = try api.addComment(link.id, body: "A comment from the sender", as: api.friend)
        launch()
        pickChat(name)
        waitForRow(link, in: "toWatch")
        app.buttons["swipeQueue.open"].tap()
        app.buttons["swipeQueue.comments"].firstMatch.tap()

        let done = app.buttons["swipeQueue.comments.done"]
        XCTAssert(done.waitForExistence(timeout: 5))
        let person = app.buttons["comment.person.\(comment.id)"]
        XCTAssert(person.waitForExistence(timeout: 10))
        XCTAssert(person.isHittable)
        person.tap()
        let block = app.buttons["personSheet.block"]
        XCTAssert(block.waitForExistence(timeout: 10), "The person sheet didn't open over Swipe Queue comments")
        block.tap()
        let confirm = app.alerts["Block Friend?"].buttons["Block"]
        XCTAssert(confirm.waitForExistence(timeout: 5))
        confirm.tap()

        XCTAssert(done.waitForNonExistence(timeout: 5), "Comments stayed open after the link was hidden")
        XCTAssert(app.scrollViews["swipeQueue"].exists)
        try api.eventually("link hidden from me") { try api.state(as: api.me).link(link.id) == nil ? true : nil }
        XCTAssertNotNil(try api.state(as: api.friend).link(link.id))
    }

    func testNewLinkDeepLinkClosesSwipeThrough() throws {
        let link = try seed(by: server.friend)
        let add = URL(string: "sharedlinks://add")!
        launch(opening: [add])
        waitForRow(link, in: "toWatch")
        app.buttons["swipeQueue.open"].tap()
        XCTAssert(app.scrollViews["swipeQueue"].waitForExistence(timeout: 10))
        app.openInApp(add)
        XCTAssert(app.textFields["addLink.text"].waitForExistence(timeout: 10), "New Link stuck behind Swipe Through")
        XCTAssertFalse(app.scrollViews["swipeQueue"].exists)
    }

    func testInboxDeepLinkClosesSwipeThrough() throws {
        let meID = try server.state(as: server.me).me
        let name = "Swipe Through \(shortID())"
        let chat = try server.startChat(name: name, members: [meID], as: server.friend)
        leaveAfterwards(chat.id)
        let link = try server.add(uniqueURL(), to: chat.id, as: server.friend)
        launch()
        waitForRow(link, in: "toWatch")
        pickChat(name)
        app.buttons["swipeQueue.open"].tap()
        let swipeQueue = app.scrollViews["swipeQueue"]
        XCTAssert(swipeQueue.waitForExistence(timeout: 10))

        XCUIDevice.shared.system.open(URL(string: "sharedlinks://inbox")!)
        let springBoard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let open = springBoard.alerts.buttons["Open"].firstMatch
        if open.waitForExistence(timeout: 5) { open.tap() }
        XCTAssert(app.wait(for: .runningForeground, timeout: 20), "Links did not open")
        XCTAssert(swipeQueue.waitForNonExistence(timeout: 10), "Swipe Through stayed open after the inbox deep link")
        XCTAssertTrue(app.buttons["chatPicker"].label.contains(name), "Links lost its in-memory chat selection")
    }

    func testSentShowsWhenTheFriendHasWatchedIt() throws {
        let link = try seed(by: server.me, note: "Sent \(shortID())")
        launch()
        app.tabBars.buttons["Sent"].tap()
        let row = waitForRow(link, in: "sent")
        XCTAssert(row.label.contains("Not seen yet"), row.label)

        try server.setSeen(link.id, true, as: server.friend)
        app.collectionViews["links.sent"].swipeDown() // pull to refresh
        waitFor(row, labelContaining: "Seen by Friend")
    }

    func testSentShowsLatestCommentAndFiltersToLinksWithComments() throws {
        let me = try server.state(as: server.me).me
        let name = "Sent Replies \(shortID())"
        let chat = try server.startChat(name: name, members: [me], as: server.friend)
        leaveAfterwards(chat.id)
        let replied = try server.add(uniqueURL(), to: chat.id, as: server.me)
        _ = try server.addComment(replied.id, body: "Older reply", as: server.friend)
        let latest = try server.addComment(replied.id, body: "Latest reply", as: server.friend)
        let noReply = try server.add(uniqueURL(), to: chat.id, as: server.me)

        launch()
        app.tabBars.buttons["Sent"].tap()
        pickChat(name)
        let repliedRow = waitForRow(replied, in: "sent")
        let noReplyRow = waitForRow(noReply, in: "sent")
        XCTAssert(repliedRow.label.contains("Friend: Latest reply"), repliedRow.label)
        XCTAssertFalse(repliedRow.label.contains("Older reply"), repliedRow.label)

        let filter = app.buttons["sent.filter"]
        filter.tap()
        app.buttons["sent.filter.withComments"].tap()
        XCTAssert(noReplyRow.waitForNonExistence(timeout: 5))
        XCTAssert(repliedRow.exists)

        let activity = app.buttons["activity.open"]
        XCTAssert(activity.isHittable, "Activity should be reachable from Sent")
        activity.tap()
        XCTAssert(app.buttons["activity.comment.\(replied.id).\(latest.id)"].waitForExistence(timeout: 10))
        app.buttons["Done"].tap()

        filter.tap()
        app.buttons["sent.filter.all"].tap()
        XCTAssert(noReplyRow.waitForExistence(timeout: 5))
    }

    func testSentWithCommentsOffersToShowAllWhenNothingMatches() throws {
        let me = try server.state(as: server.me).me
        let name = "Sent No Replies \(shortID())"
        let chat = try server.startChat(name: name, members: [me], as: server.friend)
        leaveAfterwards(chat.id)
        let link = try server.add(uniqueURL(), to: chat.id, as: server.me)

        launch()
        app.tabBars.buttons["Sent"].tap()
        pickChat(name)
        let sentRow = waitForRow(link, in: "sent")
        app.buttons["sent.filter"].tap()
        app.buttons["sent.filter.withComments"].tap()
        XCTAssert(sentRow.waitForNonExistence(timeout: 5))
        XCTAssert(app.staticTexts["No Sent Links With Comments"].exists)
        app.buttons["Show All Sent Links"].tap()
        XCTAssert(sentRow.waitForExistence(timeout: 5))
    }

    func testSearchFindsALinkByItsNote() throws {
        let word = "zebra\(shortID())"
        let match = try seed(by: server.friend, note: "Look, a \(word)")
        let other = try seed(by: server.friend, note: "Something else")
        launch()
        app.tabBars.buttons["Search"].tap()
        waitForRow(other, in: "all")

        // The search field stays tucked under the title until the list is pulled down.
        app.collectionViews["links.all"].swipeDown()
        let field = app.searchFields["Titles, people, notes"]
        XCTAssert(field.waitForExistence(timeout: 5))
        type(word, into: field)
        XCTAssert(row(match, in: "all").waitForExistence(timeout: 5))
        XCTAssert(row(other, in: "all").waitForNonExistence(timeout: 5), "a link that doesn't match")
    }

    func testSearchFiltersBySenderAndDateWithoutTyping() throws {
        let name = "Search \(shortID())"
        let me = try server.state(as: server.me).me
        let chat = try server.startChat(name: name, members: [me], as: server.friend)
        leaveAfterwards(chat.id)
        let mine = try server.add(uniqueURL(), to: chat.id, as: server.me)
        let friends = try server.add(uniqueURL(), to: chat.id, as: server.friend)
        launch()
        app.tabBars.buttons["Search"].tap()
        pickChat(name)
        let myRow = waitForRow(mine, in: "all")
        let friendRow = waitForRow(friends, in: "all")

        assertLargeTitle("All Links", above: app.buttons["search.sender"])
        app.buttons["search.sender"].tap()
        app.buttons["Friend"].tap()
        XCTAssert(myRow.waitForNonExistence(timeout: 5))
        XCTAssert(friendRow.exists)

        app.buttons["search.date"].tap()
        app.buttons["Last Month"].tap()
        XCTAssert(friendRow.waitForNonExistence(timeout: 5))
        let clearFilters = app.buttons["Clear Filters"]
        XCTAssert(clearFilters.waitForExistence(timeout: 5))
        clearFilters.tap()
        XCTAssert(myRow.waitForExistence(timeout: 5))
        XCTAssert(friendRow.exists)
    }

    func testSearchDistinguishesASenderNamedAnySender() throws {
        let api = server!
        let defaultLabel = "Any Sender"
        addTeardownBlock { try api.rename(to: "Friend", as: api.friend) }
        try api.rename(to: defaultLabel, as: api.friend)
        let name = "Search \(shortID())"
        let me = try api.state(as: api.me).me
        let chat = try api.startChat(name: name, members: [me], as: api.friend)
        leaveAfterwards(chat.id)
        let mine = try api.add(uniqueURL(), to: chat.id, as: api.me)
        let friends = try api.add(uniqueURL(), to: chat.id, as: api.friend)

        launch()
        app.tabBars.buttons["Search"].tap()
        pickChat(name)
        let myRow = waitForRow(mine, in: "all")
        let friendRow = waitForRow(friends, in: "all")
        let sender = app.buttons["search.sender"]
        XCTAssertEqual(sender.value as? String, defaultLabel)

        sender.tap()
        let namedSender = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", defaultLabel)).element(boundBy: 1)
        XCTAssert(namedSender.waitForExistence(timeout: 5))
        namedSender.tap()
        XCTAssert(myRow.waitForNonExistence(timeout: 5))
        XCTAssert(friendRow.exists)
        let selectedLabel = try XCTUnwrap(sender.value as? String)
        XCTAssertNotEqual(selectedLabel, defaultLabel, "An active sender filter must not read as unfiltered")

        sender.tap()
        app.buttons[defaultLabel].tap()
        XCTAssert(myRow.waitForExistence(timeout: 5))
        XCTAssert(friendRow.exists)
        XCTAssertEqual(sender.value as? String, defaultLabel)
    }

    func testFavoritesFromLinkPageAndRowCanBeSearchedAndRemoved() throws {
        let word = "weekend"
        let first = try seed(by: server.friend, note: "Pasta recipe for the weekend")
        let second = try seed(by: server.friend, note: "A short weekend walk with a view")
        let other = try seed(by: server.friend, note: "Weekend packing list")
        launch()
        waitForRow(second, in: "toWatch").tap()
        XCTAssert(page(second).waitForExistence(timeout: 10))
        let star = app.buttons["link.favorite"]
        XCTAssertEqual(star.label, "Add to Favorites")
        star.tap()
        waitFor(star, labelContaining: "Remove from Favorites")
        captureFavorites("Starred link page")
        app.navigationBars.buttons.firstMatch.tap()

        menu(on: waitForRow(first, in: "toWatch"), item: "Add to Favorites").tap()
        app.tabBars.buttons["Favorites"].tap()
        let latest = waitForRow(first, in: "favorites")
        let earlier = waitForRow(second, in: "favorites")
        XCTAssertLessThan(latest.frame.minY, earlier.frame.minY, "Newest star should be first")
        captureFavorites("Favorites list")

        app.tabBars.buttons["Search"].tap()
        waitForRow(other, in: "all")
        app.collectionViews["links.all"].swipeDown()
        type(word, into: app.searchFields["Titles, people, notes"])
        let scope = app.segmentedControls.buttons["Favorites"].firstMatch
        XCTAssert(scope.waitForExistence(timeout: 10), "missing Favorites search scope")
        scope.tap()
        waitForRow(first, in: "favorites")
        waitForRow(second, in: "favorites")
        XCTAssertFalse(row(other, in: "favorites").exists)

        menu(on: row(first, in: "favorites"), item: "Remove from Favorites").tap()
        XCTAssert(row(first, in: "favorites").waitForNonExistence(timeout: 10))
        XCTAssert(row(second, in: "favorites").exists)
    }

    private func captureFavorites(_ name: String) {
        guard ProcessInfo.processInfo.environment["LINKS_CAPTURE_FAVORITES_SCREENSHOTS"] == "1" else { return }
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testWidgetLinkOpensTheLinksPage() throws {
        let link = try seed(by: server.friend)
        let widget = URL(string: "sharedlinks://open/\(link.id)")!
        launch(opening: [widget])
        waitForRow(link, in: "toWatch")
        app.tabBars.buttons["Sent"].tap() // the page opens on the tab whose list has the link
        app.openInApp(widget)
        XCTAssert(page(link).waitForExistence(timeout: 10), "no page for the link")
        XCTAssert(app.tabBars.buttons["Queue"].isSelected)
        // It stays in the app, and doesn't count as watched.
        XCTAssertEqual(app.state, .runningForeground)
        let me = try server.state(as: server.me).me
        XCTAssertNil(try server.state(as: server.friend).link(link.id)?.seen[me], "the widget marked it watched")
    }

    func testSharedLinkPageOpensTheLinksPage() throws {
        let link = try seed(by: server.friend)
        let token = try XCTUnwrap(link.token, "the server gave the link no share token")
        // What a /l/ universal link hands the app; the Simulator can't open universal links.
        let shared = URL(string: "sharedlinks://l/\(token)")!
        launch(opening: [shared])
        waitForRow(link, in: "toWatch")
        app.tabBars.buttons["Sent"].tap()
        app.openInApp(shared)
        XCTAssert(page(link).waitForExistence(timeout: 10), "no page for the shared link")
        XCTAssert(app.tabBars.buttons["Queue"].isSelected)
        XCTAssertEqual(app.state, .runningForeground)
        let me = try server.state(as: server.me).me
        XCTAssertNil(try server.state(as: server.friend).link(link.id)?.seen[me], "the shared link marked it watched")
    }

    func testChatDeepLinkOpensTheChatFromFavorites() throws {
        let meID = try server.state(as: server.me).me
        let name = "Chat link \(shortID())"
        let chat = try server.startChat(name: name, members: [meID], as: server.friend)
        leaveAfterwards(chat.id)
        let link = try server.add(uniqueURL(), to: chat.id, as: server.friend)
        deleteAfterwards(link.id)
        try server.setFavorite(link.id, as: server.me)

        let chatURL = URL(string: "sharedlinks://g/\(chat.id)")!
        launch(opening: [chatURL])
        app.tabBars.buttons["Favorites"].tap()
        waitForRow(link, in: "favorites").tap()
        XCTAssert(page(link).waitForExistence(timeout: 10))

        app.openInApp(chatURL)
        XCTAssert(page(link).waitForNonExistence(timeout: 10), "chat link did not dismiss the Favorites link page")
        let picker = app.buttons["chatPicker"]
        XCTAssert(picker.waitForExistence(timeout: 10), "chat link left Favorites open")
        waitFor(picker, labelContaining: name)
        XCTAssert(app.tabBars.buttons["Queue"].isSelected)
        waitForRow(link, in: "toWatch")
    }

    func testWidgetDeepLinkOpensTheNewLinkSheet() throws {
        let add = URL(string: "sharedlinks://add")!
        launch(opening: [add])
        app.openInApp(add)
        XCTAssert(app.textFields["addLink.text"].waitForExistence(timeout: 10))
        XCTAssert(app.buttons["addLink.send"].exists)
        XCTAssertFalse(app.buttons["addLink.send"].isEnabled, "Send with nothing to send")
    }

    // MARK: Link pages

    func testTappingALinkShowsItsPage() throws {
        let note = "On the page \(shortID())"
        let link = try seed(by: server.friend, note: note)
        launch()
        waitForRow(link, in: "toWatch").tap()
        let page = page(link)
        XCTAssert(page.waitForExistence(timeout: 5), "no page for the link")
        XCTAssert(page.staticTexts[note].exists, "no note")
        XCTAssert(page.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "From Friend")).firstMatch.exists,
                  "no sender")
        XCTAssertEqual(app.buttons["linkPage.watch"].label, "Open in Browser")
        XCTAssertEqual(app.buttons["linkPage.markWatched"].label, "Mark as Seen")
        let me = try server.state(as: server.me).me
        XCTAssertNil(try server.state(as: server.friend).link(link.id)?.seen[me], "showing the page marked it watched")

        // React and mark it watched from the page, which stays. (Scrolled first: on an iPhone the
        // reactions start just above the floating tab bar.)
        page.swipeUp()
        app.buttons["reaction.😂"].tap()
        try server.eventually("my reaction") {
            try server.state(as: server.friend).link(link.id)?.reactions[me] == "😂" ? true : nil
        }
        app.buttons["linkPage.markWatched"].tap()
        try server.eventually("seen by me") { try server.state(as: server.friend).link(link.id)?.seen[me] }
        XCTAssert(app.buttons["linkPage.markNotWatched"].waitForExistence(timeout: 5))
        XCTAssert(page.exists, "marking it watched left the page")

        // Back on the list, it has gone from To Watch.
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssert(page.waitForNonExistence(timeout: 5), "still on the page")
        XCTAssert(app.collectionViews["links.toWatch"].waitForExistence(timeout: 5))
        XCTAssertFalse(row(link, in: "toWatch").exists, "still in To Watch")
    }

    /// The issue this page exists for (#7): watch it, come back, and you're on its page to react,
    /// instead of on a list it has already left. Opening it marked it watched (#76).
    func testComingBackFromWatchingLandsOnTheLinksPage() throws {
        let link = try seed(by: server.friend)
        launch()
        waitForRow(link, in: "toWatch").tap()
        XCTAssert(page(link).waitForExistence(timeout: 5), "no page for the link")

        let me = try server.state(as: server.me).me
        app.buttons["linkPage.watch"].tap()
        try server.eventually(timeout: 20, "seen by me") { try server.state(as: server.friend).link(link.id)?.seen[me] }
        let close = app.buttons["Close"]
        XCTAssert(close.waitForExistence(timeout: safariLaunch), "the in-app browser didn't open")
        XCTAssertEqual(app.state, .runningForeground)
        // Safari's remote accessibility element supplies a hit point at the edge of its rounded button.
        close.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssert(page(link).waitForExistence(timeout: 10), "not on the link's page")
        XCTAssert(app.buttons["linkPage.markNotWatched"].waitForExistence(timeout: 5), "not shown as watched")
        XCTAssertFalse(app.buttons["linkPage.markWatched"].exists, "still offers Mark as Watched")
    }

    func testNewLinkDeepLinkClosesInAppBrowser() throws {
        let link = try seed(by: server.friend)
        let add = URL(string: "sharedlinks://add")!
        launch(opening: [add])
        waitForRow(link, in: "toWatch").tap()
        XCTAssert(page(link).waitForExistence(timeout: 5), "no page for the link")

        app.buttons["linkPage.watch"].tap()
        let close = app.buttons["Close"]
        XCTAssert(close.waitForExistence(timeout: safariLaunch), "the in-app browser didn't open")

        app.openInApp(add)
        XCTAssert(app.textFields["addLink.text"].waitForExistence(timeout: 10), "New Link stuck behind the in-app browser")
        XCTAssertFalse(close.exists, "in-app browser stayed open after the New Link deep link")
    }

    func testSentLinksPageShowsWhoHasSeenIt() throws {
        let link = try seed(by: server.me)
        launch()
        app.tabBars.buttons["Sent"].tap()
        waitForRow(link, in: "sent").tap()
        let page = page(link)
        XCTAssert(page.waitForExistence(timeout: 5), "no page for the link")
        XCTAssert(page.staticTexts["Seen By"].exists)
        XCTAssertFalse(app.buttons["linkPage.markWatched"].exists, "offered to mark my own link watched")

        let receipt = page.descendants(matching: .any)
            .matching(NSPredicate(format: "label BEGINSWITH %@", "Friend")).firstMatch
        XCTAssert(receipt.waitForExistence(timeout: 5), "Friend isn't listed")
        XCTAssert(receipt.label.contains("Not yet"), receipt.label)

        try server.setSeen(link.id, true, as: server.friend)
        // The page follows the inbox, which the app polls every few seconds.
        waitFor(receipt, labelContaining: "now")
    }

    func testNudgeAnUnwatchedRecipientFromTheLinkPage() throws {
        let friendID = try server.state(as: server.friend).me
        let name = "Nudge \(shortID())"
        let chat = try server.startChat(name: name, members: [friendID], as: server.me)
        leaveAfterwards(chat.id)
        let link = try server.add(uniqueURL(), note: "Worth a watch", to: chat.id, as: server.me)
        launch()
        pickChat(name)
        app.tabBars.buttons["Sent"].tap()
        waitForRow(link, in: "sent").tap()
        let button = app.buttons["nudge.\(friendID)"]
        for _ in 0..<4 where !(button.exists && button.isHittable) { app.swipeUp() }
        XCTAssert(button.waitForExistence(timeout: 5))
        XCTAssertEqual(button.label, "Nudge")
        button.tap()
        waitFor(button, labelContaining: "Nudged")
        XCTAssertFalse(button.isEnabled)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Nudged recipient on link detail"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    // MARK: Comments

    func testReportingAPersonFromActivityShowsToast() throws {
        let link = try seed(by: server.me)
        let comment = try server.addComment(link.id, body: "Activity reply", as: server.friend)
        launch()
        let activity = app.buttons["activity.open"]
        XCTAssert(activity.waitForExistence(timeout: 10))
        activity.tap()
        let row = app.buttons["activity.comment.\(link.id).\(comment.id)"]
        XCTAssert(row.waitForExistence(timeout: 10))
        menu(on: row, item: "View Friend").tap()

        let report = app.buttons["personSheet.report"]
        XCTAssert(report.waitForExistence(timeout: 5))
        report.tap()
        app.buttons["Harassment or Bullying"].tap()

        let toast = app.staticTexts.matching(identifier: "toast.activity.message")
            .matching(NSPredicate(format: "label == %@", "Reported Friend")).firstMatch
        XCTAssert(toast.waitForExistence(timeout: 5))
        XCTAssert(app.navigationBars["Activity"].exists)
    }

    func testActivityShowsReactionsAndOpensComments() throws {
        let link = try seed(by: server.me, note: String(repeating: "Activity link with a long sender note. ", count: 18))
        let comment = try server.addComment(link.id, body: "Activity reply", as: server.friend)
        try server.react(link.id, emoji: "🧑🏽‍🚀", as: server.friend)
        launch()
        let activity = app.buttons["activity.open"]
        XCTAssert(activity.waitForExistence(timeout: 10))
        XCTAssertEqual(activity.label, "Activity")
        XCTAssertEqual(activity.value as? String, "1 unread")
        activity.tap()
        let unreadRow = app.buttons["activity.comment.\(link.id).\(comment.id)"]
        XCTAssert(unreadRow.waitForExistence(timeout: 10))
        XCTAssert(unreadRow.label.contains("Unread comment"))
        app.buttons["Done"].tap()
        XCTAssert(activity.waitForExistence(timeout: 5))
        XCTAssertEqual(activity.value as? String, "0 unread")
        launch()
        XCTAssert(activity.waitForExistence(timeout: 10))
        XCTAssertEqual(activity.value as? String, "0 unread")
        _ = try server.addComment(link.id, body: "A newer Activity reply", as: server.friend)
        launch()
        XCTAssert(activity.waitForExistence(timeout: 10))
        XCTAssertEqual(activity.value as? String, "1 unread")
        activity.tap()
        XCTAssert(unreadRow.waitForExistence(timeout: 10))
        XCTAssert(unreadRow.label.contains("Unread comment"))
        let reaction = scrolledTo(app.buttons["activity.reaction.\(link.id)"])
        XCTAssert(reaction.waitForExistence(timeout: 10))
        XCTAssert(reaction.label.contains("reacted 🧑🏽‍🚀"))
        reaction.tap()
        let reactionsHeading = app.staticTexts["Reactions"]
        XCTAssert(reactionsHeading.waitForExistence(timeout: 10))
        XCTAssert(reactionsHeading.isHittable)
        app.navigationBars.buttons.element(boundBy: 0).tap()
        let seen = scrolledTo(app.buttons["activity.seen.\(link.id)"])
        XCTAssert(seen.waitForExistence(timeout: 10))
        XCTAssert(seen.label.contains("saw your link"))
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Activity tab"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        seen.tap()
        let seenHeading = app.staticTexts["Seen By"]
        XCTAssert(seenHeading.waitForExistence(timeout: 10))
        XCTAssert(seenHeading.isHittable)
        XCTAssertLessThan(seenHeading.frame.maxY, app.textFields["comments.draft"].frame.minY)
        app.navigationBars.buttons.element(boundBy: 0).tap()
        let row = scrolledTo(unreadRow)
        XCTAssert(row.waitForExistence(timeout: 10))
        XCTAssert(row.label.contains("commented: Activity reply"))
        XCTAssertFalse(row.label.contains("Unread comment"), "Reading the thread from a Seen row should clear its comment dots")
        row.tap()
        XCTAssert(page(link).waitForExistence(timeout: 5))
        XCTAssert(app.staticTexts["Activity reply"].waitForExistence(timeout: 10))
        XCTAssert(app.staticTexts["Activity reply"].isHittable)
        XCTAssert(app.textFields["comments.draft"].exists)
        XCTAssertLessThan(app.staticTexts["Activity reply"].frame.maxY, app.textFields["comments.draft"].frame.minY)
        let landing = XCTAttachment(screenshot: app.screenshot())
        landing.name = "Activity comment landing"
        landing.lifetime = .keepAlways
        add(landing)
        XCTAssertFalse(app.buttons["comment.edit.\(comment.id)"].exists)
    }

    func testOpensACommentPhotoAtFullSize() throws {
        let link = try seed(by: server.friend)
        let comment = try server.addCommentPhoto(link.id, as: server.friend)
        XCTAssertEqual(comment.hasPhoto, true)
        launch()
        waitForRow(link, in: "toWatch").tap()
        let page = page(link)
        XCTAssert(page.waitForExistence(timeout: 5))
        XCTAssert(app.buttons["comments.attachPhoto"].waitForExistence(timeout: 10))
        let photo = app.buttons["comment.photo.\(comment.id)"]
        XCTAssert(photo.waitForExistence(timeout: 10))
        for _ in 0..<4 where !photo.isHittable { page.swipeUp() }
        photo.tap()
        let fullPhoto = app.images["comment.photo.fullSize"]
        XCTAssert(fullPhoto.waitForExistence(timeout: 5))
        app.buttons["Done"].tap()
        XCTAssert(fullPhoto.waitForNonExistence(timeout: 5))
    }

    func testCommentMentionAutocompleteAndSending() throws {
        let link = try seed(by: server.friend)
        let friendID = try server.state(as: server.friend).me
        launch()
        waitForRow(link, in: "toWatch").tap()
        let field = app.textFields["comments.draft"]
        XCTAssert(field.waitForExistence(timeout: 10))
        type("@Fri", into: field)
        let suggestion = app.buttons["comments.mention.\(friendID)"]
        XCTAssert(suggestion.waitForExistence(timeout: 10))
        suggestion.tap()
        XCTAssert(suggestion.waitForNonExistence(timeout: 5))
        app.buttons["comments.send"].tap()
        let posted = try server.eventually("mentioned comment") {
            try server.comments(link.id, as: server.friend).first { $0.body == "@Friend" }
        }
        XCTAssertEqual(posted.mentions, [friendID])
    }

    func testCommentThreadCRUDAndUnreadState() throws {
        let note = "Sender note stays separate \(shortID())"
        let link = try seed(by: server.friend, note: note)
        let friendComment = try server.addComment(link.id, body: "That ending!", as: server.friend)
        let me = try server.state(as: server.me).me
        XCTAssertNil(try server.state(as: server.me).link(link.id)?.seen[me])
        launch()
        let row = waitForRow(link, in: "toWatch")
        waitFor(row, labelContaining: "1 comment · New")
        row.tap()
        let page = page(link)
        XCTAssert(page.waitForExistence(timeout: 5))
        for _ in 0..<3 where !app.staticTexts["That ending!"].isHittable { page.swipeUp() }
        XCTAssert(app.staticTexts["That ending!"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["comment.edit.\(friendComment.id)"].exists)
        XCTAssertFalse(app.buttons["comment.delete.\(friendComment.id)"].exists)

        let field = app.textFields["comments.draft"]
        XCTAssert(field.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["comments.send"].isEnabled)
        type("   ", into: field)
        XCTAssertFalse(app.buttons["comments.send"].isEnabled, "whitespace must not send")
        type("I watched it twice", into: field)
        app.buttons["comments.send"].tap()
        let posted = try server.eventually("new comment") {
            try server.comments(link.id, as: server.friend).first { $0.body == "I watched it twice" }
        }
        let seenAt = try XCTUnwrap(server.state(as: server.me).link(link.id)?.seen[me])
        let edit = app.buttons["comment.edit.\(posted.id)"]
        for _ in 0..<4 where !edit.isHittable { page.swipeUp() }
        XCTAssert(edit.waitForExistence(timeout: 10))
        edit.tap()
        XCTAssertFalse(app.buttons["comments.attachPhoto"].exists)
        field.tap()
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: "I watched it twice".count))
        type("Even better the second time", into: field)
        app.buttons["comments.send"].tap()
        try server.eventually("edited comment") {
            try server.comments(link.id, as: server.friend).first {
                $0.id == posted.id && $0.body == "Even better the second time" && $0.editedAt != nil
            }
        }
        XCTAssertEqual(try server.state(as: server.me).link(link.id)?.note, note)
        XCTAssert(app.buttons["comments.attachPhoto"].waitForExistence(timeout: 5))
        let delete = app.buttons["comment.delete.\(posted.id)"]
        for _ in 0..<3 where !delete.isHittable { page.swipeUp() }
        delete.tap()
        app.buttons["Delete Comment"].tap()
        try server.eventually("comment deleted") {
            try server.comments(link.id, as: server.friend).count == 1 ? true : nil
        }
        app.navigationBars.buttons.element(boundBy: 0).tap()
        // Commenting marks the link seen; editing or deleting the comment doesn't undo it.
        XCTAssertEqual(try server.state(as: server.me).link(link.id)?.seen[me], seenAt)
        XCTAssert(row.waitForNonExistence(timeout: 10), "commented link stayed in Queue")
        app.tabBars.buttons["Seen"].tap()
        let seenRow = waitForRow(link, in: "watched")
        waitFor(seenRow, labelContaining: "1 comment")
        XCTAssertFalse(seenRow.label.contains("· New"), seenRow.label)
        app.quit()
        launch()
        app.tabBars.buttons["Seen"].tap()
        let readRow = waitForRow(link, in: "watched")
        XCTAssertFalse(readRow.label.contains("· New"), "read state lost after relaunch")

        try server.addComment(link.id, body: "Did you spot the cat?", as: server.friend)
        app.collectionViews["links.watched"].swipeDown()
        waitFor(readRow, labelContaining: "2 comments · New")
    }

    func testEditingCommentPreservesUnsentDraft() throws {
        let link = try seed(by: server.friend)
        let comment = try server.addComment(link.id, body: "Original comment", as: server.me)
        let draft = "An unsent reply"
        let revised = "Updated comment"
        launch()
        app.tabBars.buttons["Seen"].tap()
        waitForRow(link, in: "watched").tap()
        let page = page(link)
        XCTAssert(page.waitForExistence(timeout: 5))
        let field = app.textFields["comments.draft"]
        XCTAssert(field.waitForExistence(timeout: 5))
        let edit = app.buttons["comment.edit.\(comment.id)"]
        for _ in 0..<4 where !edit.isHittable { page.swipeUp() }
        XCTAssert(edit.waitForExistence(timeout: 10))
        type(draft, into: field)
        XCTAssertEqual(field.value as? String, draft)
        for _ in 0..<4 where !edit.isHittable { page.swipeUp() }
        edit.tap()
        let cancel = app.buttons["Cancel"]
        XCTAssert(cancel.waitForExistence(timeout: 5))
        cancel.tap()
        XCTAssert(cancel.waitForNonExistence(timeout: 5))
        XCTAssertEqual(field.value as? String, draft, "Cancel discarded the unsent draft")

        for _ in 0..<4 where !edit.isHittable { page.swipeUp() }
        edit.tap()
        XCTAssertEqual(field.value as? String, comment.body)
        field.tap()
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: comment.body.count))
        type(revised, into: field)
        app.buttons["comments.send"].tap()
        try server.eventually("edited comment") {
            try server.comments(link.id, as: server.me).first {
                $0.id == comment.id && $0.body == revised && $0.editedAt != nil
            }
        }
        XCTAssert(app.staticTexts[revised].waitForExistence(timeout: 10))
        XCTAssertEqual(field.value as? String, draft, "Save discarded the unsent draft")
    }

    func testCommentThreadRefreshesEditsWithoutActivityChanges() throws {
        let link = try seed(by: server.friend)
        let first = try server.addComment(link.id, body: "Original earlier comment", as: server.friend)
        let prefix = String(repeating: "Same prefix ", count: 10)
        let latest = try server.addComment(link.id, body: prefix + "original ending", as: server.friend)
        let before = try XCTUnwrap(server.state(as: server.me).link(link.id))
        launch()
        waitForRow(link, in: "toWatch").tap()
        let page = page(link)
        XCTAssert(page.waitForExistence(timeout: 5))
        for _ in 0..<3 where !app.staticTexts[first.body].isHittable { page.swipeUp() }
        XCTAssert(app.staticTexts[first.body].waitForExistence(timeout: 10))

        try server.editComment(first.id, body: "Updated earlier comment", as: server.friend)
        XCTAssert(app.staticTexts["Updated earlier comment"].waitForExistence(timeout: 30))
        try server.editComment(latest.id, body: prefix + "revised ending", as: server.friend)
        let edited = app.staticTexts.matching(NSPredicate(format: "label == %@", prefix + "revised ending")).firstMatch
        XCTAssert(edited.waitForExistence(timeout: 30))
        let after = try XCTUnwrap(server.state(as: server.me).link(link.id))
        XCTAssertEqual(after.commentCount, before.commentCount)
        XCTAssertEqual(after.lastComment, before.lastComment)
    }

    func testCommentThreadRefreshesAfterForegrounding() throws {
        let link = try seed(by: server.friend)
        launch()
        waitForRow(link, in: "toWatch").tap()
        let page = page(link)
        XCTAssert(page.waitForExistence(timeout: 5))
        for _ in 0..<3 where !app.staticTexts["comments.empty"].isHittable { page.swipeUp() }
        XCTAssert(app.staticTexts["comments.empty"].waitForExistence(timeout: 10))
        XCUIDevice.shared.press(.home)
        try server.addComment(link.id, body: "A fresh reply", as: server.friend)
        app.activate()
        XCTAssert(app.staticTexts["A fresh reply"].waitForExistence(timeout: 15))
        XCTAssertFalse(app.staticTexts["comments.empty"].exists)
    }

    func testReportingACommentHidesOnlyThatComment() throws {
        let link = try seed(by: server.friend, note: "Keep this link")
        let comment = try server.addComment(link.id, body: "A reportable comment", as: server.friend)
        launch()
        waitForRow(link, in: "toWatch").tap()
        let page = page(link)
        XCTAssert(page.waitForExistence(timeout: 5))
        let report = app.buttons["comment.report.\(comment.id)"]
        for _ in 0..<4 where !report.isHittable { page.swipeUp() }
        XCTAssert(report.waitForExistence(timeout: 10))
        report.tap()
        app.buttons["Harassment or Bullying"].tap()
        XCTAssert(app.staticTexts["comments.empty"].waitForExistence(timeout: 10))
        XCTAssertEqual(try server.comments(link.id, as: server.me).count, 0)
        XCTAssertEqual(try server.comments(link.id, as: server.friend).count, 1)
        XCTAssertNotNil(try server.state(as: server.me).link(link.id))
    }

    func testReportingAndBlockingAPersonFromAComment() throws {
        let api = server!
        let friendID = try api.state(as: api.friend).me
        let link = try api.add(uniqueURL(), as: api.me)
        addTeardownBlock {
            try? api.unblock(friendID, as: api.me)
            try? api.delete(link.id, as: api.me)
        }
        let comment = try api.addComment(link.id, body: "A comment from Friend", as: api.friend)
        launch()
        app.tabBars.buttons["Sent"].tap()
        waitForRow(link, in: "sent").tap()
        let page = page(link)
        XCTAssert(page.waitForExistence(timeout: 5))
        let person = app.buttons["comment.person.\(comment.id)"]
        for _ in 0..<4 where !person.isHittable { page.swipeUp() }
        XCTAssert(person.isHittable)
        person.tap()

        let report = app.buttons["personSheet.report"]
        XCTAssert(report.waitForExistence(timeout: 5))
        report.tap()
        app.buttons["Harassment or Bullying"].tap()
        XCTAssert(app.staticTexts["Reported Friend"].waitForExistence(timeout: 5))
        XCTAssertEqual(try api.comments(link.id, as: api.me).map(\.id), [comment.id])
        XCTAssertTrue(person.isHittable)
        person.tap()

        let block = app.buttons["personSheet.block"]
        XCTAssert(block.waitForExistence(timeout: 5))
        block.tap()
        let confirmation = app.alerts["Block Friend?"]
        XCTAssert(confirmation.buttons["Block and Report"].waitForExistence(timeout: 5))
        confirmation.buttons["Cancel"].tap()
        XCTAssertEqual(try api.state(as: api.me).blocked, [])
        block.tap()
        confirmation.buttons["Block"].tap()

        XCTAssert(app.staticTexts["comments.empty"].waitForExistence(timeout: 5))
        try api.eventually("blocked Friend") { try api.state(as: api.me).blocked.contains(friendID) ? true : nil }
        XCTAssertEqual(try api.comments(link.id, as: api.me).count, 0)
        XCTAssertEqual(try api.comments(link.id, as: api.friend).map(\.id), [comment.id])
    }

    // MARK: Changes

    func testAddingALinkInTheAppSendsIt() throws {
        launch()
        let url = uniqueURL()
        let note = "Added in the app \(shortID())"
        app.buttons["newLink"].tap()
        let text = app.textFields["addLink.text"]
        XCTAssert(text.waitForExistence(timeout: 5))
        type(url, into: text)
        let noteField = app.textFields["addLink.note"]
        type(note, into: noteField)
        app.buttons["addLink.send"].tap()

        // The sheet closes and the app switches to Sent, which has the new link.
        XCTAssert(text.waitForNonExistence(timeout: 10), "the New Link sheet stayed open")
        let link = try server.eventually("the new link") {
            try server.state(as: server.friend).links.first { $0.url == url }
        }
        deleteAfterwards(link.id)
        let me = try server.state(as: server.me).me
        XCTAssertEqual(link.note, note)
        XCTAssertEqual(link.addedBy, me)
        XCTAssert(app.tabBars.buttons["Sent"].isSelected)
        XCTAssert(row(link, in: "sent").waitForExistence(timeout: 5))
    }

    func testDuplicateSendToastOpensTheExistingLink() throws {
        let link = try seed(by: server.friend, note: "Original note")
        launch()
        waitForRow(link, in: "toWatch")
        app.buttons["newLink"].tap()
        let text = app.textFields["addLink.text"]
        XCTAssert(text.waitForExistence(timeout: 5))
        type(link.url, into: text)
        app.buttons["addLink.send"].tap()

        let toast = app.buttons["toast.openExistingLink"]
        XCTAssert(toast.waitForExistence(timeout: 10), "no action for the duplicate link")
        toast.tap()
        XCTAssert(page(link).waitForExistence(timeout: 10), "the original link page didn't open")
        let me = try server.state(as: server.me).me
        let existing = try XCTUnwrap(server.state(as: server.friend).link(link.id))
        XCTAssertEqual(existing.note, "Original note")
        XCTAssertNil(existing.seen[me])
    }

    func testServerErrorsAreShown() throws {
        launch()
        app.buttons["newLink"].tap()
        let text = app.textFields["addLink.text"]
        XCTAssert(text.waitForExistence(timeout: 5))
        // A bare domain: the app finds a link in it, but the server wants a path and refuses it.
        type("example.com", into: text)
        app.buttons["addLink.send"].tap()

        let alert = app.alerts["Couldn't Do That"]
        XCTAssert(alert.waitForExistence(timeout: 10))
        XCTAssert(alert.staticTexts["That doesn't look like a link."].exists)
        alert.buttons["OK"].tap()
        XCTAssert(alert.waitForNonExistence(timeout: 5))
        XCTAssert(app.buttons["addLink.send"].exists, "Send didn't come back after the failed send")

        // The sheet stays, with what was typed, so it can be fixed and sent again.
        XCTAssert(text.waitForExistence(timeout: 2), "the New Link sheet closed")
        XCTAssertEqual(text.value as? String, "example.com")
        app.navigationBars["New Link"].buttons["Cancel"].tap()

        app.buttons["account"].tap()
        let drafts = app.descendants(matching: .any)["profile.drafts"].firstMatch
        for _ in 0..<6 where !(drafts.exists && drafts.isHittable) { app.swipeUp() }
        XCTAssert(drafts.isHittable)
        drafts.tap()
        XCTAssert(app.navigationBars["Drafts"].waitForExistence(timeout: 5))
        let draft = app.staticTexts.matching(identifier: "draft.url")
            .matching(NSPredicate(format: "label CONTAINS %@", "example.com")).firstMatch
        XCTAssert(draft.waitForExistence(timeout: 5))
        draft.swipeLeft()
        app.buttons["Delete"].tap()
        XCTAssert(draft.waitForNonExistence(timeout: 5))
    }

    func testReactingAndEditingTheNote() throws {
        // On my own link: only the sender can write a link's note.
        let link = try seed(by: server.me)
        launch()
        app.tabBars.buttons["Sent"].tap()
        let row = waitForRow(link, in: "sent")
        let me = try server.state(as: server.me).me

        menu(on: row, item: "❤️").tap()
        try server.eventually("my reaction") {
            try server.state(as: server.friend).link(link.id)?.reactions[me] == "❤️" ? true : nil
        }
        waitFor(row, labelContaining: "❤️ You")

        let note = "Watch with sound \(shortID())"
        menu(on: row, item: "Add Note").tap()
        let alert = app.alerts["Add Note"]
        let field = alert.textFields.firstMatch
        XCTAssert(field.waitForExistence(timeout: 5))
        type(note, into: field)
        alert.buttons["Save"].tap()
        try server.eventually("the note") {
            try server.state(as: server.friend).link(link.id)?.note == note ? true : nil
        }
        waitFor(row, labelContaining: note)
    }

    func testAFriendsLinkHasNoNoteEditing() throws {
        let link = try seed(by: server.friend)
        launch()
        let row = waitForRow(link, in: "toWatch")
        XCTAssert(menu(on: row, item: "Report…").exists)
        XCTAssertFalse(app.buttons["Add Note"].exists)
    }

    // MARK: Reports and blocks

    func testReportingALinkHidesItForMeOnly() throws {
        let link = try seed(by: server.friend)
        launch()
        let row = waitForRow(link, in: "toWatch")
        menu(on: row, item: "Report…").tap()
        let reason = app.buttons["Offensive or Inappropriate"]
        XCTAssert(reason.waitForExistence(timeout: 5), "no report reasons")
        reason.tap()
        XCTAssert(row.waitForNonExistence(timeout: 5), "still in To Watch")
        try server.eventually("hidden for me") { try server.state(as: server.me).link(link.id) == nil ? true : nil }
        XCTAssertNotNil(try server.state(as: server.friend).link(link.id), "hidden for the sender too")
    }

    func testBlockingAndUnblockingSomeone() throws {
        let link = try seed(by: server.friend)
        let friendID = try server.state(as: server.friend).me
        let api = server!
        addTeardownBlock { try? api.unblock(friendID, as: api.me) }
        launch()
        let row = waitForRow(link, in: "toWatch")
        menu(on: row, item: "Block Friend…").tap()
        let block = app.alerts["Block Friend?"].buttons["Block"]
        XCTAssert(block.waitForExistence(timeout: 5), "no block confirmation")
        block.tap()
        XCTAssert(row.waitForNonExistence(timeout: 5), "still in To Watch")
        try server.eventually("blocked") { try server.state(as: server.me).blocked == [friendID] ? true : nil }

        app.buttons["account"].tap()
        app.buttons["blockedPeople"].tap()
        let unblock = app.buttons["unblock.\(friendID)"]
        XCTAssert(unblock.waitForExistence(timeout: 5), "not under Blocked People")
        unblock.tap()
        XCTAssert(app.staticTexts["No One Blocked"].waitForExistence(timeout: 5))
        app.buttons["Done"].tap()
        XCTAssert(row.waitForExistence(timeout: 10), "their link didn't come back")
        XCTAssertEqual(try server.state(as: server.me).blocked, [])
    }

    func testInvitingAFriendMakesALinkToSendAndCancelsIt() throws {
        launch()
        app.buttons["account"].tap()
        app.buttons["People"].tap()
        let invite = app.buttons["inviteFriend"]
        XCTAssert(invite.waitForExistence(timeout: 5), "no Invite a Friend")
        invite.tap()
        XCTAssert(app.staticTexts["Starts a chat with just you two."].waitForExistence(timeout: 5), "All Chats invites someone into a chat with just me")
        app.buttons["Cancel"].tap()
        app.buttons["Done"].tap()

        let everyone = try XCTUnwrap(server.state(as: server.me).groups.first(where: \.isDefault))
        pickChat(everyone.name.isEmpty ? "Everyone" : everyone.name)
        app.buttons["account"].tap()
        app.buttons["People"].tap()
        app.buttons["inviteFriend"].tap()
        XCTAssert(app.staticTexts["Starts a chat with just you two."].waitForExistence(timeout: 5), "Everyone invites someone into a chat with just me")
        let destination = app.descendants(matching: .any)["invite.chat"].firstMatch
        XCTAssert(app.staticTexts["Just You Two"].exists || (destination.exists &&
            (destination.label.contains("Just You Two") || destination.value as? String == "Just You Two")))
        let existing = Set(try server.pendingInvites(as: server.me).map(\.id))
        app.buttons["createInvite"].tap()
        XCTAssert(app.buttons["sendInvite"].waitForExistence(timeout: 30), "no invite link to send")
        let created = try XCTUnwrap(server.pendingInvites(as: server.me).first { !existing.contains($0.id) })
        XCTAssertNil(created.groupID, "an invite from Everyone must not grant access to Everyone")
        XCTAssert(app.staticTexts["Starts a chat with just you two. The link works once, for a week."].waitForExistence(timeout: 5))
        app.navigationBars["Add Friend"].buttons["Done"].tap()
        let pending = app.staticTexts["Invite link"]
        XCTAssert(pending.waitForExistence(timeout: 5), "not under Invited")
        swipe(pending, revealing: app.buttons["Cancel Invite"])
        app.buttons["Cancel Invite"].tap()
        XCTAssert(pending.waitForNonExistence(timeout: 5), "still under Invited")
        app.buttons["Done"].tap()
    }

    func testSendingAndCancellingAFriendRequestByEmail() throws {
        launch()
        app.buttons["account"].tap()
        app.buttons["People"].tap()
        app.buttons["inviteFriend"].tap()
        XCTAssert(app.navigationBars["Add Friend"].waitForExistence(timeout: 5))
        let email = "friend-\(shortID().lowercased())@example.com"
        let field = app.textFields["friendRequest.email"]
        XCTAssert(field.waitForExistence(timeout: 5), "no friend request email field")
        type(email, into: field)
        app.buttons["friendRequest.send"].tap()
        XCTAssert(app.staticTexts["Request sent. If they have a Links account with that email, they’ll see it under People."].waitForExistence(timeout: 10))
        app.navigationBars["Add Friend"].buttons["Done"].tap()

        let pending = app.staticTexts[email]
        XCTAssert(pending.waitForExistence(timeout: 5), "not under Sent Requests")
        swipe(pending, revealing: app.buttons["Cancel Request"])
        app.buttons["Cancel Request"].tap()
        XCTAssert(pending.waitForNonExistence(timeout: 5), "still under Sent Requests")
        app.buttons["Done"].tap()
    }

    func testCancellingAFriendRequestThatsAlreadyGoneSaysSoAndDropsIt() throws {
        let email = "gone-\(shortID().lowercased())@example.com"
        let id = try server.sendFriendRequest(email: email, as: server.me)
        launch()
        app.buttons["account"].tap()
        app.buttons["People"].tap()
        let pending = app.staticTexts[email]
        XCTAssert(pending.waitForExistence(timeout: 5), "not under Sent Requests")
        try server.cancelFriendRequest(id, as: server.spare)
        XCTAssert(pending.exists, "request disappeared before tapping Cancel")
        swipe(pending, revealing: app.buttons["Cancel Request"])
        app.buttons["Cancel Request"].tap()

        let alert = app.alerts["Couldn't Do That"]
        XCTAssert(alert.waitForExistence(timeout: 10), "no alert")
        XCTAssert(alert.staticTexts["That friend request is no longer pending."].exists)
        alert.buttons["OK"].tap()
        XCTAssert(alert.waitForNonExistence(timeout: 5))
        XCTAssert(app.buttons["inviteFriend"].exists, "People closed")
        XCTAssert(pending.waitForNonExistence(timeout: 5), "still under Sent Requests")
        app.buttons["Done"].tap()
    }

    func testCancellingAnInviteThatsAlreadyGoneSaysSoAndDropsIt() throws {
        let id = try server.invite(email: "gone@example.com", as: server.me)
        launch()
        app.buttons["account"].tap()
        app.buttons["People"].tap()
        let pending = app.staticTexts["gone@example.com"]
        XCTAssert(pending.waitForExistence(timeout: 5), "not under Invited")
        // Cancelled on another phone (or used) while this one still lists it.
        try server.cancelInvite(id, as: server.me)
        swipe(pending, revealing: app.buttons["Cancel Invite"])
        app.buttons["Cancel Invite"].tap()

        let alert = app.alerts["Couldn't Do That"]
        XCTAssert(alert.waitForExistence(timeout: 10), "no alert")
        XCTAssert(alert.staticTexts["That invite was already used or cancelled."].exists)
        alert.buttons["OK"].tap()
        XCTAssert(alert.waitForNonExistence(timeout: 5))
        XCTAssert(app.buttons["inviteFriend"].exists, "People closed")
        XCTAssert(pending.waitForNonExistence(timeout: 5), "put back under Invited")
        app.buttons["Done"].tap()
    }

    func testReactingFromTheFeed() throws {
        let link = try seed(by: server.friend)
        launch()
        let row = waitForRow(link, in: "toWatch")
        let me = try server.state(as: server.me).me

        let react = app.buttons["react.\(link.id)"]
        XCTAssertEqual(react.label, "React")
        // A generous target (TestFlight feedback: "the reaction trigger is quite small"): it runs
        // to the row's trailing edge and takes a tap well away from the smiley itself.
        XCTAssertGreaterThanOrEqual(react.frame.width, 48)
        XCTAssertGreaterThanOrEqual(react.frame.height, 48)
        XCTAssertEqual(react.frame.maxX, row.frame.maxX, accuracy: 1)
        react.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.9)).tap()
        let heart = app.buttons["reaction.❤️"]
        XCTAssert(heart.waitForExistence(timeout: 5), "no reaction bar")
        heart.tap()
        XCTAssert(heart.waitForNonExistence(timeout: 5), "the reaction bar stayed open")
        waitFor(row, labelContaining: "❤️ You")
        try server.eventually("my reaction") {
            try server.state(as: server.friend).link(link.id)?.reactions[me] == "❤️" ? true : nil
        }
        XCTAssertEqual(react.label, "Your reaction, ❤️")
        // The react button sits on the row, but tapping it mustn't open the link's page.
        XCTAssertFalse(page(link).exists, "the link's page opened")
        XCTAssert(row.exists)

        // Picking the same one again takes it back.
        react.tap()
        XCTAssert(heart.waitForExistence(timeout: 5))
        heart.tap()
        try server.eventually("no reaction") {
            try server.state(as: server.friend).link(link.id)?.reactions[me] == nil ? true : nil
        }
        XCTAssertEqual(react.label, "React")
    }

    func testCustomReactionFromTheFeedShowsOnThePageAndInSent() throws {
        let link = try seed(by: server.friend)
        let emoji = "👩🏽‍💻"
        let me = try server.state(as: server.me).me
        launch()
        let row = waitForRow(link, in: "toWatch")
        app.buttons["react.\(link.id)"].tap()
        let choose = app.buttons["reaction.custom"]
        XCTAssert(choose.waitForExistence(timeout: 5))
        choose.tap()

        let field = app.textFields["reaction.emoji"]
        let confirm = app.buttons["reaction.confirm"]
        XCTAssert(field.waitForExistence(timeout: 5))
        XCTAssertFalse(confirm.isEnabled)
        field.typeText(emoji)
        XCTAssert(confirm.isEnabled)
        confirm.tap()

        waitFor(row, labelContaining: "\(emoji) You")
        try server.eventually("custom reaction saved") {
            try server.state(as: server.friend).link(link.id)?.reactions[me] == emoji ? true : nil
        }
        row.tap()
        XCTAssert(page(link).waitForExistence(timeout: 5))
        let remove = app.buttons["reaction.currentCustom"]
        XCTAssert(remove.exists)
        XCTAssertEqual(remove.label, "Remove your reaction, \(emoji)")

        app.terminate()
        launch(as: server.friend)
        app.tabBars.buttons["Sent"].tap()
        let sent = waitForRow(link, in: "sent")
        waitFor(sent, labelContaining: "\(emoji) ")
        sent.tap()
        XCTAssert(page(link).buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "\(emoji) "))
            .firstMatch.waitForExistence(timeout: 5))
    }

    func testDeletingALinkRemovesItForEveryone() throws {
        let link = try seed(by: server.me)
        launch()
        app.tabBars.buttons["Sent"].tap()
        let row = waitForRow(link, in: "sent")
        let delete = app.collectionViews["links.sent"].buttons["Delete"]
        swipe(row, revealing: delete)
        delete.tap()

        let confirm = app.sheets.buttons["Delete"]
        XCTAssert(confirm.waitForExistence(timeout: 5), "no delete confirmation")
        confirm.tap()
        XCTAssert(row.waitForNonExistence(timeout: 5))
        try server.eventually("the link gone") {
            try server.state(as: server.friend).link(link.id) == nil ? true : nil
        }
    }

    // MARK: Account

    func testTheProfileShowsWhoIsSignedIn() throws {
        launch()
        app.buttons["account"].tap()
        let email = app.staticTexts["profile.email"]
        XCTAssert(email.waitForExistence(timeout: 5), "no email on the profile")
        XCTAssertEqual(email.label, "me@e2e.test")
        XCTAssertFalse(app.staticTexts["profile.name"].label.isEmpty, "no name on the profile")
        XCTAssert(app.buttons["people"].exists, "no People on the profile")
        app.buttons["Done"].tap()
        XCTAssert(email.waitForNonExistence(timeout: 5), "Done didn't close the profile")
    }

    /// The photo picker runs out of process, so the photo goes up through the API; this checks the
    /// profile shows it and can take it away again.
    func testRemovingTheProfilePhotoGoesBackToInitials() throws {
        let api = server!
        try api.setPhoto(as: api.me)
        addTeardownBlock { try? api.removePhoto(as: api.me) }
        launch()
        app.buttons["account"].tap()
        let photo = app.buttons["profile.photo"]
        XCTAssert(photo.waitForExistence(timeout: 5), "no photo row on the profile")
        XCTAssertEqual(photo.label, "Change Profile Photo")
        photo.tap()
        let remove = app.buttons["Remove Photo"]
        XCTAssert(remove.waitForExistence(timeout: 5), "no Remove Photo in the photo menu")
        remove.tap()
        try api.eventually("the photo removed") { try api.avatar(as: api.me) == nil ? true : nil }
        XCTAssert(app.buttons["Add Profile Photo"].waitForExistence(timeout: 10), "the profile still offers to change the photo")
    }

    func testDailyCatchUpPersistsAcrossLaunches() throws {
        try server.disableCatchUp(as: server.me)
        let api = server!
        addTeardownBlock { try? api.disableCatchUp(as: api.me) }
        launch()
        app.buttons["account"].tap()
        scrolledTo(app.buttons["notify.catchup"]).tap()
        app.buttons.matching(NSPredicate(format: "label == %@", "Daily Catch-Up")).firstMatch.tap()
        XCTAssert(scrolledTo(app.datePickers["notify.catchupTime"]).waitForExistence(timeout: 10))
        try api.eventually("catch-up enabled") {
            try api.notifications(as: api.me)?.catchup?.time == "18:00" ? true : nil
        }
        app.terminate()
        launch()
        app.buttons["account"].tap()
        XCTAssert(scrolledTo(app.datePickers["notify.catchupTime"]).waitForExistence(timeout: 10))
    }

    func testNotificationTogglesSaveEachSetting() throws {
        let api = server!
        guard try api.notifications(as: api.me) != nil else {
            return XCTFail("this server has no notification settings (GET /api/me has no notifications)")
        }
        try api.setNotifications(watched: true, reactions: true, as: api.me)
        addTeardownBlock { try? api.setNotifications(watched: true, reactions: true, as: api.me) }
        launch()
        app.buttons["account"].tap()
        let watched = scrolledTo(app.switches["notify.watched"])
        let reactions = app.switches["notify.reactions"]
        XCTAssert(watched.waitForExistence(timeout: 10), "no watched toggle on the profile")
        XCTAssertEqual(watched.value as? String, "1")
        XCTAssertEqual(reactions.value as? String, "1")

        flip(watched, to: "0")
        try api.eventually("watched pushes off") {
            try api.notifications(as: api.me) == .init(watched: false, reactions: true) ? true : nil
        }
        flip(reactions, to: "0")
        try api.eventually("reaction pushes off") {
            try api.notifications(as: api.me) == .init(watched: false, reactions: false) ? true : nil
        }
        flip(watched, to: "1")
        try api.eventually("watched pushes back on") {
            try api.notifications(as: api.me) == .init(watched: true, reactions: false) ? true : nil
        }
    }

    func testSigningOutReturnsToSignIn() throws {
        launch(as: server.spare)
        app.buttons["account"].tap()
        XCTAssert(app.staticTexts["profile.email"].waitForExistence(timeout: 5), "the profile didn't open")
        // The Help rows start below the fold, and a List only makes the rows on screen.
        XCTAssert(scrolledTo(app.descendants(matching: .any)["Privacy Policy"]).exists,
                  "no Privacy Policy in the profile")
        scrolledTo(app.buttons["About Links"]).tap()
        let about = app.alerts.firstMatch
        XCTAssert(about.waitForExistence(timeout: 5), "About Links didn't open")
        XCTAssert(about.label.hasPrefix("Links "), "the About title has no version: \(about.label)")
        let fullNotice = about.staticTexts.containing(NSPredicate(format: "label CONTAINS %@",
                                                                  "Facebook is a trademark of Meta Platforms, Inc."))
        XCTAssert(fullNotice.firstMatch.exists, "About Links doesn't list every platform's owner")
        about.buttons["OK"].tap()
        XCTAssert(about.waitForNonExistence(timeout: 5))
        let signOut = scrolledTo(app.buttons["Sign Out"])
        XCTAssert(signOut.waitForExistence(timeout: 5))
        signOut.tap()
        let signIn = app.buttons["signIn"]
        XCTAssert(signIn.waitForExistence(timeout: 10))
        XCTAssert(app.descendants(matching: .any)["signIn.privacy"].exists, "no Privacy Policy on the sign-in screen")
        XCTAssert(app.descendants(matching: .any)["trademarkNotice"].exists, "no trademark notice on the sign-in screen")
        XCTAssertFalse(app.tabBars.firstMatch.exists)
        XCTAssertEqual(app.buttons["Create Account"].frame.width, signIn.frame.width, accuracy: 1,
                       "the sign-in buttons differ in width")
        // The server ended that session too.
        try server.eventually("the session ended") {
            try server.status("GET", "api/state", as: server.spare) == 401 ? true : nil
        }
    }

    func testSignedOutChatInviteExplainsWhoCanJoin() throws {
        let chat = try server.startChat(name: "Invites \(shortID())", as: server.me)
        leaveAfterwards(chat.id)
        let chatToken = try server.chatInvite(to: chat.id, as: server.me)
        let personalToken = try server.invite(as: server.friend)
        app.launchEnvironment = [
            "LINKS_SERVER_URL": server.url.absoluteString,
            "LINKS_DEV_TOKEN": "expired-session",
            "LINKS_UI_TESTS": "1",
        ]
        let invites = [chatToken, personalToken, "invalid"].map { URL(string: "sharedlinks://invite/\($0)")! }
        app.prepareToOpen(invites)
        app.prepareToQuit()
        app.launch()
        XCTAssert(app.buttons["signIn"].waitForExistence(timeout: 20), "no signed-out screen")
        XCTAssertFalse(app.descendants(matching: .any)["invited"].exists)
        XCTAssertTrue(app.buttons["Create Account"].isEnabled)
        app.launchEnvironment.removeValue(forKey: "LINKS_DEV_TOKEN")

        app.openInApp(invites[0])
        let invited = app.descendants(matching: .any)["invited"]
        XCTAssert(invited.waitForExistence(timeout: 10))
        let chatCopy = "You’re invited to a chat. Sign in or create an account to join."
        let resolved = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", chatCopy), object: invited)
        wait(for: [resolved], timeout: 10)
        XCTAssert(app.buttons["Create Account"].exists)
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "Signed-out chat invite"
        attachment.lifetime = .keepAlways
        add(attachment)

        for invite in invites.dropFirst() {
            app.openInApp(invite)
            XCTAssert(invited.waitForExistence(timeout: 10))
            XCTAssertEqual(invited.label, "You’re invited. Sign in or create an account to join.")
        }
    }

    func testDeletingTheAccountSignsOutAndDeletesTheLinksItSent() throws {
        // An account of its own: deleting "Me" would sign every later test out.
        let sent = try seed(by: server.deletable, note: "Mine \(shortID())")
        let friends = try seed(by: server.friend)
        let others = try seed(by: server.me)
        try server.setSeen(friends.id, true, as: server.deletable)
        let deleted = try server.state(as: server.deletable).me
        launch(as: server.deletable)
        app.tabBars.buttons["Sent"].tap()
        waitForRow(sent, in: "sent") // so the warning can count it

        app.buttons["account"].tap()
        scrolledTo(app.buttons["Delete Account…"]).tap()
        let alert = app.alerts["Delete Your Account?"]
        XCTAssert(alert.waitForExistence(timeout: 5), "no confirmation")
        let warning = NSPredicate(format: "label CONTAINS %@", "the link you sent and its note (your friends lose it too)")
        XCTAssert(alert.staticTexts.matching(warning).firstMatch.exists, "the warning doesn't say what goes")
        alert.buttons["Delete Account"].tap()

        XCTAssert(app.buttons["signIn"].waitForExistence(timeout: 15), "not back at sign-in")
        XCTAssertFalse(app.tabBars.firstMatch.exists)
        XCTAssertEqual(try server.status("GET", "api/state", as: server.deletable), 401)
        let state = try server.state(as: server.friend)
        XCTAssertNil(state.link(sent.id), "the link they sent is still there")
        let kept = try XCTUnwrap(state.link(friends.id), "the friend's link went")
        XCTAssertNil(kept.seen[deleted], "their watched mark is still there")

        // The friend no longer has it to watch.
        launch(as: server.friend)
        waitForRow(others, in: "toWatch")
        XCTAssertFalse(row(sent, in: "toWatch").exists, "the friend still has it")
    }

    // MARK: Chats

    func testChatTasteMatchCountsAllAndOpensTheLatestThreeLinkPages() throws {
        let meID = try server.state(as: server.me).me
        let name = "Taste \(shortID())"
        let chat = try server.startChat(name: name, members: [meID], as: server.friend)
        leaveAfterwards(chat.id)
        var matches: [LinksServer.Link] = []
        for _ in 0..<4 {
            let link = try server.add(uniqueURL(), to: chat.id, as: server.friend)
            try server.react(link.id, emoji: "❤️", as: server.me)
            try server.react(link.id, emoji: "🔥", as: server.friend)
            matches.append(link)
        }
        let oneSided = try server.add(uniqueURL(), to: chat.id, as: server.friend)
        try server.react(oneSided.id, emoji: "❤️", as: server.me)
        launch()
        pickChat(name)
        openChatPicker()
        app.buttons["Chat Info"].tap()
        let summary = app.staticTexts["tasteMatch.summary"]
        XCTAssert(summary.waitForExistence(timeout: 5))
        XCTAssertEqual(summary.label, "You and Friend both loved 4 links")
        XCTAssertFalse(app.buttons["tasteMatch.link.\(matches[0].id)"].exists)
        XCTAssertFalse(app.buttons["tasteMatch.link.\(oneSided.id)"].exists)
        for link in matches.suffix(3).reversed() {
            scrolledTo(app.buttons["tasteMatch.link.\(link.id)"]).tap()
            XCTAssert(app.scrollViews["linkPage.\(link.id)"].waitForExistence(timeout: 5))
            app.navigationBars.buttons.element(boundBy: 0).tap()
            openChatPicker()
            app.buttons["Chat Info"].tap()
        }
        let state = try server.state(as: server.me)
        XCTAssert(matches.allSatisfy { state.link($0.id)?.seen[meID] == nil }, "browsing matches marked links seen")
    }

    func testChatTasteMatchShowsAnEmptyStateForOneSidedLoves() throws {
        let meID = try server.state(as: server.me).me
        let name = "New taste \(shortID())"
        let chat = try server.startChat(name: name, members: [meID], as: server.friend)
        leaveAfterwards(chat.id)
        let link = try server.add(uniqueURL(), to: chat.id, as: server.friend)
        try server.react(link.id, emoji: "❤️", as: server.me)
        launch()
        pickChat(name)
        openChatPicker()
        app.buttons["Chat Info"].tap()
        XCTAssert(app.staticTexts["tasteMatch.empty"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["tasteMatch.summary"].exists)
        XCTAssertFalse(app.buttons["tasteMatch.link.\(link.id)"].exists)
    }

    func testChatTasteMatchOpensFromTheChatsList() throws {
        let meID = try server.state(as: server.me).me
        let name = "List taste \(shortID())"
        let chat = try server.startChat(name: name, members: [meID], as: server.friend)
        leaveAfterwards(chat.id)
        let link = try server.add(uniqueURL(), to: chat.id, as: server.friend)
        try server.react(link.id, emoji: "❤️", as: server.me)
        try server.react(link.id, emoji: "🔥", as: server.friend)
        launch()
        openChatPicker()
        app.buttons["Chats…"].tap()
        scrolledTo(app.buttons["chat.info.\(chat.id)"]).tap()
        scrolledTo(app.buttons["tasteMatch.link.\(link.id)"]).tap()
        XCTAssert(app.scrollViews["linkPage.\(link.id)"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.navigationBars["Chat Info"].exists)
        XCTAssertNil(try server.state(as: server.me).link(link.id)?.seen[meID])
    }

    func testChatTasteMatchNeedsTheWholeGroupAndRefreshesReactionChanges() throws {
        let meID = try server.state(as: server.me).me
        let thirdID = try server.state(as: server.deletable).me
        let name = "Group taste \(shortID())"
        let chat = try server.startChat(name: name, members: [meID, thirdID], as: server.friend)
        leaveAfterwards(chat.id)
        let server = server!
        addTeardownBlock { try? server.leaveChat(chat.id, as: server.deletable) }
        let link = try server.add(uniqueURL(), to: chat.id, as: server.friend)
        try server.react(link.id, emoji: "❤️", as: server.me)
        try server.react(link.id, emoji: "🔥", as: server.friend)
        launch()
        pickChat(name)
        openChatPicker()
        app.buttons["Chat Info"].tap()
        XCTAssert(app.staticTexts["tasteMatch.empty"].waitForExistence(timeout: 5))

        try server.react(link.id, emoji: "😂", as: server.deletable)
        app.swipeDown()
        let summary = app.staticTexts["tasteMatch.summary"]
        XCTAssert(summary.waitForExistence(timeout: 15))
        XCTAssertEqual(summary.label, "All 3 of you loved 1 link")
        try server.react(link.id, emoji: "👎", as: server.deletable)
        app.swipeDown()
        XCTAssert(app.staticTexts["tasteMatch.empty"].waitForExistence(timeout: 15))
        XCTAssertFalse(app.buttons["tasteMatch.link.\(link.id)"].exists)
    }

    func testChatTasteMatchAtLargestTextSizeOpensTheLinkPage() throws {
        let meID = try server.state(as: server.me).me
        let name = "Large taste \(shortID())"
        let chat = try server.startChat(name: name, members: [meID], as: server.friend)
        leaveAfterwards(chat.id)
        let link = try server.add(uniqueURL(), to: chat.id, as: server.friend)
        try server.react(link.id, emoji: "❤️", as: server.me)
        try server.react(link.id, emoji: "🔥", as: server.friend)
        app.launchArguments = ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        defer { app.launchArguments = [] }
        launch()
        pickChat(name)
        openChatPicker()
        var infoReady = false
        for attempt in 0...5 {
            let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                let info = self.app.buttons["Chat Info"]
                return info.exists && info.isHittable
            }, object: nil)
            if XCTWaiter.wait(for: [ready], timeout: 5) == .completed {
                infoReady = true
                break
            }
            if attempt < 5 { app.swipeUp() }
        }
        XCTAssertTrue(infoReady, "Chat Info did not become hittable after scrolling the picker")
        app.buttons["Chat Info"].tap()
        let summary = app.staticTexts["tasteMatch.summary"]
        XCTAssert(summary.waitForExistence(timeout: 5))
        XCTAssertGreaterThan(summary.frame.width, 0)
        scrolledTo(app.buttons["tasteMatch.link.\(link.id)"]).tap()
        XCTAssert(app.scrollViews["linkPage.\(link.id)"].waitForExistence(timeout: 5))
    }

    func testChatInviteLinkCreateResetAndTurnOff() throws {
        let meID = try server.state(as: server.me).me
        let name = "Invites \(shortID())"
        let chat = try server.startChat(name: name, members: [meID], as: server.friend)
        leaveAfterwards(chat.id)
        launch()
        pickChat(name)
        openChatPicker()
        app.buttons["Chat Info"].tap()
        scrolledTo(app.buttons["chatLink.create"]).tap()
        XCTAssert(app.buttons["chatLink.share"].waitForExistence(timeout: 10))
        scrolledTo(app.buttons["chatLink.share"]).tap()
        let sheet = app.collectionViews["activityCollectionView"]
        XCTAssert(sheet.waitForExistence(timeout: 30), "no chat invite share sheet")
        let visible = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isHittable == true"), object: sheet)
        XCTAssertEqual(XCTWaiter.wait(for: [visible], timeout: 10), .completed)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Chat invite share sheet"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        app.buttons["Close"].firstMatch.tap()
        XCTAssert(sheet.waitForNonExistence(timeout: 10))
        scrolledTo(app.buttons["chatLink.reset"]).tap()
        app.buttons.matching(NSPredicate(format: "label == %@ AND identifier != %@", "Reset Link", "chatLink.reset")).firstMatch.tap()
        XCTAssert(app.buttons["chatLink.share"].waitForExistence(timeout: 10))
        scrolledTo(app.buttons["chatLink.off"]).tap()
        app.buttons.matching(NSPredicate(format: "label == %@ AND identifier != %@", "Turn Off Link", "chatLink.off")).firstMatch.tap()
        XCTAssert(app.buttons["chatLink.create"].waitForExistence(timeout: 10))
    }

    func testChatCreatorRemovesAMemberFromChatInfo() throws {
        let meID = try server.state(as: server.me).me
        let friendID = try server.state(as: server.friend).me
        let name = "Remove Member \(shortID())"
        let chat = try server.startChat(name: name, members: [friendID], as: server.me)
        leaveAfterwards(chat.id)

        launch()
        pickChat(name)
        openChatPicker()
        app.buttons["Chat Info"].tap()
        let remove = scrolledTo(app.buttons["chat.removeMember.\(friendID)"])
        XCTAssert(remove.exists)
        remove.tap()
        let confirm = app.buttons["Remove Member"]
        XCTAssert(confirm.waitForExistence(timeout: 5))
        confirm.tap()
        XCTAssert(remove.waitForNonExistence(timeout: 10))
        XCTAssertEqual(try server.state(as: server.me).group(chat.id)?.members, [meID])
        XCTAssertNil(try server.state(as: server.friend).group(chat.id))
    }

    func testGroupIconCanBeChangedByAMemberAndLeavesNoticesInAnEmptyChat() throws {
        let meID = try server.state(as: server.me).me
        let name = "Icons \(shortID())"
        let chat = try server.startChat(name: name, members: [meID], as: server.friend)
        leaveAfterwards(chat.id)
        launch()
        pickChat(name)
        openChatPicker()
        app.buttons["Chat Info"].tap()

        let edit = app.buttons["chat.editIcon"]
        XCTAssert(edit.waitForExistence(timeout: 10))
        edit.tap()
        let save = app.buttons["chat.saveIcon"]
        XCTAssert(save.waitForExistence(timeout: 10))
        XCTAssertFalse(save.isEnabled)
        app.buttons["🔥"].tap()
        save.tap()
        XCTAssert(save.waitForNonExistence(timeout: 10))
        XCTAssertEqual(try server.state(as: server.friend).group(chat.id)?.icon, "🔥")
        XCTAssert(app.staticTexts["🔥"].exists)
        app.buttons["Done"].tap()

        let notices = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "chat.iconEvent."))
        let change = notices.matching(NSPredicate(format: "label CONTAINS %@", "You changed the group icon to 🔥")).firstMatch
        XCTAssert(change.waitForExistence(timeout: 10))
        openChatPicker()
        XCTAssert(app.buttons["🔥 \(name)"].exists)
        app.buttons["Chat Info"].tap()
        edit.tap()
        let remove = app.buttons["chat.removeIcon"]
        XCTAssert(remove.waitForExistence(timeout: 10))
        remove.tap()
        XCTAssert(remove.waitForNonExistence(timeout: 10))
        XCTAssertNil(try server.state(as: server.friend).group(chat.id)?.icon)
        app.buttons["Done"].tap()
        let removal = notices.matching(NSPredicate(format: "label CONTAINS %@", "You removed the group icon")).firstMatch
        XCTAssert(removal.waitForExistence(timeout: 10))
    }

    func testChatInfoSavesMuteDurationsAndKeepsLinksVisible() throws {
        let meID = try server.state(as: server.me).me
        let name = "Mute \(shortID())"
        let chat = try server.startChat(name: name, members: [meID], as: server.friend)
        leaveAfterwards(chat.id)
        let link = try server.add(uniqueURL(), to: chat.id, as: server.friend)
        deleteAfterwards(link.id)
        launch()
        pickChat(name)
        openChatPicker()
        app.buttons["Chat Info"].tap()
        let toggle = scrolledTo(app.switches["chat.mute"])
        XCTAssert(toggle.waitForExistence(timeout: 5))

        toggle.switches.firstMatch.tap()
        // Popover-style confirmation dialogs dismiss by tapping outside instead of a Cancel row.
        if app.buttons["Cancel"].exists { app.buttons["Cancel"].tap() }
        else { app.navigationBars["Chat Info"].tap() }
        waitFor(toggle, value: "0")
        XCTAssertEqual(try server.state(as: server.me).group(chat.id)?.muted, false)

        let start = Date().timeIntervalSince1970
        toggle.switches.firstMatch.tap()
        app.buttons["For 1 Hour"].tap()
        waitFor(toggle, value: "1")
        let hour = try server.eventually("chat muted for an hour") {
            let group = try server.state(as: server.me).group(chat.id)
            return group?.muted == true ? group?.mutedUntil : nil
        }
        XCTAssertEqual(hour, start + 3600, accuracy: 60)
        XCTAssertEqual(try server.state(as: server.friend).group(chat.id)?.muted, false)

        changeMuteDuration(to: "Until Tomorrow")
        let tomorrow = try server.eventually("chat muted until tomorrow") {
            let until = try server.state(as: server.me).group(chat.id)?.mutedUntil
            return until != hour ? until : nil
        }
        let expected = Calendar.current.date(bySettingHour: 9, minute: 0, second: 0,
            of: Calendar.current.date(byAdding: .day, value: 1, to: Date())!)!
        XCTAssertEqual(tomorrow, expected.timeIntervalSince1970, accuracy: 1)

        changeMuteDuration(to: "Until I Turn It Back On")
        try server.eventually("chat muted indefinitely") {
            let group = try server.state(as: server.me).group(chat.id)
            return group?.muted == true && group?.mutedUntil == nil ? true : nil
        }
        app.buttons["Done"].tap()
        waitForRow(link, in: "toWatch")
        app.quit()
        launch()
        pickChat(name)
        openChatPicker()
        app.buttons["Chat Info"].tap()
        XCTAssert(toggle.waitForExistence(timeout: 5))
        waitFor(toggle, value: "1")
        flip(scrolledTo(toggle), to: "0")
        try server.eventually("chat unmuted") {
            try server.state(as: server.me).group(chat.id)?.muted == false ? true : nil
        }
    }

    func testChatListSwipeMutesAndUnmutesOneChat() throws {
        let meID = try server.state(as: server.me).me
        let chat = try server.startChat(name: "Swipe \(shortID())", members: [meID], as: server.friend)
        leaveAfterwards(chat.id)
        launch()
        openChatPicker()
        app.buttons["Chats…"].tap()
        let row = app.buttons["chat.row.\(chat.id)"]
        XCTAssert(row.waitForExistence(timeout: 5))
        swipe(scrolledTo(row), revealing: app.buttons["Mute"])
        app.buttons["Mute"].tap()
        app.buttons["Until I Turn It Back On"].tap()
        let indicator = app.images["chat.muted.\(chat.id)"]
        XCTAssert(indicator.waitForExistence(timeout: 30))
        try server.eventually("swipe muted the chat") {
            try server.state(as: server.me).group(chat.id)?.muted == true ? true : nil
        }
        swipe(row, revealing: app.buttons["Unmute"])
        app.buttons["Unmute"].tap()
        XCTAssert(indicator.waitForNonExistence(timeout: 30))
        try server.eventually("swipe unmuted the chat") {
            try server.state(as: server.me).group(chat.id)?.muted == false ? true : nil
        }
    }

    func testStartingAChatAndSendingALinkToIt() throws {
        let friendID = try server.state(as: server.friend).me
        let third = try XCTUnwrap(ProcessInfo.processInfo.environment["LINKS_NO_CHATS_TOKEN"])
        let thirdID = try server.state(as: third).me
        let server = server!
        try server.acceptInvite(server.invite(as: server.me), as: third)
        addTeardownBlock {
            for chat in try server.state(as: third).groups where chat.isDirect == true {
                try server.leaveChat(chat.id, as: third)
                let peer = chat.members.contains(friendID) ? server.friend : server.me
                try server.leaveChat(chat.id, as: peer)
            }
        }
        launch()
        let name = "Film club \(shortID())"
        openChatPicker()
        app.buttons["New Chat…"].tap()
        let field = app.textFields["chat.name"]
        XCTAssert(field.waitForExistence(timeout: 5), "no New Chat sheet")
        type(name, into: field)
        app.buttons["chat.person.Friend"].tap()
        scrolledTo(app.buttons["chat.person.No Chats"]).tap()
        app.buttons["chat.save"].tap()
        XCTAssert(field.waitForNonExistence(timeout: 10), "the New Chat sheet stayed open")

        let chat = try server.eventually("the new chat") {
            try server.state(as: server.me).groups.first { $0.name == name }
        }
        leaveAfterwards(chat.id)
        addTeardownBlock { try server.leaveChat(chat.id, as: third) }
        XCTAssertFalse(chat.isDefault)
        XCTAssertEqual(Set(chat.members), Set([try server.state(as: server.me).me, friendID, thirdID]))
        // The lists now show the new chat.
        XCTAssert(app.buttons["chatPicker"].label.contains(name), app.buttons["chatPicker"].label)

        // A new link goes to the chat the lists show.
        let url = uniqueURL()
        app.buttons["newLink"].tap()
        let text = app.textFields["addLink.text"]
        XCTAssert(text.waitForExistence(timeout: 5))
        XCTAssert(app.buttons["addLink.chat"].label.contains(name), app.buttons["addLink.chat"].label)
        type(url, into: text)
        app.buttons["addLink.send"].tap()
        XCTAssert(text.waitForNonExistence(timeout: 10), "the New Link sheet stayed open")
        let link = try server.eventually("the new link") {
            try server.state(as: server.friend).links.first { $0.url == url }
        }
        deleteAfterwards(link.id)
        XCTAssertEqual(link.groupID, chat.id)
    }

    func testNewChatWithOnePersonReusesTheDirectChatAndKeepsTheGroup() throws {
        let before = try server.state(as: server.me)
        let friendID = try server.state(as: server.friend).me
        let group = try server.startChat(members: [before.me], as: server.friend)
        leaveAfterwards(group.id)
        let direct = try XCTUnwrap(before.groups.first { $0.isDirect == true && $0.members.contains(friendID) })
        let link = try server.add(uniqueURL(), to: direct.id, as: server.friend)
        deleteAfterwards(link.id)
        let groupsBefore = Set(try server.state(as: server.me).groups.map(\.id))

        launch()
        openChatPicker()
        app.buttons["New Chat…"].tap()
        let field = app.textFields["chat.name"]
        XCTAssert(field.waitForExistence(timeout: 5))
        type("Not a new group", into: field)
        app.buttons["chat.person.Friend"].tap()
        XCTAssertFalse(field.isEnabled)
        app.buttons["chat.save"].tap()
        XCTAssert(field.waitForNonExistence(timeout: 10))

        XCTAssertEqual(app.buttons["chatPicker"].label, "Friend")
        waitForRow(link, in: "toWatch")
        XCTAssertEqual(Set(try server.state(as: server.me).groups.map(\.id)), groupsBefore)
    }

    func testNewChatUpdatesItsActionWhenASelectedPersonLeaves() throws {
        let third = try XCTUnwrap(ProcessInfo.processInfo.environment["LINKS_NO_CHATS_TOKEN"])
        let server = server!
        let me = try server.state(as: server.me).me
        try server.acceptInvite(server.invite(as: server.me), as: third)
        let direct = try XCTUnwrap(server.state(as: third).groups.first {
            $0.isDirect == true && $0.members.contains(me)
        })
        addTeardownBlock {
            try? server.leaveChat(direct.id, as: third)
            try server.leaveChat(direct.id, as: server.me)
        }

        launch()
        openChatPicker()
        app.buttons["New Chat…"].tap()
        let field = app.textFields["chat.name"]
        let save = app.buttons["chat.save"]
        XCTAssert(field.waitForExistence(timeout: 5))
        app.buttons["chat.person.Friend"].tap()
        let thirdRow = scrolledTo(app.buttons["chat.person.No Chats"])
        thirdRow.tap()
        XCTAssertEqual(save.label, "Start")
        XCTAssertTrue(field.isEnabled)

        try server.leaveChat(direct.id, as: third)
        XCTAssert(thirdRow.waitForNonExistence(timeout: 30))
        XCTAssertEqual(save.label, "Open Chat")
        XCTAssertFalse(field.isEnabled)
        save.tap()
        XCTAssert(field.waitForNonExistence(timeout: 10))
        XCTAssertEqual(app.buttons["chatPicker"].label, "Friend")
    }

    func testChatSwitcherSearchesOlderChatsByMemberAndSwitchesToThem() throws {
        let me = try server.state(as: server.me)
        let friendID = try server.state(as: server.friend).me
        let direct = try XCTUnwrap(me.groups.first { $0.isDirect == true && $0.members.contains(friendID) })
        let name = "Film club \(shortID())"
        let chat = try server.startChat(name: name, members: [me.me], as: server.friend)
        leaveAfterwards(chat.id)
        for _ in 0..<4 {
            leaveAfterwards(try server.startChat(name: "Other \(shortID())", as: server.me).id)
        }

        launch()
        openChatPicker()
        let chats = app.buttons["Chats…"]
        XCTAssert(chats.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons[name].exists, "only recent chats should appear in the menu")
        chats.tap()
        let search = app.searchFields["Search chats or people"]
        XCTAssert(search.waitForExistence(timeout: 5))
        type("friend", into: search)
        XCTAssert(app.buttons["chat.row.\(direct.id)"].waitForExistence(timeout: 5))
        let row = app.buttons["chat.row.\(chat.id)"]
        XCTAssert(row.waitForExistence(timeout: 5), "a group should match its member's name")
        XCTAssert(row.label.contains("2 members"))
        scrolledTo(row).tap()
        XCTAssert(search.waitForNonExistence(timeout: 5))
        waitFor(app.buttons["chatPicker"], labelContaining: name)
    }

    func testSendingALinkToAnotherChatWithANewNote() throws {
        let meID = try server.state(as: server.me).me
        let source = try server.startChat(name: "Source \(shortID())", members: [meID], as: server.friend)
        leaveAfterwards(source.id)
        let target = try server.startChat(name: "Destination \(shortID())", members: [meID], as: server.friend)
        leaveAfterwards(target.id)
        let link = try server.add(uniqueURL(), note: "Original note", to: source.id, as: server.friend)

        launch()
        pickChat(source.name)
        let row = waitForRow(link, in: "toWatch")
        menu(on: row, item: "Send to Chat…").tap()
        let picker = app.buttons["sendToChat.chat"]
        XCTAssert(picker.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["sendToChat.send"].isEnabled)
        app.buttons["Cancel"].tap()
        XCTAssert(picker.waitForNonExistence(timeout: 5))

        row.tap()
        let more = app.buttons["linkPage.more"]
        XCTAssert(more.waitForExistence(timeout: 5))
        more.tap()
        app.buttons["Send to Chat…"].tap()
        XCTAssert(picker.waitForExistence(timeout: 5))
        picker.tap()
        let destination = app.buttons[target.name].firstMatch
        XCTAssert(destination.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons[source.name].exists)
        destination.tap()
        let note = app.textFields["sendToChat.note"]
        XCTAssertNotEqual(note.value as? String, link.note)
        type("New note", into: note)
        app.buttons["sendToChat.send"].tap()

        XCTAssert(picker.waitForNonExistence(timeout: 10))
        XCTAssert(page(link).exists, "sending should stay on the original link")
        let forwarded = try server.eventually("the link in the destination chat") {
            try server.state(as: server.friend).links.first { $0.groupID == target.id && $0.url == link.url }
        }
        XCTAssertNotEqual(forwarded.id, link.id)
        XCTAssertEqual(forwarded.addedBy, meID)
        XCTAssertEqual(forwarded.note, "New note")
        XCTAssertEqual(try server.state(as: server.friend).link(link.id)?.note, "Original note")
    }

    func testTheChatPickerFiltersEveryList() throws {
        let meID = try server.state(as: server.me).me
        let name = "Picker \(shortID())"
        let chat = try server.startChat(name: name, members: [meID], as: server.friend)
        leaveAfterwards(chat.id)
        let inChat = try server.add(uniqueURL(), to: chat.id, as: server.friend)
        let everyone = try seed(by: server.friend)
        deleteAfterwards(inChat.id)

        launch()
        XCTAssert(app.buttons["chatPicker"].label.contains("All Chats"), app.buttons["chatPicker"].label)
        waitForRow(inChat, in: "toWatch")
        XCTAssert(row(everyone, in: "toWatch").exists)

        pickChat(name)
        XCTAssert(row(everyone, in: "toWatch").waitForNonExistence(timeout: 5), "a link from another chat still shows")
        XCTAssert(row(inChat, in: "toWatch").exists)

        // An invite from a group still starts a chat with just the inviter.
        app.buttons["account"].tap()
        app.buttons["People"].tap()
        app.buttons["inviteFriend"].tap()
        XCTAssert(app.staticTexts["Starts a chat with just you two."].waitForExistence(timeout: 5))
        let existing = Set(try server.pendingInvites(as: server.me).map(\.id))
        app.buttons["createInvite"].tap()
        XCTAssert(app.buttons["sendInvite"].waitForExistence(timeout: 30), "no invite link to send")
        let created = try XCTUnwrap(server.pendingInvites(as: server.me).first { !existing.contains($0.id) })
        defer { try? server.cancelInvite(created.id, as: server.me) }
        XCTAssertNil(created.groupID, "an invite from a named group must not grant access to the group")
        app.navigationBars["Add Friend"].buttons["Done"].tap()
        app.buttons["Done"].tap()

        // Every tab shows the same chat.
        app.tabBars.buttons["Search"].tap()
        XCTAssert(row(inChat, in: "all").waitForExistence(timeout: 5))
        XCTAssertFalse(row(everyone, in: "all").exists)

        pickChat("All Chats")
        XCTAssert(row(everyone, in: "all").waitForExistence(timeout: 5))
    }

    func testInviteLinkWhileSignedInOpensItsChat() throws {
        let me = try server.state(as: server.me).me
        let friend = try server.state(as: server.friend)
        let direct = try XCTUnwrap(friend.groups.first { $0.isDirect == true && $0.members.contains(me) })
        let chat = try server.startChat(name: "Private \(shortID())", as: server.friend)
        leaveAfterwards(chat.id)
        let inDirect = try server.add(uniqueURL(), to: direct.id, as: server.friend)
        deleteAfterwards(inDirect.id)
        let invite = try server.invite(to: chat.id, as: server.friend)

        let inviteURL = URL(string: "sharedlinks://invite/\(invite)")!
        launch(opening: [inviteURL])
        app.openInApp(inviteURL)
        waitFor(app.buttons["chatPicker"], labelContaining: "Friend")
        XCTAssert(row(inDirect, in: "toWatch").waitForExistence(timeout: 5))
        XCTAssertNil(try server.state(as: server.me).group(chat.id), "the invite granted access to the group")
    }

    func testRenamingAddingPeopleToAndLeavingAChat() throws {
        let friendID = try server.state(as: server.friend).me
        let chat = try server.startChat(as: server.me)
        leaveAfterwards(chat.id)
        let mine = try server.add(uniqueURL(), to: chat.id, as: server.me)
        deleteAfterwards(mine.id)

        let chatURL = URL(string: "sharedlinks://g/\(chat.id)")!
        launch(opening: [chatURL])
        let picker = app.buttons["chatPicker"]
        let unfilteredLabel = picker.label
        app.openInApp(chatURL)
        let selected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label != %@", unfilteredLabel), object: picker)
        wait(for: [selected], timeout: 10)
        let name = "Renamed \(shortID())"
        openChatPicker()
        app.buttons["Rename…"].tap()
        let field = app.textFields["chat.name"]
        XCTAssert(field.waitForExistence(timeout: 5), "no Rename sheet")
        type(name, into: field)
        app.buttons["chat.save"].tap()
        XCTAssert(field.waitForNonExistence(timeout: 10), "the Rename sheet stayed open")
        try server.eventually("the new name") { try server.state(as: server.me).group(chat.id)?.name == name ? true : nil }

        openChatPicker()
        app.buttons["Add People…"].tap()
        let friend = app.buttons["chat.person.Friend"]
        XCTAssert(friend.waitForExistence(timeout: 5), "no Add People sheet")
        friend.tap()
        app.buttons["chat.save"].tap()
        XCTAssert(friend.waitForNonExistence(timeout: 10), "the Add People sheet stayed open")
        // Friend now sees the chat, and the link sent before they joined.
        let theirs = try server.eventually("Friend in the chat") {
            try server.state(as: server.friend).group(chat.id)
        }
        XCTAssert(theirs.members.contains(friendID))
        XCTAssertNotNil(try server.state(as: server.friend).link(mine.id))

        openChatPicker()
        app.buttons["Leave Chat"].tap()
        let confirm = app.sheets.buttons["Leave Chat"].exists ? app.sheets.buttons["Leave Chat"] : app.buttons["Leave Chat"].firstMatch
        XCTAssert(confirm.waitForExistence(timeout: 5), "no confirmation")
        confirm.tap()
        try server.eventually("left the chat") { try server.state(as: server.me).group(chat.id) == nil ? true : nil }
        XCTAssert(app.buttons["chatPicker"].label.contains("All Chats"), app.buttons["chatPicker"].label)
        // The link I sent stays in the chat for Friend.
        XCTAssertNotNil(try server.state(as: server.friend).link(mine.id))
    }

    func testTheAppDistinguishesGroupAndDirectChatDestinations() throws {
        let meID = try server.state(as: server.me).me
        let group = try server.startChat(name: "", members: [meID], as: server.friend)
        leaveAfterwards(group.id)
        let direct = try XCTUnwrap(server.state(as: server.friend).groups.first {
            $0.isDirect == true && $0.members.contains(meID)
        })
        let link = try server.add(uniqueURL(), to: direct.id, as: server.friend)
        deleteAfterwards(link.id)

        launch()
        openChatPicker()
        let groupChoice = app.buttons["Friend (Group)"].firstMatch
        XCTAssert(groupChoice.waitForExistence(timeout: 5), "the chat menu should label the group distinctly")
        XCTAssert(app.buttons["Friend"].firstMatch.exists, "the chat menu should include the direct chat")
        groupChoice.tap()
        XCTAssert(app.buttons["chatPicker"].label.contains("Friend (Group)"))

        app.buttons["newLink"].tap()
        let to = app.buttons["addLink.chat"]
        XCTAssert(to.waitForExistence(timeout: 5), "no recipient picker")
        XCTAssert(to.label.contains("Friend (Group)") || to.value as? String == "Friend (Group)")
        to.tap()
        XCTAssert(app.buttons["Friend (Group)"].firstMatch.waitForExistence(timeout: 5))
        app.buttons["Friend"].firstMatch.tap()
        XCTAssert(to.label.contains("Friend") || to.value as? String == "Friend")
        XCTAssertFalse(to.label.contains("(Group)") || to.value as? String == "Friend (Group)")
        app.buttons["Cancel"].firstMatch.tap()
    }

    func testTheShareSheetsToRowPicksAChat() throws {
        let meID = try server.state(as: server.me).me
        let name = "Shared \(shortID())"
        let chat = try server.startChat(name: name, members: [meID], as: server.friend)
        leaveAfterwards(chat.id)
        let second = try server.startChat(name: "\(name) Second", members: [meID], as: server.friend)
        leaveAfterwards(second.id)
        let stale = try server.startChat(name: "\(name) Stale", members: [meID], as: server.friend)
        leaveAfterwards(stale.id)
        let everyone = try seed(by: server.friend)

        launch()
        waitForRow(everyone, in: "toWatch").tap()
        XCTAssert(page(everyone).waitForExistence(timeout: 5), "no page for the link")
        app.navigationBars.buttons["Share…"].firstMatch.tap()
        let sheet = app.collectionViews["activityCollectionView"]
        XCTAssert(sheet.waitForExistence(timeout: 30), "no share sheet")
        if !sheet.cells["Links"].waitForExistence(timeout: 10) {
            sheet.cells["More"].tap()
        }
        app.cells["Links"].firstMatch.tap()

        let search = app.textFields["share.search"]
        XCTAssert(search.waitForExistence(timeout: 30), "no search in the Share Extension")
        let note = "A note for both chats"
        type(note, into: app.textFields["share.note"])
        type("No such chat \(shortID())\n", into: search)
        let send = app.buttons["share.send.\(chat.id)"]
        XCTAssertFalse(send.exists, "search should hide chats that don't match")
        app.buttons["Clear Search"].tap()
        type("\(name)\n", into: search)
        XCTAssert(send.waitForExistence(timeout: 10), "no \(name) in the chat list")
        XCTAssert(app.staticTexts["share.chat.\(chat.id)"].exists)
        XCTAssert(app.staticTexts["Friend"].firstMatch.exists, "no group member subtitle")
        send.tap()
        let sent = app.descendants(matching: .any)["share.sent.\(chat.id)"]
        XCTAssert(sent.waitForExistence(timeout: 30), "first chat wasn't marked sent")
        scrolledTo(app.buttons["share.send.\(second.id)"]).tap()
        XCTAssert(app.descendants(matching: .any)["share.sent.\(second.id)"].waitForExistence(timeout: 30))
        XCTAssert(sent.exists, "sending to another chat shouldn't clear the first result")

        try server.leaveChat(stale.id, as: server.me)
        let retry = app.buttons["share.send.\(stale.id)"]
        scrolledTo(retry).tap()
        let error = app.staticTexts["share.error.\(stale.id)"]
        XCTAssert(error.waitForExistence(timeout: 30))
        XCTAssert(error.label.contains("Saved in Profile → Drafts."))
        XCTAssertEqual(retry.label, "Retry to \(name) Stale")

        app.buttons["share.done"].tap()
        XCTAssert(search.waitForNonExistence(timeout: 10), "the Share Extension stayed open")
        let copies = try server.state(as: server.me).links.filter { $0.url == everyone.url && $0.note == note }
        XCTAssertEqual(Set(copies.map(\.groupID)), Set([chat.id, second.id]))
    }

    func testSharingARowBackToItsChatOpensTheOriginalLink() throws {
        let link = try seed(by: server.friend)
        launch()
        let row = waitForRow(link, in: "toWatch")
        menu(on: row, item: "Share…").tap()
        let sheet = app.collectionViews["activityCollectionView"]
        XCTAssert(sheet.waitForExistence(timeout: 30), "no share sheet")
        if !sheet.cells["Links"].waitForExistence(timeout: 10) {
            sheet.cells["More"].tap()
        }
        app.cells["Links"].firstMatch.tap()
        let send = app.buttons["share.send.\(link.groupID)"]
        XCTAssert(app.textFields["share.search"].waitForExistence(timeout: 30), "no Links compose sheet")
        scrolledTo(send).tap()
        let existing = app.buttons["share.openExistingLink.\(link.groupID)"]
        XCTAssert(existing.waitForExistence(timeout: 30), "no duplicate notice")
        existing.tap()
        XCTAssert(existing.waitForNonExistence(timeout: 15), "the Share extension stayed open")
        XCTAssert(page(link).waitForExistence(timeout: 10), "the original link did not open without switching apps")
    }

    // MARK: Helpers

    private func openChatPicker() {
        let picker = app.buttons["chatPicker"]
        XCTAssert(picker.waitForExistence(timeout: 10), "no chat picker")
        picker.tap()
    }

    /// Picks a chat in the picker on the tab showing, waiting for one the server just made.
    private func pickChat(_ title: String) {
        for attempt in 1...3 {
            openChatPicker()
            let item = app.buttons[title].firstMatch
            if item.waitForExistence(timeout: 5) {
                item.tap()
                break
            }
            // Not in the inbox yet: close the menu and pull to refresh, as a person would.
            app.tap()
            if attempt < 3 { app.collectionViews.firstMatch.swipeDown() }
        }
        if !app.buttons["chatPicker"].label.contains(title) {
            openChatPicker()
            app.buttons["Chats…"].tap()
            let search = app.searchFields["Search chats or people"]
            XCTAssert(search.waitForExistence(timeout: 5))
            type(title, into: search)
            let result = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label BEGINSWITH %@",
                                                          "chat.row.", title)).firstMatch
            scrolledTo(result).tap()
        }
        XCTAssert(app.buttons["chatPicker"].label.contains(title), "picked \(title), shows \(app.buttons["chatPicker"].label)")
    }

    /// Me and Friend both leave, which deletes the chat and its links.
    private func leaveAfterwards(_ id: Int) {
        let server = server!
        addTeardownBlock {
            try? server.leaveChat(id, as: server.me)
            try? server.leaveChat(id, as: server.friend)
        }
    }

    /// Launches signed in (DEBUG builds take a session token from LINKS_DEV_TOKEN), on the inbox.
    private func launch(as token: String? = nil, environment: [String: String] = [:], opening urls: [URL] = []) {
        app.launchEnvironment = [
            "LINKS_SERVER_URL": server.url.absoluteString,
            "LINKS_DEV_TOKEN": token ?? server.me,
            // No notification prompt (AppModel.requestNotificationPermission), and no pages restored
            // from an earlier test (RootView.restoreNavigation).
            "LINKS_UI_TESTS": "1",
        ]
        app.launchEnvironment.merge(environment) { _, value in value }
        app.prepareToOpen(urls)
        app.prepareToQuit()
        app.launch()
        XCTAssert(app.tabBars.buttons["Queue"].waitForExistence(timeout: 20), "no inbox")
    }

    /// The profile's list makes rows only as they scroll in, so the bottom ones need a swipe.
    @discardableResult
    private func scrolledTo(_ element: XCUIElement) -> XCUIElement {
        for _ in 0..<5 where !(element.exists && element.isHittable) {
            app.swipeUp()
        }
        return element
    }

    private func row(_ link: LinksServer.Link, in list: String) -> XCUIElement {
        app.collectionViews["links.\(list)"].buttons["link.\(link.id)"]
    }

    private func assertLargeTitle(_ title: String, above control: XCUIElement,
                                  file: StaticString = #filePath, line: UInt = #line) {
        let bar = app.navigationBars[title]
        let heading = bar.staticTexts[title]
        let profile = bar.buttons["account"]
        XCTAssertTrue(heading.exists, "Missing navigation title", file: file, line: line)
        XCTAssertTrue(profile.exists, "Missing profile toolbar button", file: file, line: line)
        XCTAssertTrue(control.exists, "Missing filter control", file: file, line: line)
        XCTAssertGreaterThan(heading.frame.minY, profile.frame.midY,
                             "The title should be large, below the toolbar buttons", file: file, line: line)
        XCTAssertLessThanOrEqual(heading.frame.maxY, control.frame.minY,
                                 "The title and filter controls should not overlap", file: file, line: line)
    }

    private func page(_ link: LinksServer.Link) -> XCUIElement {
        app.scrollViews["linkPage.\(link.id)"]
    }

    /// Where the links (all on .invalid hosts) open.
    private var safari: XCUIApplication { XCUIApplication(bundleIdentifier: "com.apple.mobilesafari") }
    /// Generous: on a busy CI runner the app's own idle wait after the tap can take 10 seconds
    /// before Safari's launch even starts.
    private let safariLaunch: TimeInterval = 30

    /// The row of a link the server already had at launch. If the launch fetch hasn't landed yet
    /// (a slow CI Simulator), pull to refresh once, as a person would, before failing.
    @discardableResult
    private func waitForRow(_ link: LinksServer.Link, in list: String) -> XCUIElement {
        let row = row(link, in: list)
        if !row.waitForExistence(timeout: 10) {
            app.collectionViews["links.\(list)"].swipeDown()
            XCTAssert(row.waitForExistence(timeout: 10), "link \(link.id) never showed up in \(list)")
        }
        return row
    }

    /// Long-presses a row for its context menu and returns one of the menu's buttons.
    private func menu(on row: XCUIElement, item: String) -> XCUIElement {
        let button = app.buttons[item]
        // Picking a reaction (a palette) leaves the menu open.
        if !button.exists {
            row.press(forDuration: 1.2)
        }
        XCTAssert(button.waitForExistence(timeout: 5), "no \(item) in the context menu")
        return button
    }

    /// Swipes `row` until `action` shows. On a slow CI Simulator a synthesized swipe can land as
    /// a drag that reveals nothing, so swipe again rather than tap a button that isn't there.
    private func swipe(_ row: XCUIElement, revealing action: XCUIElement, leading: Bool = false) {
        for _ in 1...3 {
            leading ? row.swipeRight() : row.swipeLeft()
            if action.waitForExistence(timeout: 5) { return }
        }
    }

    /// A change made on the server shows up at the app's next inbox poll, up to 8 seconds away, and
    /// on a slow CI Simulator a single accessibility query can take another 15.
    private func waitFor(_ element: XCUIElement, labelContaining text: String, timeout: TimeInterval = 30) {
        let label = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", text), object: element)
        wait(for: [label], timeout: timeout)
    }

    /// The app flips a notification toggle as soon as the tap lands (AppModel.setNotifications), so a
    /// toggle that hasn't flipped missed the tap: a slow Simulator can still be scrolling the profile
    /// when it lands. Tap again rather than wait out the 30 seconds.
    private func flip(_ toggle: XCUIElement, to value: String) {
        for _ in 1...3 where toggle.value as? String != value {
            toggle.switches.firstMatch.tap()
            let flipped = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", value), object: toggle)
            if XCTWaiter().wait(for: [flipped], timeout: 10) == .completed { return }
        }
        waitFor(toggle, value: value)
    }

    private func changeMuteDuration(to title: String) {
        let change = app.buttons["Change Duration…"]
        // The updated mute can be visible before the save has re-enabled this button.
        XCTAssert(change.wait(for: \.isEnabled, toEqual: true, timeout: 5),
                  "Change Duration… did not become enabled")
        change.tap()
        let option = app.buttons[title]
        XCTAssert(option.waitForExistence(timeout: 5), "Change Duration… did not show \(title)")
        // Let tap resolve the hit point without a predicate waiter interrupting the AX lookup.
        option.tap()
    }

    private func waitFor(_ toggle: XCUIElement, value: String, timeout: TimeInterval = 30) {
        let flipped = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", value), object: toggle)
        wait(for: [flipped], timeout: timeout)
    }

    /// ".invalid" never resolves, so the server's preview fetch fails at once, even online.
    private func uniqueURL() -> String { "https://links-e2e.invalid/\(UUID().uuidString.lowercased())" }

    private func shortID() -> String { String(UUID().uuidString.prefix(8)) }

    private func seed(by token: String, note: String = "") throws -> LinksServer.Link {
        let link = try server.add(uniqueURL(), note: note, as: token)
        deleteAfterwards(link.id)
        return link
    }

    private func deleteAfterwards(_ id: Int) {
        let server = server!
        addTeardownBlock { try? server.delete(id, as: server.friend) }
    }
}

extension XCTestCase {
    /// Taps a text field and types once it has the keyboard focus. A slow CI Simulator can still
    /// be animating the field in (an alert, a sheet) when the tap lands, and typeText fails on a
    /// field without focus, so tap again until it takes.
    func type(_ text: String, into field: XCUIElement) {
        for _ in 1...3 {
            field.tap()
            let focused = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hasKeyboardFocus == true"), object: field)
            if XCTWaiter().wait(for: [focused], timeout: 5) == .completed { break }
        }
        field.typeText(text)
    }
}
