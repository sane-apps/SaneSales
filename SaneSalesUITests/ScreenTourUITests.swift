import XCTest

/// Opens every iPhone/iPad screen a customer can reach, saves a picture of each, and lists what Apple's clipped-text audit suspects.
/// Pictures go to outputs/visual-audit/ios-tour/<device>/ for a person or reviewer to look at one by one.
/// Run on every release device with scripts/screen_tour.sh.
@MainActor
final class ScreenTourUITests: XCTestCase {
    private var clipped: [String] = []

    override func setUpWithError() throws {
        continueAfterFailure = true
        clipped = []
    }

    func testTourWelcome() throws {
        let app = launch(["--force-onboarding"])
        XCTAssertTrue(app.buttons["onboarding.demoButton"].waitForExistence(timeout: 10))
        try shootWholePage("01-welcome", in: app)
        app.buttons["onboarding.provider.gumroad"].firstMatch.tap()
        try shoot("01-welcome-gumroad", in: app)
        app.buttons["onboarding.provider.stripe"].firstMatch.tap()
        try shoot("01-welcome-stripe", in: app)
        try saveClippedList()
    }

    func testTourMainScreens() throws {
        let app = launch(["--skip-onboarding", "--demo", "--force-pro-mode"])
        openTab("Dashboard", in: app)
        for range in ["today", "sevenDays", "thirtyDays", "allTime"] {
            app.buttons["dashboard.range.\(range)"].firstMatch.tap()
            try shoot("02-dashboard-\(range)", in: app)
        }
        app.buttons["dashboard.range.custom"].firstMatch.tap()
        XCTAssertTrue(app.buttons["customRange.applyButton"].waitForExistence(timeout: 5))
        try shoot("03-custom-dates-sheet", in: app)
        app.buttons["customRange.applyButton"].tap()
        try shootWholePage("02-dashboard-custom", in: app)
        app.swipeDown(velocity: .fast)
        app.swipeDown(velocity: .fast)
        app.buttons["dashboard.providerMenu"].firstMatch.tap()
        try shoot("04-dashboard-store-menu", in: app, audit: false)
        dismissMenu(in: app)

        openTab("Orders", in: app)
        app.buttons["orders.range.allTime"].firstMatch.tap()
        try shootWholePage("05-orders-all", in: app)
        app.swipeDown(velocity: .fast)
        app.buttons["orders.range.today"].firstMatch.tap()
        try shoot("05-orders-today", in: app)

        openTab("Products", in: app)
        try shootWholePage("08-products", in: app)
        openTab("Settings", in: app)
        try shootWholePage("09-settings", in: app)
        try saveClippedList()
    }

    /// On its own: an iPad hides the tabs while the search field is active.
    func testTourSearch() throws {
        let app = launch(["--skip-onboarding", "--demo", "--force-pro-mode"])
        openTab("Orders", in: app)
        app.buttons["orders.range.thirtyDays"].firstMatch.tap()
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText("ColorKit")
        try shoot("06-orders-search", in: app)
        search.typeText("zzzz")
        try shoot("06-orders-no-results", in: app)
    }

    func testTourOrderDetail() throws {
        let app = launch(["--skip-onboarding", "--demo", "--force-pro-mode"])
        openTab("Orders", in: app)
        app.buttons["orders.range.allTime"].firstMatch.tap()
        let row = app.cells.element(boundBy: 1)
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.tap()
        try shootWholePage("07-order-detail", in: app)
        try saveClippedList()
    }

    func testTourOneStoreConnected() throws {
        let app = launch(["--skip-onboarding", "--demo", "--demo-connected-provider=lemonsqueezy", "--force-pro-mode"])
        openTab("Orders", in: app)
        try shoot("10-orders-one-store", in: app)
        openTab("Settings", in: app)
        try shoot("10-settings-one-store", in: app)
        let connect = app.buttons["settings.provider.gumroad.connect"].firstMatch
        if connect.waitForExistence(timeout: 3) {
            connect.tap()
            XCTAssertTrue(app.secureTextFields.firstMatch.waitForExistence(timeout: 5), "The connect sheet opened empty")
            try shoot("11-connect-store-sheet", in: app)
        }
        try saveClippedList()
    }

