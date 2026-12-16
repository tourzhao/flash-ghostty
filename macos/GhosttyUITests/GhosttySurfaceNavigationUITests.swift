import AppKit
import XCTest

/// End-to-end coverage for the FLASH controls layered over a real terminal
/// surface. Controls expose navigation state, while the opt-in visible-text
/// accessibility value verifies that a tracked pin locates the original row.
final class GhosttySurfaceNavigationUITests: GhosttyCustomConfigCase {
    override func setUpWithError() throws {
        try super.setUpWithError()

        try updateConfig(
            """
            title = "GhosttySurfaceNavigationUITests"
            working-directory = /private/tmp
            command = /bin/sh -c "/usr/bin/jot 600; exec /bin/cat"
            shell-integration = none
            keybind = ctrl+shift+u=scroll_page_up
            """
        )
    }

    @MainActor
    func testCommandPaletteRevealsZoomedOutPaneAndMovesKeyboardFocus() throws {
        try updateConfig(
            """
            working-directory = /private/tmp
            command = /bin/cat
            shell-integration = none
            keybind = ctrl+shift+z=toggle_split_zoom
            """
        )
        let app = try ghosttyApplication(
            defaultsSuite: "\(Self.defaultsSuiteName).PaletteZoom.\(UUID().uuidString)"
        )
        app.launchEnvironment["GHOSTTY_TEST_EXPOSE_VISIBLE_VIEWPORT"] = "true"
        app.launch()
        let terminal = app.groups["Terminal pane"]
        XCTAssertTrue(terminal.waitForExistence(timeout: 5))
        terminal.typeKey("d", modifierFlags: .command)

        let left = app.groups["Left pane"]
        let right = app.groups["Right pane"]
        XCTAssertTrue(left.waitForExistence(timeout: 5))
        XCTAssertTrue(right.waitForExistence(timeout: 5))
        right.textViews.firstMatch.click()
        app.typeKey("z", modifierFlags: [.control, .shift])
        XCTAssertTrue(left.waitForNonExistence(timeout: 5))
        XCTAssertTrue(terminal.waitForExistence(timeout: 5))

        app.typeKey("p", modifierFlags: .command)
        let field = app.textFields["command-palette.search"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.typeText("sessions:Pane 1")
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(field.waitForNonExistence(timeout: 5))
        XCTAssertTrue(left.waitForExistence(timeout: 5))
        XCTAssertTrue(right.waitForExistence(timeout: 5))

        // Send keys to the app. Clicking the target here would mask a focus bug.
        app.typeText("leftfocus")
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(waitForVisibleText("leftfocus", in: left.textViews.firstMatch))
        XCTAssertFalse((right.textViews.firstMatch.value as? String)?.contains("leftfocus") == true)
    }

    @MainActor
    func testScrollToBottomAndPinRestoreSavedViewport() throws {
        let app = try ghosttyApplication(
            defaultsSuite: "\(Self.defaultsSuiteName).Navigation.\(UUID().uuidString)"
        )
        app.launchEnvironment["GHOSTTY_TEST_EXPOSE_VISIBLE_VIEWPORT"] = "true"
        app.launch()

        let terminal = app.groups["Terminal pane"]
        XCTAssertTrue(
            terminal.waitForExistence(timeout: 5),
            "A terminal surface must exist before generating scrollback"
        )

        let scrollToBottom = navigationElement(
            prefixedBy: "terminal-surface.scroll-to-bottom.",
            in: app
        )
        let visibleTerminal = terminal.textViews.firstMatch
        XCTAssertTrue(waitForVisibleText("600", in: visibleTerminal))
        XCTAssertTrue(
            scrollToBottom.waitForNonExistence(timeout: 5),
            "The down control must be absent at the initial bottom"
        )

        let addPin = navigationElement(
            prefixedBy: "terminal-surface.add-pin.",
            in: app
        )
        terminal.typeKey("u", modifierFlags: [.control, .shift])
        XCTAssertTrue(
            waitUntilEnabled(scrollToBottom, timeout: 5),
            "Leaving the bottom of scrollback must reveal the down control"
        )
        revealAddPin(in: terminal)
        XCTAssertTrue(
            waitUntilEnabled(addPin, timeout: 5),
            "A viewport inside scrollback history must be pinnable"
        )
        let savedLine = try XCTUnwrap(firstVisibleLine(in: visibleTerminal))

        addPin.click()

        let firstPin = navigationElement(
            prefixedBy: "terminal-surface.pin.",
            suffixedBy: ".1",
            in: app
        )
        XCTAssertTrue(
            firstPin.waitForExistence(timeout: 5),
            "Adding a pin must expose the numbered Pin 1 control"
        )
        XCTAssertEqual(firstPin.label, "Pin 1")
        let originalFrame = firstPin.frame
        terminal.hover()
        if !NSWorkspace.shared.isVoiceOverEnabled &&
            !NSWorkspace.shared.isSwitchControlEnabled && !NSApplication.shared.isFullKeyboardAccessEnabled {
            XCTAssertTrue(addPin.waitForNonExistence(timeout: 5))
        }
        XCTAssertTrue(firstPin.exists)
        XCTAssertEqual(firstPin.frame, originalFrame, "Hiding Add Pin must not move saved pins")

        scrollToBottom.click()
        XCTAssertTrue(
            scrollToBottom.waitForNonExistence(timeout: 5),
            "Returning to the newest output must remove the down control"
        )
        XCTAssertTrue(waitForVisibleText("600", in: visibleTerminal))

        firstPin.click()
        XCTAssertTrue(
            waitUntilEnabled(scrollToBottom, timeout: 5),
            "Clicking Pin 1 must restore its saved viewport and reveal the down control"
        )
        XCTAssertTrue(waitForFirstVisibleLine(savedLine, in: visibleTerminal))

        scrollToBottom.click()
        XCTAssertTrue(
            scrollToBottom.waitForNonExistence(timeout: 5),
            "The restored viewport must still return to the bottom and hide the control"
        )
        XCTAssertTrue(waitForVisibleText("600", in: visibleTerminal))

        firstPin.rightClick()
        let removePin = app.menuItems["Remove Pin 1"]
        XCTAssertTrue(
            removePin.waitForExistence(timeout: 2),
            "Right-clicking a numbered pin must expose its removal action"
        )
        removePin.click()
        XCTAssertTrue(
            firstPin.waitForNonExistence(timeout: 5),
            "Removing Pin 1 must clear its numbered control"
        )
    }

    @MainActor
    func testPinAtBottomFollowsOutputAcrossAppendAndSplitResize() throws {
        try updateConfig(
            """
            title = "GhosttySurfaceNavigationUITests"
            working-directory = /private/tmp
            command = /bin/zsh
            """
        )
        let app = try ghosttyApplication(
            defaultsSuite: "\(Self.defaultsSuiteName).TrackedPin.\(UUID().uuidString)"
        )
        app.launchEnvironment["GHOSTTY_TEST_EXPOSE_VISIBLE_VIEWPORT"] = "true"
        app.launch()

        let terminal = app.groups["Terminal pane"].textViews.firstMatch
        XCTAssertTrue(terminal.waitForExistence(timeout: 5))
        let scrollToBottom = navigationElement(prefixedBy: "terminal-surface.scroll-to-bottom.", in: app)
        XCTAssertTrue(
            scrollToBottom.waitForNonExistence(timeout: 5),
            "A surface without scrollback must not expose a down control"
        )
        runShellCommand(
            "printf 'PIN%04d\\n' {1..160}; printf 'PIN_READY\\n'",
            into: terminal,
            app: app
        )
        XCTAssertTrue(waitForVisibleText("PIN_READY", in: terminal))
        XCTAssertTrue(scrollToBottom.waitForNonExistence(timeout: 5))
        let savedLine = try XCTUnwrap(firstVisibleLine(in: terminal))
        XCTAssertNotNil(savedLine.range(of: "^PIN[0-9]{4}$", options: .regularExpression))

        let addPin = navigationElement(prefixedBy: "terminal-surface.add-pin.", in: app)
        revealAddPin(in: terminal)
        XCTAssertTrue(waitUntilEnabled(addPin, timeout: 5), "The current bottom viewport must be pinnable")
        addPin.click()
        let pin = navigationElement(prefixedBy: "terminal-surface.pin.", suffixedBy: ".1", in: app)
        XCTAssertTrue(pin.waitForExistence(timeout: 5))

        runShellCommand(
            "printf 'MORE%04d\\n' {1..220}; printf 'MORE_READY\\n'",
            into: terminal,
            app: app
        )
        XCTAssertTrue(waitForVisibleText("MORE_READY", in: terminal))
        XCTAssertTrue(scrollToBottom.waitForNonExistence(timeout: 5))
        XCTAssertNotEqual(firstVisibleLine(in: terminal), savedLine)
        pin.click()
        XCTAssertTrue(
            waitForFirstVisibleLine(savedLine, in: terminal),
            "The pin must return to the saved output, not merely some earlier viewport"
        )
        XCTAssertTrue(waitUntilEnabled(scrollToBottom, timeout: 5))
        scrollToBottom.click()
        XCTAssertTrue(
            waitForVisibleText("MORE_READY", in: terminal),
            "The down control must return to the actual appended output"
        )
        XCTAssertTrue(scrollToBottom.waitForNonExistence(timeout: 5))
        pin.click()
        XCTAssertTrue(waitForFirstVisibleLine(savedLine, in: terminal))
        XCTAssertTrue(waitUntilEnabled(scrollToBottom, timeout: 5))

        // A new split changes the original terminal's columns and reflows
        // earlier command lines. The numbered pin must follow its saved row.
        app.typeKey("d", modifierFlags: .command)
        let leftPane = app.groups["Left pane"]
        let rightPane = app.groups["Right pane"]
        XCTAssertTrue(leftPane.waitForExistence(timeout: 5))
        XCTAssertTrue(rightPane.waitForExistence(timeout: 5))
        let leftBottom = navigationElement(prefixedBy: "terminal-surface.scroll-to-bottom.", in: leftPane)
        let rightBottom = navigationElement(prefixedBy: "terminal-surface.scroll-to-bottom.", in: rightPane)
        XCTAssertTrue(rightBottom.waitForNonExistence(timeout: 5))
        XCTAssertTrue(pin.waitForExistence(timeout: 5), "Resizing must preserve a pin whose output still exists")
        pin.click()
        XCTAssertTrue(
            waitForFirstVisibleLine(savedLine, in: leftPane.textViews.firstMatch),
            "After reflow, the pin must still locate the saved output"
        )
        XCTAssertTrue(waitUntilEnabled(leftBottom, timeout: 5))
        leftBottom.click()
        XCTAssertTrue(waitForVisibleText("MORE_READY", in: leftPane.textViews.firstMatch))
        XCTAssertTrue(leftBottom.waitForNonExistence(timeout: 5))
        XCTAssertTrue(rightBottom.waitForNonExistence(timeout: 5))
        pin.click()
        XCTAssertTrue(waitForFirstVisibleLine(savedLine, in: leftPane.textViews.firstMatch))
        XCTAssertTrue(waitUntilEnabled(leftBottom, timeout: 5))
        XCTAssertTrue(rightBottom.waitForNonExistence(timeout: 5))

        pin.rightClick()
        let removePin = app.menuItems["Remove Pin 1"]
        XCTAssertTrue(removePin.waitForExistence(timeout: 5))
        removePin.click()
        XCTAssertTrue(pin.waitForNonExistence(timeout: 5))
    }

    @MainActor
    func testSplitSurfacesKeepIndependentBottomStateAcrossSidebarToggle() throws {
        let app = try ghosttyApplication(
            defaultsSuite: "\(Self.defaultsSuiteName).NavigationSplits.\(UUID().uuidString)"
        )
        app.launchEnvironment["GHOSTTY_TEST_EXPOSE_VISIBLE_VIEWPORT"] = "true"
        app.launch()

        let terminal = app.groups["Terminal pane"]
        XCTAssertTrue(terminal.waitForExistence(timeout: 5))
        terminal.typeKey("d", modifierFlags: .command)

        let leftPane = app.groups["Left pane"]
        let rightPane = app.groups["Right pane"]
        XCTAssertTrue(leftPane.waitForExistence(timeout: 5))
        XCTAssertTrue(rightPane.waitForExistence(timeout: 5))
        let leftBottom = navigationElement(prefixedBy: "terminal-surface.scroll-to-bottom.", in: leftPane)
        let rightBottom = navigationElement(prefixedBy: "terminal-surface.scroll-to-bottom.", in: rightPane)
        XCTAssertTrue(waitForVisibleText("600", in: leftPane.textViews.firstMatch))
        XCTAssertTrue(waitForVisibleText("600", in: rightPane.textViews.firstMatch))
        XCTAssertTrue(leftBottom.waitForNonExistence(timeout: 5))
        XCTAssertTrue(rightBottom.waitForNonExistence(timeout: 5))
        XCTAssertTrue(
            waitForNavigationElementCount(
                prefixedBy: "terminal-surface.scroll-to-bottom.",
                count: 0,
                in: app
            ),
            "Neither split should show a down control at the bottom"
        )

        rightPane.click()
        rightPane.typeKey("u", modifierFlags: [.control, .shift])
        XCTAssertTrue(
            waitUntilEnabled(rightBottom, timeout: 5),
            "Scrolling the right split must reveal only its own down control"
        )
        XCTAssertTrue(leftBottom.waitForNonExistence(timeout: 5))
        let rightSavedLine = try XCTUnwrap(firstVisibleLine(in: rightPane.textViews.firstMatch))

        leftPane.click()
        leftPane.typeKey("u", modifierFlags: [.control, .shift])
        XCTAssertTrue(
            waitUntilEnabled(leftBottom, timeout: 5),
            "Scrolling the left split must reveal its own down control"
        )
        XCTAssertTrue(waitUntilEnabled(rightBottom, timeout: 5))
        let leftSavedLine = try XCTUnwrap(firstVisibleLine(in: leftPane.textViews.firstMatch))
        let originalIdentifiers = Set(
            navigationElements(
                prefixedBy: "terminal-surface.scroll-to-bottom.",
                in: app
            ).allElementsBoundByIndex.map(\.identifier)
        )
        XCTAssertEqual(originalIdentifiers.count, 2)
        XCTAssertTrue(leftPane.frame.contains(leftBottom.frame))
        XCTAssertTrue(rightPane.frame.contains(rightBottom.frame))

        let fileBrowserToggle = app.buttons["terminal-file-sidebar.toggle"]
        XCTAssertTrue(fileBrowserToggle.waitForExistence(timeout: 5))
        fileBrowserToggle.click()
        XCTAssertTrue(
            app.groups["terminal-file-sidebar"].waitForNonExistence(timeout: 5)
        )
        XCTAssertTrue(waitUntilEnabled(leftBottom, timeout: 5))
        XCTAssertTrue(waitUntilEnabled(rightBottom, timeout: 5))
        XCTAssertTrue(leftPane.frame.contains(leftBottom.frame))
        XCTAssertTrue(rightPane.frame.contains(rightBottom.frame))
        fileBrowserToggle.click()
        XCTAssertTrue(
            app.groups["terminal-file-sidebar"].waitForExistence(timeout: 5)
        )
        XCTAssertTrue(
            waitForNavigationElementCount(
                prefixedBy: "terminal-surface.scroll-to-bottom.",
                count: 2,
                in: app
            )
        )
        XCTAssertEqual(
            Set(
                navigationElements(
                    prefixedBy: "terminal-surface.scroll-to-bottom.",
                    in: app
                ).allElementsBoundByIndex.map(\.identifier)
            ),
            originalIdentifiers,
            "Sidebar reconstruction must retain each split's navigation model"
        )
        XCTAssertTrue(waitUntilEnabled(leftBottom, timeout: 5))
        XCTAssertTrue(waitUntilEnabled(rightBottom, timeout: 5))
        XCTAssertTrue(leftPane.frame.contains(leftBottom.frame))
        XCTAssertTrue(rightPane.frame.contains(rightBottom.frame))
        XCTAssertTrue(waitForFirstVisibleLine(leftSavedLine, in: leftPane.textViews.firstMatch))
        XCTAssertTrue(waitForFirstVisibleLine(rightSavedLine, in: rightPane.textViews.firstMatch))

        leftBottom.click()
        XCTAssertTrue(
            leftBottom.waitForNonExistence(timeout: 5),
            "Returning the left split to bottom must hide its control"
        )
        XCTAssertTrue(
            waitUntilEnabled(rightBottom, timeout: 5),
            "Returning one split to bottom must not change the other split"
        )
        XCTAssertTrue(waitForVisibleText("600", in: leftPane.textViews.firstMatch))
        XCTAssertTrue(waitForFirstVisibleLine(rightSavedLine, in: rightPane.textViews.firstMatch))

        rightBottom.click()
        XCTAssertTrue(leftBottom.waitForNonExistence(timeout: 5))
        XCTAssertTrue(rightBottom.waitForNonExistence(timeout: 5))
        XCTAssertTrue(waitForVisibleText("600", in: rightPane.textViews.firstMatch))
        XCTAssertTrue(
            waitForNavigationElementCount(
                prefixedBy: "terminal-surface.scroll-to-bottom.",
                count: 0,
                in: app
            ),
            "Both controls must be gone after both splits return to bottom"
        )
    }

    @MainActor
    private func revealAddPin(in terminal: XCUIElement) {
        terminal.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0))
            .withOffset(CGVector(dx: -48, dy: 36))
            .hover()
    }

    @MainActor
    private func runShellCommand(_ command: String, into terminal: XCUIElement, app: XCUIApplication) {
        XCTAssertTrue(app.dialogs.firstMatch.waitForNonExistence(timeout: 5))
        terminal.click()
        let pasteboard = NSPasteboard.general
        let originalItems = pasteboard.pasteboardItems?.map { item in
            item.types.compactMap { type in
                item.data(forType: type).map { (type, $0) }
            }
        }
        defer {
            pasteboard.clearContents()
            if let originalItems {
                pasteboard.writeObjects(originalItems.map { values in
                    let item = NSPasteboardItem()
                    for (type, data) in values { item.setData(data, forType: type) }
                    return item
                })
            }
        }
        pasteboard.clearContents()
        XCTAssertTrue(pasteboard.setString(command, forType: .string))
        terminal.typeKey("v", modifierFlags: .command)
        terminal.typeKey(.return, modifierFlags: [])
    }

    @MainActor
    private func firstVisibleLine(in terminal: XCUIElement) -> String? {
        (terminal.value as? String)?.components(separatedBy: .newlines).first
    }

    @MainActor
    private func waitForVisibleText(_ text: String, in terminal: XCUIElement) -> Bool {
        let predicate = NSPredicate { _, _ in
            (terminal.value as? String)?.components(separatedBy: .newlines).contains(text) == true
        }
        return XCTWaiter.wait(
            for: [XCTNSPredicateExpectation(predicate: predicate, object: terminal)],
            timeout: 10
        ) == .completed
    }

    @MainActor
    private func waitForFirstVisibleLine(_ line: String, in terminal: XCUIElement) -> Bool {
        let predicate = NSPredicate { _, _ in self.firstVisibleLine(in: terminal) == line }
        return XCTWaiter.wait(
            for: [XCTNSPredicateExpectation(predicate: predicate, object: terminal)],
            timeout: 10
        ) == .completed
    }

    @MainActor
    private func navigationElement(
        prefixedBy prefix: String,
        suffixedBy suffix: String? = nil,
        in root: XCUIElement
    ) -> XCUIElement {
        let predicate: NSPredicate
        if let suffix {
            predicate = NSPredicate(
                format: "identifier BEGINSWITH %@ AND identifier ENDSWITH %@",
                prefix,
                suffix
            )
        } else {
            predicate = NSPredicate(
                format: "identifier BEGINSWITH %@",
                prefix
            )
        }

        return root.descendants(matching: .any)
            .matching(predicate)
            .firstMatch
    }

    @MainActor
    private func navigationElements(
        prefixedBy prefix: String,
        in app: XCUIApplication
    ) -> XCUIElementQuery {
        app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH %@", prefix)
        )
    }

    @MainActor
    private func waitForNavigationElementCount(
        prefixedBy prefix: String,
        count: Int,
        in app: XCUIApplication,
        timeout: TimeInterval = 5
    ) -> Bool {
        let query = navigationElements(prefixedBy: prefix, in: app)
        let expectation = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in query.count == count },
            object: query
        )
        return XCTWaiter.wait(
            for: [expectation],
            timeout: timeout
        ) == .completed
    }

    @MainActor
    private func waitUntilEnabled(
        _ element: XCUIElement,
        timeout: TimeInterval
    ) -> Bool {
        let expectation = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == true AND enabled == true"),
            object: element
        )
        return XCTWaiter.wait(
            for: [expectation],
            timeout: timeout
        ) == .completed
    }
}
