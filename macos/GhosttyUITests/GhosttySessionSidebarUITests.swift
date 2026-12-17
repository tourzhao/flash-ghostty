import XCTest

final class GhosttySessionSidebarUITests: GhosttyCustomConfigCase {
    override func setUp() async throws {
        try await super.setUp()

        try updateConfig(
            """
            title = "GhosttySessionSidebarUITests"
            command = /bin/zsh
            working-directory = /private/tmp
            """
        )
    }

    @MainActor
    func testCleanProductDefaultsExposeSessionSidebar() throws {
        let app = try isolatedGhosttyApplication(testName: #function)
        app.launch()

        XCTAssertTrue(app.groups["Terminal pane"].waitForExistence(timeout: 2))
        XCTAssertTrue(
            app.groups["terminal-session-sidebar"]
                .waitForExistence(timeout: 2),
            "A clean FLASH-Ghostty configuration must expose the session sidebar group"
        )
        XCTAssertTrue(waitForSessionCount(1, in: app))
        XCTAssertEqual(app.windows.firstMatch.title, "FLASH-Ghostty")
    }

    @MainActor
    func testSessionRowsSurviveNativeTabSelection() throws {
        let app = try isolatedGhosttyApplication(testName: #function)
        app.launch()

        let terminal = app.groups["Terminal pane"]
        XCTAssertTrue(terminal.waitForExistence(timeout: 2))
        XCTAssertEqual(app.windows.firstMatch.title, "FLASH-Ghostty")
        XCTAssertTrue(waitForSessionCount(1, in: app))

        XCTAssertTrue(
            waitForWorkingDirectory("/private/tmp", in: app),
            """
            The directory header must leave its loading state after launch; \
            observed accessibility value: \
            \(String(describing: workingDirectoryElement(in: app).value))
            """
        )

        let initialWindowFrame = app.windows.firstMatch.frame
        for sessionIndex in 1...2 {
            app.groups["Terminal pane"].typeKey("t", modifierFlags: .command)
            XCTAssertTrue(waitForSelectedSession(
                at: sessionIndex,
                count: sessionIndex + 1,
                in: app
            ))
            XCTAssertEqual(app.windows.count, 1, "New sidebar sessions must remain native tabs in one window")
            XCTAssertEqual(
                app.windows.firstMatch.frame,
                initialWindowFrame,
                "A new native tab must not cascade or reposition the workspace"
            )
        }

        // Exercise the same path as a user clicking a newly created session.
        // Background native-tab roots retain inert sidebar placeholders. The
        // newly selected root must remount and expose all three live rows.
        let selectors = sessionSelectors(in: app)
        selectors.element(boundBy: 0).click()
        XCTAssertTrue(waitForSelectedSession(at: 0, count: 3, in: app))
        XCTAssertTrue(waitForWorkingDirectory("/private/tmp", in: app))
        sessionSelectors(in: app).element(boundBy: 2).click()
        XCTAssertTrue(waitForSelectedSession(at: 2, count: 3, in: app))
        XCTAssertTrue(waitForWorkingDirectory("/private/tmp", in: app))
        XCTAssertEqual(app.windows.firstMatch.title, "FLASH-Ghostty")

        for index in [1, 2, 3, 1] {
            app.typeKey("\(index)", modifierFlags: .command)
            XCTAssertTrue(
                waitForSelectedSession(at: index - 1, count: 3, in: app),
                "Selecting session \(index) must remount every sidebar row"
            )
        }
    }

    @MainActor
    func testDoubleClickSelectedSessionRenamesInline() throws {
        let app = try isolatedGhosttyApplication(testName: #function)
        app.launch()
        XCTAssertTrue(waitForSessionCount(1, in: app))
        let selector = sessionSelectors(in: app).firstMatch
        let rowIdentifier = String(selector.identifier.dropLast(".select".count))
        selector.doubleClick()
        let field = element(withIdentifier: "\(rowIdentifier).name-field", in: app)
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertTrue(app.dialogs.firstMatch.waitForNonExistence(timeout: 5))
        field.typeKey("a", modifierFlags: .command)
        XCTAssertTrue(app.dialogs.firstMatch.waitForNonExistence(timeout: 5))
        pasteText("Session Alpha", into: field)
        XCTAssertTrue(app.dialogs.firstMatch.waitForNonExistence(timeout: 5))
        field.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(app.buttons["Select Session Alpha"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testDirectorySearchSurvivesNativeTabSwitchesAndEscapeClearsIt() throws {
        let app = try isolatedGhosttyApplication(testName: #function)
        app.launch()
        XCTAssertTrue(waitForWorkingDirectory("/private/tmp", in: app))
        app.groups["Terminal pane"].typeKey("t", modifierFlags: .command)
        XCTAssertTrue(waitForSelectedSession(at: 1, count: 2, in: app))
        XCTAssertTrue(waitForWorkingDirectory("/private/tmp", in: app))

        let search = element(withIdentifier: "terminal-session-sidebar.search", in: app)
        search.click()
        // An active input method can turn synthetic keystrokes into an
        // unfinished composition. Exercise the filter with committed text.
        XCTAssertTrue(app.dialogs.firstMatch.waitForNonExistence(timeout: 5))
        pasteText("/tmp", into: search)
        XCTAssertTrue(waitForSessionCount(2, in: app))
        XCTAssertTrue(app.dialogs.firstMatch.waitForNonExistence(timeout: 5))
        search.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(waitForSelectedSession(at: 0, count: 2, in: app))
        XCTAssertEqual(search.value as? String, "/tmp")
        search.click()
        XCTAssertTrue(app.dialogs.firstMatch.waitForNonExistence(timeout: 5))
        search.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(app.buttons["terminal-session-sidebar.clear-search"].waitForNonExistence(timeout: 5))
        XCTAssertTrue(waitForSessionCount(2, in: app))
    }

    @MainActor
    func testBothSidebarsFollowTerminalFontSizeAndReset() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("flash-sidebar-font-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data().write(to: directory.appendingPathComponent("sample.swift"))
        try updateConfig("command = /bin/zsh\nworking-directory = \(directory.path)")

        let app = try isolatedGhosttyApplication(testName: #function)
        app.launchEnvironment["GHOSTTY_TEST_EXPOSE_SIDEBAR_FONT_SIZE"] = "true"
        app.launch()
        XCTAssertTrue(waitForSessionCount(1, in: app))
        XCTAssertTrue(app.buttons["sample.swift"].waitForExistence(timeout: 10))

        assertSidebarSizes(12, in: app)
        let terminal = app.groups["Terminal pane"]
        terminal.typeKey("=", modifierFlags: .command)
        assertSidebarSizes(13, in: app)
        terminal.typeKey("-", modifierFlags: .command)
        assertSidebarSizes(12, in: app)
        // Reset from below the original size so an ignored shortcut cannot pass.
        terminal.typeKey("-", modifierFlags: .command)
        assertSidebarSizes(11, in: app)
        terminal.typeKey("0", modifierFlags: .command)
        assertSidebarSizes(12, in: app)
    }

    @MainActor
    func testSidebarZoomFollowsSplitFocusWithoutFontInheritance() throws {
        try updateConfig("""
            command = /bin/cat
            working-directory = /private/tmp
            font-size = 15.5
            window-inherit-font-size = false
            keybind = ctrl+shift+u=set_font_size:22
            """)
        let app = try isolatedGhosttyApplication(testName: #function)
        app.launchEnvironment["GHOSTTY_TEST_EXPOSE_SIDEBAR_FONT_SIZE"] = "true"
        app.launch()
        XCTAssertTrue(waitForSessionCount(1, in: app))
        assertSidebarSizes(14.5, in: app)
        let terminal = app.groups["Terminal pane"]
        terminal.typeKey("u", modifierFlags: [.control, .shift])
        assertSidebarSizes(21, in: app)
        XCTAssertTrue(waitForSessionCardHeight(53, count: 1, in: app))
        terminal.typeKey("d", modifierFlags: .command)
        let left = app.groups["Left pane"]
        let right = app.groups["Right pane"]
        XCTAssertTrue(left.waitForExistence(timeout: 5))
        XCTAssertTrue(right.waitForExistence(timeout: 5))
        right.textViews.firstMatch.click()
        assertSidebarSizes(14.5, in: app)
        left.textViews.firstMatch.click()
        assertSidebarSizes(21, in: app)
        app.typeKey("0", modifierFlags: .command)
        assertSidebarSizes(14.5, in: app)
        XCTAssertTrue(waitForSessionCardHeight(48, count: 1, in: app))
    }

    @MainActor
    private func assertSidebarSizes(
        _ expected: Double,
        in app: XCUIApplication,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let sessions = app.groups["terminal-session-sidebar"]
        let files = element(withIdentifier: "terminal-file-sidebar", in: app)
        let predicate = NSPredicate { _, _ in
            Double(sessions.label) == expected && Double(files.label) == expected
        }
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: app)
        XCTAssertEqual(
            XCTWaiter.wait(for: [expectation], timeout: 10), .completed,
            "Expected \(expected) pt, got sessions \(sessions.label), files \(files.label)",
            file: file, line: line
        )
        // The input-source indicator can briefly cover the terminal after a
        // shortcut. Let it disappear before XCTest sends the next key.
        XCTAssertTrue(app.dialogs.firstMatch.waitForNonExistence(timeout: 5), file: file, line: line)
    }

    @MainActor
    func testSessionCardHeightCommitsUniformlyAndPersistsForNewSessions() throws {
        // Relaunch with a fresh window. Only the preference should persist,
        // without a prompt to restore the three tabs created below.
        try updateConfig("""
            command = /bin/zsh
            working-directory = /private/tmp
            window-save-state = never
            """)
        let app = try isolatedGhosttyApplication(testName: #function)
        app.launch()
        XCTAssertTrue(waitForSessionCount(1, in: app))
        app.groups["Terminal pane"].typeKey("t", modifierFlags: .command)
        XCTAssertTrue(waitForSessionCount(2, in: app))
        XCTAssertTrue(waitForSessionCardHeight(48, count: 2, in: app))

        app.buttons["terminal-session-sidebar.font-size"].click()
        let slider = app.sliders["terminal-session-sidebar.row-height.slider"]
        XCTAssertTrue(slider.waitForExistence(timeout: 5))
        slider.adjust(toNormalizedSliderPosition: 0.25)
        let value = element(withIdentifier: "terminal-session-sidebar.row-height.value", in: app)
        let displayedValue = try XCTUnwrap(value.value as? String)
        let firstToken = try XCTUnwrap(displayedValue.split(separator: " ").first)
        let requestedHeight = try XCTUnwrap(Double(firstToken))
        XCTAssertGreaterThan(requestedHeight, 48)
        XCTAssertTrue(
            waitForSessionCardHeight(48, count: 2, in: app),
            "Popover drafts must not resize the presenting sidebar before dismissal"
        )

        app.buttons["terminal-session-sidebar.font-size.done"].click()
        XCTAssertTrue(waitForSessionCardHeight(CGFloat(requestedHeight), count: 2, in: app))
        app.groups["Terminal pane"].typeKey("t", modifierFlags: .command)
        XCTAssertTrue(waitForSessionCount(3, in: app))
        XCTAssertTrue(waitForSessionCardHeight(CGFloat(requestedHeight), count: 3, in: app))
        sessionSelectors(in: app).element(boundBy: 0).click()
        XCTAssertTrue(waitForSelectedSession(at: 0, count: 3, in: app))
        XCTAssertTrue(waitForSessionCardHeight(CGFloat(requestedHeight), count: 3, in: app))

        app.terminate()
        app.launch()
        XCTAssertTrue(waitForSessionCount(1, in: app))
        XCTAssertTrue(waitForSessionCardHeight(CGFloat(requestedHeight), count: 1, in: app))
    }

    @MainActor
    func testMinimumSessionCardHeightKeepsLargeTextRenameUsable() throws {
        let app = try isolatedGhosttyApplication(testName: #function)
        app.launch()
        XCTAssertTrue(waitForSessionCount(1, in: app))
        app.buttons["terminal-session-sidebar.font-size"].click()
        let slider = app.sliders["terminal-session-sidebar.row-height.slider"]
        XCTAssertTrue(slider.waitForExistence(timeout: 5))
        // XCUITest can stop a stepped slider short of the last tick (192 pt
        // for a requested 200 pt). Drag from the minimum thumb to the edge.
        let thumb = slider.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5))
            .withOffset(CGVector(dx: slider.frame.height / 2, dy: 0))
        let end = slider.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5))
        thumb.click(forDuration: 0.2, thenDragTo: end)
        let value = element(withIdentifier: "terminal-session-sidebar.row-height.value", in: app)
        XCTAssertEqual(value.value as? String, "200 points")
        app.buttons["terminal-session-sidebar.font-size.done"].click()
        XCTAssertTrue(waitForSessionCardHeight(200, count: 1, in: app))

        app.buttons["terminal-session-sidebar.font-size"].click()
        app.buttons["terminal-session-sidebar.row-height.reset"].click()
        let increase = app.buttons["terminal-session-sidebar.font-size.session.increase"]
        for _ in 0..<12 {
            increase.click()
        }
        XCTAssertFalse(increase.isEnabled, "The compact-card test must exercise the largest text size")
        app.buttons["terminal-session-sidebar.font-size.done"].click()
        XCTAssertTrue(waitForSessionCardHeight(48, count: 1, in: app))

        let selector = sessionSelectors(in: app).firstMatch
        let rowIdentifier = String(selector.identifier.dropLast(".select".count))
        app.buttons["\(rowIdentifier).rename"].click()
        let nameField = element(withIdentifier: "\(rowIdentifier).name-field", in: app)
        XCTAssertTrue(nameField.waitForExistence(timeout: 5))
        XCTAssertTrue(nameField.isHittable)
        // Use a long numeric title so phonetic input methods don't open a
        // candidate window over Save while exercising the narrow name field.
        let title = "1234 5678 9012 3456"
        XCTAssertTrue(app.dialogs.firstMatch.waitForNonExistence(timeout: 5))
        nameField.typeText(title)
        XCTAssertEqual(nameField.value as? String, title)
        let save = app.buttons["\(rowIdentifier).save-name"]
        XCTAssertTrue(save.isHittable)
        save.click()
        XCTAssertTrue(app.buttons["Select \(title)"].waitForExistence(timeout: 5))
        XCTAssertTrue(waitForSessionCardHeight(48, count: 1, in: app))
    }

    @MainActor
    func testSidebarTogglePersistsAcrossNativeTabSelection() async throws {
        let app = try isolatedGhosttyApplication(testName: #function)
        app.launch()

        let terminal = app.groups["Terminal pane"]
        let window = app.windows.firstMatch
        XCTAssertTrue(terminal.waitForExistence(timeout: 2))
        XCTAssertTrue(sidebarToggle(in: app).waitForExistence(timeout: 2))
        XCTAssertTrue(waitForSessionCount(1, in: app))

        terminal.typeKey("t", modifierFlags: .command)
        XCTAssertTrue(waitForSessionCount(2, in: app))

        let initialWindowFrame = window.frame
        let initialSidebarWidth = sessionSelectors(in: app).firstMatch.frame.width
        XCTAssertGreaterThan(initialSidebarWidth, 0)

        sidebarToggle(in: app).click()
        XCTAssertTrue(waitForSessionCount(0, in: app))
        XCTAssertTrue(sidebarToggle(in: app).waitForExistence(timeout: 2))
        XCTAssertTrue(terminal.waitForExistence(timeout: 2))
        XCTAssertEqual(
            window.frame,
            initialWindowFrame,
            "Hiding the sidebar must give its space to the terminal without resizing the window"
        )

        // A session created while the sidebar is hidden must inherit the
        // logical window group's state instead of flashing the sidebar back on.
        app.groups["Terminal pane"].typeKey("t", modifierFlags: .command)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(sessionSelectors(in: app).count, 0)
        XCTAssertTrue(sidebarToggle(in: app).isHittable)

        // Each session is backed by a separate native tab window. The hidden
        // state and the titlebar control must follow selection to every one.
        for index in [1, 2, 3] {
            app.typeKey("\(index)", modifierFlags: .command)
            try await Task.sleep(for: .milliseconds(200))
            XCTAssertEqual(sessionSelectors(in: app).count, 0)
            XCTAssertTrue(
                sidebarToggle(in: app).isHittable,
                "The sidebar toggle must remain available after selecting session \(index)"
            )
            XCTAssertTrue(app.groups["Terminal pane"].exists)
        }

        sidebarToggle(in: app).click()
        XCTAssertTrue(waitForSessionCount(3, in: app))
        XCTAssertEqual(
            sessionSelectors(in: app).firstMatch.frame.width,
            initialSidebarWidth,
            accuracy: 1,
            "Showing the sidebar must restore its previous width"
        )
        XCTAssertEqual(window.frame, initialWindowFrame)
    }

    @MainActor
    func testViewMenuAndKeyboardShortcutTrackSidebarVisibility() throws {
        let app = try isolatedGhosttyApplication(testName: #function)
        app.launch()

        XCTAssertTrue(sidebarToggle(in: app).waitForExistence(timeout: 2))
        XCTAssertTrue(waitForSessionCount(1, in: app))
        XCTAssertTrue(openViewMenu(in: app))
        XCTAssertTrue(app.menuItems["Hide Sidebar"].waitForExistence(timeout: 2))
        app.typeKey(.escape, modifierFlags: [])

        app.typeKey("s", modifierFlags: [.command, .control])
        XCTAssertTrue(waitForSessionCount(0, in: app))
        XCTAssertTrue(sidebarToggle(in: app).exists)

        XCTAssertTrue(openViewMenu(in: app))
        let showSidebar = app.menuItems["Show Sidebar"]
        XCTAssertTrue(showSidebar.waitForExistence(timeout: 2))
        showSidebar.click()

        XCTAssertTrue(waitForSessionCount(1, in: app))
        XCTAssertTrue(openViewMenu(in: app))
        XCTAssertTrue(app.menuItems["Hide Sidebar"].waitForExistence(timeout: 2))
        app.typeKey(.escape, modifierFlags: [])
    }

    @MainActor
    func testHiddenTitlebarNewTabCascadesStandaloneWindow() throws {
        try updateConfig(
            """
            macos-titlebar-style = hidden
            title = "GhosttySessionSidebarUITests"
            command = /bin/zsh
            working-directory = /private/tmp
            """
        )
        let app = try isolatedGhosttyApplication(testName: #function)
        app.launch()
        XCTAssertTrue(app.groups["Terminal pane"].waitForExistence(timeout: 2))
        let initialFrame = app.windows.firstMatch.frame

        app.groups["Terminal pane"].typeKey("t", modifierFlags: .command)
        XCTAssertTrue(app.wait(for: \.windows.count, toEqual: 2, timeout: 10))
        let cascade = NSPredicate { _, _ in
            app.windows.firstMatch.frame.origin != initialFrame.origin
        }
        XCTAssertEqual(
            XCTWaiter.wait(
                for: [XCTNSPredicateExpectation(predicate: cascade, object: app)],
                timeout: 10
            ),
            .completed,
            "The hidden-titlebar new-tab action must cascade its standalone window after initial positioning"
        )
        XCTAssertEqual(sessionSelectors(in: app).count, 0)
    }

    @MainActor
    func testCloseWindowReviewSelectsBusySessionsAndClosesIdleSession() throws {
        let fixtureDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("flash-close-review-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: fixtureDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: fixtureDirectory) }

        let app = try isolatedGhosttyApplication(testName: #function)
        app.launch()
        XCTAssertTrue(app.groups["Terminal pane"].waitForExistence(timeout: 2))
        XCTAssertTrue(waitForSessionCount(1, in: app))

        for index in 0...1 {
            XCTAssertTrue(waitForWorkingDirectory("/private/tmp", in: app))
            let sentinel = fixtureDirectory.appendingPathComponent("running-\(index)")
            let quotedPath = sentinel.path.replacingOccurrences(of: "'", with: "'\\''")
            app.activate()
            let terminal = app.groups["Terminal pane"].textViews.firstMatch
            XCTAssertTrue(terminal.waitForExistence(timeout: 5))
            pasteText("touch '\(quotedPath)'; sleep 600", into: terminal)
            terminal.typeKey(.return, modifierFlags: [])
            // The shell creates this only after its pre-exec integration has
            // reported a running command. Ordinary shell jobs intentionally
            // do not use the sidebar's AI-provider activity indicators.
            let running = NSPredicate { _, _ in
                FileManager.default.fileExists(atPath: sentinel.path)
            }
            XCTAssertEqual(
                XCTWaiter.wait(
                    for: [XCTNSPredicateExpectation(predicate: running, object: app)],
                    timeout: 10
                ),
                .completed
            )
            app.groups["Terminal pane"].typeKey("t", modifierFlags: .command)
            XCTAssertTrue(waitForSelectedSession(at: index + 1, count: index + 2, in: app))
        }
        XCTAssertTrue(waitForWorkingDirectory("/private/tmp", in: app))

        openCloseWindowReview(in: app)
        app.sheets.buttons["Cancel"].click()
        XCTAssertTrue(waitForSessionCount(3, in: app))

        openCloseWindowReview(in: app)
        app.sheets.buttons["Review Windows..."].click()
        XCTAssertTrue(app.sheets.staticTexts["Close Tab?"].waitForExistence(timeout: 5))
        XCTAssertTrue(waitForSelectedSession(at: 0, count: 3, in: app))
        app.sheets.buttons["Cancel"].click()
        XCTAssertTrue(waitForSessionCount(3, in: app), "Canceling review must preserve the unreviewed sessions")

        openCloseWindowReview(in: app)
        app.sheets.buttons["Review Windows..."].click()
        for remainingCount in [3, 2] {
            XCTAssertTrue(app.sheets.staticTexts["Close Tab?"].waitForExistence(timeout: 5))
            XCTAssertTrue(waitForSelectedSession(at: 0, count: remainingCount, in: app))
            app.sheets.buttons["Close"].click()
        }
        XCTAssertTrue(
            app.wait(for: \.windows.count, toEqual: 0, timeout: 10),
            "Accepting both busy sessions must also close the idle session from the original window"
        )
    }

    @MainActor
    private func openCloseWindowReview(in app: XCUIApplication) {
        app.menuBars.menuBarItems["File"].click()
        app.menuItems["Close Window"].click()
        XCTAssertTrue(app.sheets.buttons["Review Windows..."].waitForExistence(timeout: 5))
    }

    @MainActor
    private func waitForSessionCount(
        _ expectedCount: Int,
        in app: XCUIApplication,
        timeout: TimeInterval = 10
    ) -> Bool {
        // XCUIElementQuery.count is a cross-process accessibility snapshot.
        // A debug build with both sidebars visible can take longer than two
        // seconds to complete the first snapshot, so a shorter waiter cancels
        // a query that would otherwise return the correct row count.
        let predicate = NSPredicate { _, _ in
            self.sessionSelectors(in: app).count == expectedCount
        }
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: app)
        return XCTWaiter.wait(for: [expectation], timeout: timeout) == .completed
    }

    @MainActor
    private func waitForSelectedSession(
        at index: Int,
        count expectedCount: Int,
        in app: XCUIApplication,
        timeout: TimeInterval = 10
    ) -> Bool {
        let predicate = NSPredicate { _, _ in
            let selectors = self.sessionSelectors(in: app)
            guard selectors.count == expectedCount else { return false }
            return (selectors.element(boundBy: index).value as? String)?
                .contains("Selected") == true
        }
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: app)
        return XCTWaiter.wait(for: [expectation], timeout: timeout) == .completed
    }

    @MainActor
    private func waitForSessionCardHeight(
        _ expectedHeight: CGFloat,
        count expectedCount: Int,
        in app: XCUIApplication
    ) -> Bool {
        let predicate = NSPredicate { _, _ in
            let selectors = self.sessionSelectors(in: app)
            guard selectors.count == expectedCount else { return false }
            return selectors.allElementsBoundByIndex.allSatisfy { selector in
                // The selection button covers its text; the containing group
                // includes the card's padding and user-adjustable height.
                let identifier = String(selector.identifier.dropLast(".select".count))
                let card = app.groups[identifier]
                return card.exists && abs(card.frame.height - expectedHeight) <= 1
            }
        }
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: app)
        return XCTWaiter.wait(for: [expectation], timeout: 10) == .completed
    }

    @MainActor
    private func waitForWorkingDirectory(
        _ expectedPath: String,
        in app: XCUIApplication,
        timeout: TimeInterval = 15
    ) -> Bool {
        // The app can mount its AX tree before zsh integration publishes the
        // first OSC 7 report. Match the cold-start budget used by the file
        // browser and restoration suites while still failing a missing report.
        // Query the leaf by its unique identifier. A label lookup can still
        // match the text after SwiftUI has propagated an ancestor identifier,
        // masking a broken accessibility hierarchy.
        let element = workingDirectoryElement(in: app)
        // The product intentionally displays a standardized file URL. On
        // macOS, the system alias `/private/tmp` canonicalizes to `/tmp`.
        let expectedValue = URL(fileURLWithPath: expectedPath)
            .standardizedFileURL.path
        let predicate = NSPredicate(format: "value == %@", expectedValue)
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: element)
        return XCTWaiter.wait(for: [expectation], timeout: timeout) == .completed
    }

    @MainActor
    private func workingDirectoryElement(in app: XCUIApplication) -> XCUIElement {
        element(
            withIdentifier: "terminal-session-working-directory.text",
            in: app
        )
    }

    @MainActor
    private func sessionSelectors(in app: XCUIApplication) -> XCUIElementQuery {
        app.buttons.matching(
            NSPredicate(
                format: "identifier BEGINSWITH %@ AND identifier ENDSWITH %@",
                "terminal-session-sidebar.row.",
                ".select"
            )
        )
    }

    @MainActor
    private func isolatedGhosttyApplication(testName: String) throws -> XCUIApplication {
        try ghosttyApplication(
            defaultsSuite: "\(Self.defaultsSuiteName).\(testName).\(UUID().uuidString)"
        )
    }

    @MainActor
    private func sidebarToggle(in app: XCUIApplication) -> XCUIElement {
        element(withIdentifier: "terminal-session-sidebar.toggle", in: app)
    }

    @MainActor
    private func element(
        withIdentifier identifier: String,
        in app: XCUIApplication
    ) -> XCUIElement {
        app.descendants(matching: .any)
            .matching(identifier: identifier)
            .firstMatch
    }

    @MainActor
    private func openViewMenu(in app: XCUIApplication) -> Bool {
        let viewMenu = app.menuBars.menuBarItems["View"]
        guard viewMenu.waitForExistence(timeout: 2) else { return false }
        viewMenu.click()
        return true
    }
}
