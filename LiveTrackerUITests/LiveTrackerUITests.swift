import XCTest

final class LiveTrackerUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testSettingsPayPeriodNavigationAndCreation() throws {
        let app = launchApp(seedData: true)

        openSettings(in: app)
        XCTAssertTrue(app.otherElements["settings.list"].exists || app.collectionViews["settings.list"].exists)

        let payPeriodRows = app.descendants(matching: .any).matching(identifier: "settings.payPeriodRow")
        XCTAssertEqual(payPeriodRows.count, 1)

        app.buttons["settings.addPayPeriod"].tap()
        XCTAssertTrue(waitForCount(payPeriodRows, 2))

        payPeriodRows.firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Löneperiod"].waitForExistence(timeout: 2))
        XCTAssertTrue(scrollUntilExists(app.staticTexts["Uppskattade nettobelopp"], in: app))
        XCTAssertTrue(scrollUntilExists(app.staticTexts["Dag"], in: app))
    }

    @MainActor
    func testShiftCreationEditingAndMonthNavigation() throws {
        let app = launchApp(seedData: true)

        openShifts(in: app)

        let shiftRows = app.descendants(matching: .any).matching(identifier: "shifts.row")
        XCTAssertEqual(shiftRows.count, 1)

        app.buttons["shifts.add"].tap()
        XCTAssertTrue(app.navigationBars["Nytt pass"].waitForExistence(timeout: 2))
        app.buttons["shiftEditor.save"].tap()
        XCTAssertTrue(waitForCount(shiftRows, 2))

        shiftRows.firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Redigera pass"].waitForExistence(timeout: 2))
        app.buttons["Avbryt"].tap()

        app.buttons["shifts.nextMonth"].tap()
        XCTAssertTrue(app.staticTexts["Inga pass"].waitForExistence(timeout: 2))
        app.buttons["shifts.previousMonth"].tap()
        XCTAssertTrue(waitForCount(shiftRows, 2))
    }

    @MainActor
    func testEmptyMonthOffersAddShiftAction() throws {
        let app = launchApp(seedData: false)

        app.buttons["dashboard.shifts"].tap()
        XCTAssertTrue(app.staticTexts["Inga pass"].waitForExistence(timeout: 2))
        app.buttons["shifts.empty.add"].tap()
        XCTAssertTrue(app.navigationBars["Nytt pass"].waitForExistence(timeout: 2))
    }

    @MainActor
    func testTaxRefundIsAccessibleFromDashboard() throws {
        let app = launchApp(seedData: true)

        openSettings(in: app)
        app.buttons["settings.taxRefund"].tap()
        XCTAssertTrue(app.navigationBars["Skatteåterbäring"].waitForExistence(timeout: 2))
        XCTAssertTrue(app.otherElements["taxRefund.list"].exists || app.collectionViews["taxRefund.list"].exists)
    }

    @MainActor
    func testShiftDeletionRequiresConfirmation() throws {
        let app = launchApp(seedData: true)

        openShifts(in: app)
        let row = app.descendants(matching: .any).matching(identifier: "shifts.row").firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 2))
        let deleteAction = app.buttons["Ta bort"]
        for _ in 0..<3 where !deleteAction.exists {
            row.swipeLeft()
            _ = deleteAction.waitForExistence(timeout: 1)
        }
        deleteAction.tap()
        XCTAssertTrue(app.buttons["Ta bort pass"].waitForExistence(timeout: 2))
        app.buttons["Ta bort pass"].tap()
        XCTAssertTrue(app.staticTexts["Inga pass"].waitForExistence(timeout: 2))
    }

    @MainActor
    func testFirstRunSetupWalksThroughToTheDashboard() throws {
        let app = launchApp(arguments: ["--ui-testing", "--ui-testing-onboarding"])

        XCTAssertTrue(app.navigationBars["Välkommen"].waitForExistence(timeout: 3))
        let next = app.buttons["onboarding.next"]
        next.tap()

        XCTAssertTrue(app.navigationBars["Lön"].waitForExistence(timeout: 2))
        XCTAssertFalse(next.isEnabled, "A wage is needed before continuing.")
        let wage = app.textFields["onboarding.hourlyRate"]
        wage.tap()
        wage.typeText("180")
        XCTAssertTrue(next.waitForEnabled(timeout: 2))
        next.tap()

        XCTAssertTrue(app.navigationBars["Skatt"].waitForExistence(timeout: 2))
        XCTAssertTrue(app.staticTexts["Dras i skatt"].exists)
        next.tap()
        XCTAssertTrue(app.navigationBars["OB-tillägg"].waitForExistence(timeout: 2))
        next.tap()
        XCTAssertTrue(app.navigationBars["Kalender"].waitForExistence(timeout: 2))
        XCTAssertTrue(app.buttons["Anslut kalender"].exists)
        next.tap()

        XCTAssertTrue(app.buttons["dashboard.shifts"].waitForExistence(timeout: 3))
    }

    @MainActor
    func testHidingEarningsHidesAmountsInTheShiftList() throws {
        let app = launchApp(seedData: true)

        openSettings(in: app)
        let toggle = app.switches.matching(NSPredicate(format: "label CONTAINS 'Visa intjänat'")).firstMatch
        XCTAssertTrue(scrollUntilExists(toggle, in: app))
        // Tap the switch itself, at the trailing edge of the row. A tap that
        // lands while the list is still settling after scrolling is retried.
        let switchedOff = NSPredicate(format: "value == '0'")
        for _ in 0..<2 where toggle.value as? String != "0" {
            toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
            _ = XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: switchedOff, object: toggle)], timeout: 2)
        }
        XCTAssertEqual(toggle.value as? String, "0")
        app.navigationBars["Inställningar"].buttons["Klar"].tap()

        openShifts(in: app)
        let row = app.descendants(matching: .any).matching(identifier: "shifts.row").firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 2))
        XCTAssertFalse(row.label.contains("kr"), "VoiceOver must not read hidden amounts: \(row.label)")
    }

    @MainActor
    func testPayPeriodCanSwitchToAFlatTaxRate() throws {
        let app = launchApp(seedData: true)

        openSettings(in: app)
        let row = app.descendants(matching: .any).matching(identifier: "settings.payPeriodRow").firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 2))
        row.tap()
        XCTAssertTrue(app.navigationBars["Löneperiod"].waitForExistence(timeout: 2))

        XCTAssertTrue(scrollUntilExists(app.textFields["Kommunalskatt"], in: app))
        let picker = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Preliminärskatt'")).firstMatch
        XCTAssertTrue(picker.exists)
        picker.tap()
        app.buttons["Fast procent"].tap()

        XCTAssertTrue(app.textFields["Skatt"].waitForExistence(timeout: 2))
        XCTAssertFalse(app.textFields["Kommunalskatt"].exists)
    }

    @MainActor
    func testLaunchPerformance() throws {
        measure(metrics: [XCTApplicationLaunchMetric()]) {
            let app = XCUIApplication()
            app.launchArguments = ["--ui-testing"] + Self.swedish
            app.launch()
        }
    }

    /// Taps can be lost while the app finishes launching, so wait for the
    /// button and retry once if the sheet does not appear.
    @MainActor
    private func openSettings(in app: XCUIApplication) {
        let button = app.buttons["dashboard.settings"]
        XCTAssertTrue(button.waitForExistence(timeout: 5))
        for _ in 0..<2 where !app.navigationBars["Inställningar"].exists {
            button.tap()
            _ = app.navigationBars["Inställningar"].waitForExistence(timeout: 4)
        }
        XCTAssertTrue(app.navigationBars["Inställningar"].exists)
    }

    /// Opens the shift list. If a sheet grabber is shown, drag it to full
    /// height so lazily rendered rows below the fold exist.
    @MainActor
    private func openShifts(in app: XCUIApplication) {
        let button = app.buttons["dashboard.shifts"]
        XCTAssertTrue(button.waitForExistence(timeout: 5))
        for _ in 0..<2 where !app.navigationBars["Arbetspass"].exists {
            button.tap()
            _ = app.navigationBars["Arbetspass"].waitForExistence(timeout: 4)
        }
        XCTAssertTrue(app.navigationBars["Arbetspass"].exists)
        let grabber = app.buttons["Handtag för blad"]
        if grabber.exists {
            let center = grabber.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            let top = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.05))
            center.press(forDuration: 0.1, thenDragTo: top)
        }
    }

    /// Waits for SwiftUI to apply an async update before comparing counts.
    @MainActor
    private func waitForCount(_ query: XCUIElementQuery, _ expected: Int, timeout: TimeInterval = 5) -> Bool {
        let predicate = NSPredicate(format: "count == %d", expected)
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: query)
        return XCTWaiter.wait(for: [expectation], timeout: timeout) == .completed
    }

    /// Lists render lazily, so off-screen rows only exist after scrolling to them.
    @MainActor
    private func scrollUntilExists(_ element: XCUIElement, in app: XCUIApplication, maxSwipes: Int = 6) -> Bool {
        for _ in 0..<maxSwipes where !element.exists {
            app.swipeUp()
        }
        return element.exists
    }

    /// The tests look elements up by their Swedish labels, so pin the
    /// language whatever the simulator is set to.
    private static let swedish = ["-AppleLanguages", "(sv)", "-AppleLocale", "sv_SE"]

    @MainActor
    private func launchApp(seedData: Bool) -> XCUIApplication {
        launchApp(arguments: seedData ? ["--ui-testing", "--ui-testing-seeded"] : ["--ui-testing"])
    }

    @MainActor
    private func launchApp(arguments: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = arguments + Self.swedish
        app.launch()
        return app
    }
}

private extension XCUIElement {
    func waitForEnabled(timeout: TimeInterval) -> Bool {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isEnabled == true"), object: self)
        return XCTWaiter.wait(for: [expectation], timeout: timeout) == .completed
    }
}
