import AppKit
import XCTest

/// Exercises direct terminal copying and the file browser's independent menu.
final class GhosttyClipboardUITests: GhosttyCustomConfigCase {
    private static let marker = "FLASHCLIPBOARDTOKEN4862"
    private static let fixtureLine = marker + " SECONDWORD"
    private static let clipboardSentinel = "CLIPBOARD_UNCHANGED"
    private typealias PasteboardSnapshot = [[(NSPasteboard.PasteboardType, Data)]]

    private let fixtureDirectory = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString, isDirectory: true)

    override func setUpWithError() throws {
        try super.setUpWithError()
        try FileManager.default.createDirectory(
            at: fixtureDirectory,
            withIntermediateDirectories: true
        )
        let script = fixtureDirectory.appendingPathComponent("clipboard.sh")
        try #"""
        #!/bin/sh
        printf '\033]7;file://localhost%s\007' "$PWD"
        printf '\033[2J\033[H%s\n' '\#(Self.fixtureLine)'
        exec /bin/cat
        """#.write(to: script, atomically: true, encoding: .utf8)
        try Data("clipboard fixture".utf8).write(
            to: fixtureDirectory.appendingPathComponent("copy-target.txt")
        )
        try updateFixtureConfig()
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: fixtureDirectory)
        try await super.tearDown()
    }

    @MainActor
    func testRightClickCopiesExactSelectionAndShowsFeedback() throws {
        let originalItems = savePasteboard()
        defer { restorePasteboard(originalItems) }
        seedPasteboard()
        let (app, terminal) = try launchFixture()
        let markerPoint = firstRowPoint(in: terminal)
        markerPoint.doubleClick()
        XCTAssertEqual(
            NSPasteboard.general.string(forType: .string),
            Self.clipboardSentinel,
            "Selection alone must not write to the clipboard"
        )
        markerPoint.rightClick()

        let feedback = clipboardFeedback(in: app)
        XCTAssertTrue(feedback.waitForExistence(timeout: 2))
        XCTAssertEqual(feedback.label, "Copied to Clipboard")
        XCTAssertEqual(
            NSPasteboard.general.string(forType: .string),
            Self.marker,
            "Right-click must immediately copy only the selected word"
        )
        XCTAssertFalse(terminalContextMenu(in: app).exists)
        XCTAssertTrue(
            feedback.waitForNonExistence(timeout: 6),
            "The clipboard confirmation must disappear automatically"
        )
    }

    @MainActor
    func testControlClickCopiesExactSelectionAndShowsFeedback() throws {
        let originalItems = savePasteboard()
        defer { restorePasteboard(originalItems) }
        seedPasteboard()
        let (app, terminal) = try launchFixture()
        let markerPoint = firstRowPoint(in: terminal)
        markerPoint.doubleClick()
        XCTAssertEqual(NSPasteboard.general.string(forType: .string), Self.clipboardSentinel)

        XCUIElement.perform(withKeyModifiers: .control) {
            markerPoint.click()
        }

        let feedback = clipboardFeedback(in: app)
        XCTAssertTrue(feedback.waitForExistence(timeout: 2))
        XCTAssertEqual(feedback.label, "Copied to Clipboard")
        XCTAssertEqual(
            NSPasteboard.general.string(forType: .string),
            Self.marker,
            "Control-click must copy the selection like a secondary mouse click"
        )
        XCTAssertFalse(terminalContextMenu(in: app).exists)
    }

    @MainActor
    func testControlClickWithCopyOnSelectPreservesOnlySelectedWord() throws {
        let originalItems = savePasteboard()
        defer { restorePasteboard(originalItems) }
        seedPasteboard()
        try updateFixtureConfig(copyOnSelect: "clipboard", clickRepeatInterval: 10_000)
        let (app, terminal) = try launchFixture()
        let markerPoint = firstRowPoint(in: terminal)
        markerPoint.doubleClick()
        XCTAssertEqual(NSPasteboard.general.string(forType: .string), Self.marker)
        XCTAssertFalse(clipboardFeedback(in: app).exists)
        seedPasteboard()

        // This secondary click must not also count as a third left click,
        // which would select and automatically copy the entire two-word line.
        XCUIElement.perform(withKeyModifiers: .control) {
            markerPoint.click()
        }

        XCTAssertTrue(clipboardFeedback(in: app).waitForExistence(timeout: 2))
        XCTAssertEqual(
            NSPasteboard.general.string(forType: .string),
            Self.marker,
            "Control-click must not overwrite the copied word with a whole-line selection"
        )
        XCTAssertFalse(terminalContextMenu(in: app).exists)
    }

    @MainActor
    func testRightClickWithoutSelectionLeavesClipboardUnchanged() throws {
        let originalItems = savePasteboard()
        defer { restorePasteboard(originalItems) }
        seedPasteboard()
        let (app, terminal) = try launchFixture()
        firstRowPoint(in: terminal).doubleClick()

        // Clicking the next, blank row clears the previous word selection.
        let blankRow = terminal.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: 60, dy: 48))
        blankRow.click()
        blankRow.rightClick()
        XCTAssertFalse(terminalContextMenu(in: app).exists)
        XCTAssertFalse(clipboardFeedback(in: app).exists)
        XCTAssertEqual(NSPasteboard.general.string(forType: .string), Self.clipboardSentinel)
    }

    @MainActor
    func testFileBrowserRightClickKeepsMenuAndCopiesFileURL() throws {
        let originalItems = savePasteboard()
        defer { restorePasteboard(originalItems) }
        seedPasteboard()
        let (app, _) = try launchFixture()
        let table = app.descendants(matching: .any)["terminal-file-sidebar.list"]
        XCTAssertTrue(table.waitForExistence(timeout: 5))
        let file = app.buttons["copy-target.txt"]
        XCTAssertTrue(file.waitForExistence(timeout: 5))
        file.rightClick()

        let contextMenu = app.menus
            .containing(.menuItem, identifier: "Show in Finder")
            .firstMatch
        XCTAssertTrue(contextMenu.waitForExistence(timeout: 5))
        for title in ["Open", "Copy", "Copy Path", "Paste", "Rename…", "Duplicate", "Move to Trash…"] {
            XCTAssertTrue(contextMenu.menuItems[title].exists, "The file menu must retain \(title)")
        }
        XCTAssertEqual(
            NSPasteboard.general.string(forType: .string),
            Self.clipboardSentinel,
            "Opening the file menu must not copy automatically"
        )
        XCTAssertFalse(clipboardFeedback(in: app).exists)
        let copy = contextMenu.menuItems["Copy"]
        XCTAssertTrue(copy.isEnabled)
        copy.click()

        let expectedURL = fixtureDirectory.appendingPathComponent("copy-target.txt")
            .resolvingSymlinksInPath()
        let copied = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in
                let urls = NSPasteboard.general.readObjects(
                    forClasses: [NSURL.self],
                    options: [.urlReadingFileURLsOnly: true]
                ) as? [URL]
                return urls?.map { $0.resolvingSymlinksInPath() } == [expectedURL]
            },
            object: NSPasteboard.general
        )
        XCTAssertEqual(XCTWaiter.wait(for: [copied], timeout: 5), .completed)
        XCTAssertFalse(clipboardFeedback(in: app).exists)
    }

    private func updateFixtureConfig(
        copyOnSelect: String = "false",
        clickRepeatInterval: UInt32 = 0
    ) throws {
        let script = fixtureDirectory.appendingPathComponent("clipboard.sh")
        try updateConfig(
            """
            title = "GhosttyClipboardUITests"
            working-directory = \(fixtureDirectory.path)
            command = /bin/sh "\(script.path)"
            shell-integration = none
            font-family = Menlo
            font-size = 20
            window-width = 80
            window-height = 24
            window-padding-x = 12
            window-padding-y = 12
            window-padding-balance = false
            copy-on-select = \(copyOnSelect)
            click-repeat-interval = \(clickRepeatInterval)
            window-save-state = never
            """
        )
    }

    @MainActor
    private func launchFixture() throws -> (XCUIApplication, XCUIElement) {
        let defaultsSuite = "\(Self.defaultsSuiteName).Clipboard.\(UUID().uuidString)"
        addTeardownBlock {
            UserDefaults.standard.removePersistentDomain(forName: defaultsSuite)
        }
        let app = try ghosttyApplication(defaultsSuite: defaultsSuite)
        app.launchEnvironment["GHOSTTY_TEST_EXPOSE_VISIBLE_VIEWPORT"] = "true"
        app.launch()
        app.activate()
        let terminal = app.groups["Terminal pane"].textViews.firstMatch
        XCTAssertTrue(terminal.waitForExistence(timeout: 5))
        let markerVisible = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in
                (terminal.value as? String)?.components(separatedBy: .newlines).first == Self.fixtureLine
            },
            object: terminal
        )
        XCTAssertEqual(XCTWaiter.wait(for: [markerVisible], timeout: 10), .completed)
        terminal.click()
        return (app, terminal)
    }

    @MainActor
    private func firstRowPoint(in terminal: XCUIElement) -> XCUICoordinate {
        // Menlo 20pt gives roughly 12x24pt cells. With 12pt padding,
        // (60, 24) lies inside the marker's fifth character on the first row.
        terminal.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: 60, dy: 24))
    }

    @MainActor
    private func clipboardFeedback(in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH %@", "terminal-surface.clipboard-feedback.")
        ).firstMatch
    }

    @MainActor
    private func terminalContextMenu(in app: XCUIApplication) -> XCUIElement {
        app.menus.containing(.menuItem, identifier: "Reset Terminal").firstMatch
    }

    @MainActor
    private func savePasteboard() -> PasteboardSnapshot {
        NSPasteboard.general.pasteboardItems?.map { item in
            item.types.compactMap { type in
                item.data(forType: type).map { (type, $0) }
            }
        } ?? []
    }

    @MainActor
    private func restorePasteboard(_ snapshot: PasteboardSnapshot) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        guard !snapshot.isEmpty else { return }
        XCTAssertTrue(pasteboard.writeObjects(snapshot.map { values in
            let item = NSPasteboardItem()
            for (type, data) in values { item.setData(data, forType: type) }
            return item
        }))
    }

    @MainActor
    private func seedPasteboard() {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        XCTAssertTrue(pasteboard.setString(Self.clipboardSentinel, forType: .string))
    }
}