    /// Windows that open over Settings: bug report, disconnect question and a refused key.
    func testTourSettingsWindows() throws {
        let app = launch(["--skip-onboarding", "--demo", "--demo-connected-provider=lemonsqueezy", "--force-pro-mode"])
        openTab("Settings", in: app)

        let manage = app.buttons["settings.provider.lemonsqueezy.manage"].firstMatch
        XCTAssertTrue(manage.waitForExistence(timeout: 5))
        manage.tap()
        try shoot("13-manage-store-menu", in: app, audit: false)
        app.buttons["Disconnect"].firstMatch.tap()
        try shoot("14-disconnect-question", in: app, audit: false)
        let cancel = app.buttons["Cancel"].firstMatch
        if cancel.exists { cancel.tap() } else { dismissMenu(in: app) }

        app.buttons["settings.provider.gumroad.connect"].firstMatch.tap()
        let field = app.secureTextFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("not-a-real-key")
        try shoot("15-connect-typed", in: app, audit: false)
        app.buttons["Save"].firstMatch.tap()
        XCTAssertTrue(app.alerts.firstMatch.waitForExistence(timeout: 30), "A refused key showed no message")
        try shoot("15-connect-refused", in: app, audit: false)
        app.alerts.firstMatch.buttons.firstMatch.tap()
        app.buttons["Cancel"].firstMatch.tap()

        let report = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Report a Bug'")).firstMatch
        for _ in 0 ..< 6 where !(report.exists && report.isHittable) { app.swipeUp() }
        app.swipeUp()
        report.tap() // the middle of the row
        XCTAssertTrue(app.textViews.firstMatch.waitForExistence(timeout: 5), "Report a Bug did not open")
        try shootWholePage("16-bug-report", in: app)
    }

    /// Every customer gets full access, so the empty screens to check are the ones without a store.
    func testTourNoStore() throws {
        let app = launch(["--skip-onboarding", "--force-pro-mode"])
        for tab in ["Dashboard", "Orders", "Products", "Settings"] {
            openTab(tab, in: app)
            try shootWholePage("12-no-store-\(tab.lowercased())", in: app)
        }
    }

    func testTourTwoCurrencies() throws {
        let app = launch(["--skip-onboarding", "--demo", "--force-pro-mode", "--screenshot-mixed-currency"])
        openTab("Dashboard", in: app)
        app.buttons["dashboard.range.thirtyDays"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["totals.otherCurrencies"].firstMatch.waitForExistence(timeout: 5))
        try shoot("17-dashboard-two-currencies", in: app)
        openTab("Products", in: app)
        try shoot("17-products-two-currencies", in: app)
        try saveClippedList()
    }

    // MARK: - Helpers

    private func launch(_ arguments: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += ["--uitest-reset"] + arguments
        app.launch()
        return app
    }

    private func openTab(_ title: String, in app: XCUIApplication) {
        let inBar = app.tabBars.firstMatch.buttons[title].firstMatch
        let button = inBar.waitForExistence(timeout: 5) ? inBar : app.buttons[title].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 5), "No \(title) tab")
        button.tap()
    }

    private func dismissMenu(in app: XCUIApplication) {
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9)).tap()
    }

    private var folder: URL {
        let name = UIDevice.current.name.replacingOccurrences(of: " ", with: "-")
        return URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("outputs/visual-audit/ios-tour/\(name)", isDirectory: true)
    }

    private func shoot(_ name: String, in app: XCUIApplication, audit: Bool = true) throws {
        _ = app.wait(for: .runningForeground, timeout: 2)
        RunLoop.current.run(until: Date().addingTimeInterval(0.8)) // let the transition finish
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try XCUIScreen.main.screenshot().pngRepresentation.write(to: folder.appendingPathComponent("\(name).png"))
        guard audit else { return }
        try app.performAccessibilityAudit(for: [.textClipped]) { issue in
            self.clipped.append("\(name): \(issue.element?.label ?? "unknown") \(issue.element?.frame ?? .zero)")
            return true
        }
    }

    /// Top, middle and end of a scrolling page.
    private func shootWholePage(_ name: String, in app: XCUIApplication) throws {
        try shoot(name, in: app)
        app.swipeUp()
        try shoot("\(name)-middle", in: app)
        for _ in 0 ..< 6 { app.swipeUp(velocity: .fast) }
        try shoot("\(name)-end", in: app)
        for _ in 0 ..< 8 { app.swipeDown(velocity: .fast) }
    }

    /// Apple's audit also names labels that are fine in the picture, so its list is a hint for the reviewer, not a failure.
    private func saveClippedList() throws {
        let file = folder.appendingPathComponent("possible-cut-off-\(name.filter(\.isLetter)).txt")
        try clipped.joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
    }
}
