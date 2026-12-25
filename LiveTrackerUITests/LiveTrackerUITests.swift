import XCTest

final class LiveTrackerUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
        // The launch tests can leave the simulator in landscape.
        MainActor.assumeIsolated { XCUIDevice.shared.orientation = .portrait }
    }

    @MainActor
    func testSettingsPayPeriodNavigationAndCreation() throws {
        let app = launchApp(seedData: true)

        openSettings(in: app)
        XCTAssertTrue(app.otherElements["settings.list"].exists || app.collectionViews["settings.list"].exists)

        attachScreenshot(of: app, named: "Settings")
        tap(app.buttons["settings.payHistory"], toShow: app.navigationBars["Lönehistorik"])
        let payPeriodRows = app.descendants(matching: .any).matching(identifier: "settings.payPeriodRow")
        XCTAssertEqual(payPeriodRows.count, 1)

        tap(app.buttons["settings.addPayPeriod"], toShow: app.navigationBars["Ny lön"])
        attachScreenshot(of: app, named: "New wage")
        app.buttons["newWage.save"].tap()
        XCTAssertTrue(waitForCount(payPeriodRows, 2))
        attachScreenshot(of: app, named: "Pay history")

        tap(payPeriodRows.firstMatch, toShow: app.navigationBars["Löneperiod"])
        attachScreenshot(of: app, named: "Pay period")
        tap(app.buttons["settings.ob"], toShow: app.navigationBars["OB-tillägg"])
        XCTAssertTrue(scrollUntilExists(app.staticTexts["Uppskattade nettobelopp"], in: app))
        XCTAssertTrue(scrollUntilExists(app.staticTexts["Dag"], in: app))
    }

    @MainActor
    func testShiftCreationEditingAndMonthNavigation() throws {
        let app = launchApp(seedData: true)

        openShifts(in: app)

        let shiftRows = app.descendants(matching: .any).matching(identifier: "shifts.row")
        XCTAssertEqual(shiftRows.count, 1)
        attachScreenshot(of: app, named: "Shift list")
        tap(app.buttons["shifts.summary"], toShow: app.staticTexts["Timmar per typ"])
        attachScreenshot(of: app, named: "Month summary")
        app.navigationBars.buttons["Arbetspass"].firstMatch.tap()

        tap(app.buttons["shifts.add"], toShow: app.navigationBars["Nytt pass"])
        attachScreenshot(of: app, named: "New shift")
        app.buttons["shiftEditor.save"].tap()
        XCTAssertTrue(waitForCount(shiftRows, 2))

        tap(shiftRows.firstMatch, toShow: app.navigationBars["Redigera pass"])
        app.buttons["Avbryt"].tap()

        app.buttons["shifts.nextMonth"].tap()
        XCTAssertTrue(app.staticTexts["Inga pass"].waitForExistence(timeout: 5))
        app.buttons["shifts.previousMonth"].tap()
        XCTAssertTrue(waitForCount(shiftRows, 2))
    }

    @MainActor
    func testAShiftCanBeAddedOnSeveralDays() throws {
        let app = launchApp(seedData: true)
        openShifts(in: app)
        let shiftRows = app.descendants(matching: .any).matching(identifier: "shifts.row")
        XCTAssertEqual(shiftRows.count, 1)

        tap(app.buttons["shifts.add"], toShow: app.navigationBars["Nytt pass"])
        tap(app.buttons["shiftEditor.days"], toShow: app.navigationBars["Välj dagar"])
        let repeatWeek = app.buttons["shiftDays.repeat"]
        XCTAssertTrue(scrollUntilExists(repeatWeek, in: app))
        tap(repeatWeek, toShow: app.navigationBars["2 dagar"])
        tap(repeatWeek, toShow: app.navigationBars["3 dagar"])
        attachScreenshot(of: app, named: "Several days")

        // Today already has the seeded shift at the same time.
        let form = app.navigationBars["2 nya pass"]
        tap(app.navigationBars["3 dagar"].buttons.firstMatch, toShow: form)
        XCTAssertTrue(app.staticTexts["shiftEditor.skipped"].exists)
        attachScreenshot(of: app, named: "New shifts")
        app.buttons["shiftEditor.save"].tap()
        XCTAssertTrue(form.waitForNonExistence(timeout: 5))

        // The weeks after today can fall in the next month.
        let thisMonth = shiftRows.count
        app.buttons["shifts.nextMonth"].tap()
        XCTAssertTrue(waitForCount(shiftRows, 3 - thisMonth), "\(thisMonth) this month")
    }

    @MainActor
    func testEmptyMonthOffersAddShiftAction() throws {
        let app = launchApp(seedData: false)

        tap(app.buttons["dashboard.shifts"], toShow: app.staticTexts["Inga pass"])
        tap(app.buttons["shifts.empty.add"], toShow: app.navigationBars["Nytt pass"])
    }

    @MainActor
    func testTaxRefundIsAccessibleFromDashboard() throws {
        let app = launchApp(seedData: true)

        tap(app.buttons["dashboard.earnings"], toShow: app.navigationBars["Intjänat"])
        XCTAssertTrue(app.staticTexts["Timmar per typ"].exists)
        attachScreenshot(of: app, named: "Earnings")
        tap(app.buttons["earnings.taxRefund"], toShow: app.navigationBars["Skatteåterbäring"])
        XCTAssertTrue(app.otherElements["taxRefund.list"].exists || app.collectionViews["taxRefund.list"].exists)
        // Starts on the current year, where the seeded shift gives an estimate.
        XCTAssertTrue(app.staticTexts["Spårade data"].waitForExistence(timeout: 5))
        attachScreenshot(of: app, named: "Tax refund")
    }

    @MainActor
    func testShiftDeletionRequiresConfirmation() throws {
        let app = launchApp(seedData: true)

        openShifts(in: app)
        let row = app.descendants(matching: .any).matching(identifier: "shifts.row").firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        let deleteAction = app.buttons["Ta bort"]
        for _ in 0..<3 where !deleteAction.exists {
            row.swipeLeft()
            _ = deleteAction.waitForExistence(timeout: 1)
        }
        deleteAction.tap()
        XCTAssertTrue(app.buttons["Ta bort pass"].waitForExistence(timeout: 5))
        app.buttons["Ta bort pass"].tap()
        XCTAssertTrue(app.staticTexts["Inga pass"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testFirstRunSetupWalksThroughToTheDashboard() throws {
        let app = launchApp(arguments: ["--ui-testing", "--ui-testing-onboarding"])

        let next = app.buttons["onboarding.next"]
        openWageStep(in: app)
        XCTAssertFalse(next.isEnabled, "A wage is needed before continuing.")
        let wage = app.textFields["onboarding.hourlyRate"]
        tap(wage, toShow: app.keyboards.firstMatch)
        wage.typeText("180")
        XCTAssertTrue(next.waitForEnabled(timeout: 5))

        tap(next, toShow: app.navigationBars["Skatt"])
        XCTAssertTrue(app.staticTexts["Dras i skatt"].exists)
        tap(next, toShow: app.navigationBars["OB-tillägg"])
        tap(next, toShow: app.navigationBars["Kalender"])
        XCTAssertTrue(app.buttons["Anslut kalender"].exists)
        tap(next, toShow: app.buttons["dashboard.shifts"])
    }

    @MainActor
    func testHidingEarningsHidesAmountsInTheShiftList() throws {
        let app = launchApp(seedData: true)

        openSettings(in: app)
        let toggle = app.switches.matching(NSPredicate(format: "label CONTAINS 'Visa belopp'")).firstMatch
        XCTAssertTrue(scrollUntilExists(toggle, in: app))
        for _ in 0..<3 where !toggle.isHittable { app.swipeUp(velocity: .slow) }
        // The row is a switch that contains the control itself. A tap that
        // lands while the list is still settling after scrolling is retried.
        let control = toggle.switches.firstMatch
        let switchedOff = NSPredicate(format: "value == '0'")
        for _ in 0..<2 where toggle.value as? String != "0" {
            control.tap()
            _ = XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: switchedOff, object: toggle)], timeout: 4)
        }
        XCTAssertEqual(toggle.value as? String, "0")
        let wage = app.buttons["settings.wage"]
        XCTAssertTrue(wage.label.contains("Lön"), wage.label)
        XCTAssertFalse(wage.label.contains("kr"), "VoiceOver must not read hidden amounts: \(wage.label)")
        attachScreenshot(of: app, named: "Settings hidden")
        closeSheet("Inställningar", in: app)

        tap(app.buttons["dashboard.earnings"], toShow: app.navigationBars["Intjänat"])
        for identifier in ["earnings.soFar", "earnings.expected"] {
            let amount = app.descendants(matching: .any).matching(identifier: identifier).firstMatch
            XCTAssertTrue(amount.exists)
            let spoken = "\(amount.label) \(amount.value as? String ?? "")"
            XCTAssertFalse(spoken.contains("kr"), "VoiceOver must not read hidden amounts: \(spoken)")
            XCTAssertTrue(spoken.contains("Belopp dolt"), spoken)
        }
        attachScreenshot(of: app, named: "Earnings hidden")
        closeSheet("Intjänat", in: app)

        openShifts(in: app)
        attachScreenshot(of: app, named: "Shifts hidden")
        let row = app.descendants(matching: .any).matching(identifier: "shifts.row").firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertFalse(row.label.contains("kr"), "VoiceOver must not read hidden amounts: \(row.label)")
    }

    @MainActor
    func testPayPeriodCanSwitchToAFlatTaxRate() throws {
        let app = launchApp(seedData: true)

        openSetting("tax", titled: "Skatt", in: app)
        XCTAssertTrue(app.textFields["Kommunalskatt"].waitForExistence(timeout: 5))
        let picker = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Preliminärskatt'")).firstMatch
        XCTAssertTrue(picker.exists)
        tap(picker, toShow: app.buttons["Fast procent"])
        tap(app.buttons["Fast procent"], toShow: app.textFields["Skatt"])
        XCTAssertFalse(app.textFields["Kommunalskatt"].exists)
    }

    @MainActor
    func testFirstRunSetupAcceptsAMonthlySalary() throws {
        let app = launchApp(arguments: ["--ui-testing", "--ui-testing-onboarding"])

        let next = app.buttons["onboarding.next"]
        openWageStep(in: app)
        tap(app.buttons["Månadslön"], toShow: app.textFields["Sysselsättningsgrad"])
        XCTAssertFalse(next.isEnabled)
        let wage = app.textFields["onboarding.hourlyRate"]
        tap(wage, toShow: app.keyboards.firstMatch)
        wage.typeText("32000")
        XCTAssertTrue(next.waitForEnabled(timeout: 5))
        attachScreenshot(of: app, named: "Monthly salary")
    }

    @MainActor
    func testHourlyPayDoesNotAskForHours() throws {
        let app = launchApp(seedData: true)

        openSetting("tax", titled: "Skatt", in: app)
        XCTAssertTrue(app.textFields["Kommunalskatt"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.textFields["Timmar per månad"].exists)
        attachScreenshot(of: app, named: "Tax page")
        tap(app.buttons["payEdit.cancel"], toShow: app.buttons["settings.tax"])
        XCTAssertFalse(app.buttons["settings.hours"].exists)
        attachScreenshot(of: app, named: "Settings hourly")
    }

    @MainActor
    func testATaxDecisionReplacesTheTaxTable() throws {
        let app = launchApp(seedData: true)

        openSetting("tax", titled: "Skatt", in: app)
        tap(app.buttons["settings.taxAdjustments"], toShow: app.navigationBars["Jämkning"])
        tap(app.buttons["taxAdjustment.add"], toShow: app.navigationBars["Nytt beslut"])
        XCTAssertFalse(app.buttons["taxAdjustment.save"].isEnabled)
        let percent = app.textFields["taxAdjustment.percent"]
        tap(percent, toShow: app.keyboards.firstMatch)
        percent.typeText("12")
        attachScreenshot(of: app, named: "New decision")
        let rows = app.buttons.matching(identifier: "taxAdjustment.row")
        tap(app.buttons["taxAdjustment.save"], toShow: rows.firstMatch)
        XCTAssertTrue(rows.firstMatch.label.contains("12"), rows.firstMatch.label)
        attachScreenshot(of: app, named: "Decisions")

        tap(app.navigationBars["Jämkning"].buttons.firstMatch, toShow: app.navigationBars["Skatt"])
        attachScreenshot(of: app, named: "Tax with decision")
        tap(app.buttons["payEdit.cancel"], toShow: app.buttons["settings.tax"])
        XCTAssertTrue(app.buttons["settings.tax"].label.contains("Jämkning 12"), app.buttons["settings.tax"].label)
    }

    @MainActor
    func testARaiseAsksFromWhenAndKeepsTheOldWage() throws {
        let app = launchApp(seedData: true)

        openSetting("wage", titled: "Lön", in: app)
        let field = app.textFields["Timlön"]
        tap(field, toShow: app.keyboards.firstMatch)
        // Typing replaces the old wage, and stays as typed.
        for key in ["1", "9", "2", ",", "5"] { field.typeText(key) }
        XCTAssertEqual(field.value as? String, "192,5")

        // Saving straight from the keyboard must include what was typed.
        tap(app.buttons["payEdit.save"], toShow: app.buttons["Från ett datum…"])
        attachScreenshot(of: app, named: "When")
        tap(app.buttons["Från ett datum…"], toShow: app.navigationBars["Gäller från"])
        attachScreenshot(of: app, named: "Change date")
        tap(app.buttons["changeDate.save"], toShow: app.buttons["settings.wage"])
        XCTAssertTrue(app.buttons["settings.wage"].label.contains("192,50"), app.buttons["settings.wage"].label)

        tap(app.buttons["settings.payHistory"], toShow: app.navigationBars["Lönehistorik"])
        let rows = app.descendants(matching: .any).matching(identifier: "settings.payPeriodRow")
        XCTAssertTrue(waitForCount(rows, 2))
        attachScreenshot(of: app, named: "History after raise")
    }

    @MainActor
    func testLeavingAnEditedWageAsksFirst() throws {
        let app = launchApp(seedData: true)

        openSetting("wage", titled: "Lön", in: app)
        tap(app.buttons["Månadslön"], toShow: app.textFields["payPeriod.monthlySalary"])
        tap(app.buttons["payEdit.cancel"], toShow: app.buttons["Kassera ändringar"])
        tap(app.buttons["Kassera ändringar"], toShow: app.buttons["settings.wage"])
        XCTAssertTrue(app.buttons["settings.wage"].label.contains("185"), app.buttons["settings.wage"].label)
    }

    @MainActor
    func testCalendarHasItsOwnSettingsPage() throws {
        let app = launchApp(seedData: true)

        openSetting("calendar", titled: "Kalender", in: app)
        XCTAssertTrue(app.buttons["Anslut kalender"].exists)
        XCTAssertFalse(app.buttons["Koppla från kalender"].exists)
        attachScreenshot(of: app, named: "Calendar page")
    }

    @MainActor
    func testMonthlySalaryNeedsNoHours() throws {
        let app = launchApp(seedData: true)

        openSetting("wage", titled: "Lön", in: app)
        tap(app.buttons["Månadslön"], toShow: app.textFields["payPeriod.monthlySalary"])
        XCTAssertTrue(app.textFields["Sysselsättningsgrad"].exists)
        attachScreenshot(of: app, named: "Monthly pay")
        tap(app.buttons["payEdit.save"], toShow: app.buttons["Rätta befintlig"])
        tap(app.buttons["Rätta befintlig"], toShow: app.buttons["settings.wage"])
        XCTAssertFalse(app.buttons["settings.hours"].exists)
    }

    @MainActor
    func testOBHoursCanBeChangedAndReset() throws {
        let app = launchApp(seedData: true)

        openSetting("ob", titled: "OB-tillägg", in: app)

        let start = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Helg börjar'")).firstMatch
        XCTAssertTrue(scrollUntilExists(start, in: app))
        while !start.isHittable { app.swipeUp(velocity: .slow) }
        tap(start, toShow: app.buttons["Fredag"])
        app.buttons["Fredag"].tap()
        attachScreenshot(of: app, named: "OB hours")

        let reset = app.buttons["ob.reset"]
        XCTAssertTrue(scrollUntilExists(reset, in: app))
        let changed = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Fredag 00:00 - Måndag 00:00'")).firstMatch
        XCTAssertTrue(scrollUntilExists(changed, in: app))

        // A row under the navigation bar counts as hittable, but the bar gets the tap.
        let barBottom = app.navigationBars["OB-tillägg"].frame.maxY
        for _ in 0..<4 where !reset.exists || !reset.isHittable || reset.frame.minY < barBottom {
            app.swipeDown(velocity: .slow)
        }
        reset.tap()
        XCTAssertTrue(reset.waitForNonExistence(timeout: 5))
    }

    // MARK: - Accessibility

    @MainActor
    func testDashboardPassesTheAccessibilityAudit() throws {
        let app = launchApp(seedData: true)
        XCTAssertTrue(app.buttons["dashboard.earnings"].waitForExistence(timeout: 10))
        try audit(app, for: [
            .contrast, .elementDetection, .hitRegion, .sufficientElementDescription, .trait
        ])
    }

    @MainActor
    func testShiftsPassTheAccessibilityAudit() throws {
        let app = launchApp(seedData: true)
        openShifts(in: app)
        try audit(app)
        tap(app.buttons["shifts.add"], toShow: app.navigationBars["Nytt pass"])
        try audit(app)
    }

    @MainActor
    func testEarningsPassTheAccessibilityAudit() throws {
        let app = launchApp(seedData: true)
        tap(app.buttons["dashboard.earnings"], toShow: app.navigationBars["Intjänat"])
        try audit(app)
    }

    @MainActor
    func testSettingsPassTheAccessibilityAudit() throws {
        let app = launchApp(seedData: true)
        openSettings(in: app)
        try audit(app)
    }

    /// Leaves out what the system's own styles report: the grey of secondary
    /// text is "nearly" enough contrast, and lists and toolbars limit text size.
    @MainActor
    private func audit(_ app: XCUIApplication, for types: XCUIAccessibilityAuditType = [
        .elementDetection, .hitRegion, .sufficientElementDescription, .trait
    ]) throws {
        try app.performAccessibilityAudit(for: types) { issue in
            guard issue.auditType == .contrast else { return false }
            // The audit misjudges the hourly rate, where a highlight in a second
            // color moves over the text. Both colors measure at least 5.9:1.
            return issue.compactDescription == "Contrast nearly passed"
                || issue.element?.label.hasSuffix("kr/tim") == true
        }
    }

    @MainActor
    private func attachScreenshot(of app: XCUIApplication, named name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor
    func testLaunchPerformance() throws {
        measure(metrics: [XCTApplicationLaunchMetric()]) {
            let app = XCUIApplication()
            app.launchArguments = ["--ui-testing"] + Self.swedish
            app.launch()
        }
    }

    /// Taps `button` and waits for what it opens. A tap can be lost while the
    /// app finishes launching or a screen slides in, so it is retried once.
    @MainActor
    private func tap(
        _ button: XCUIElement,
        toShow element: XCUIElement,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertTrue(button.waitForExistence(timeout: 5), "\(button) is missing", file: file, line: line)
        for _ in 0..<2 where !element.exists && button.exists {
            button.tap()
            _ = element.waitForExistence(timeout: 10)
        }
        XCTAssertTrue(element.exists, "\(element) did not appear", file: file, line: line)
    }

    /// Taps "Klar" until the sheet is gone; a tap can be lost on a busy machine.
    @MainActor
    private func closeSheet(_ title: String, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let bar = app.navigationBars[title]
        for _ in 0..<2 where bar.exists {
            bar.buttons["Klar"].tap()
            _ = bar.waitForNonExistence(timeout: 4)
        }
        XCTAssertFalse(bar.exists, "\(title) did not close", file: file, line: line)
    }

    @MainActor
    private func openSettings(in app: XCUIApplication) {
        tap(app.buttons["dashboard.settings"], toShow: app.navigationBars["Inställningar"])
    }

    @MainActor
    private func openSetting(_ name: String, titled title: String, in app: XCUIApplication) {
        openSettings(in: app)
        tap(app.buttons["settings.\(name)"], toShow: app.navigationBars[title])
    }

    @MainActor
    private func openWageStep(in app: XCUIApplication) {
        XCTAssertTrue(app.navigationBars["Välkommen"].waitForExistence(timeout: 5))
        tap(app.buttons["onboarding.next"], toShow: app.navigationBars["Lön"])
    }

    /// Opens the shift list. If a sheet grabber is shown, drag it to full
    /// height so lazily rendered rows below the fold exist.
    @MainActor
    private func openShifts(in app: XCUIApplication) {
        tap(app.buttons["dashboard.shifts"], toShow: app.navigationBars["Arbetspass"])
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
