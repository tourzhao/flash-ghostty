import AppKit
import CoreServices
import XCTest

final class GhosttyWindowLifecycleUITests: GhosttyCustomConfigCase {
    override func setUpWithError() throws {
        try super.setUpWithError()
        try updateConfig(
            """
            command = /bin/zsh
            working-directory = /private/tmp
            confirm-close-surface = false
            undo-timeout = 60s
            quit-after-last-window-closed = false
            window-save-state = never
            macos-titlebar-style = sidebar
            macos-applescript = true
            """
        )
    }

    /// A focus request for the selected tab must raise its background window
    /// without detaching that tab from the native group.
    @MainActor
    func testExternalFocusRaisesSelectedBackgroundTabWithoutDetachingIt() throws {
        let bundleIdentifier = try isolatedHostBundleIdentifier()
        let app = try isolatedApplication(bundleIdentifier: bundleIdentifier)
        defer { app.terminate() }
        app.launch()
        app.activate()
        XCTAssertTrue(waitForSessionCount(1, in: app.windows.firstMatch))

        #if DEBUG && GHOSTTY_RUN_UI_TESTS && GHOSTTY_CI_AUTOMATION_CONSENT
        try prepareCIAppleEventConsent(in: bundleIdentifier)
        // Consent may change activation; establish the focus scenario afterward.
        app.activate()
        #endif

        app.typeKey("t", modifierFlags: .command)
        XCTAssertTrue(waitForSessionCount(2, in: app.windows.firstMatch))
        XCTAssertEqual(app.windows.count, 1)
        let sessionIDs = sessionIdentifiers(in: app.windows.firstMatch)
        let windowID = try scriptText("get id of front window", in: bundleIdentifier)
        let selectedTabID = try scriptText("get id of selected tab of front window", in: bundleIdentifier)
        let terminalID = try scriptText(
            "get id of focused terminal of selected tab of front window",
            in: bundleIdentifier
        )

        // Keep this application active while another one of its windows is in
        // front. App activation alone cannot satisfy the focus request.
        app.typeKey("n", modifierFlags: .command)
        XCTAssertTrue(app.wait(for: \.windows.count, toEqual: 2, timeout: 10))
        XCTAssertTrue(waitForSessionCount(1, in: app.windows.firstMatch))
        XCTAssertNotEqual(try scriptText("get id of front window", in: bundleIdentifier), windowID)
        XCTAssertEqual(app.state, .runningForeground)
        XCTAssertEqual(
            try scriptText("get id of selected tab of window id \"\(windowID)\"", in: bundleIdentifier),
            selectedTabID,
            "The target tab must already be selected before the external focus request"
        )

        // Use the public AppleScript entry point. Do not click the target or
        // activate the app after this call, which would mask a failed raise.
        try runScript("focus terminal id \"\(terminalID)\"", in: bundleIdentifier)
        let raised = NSPredicate { _, _ in
            (try? self.scriptText("get id of front window", in: bundleIdentifier)) == windowID
        }
        XCTAssertEqual(
            XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: raised, object: app)], timeout: 10),
            .completed,
            "External focus must raise the selected tab's background window"
        )
        XCTAssertEqual(app.windows.count, 2, "Focusing a native tab must not create a detached window")
        XCTAssertEqual(
            try scriptText("get count of tabs of window id \"\(windowID)\"", in: bundleIdentifier),
            "2"
        )
        XCTAssertEqual(
            try scriptText("get id of selected tab of front window", in: bundleIdentifier),
            selectedTabID
        )
        XCTAssertTrue(waitForSessionCount(2, in: app.windows.firstMatch))
        XCTAssertEqual(sessionIdentifiers(in: app.windows.firstMatch), sessionIDs)
    }

    /// Include the one-tab case: its original controller has no native tab
    /// group that could accidentally extend its lifetime after Close Window.
    @MainActor
    func testCloseWindowUndoRedoPreservesUnrelatedWindow() throws {
        for sessionCount in [1, 2] {
            try assertCloseWindowUndoRedo(sessionCount: sessionCount)
        }
    }

    @MainActor
    private func assertCloseWindowUndoRedo(sessionCount: Int) throws {
        let app = try isolatedApplication(bundleIdentifier: isolatedHostBundleIdentifier())
        defer { app.terminate() }
        app.launch()
        app.activate()
        XCTAssertTrue(waitForSessionCount(1, in: app.windows.firstMatch))
        let survivorID = try XCTUnwrap(sessionIdentifiers(in: app.windows.firstMatch).first)

        // The original independent window survives every close/redo so the
        // process and its application-owned undo manager stay alive.
        app.typeKey("n", modifierFlags: .command)
        XCTAssertTrue(app.wait(for: \.windows.count, toEqual: 2, timeout: 10))
        XCTAssertTrue(waitForSessionCount(1, in: app.windows.firstMatch))
        if sessionCount > 1 {
            app.typeKey("t", modifierFlags: .command)
            XCTAssertTrue(waitForSessionCount(sessionCount, in: app.windows.firstMatch))
        }
        let closedSessionIDs = sessionIdentifiers(in: app.windows.firstMatch)
        XCTAssertEqual(closedSessionIDs.count, sessionCount)
        XCTAssertFalse(closedSessionIDs.contains(survivorID))
        XCTAssertTrue(waitForSelectedSession(closedSessionIDs[sessionCount - 1], in: app.windows.firstMatch))
        let selectedSessionID = try XCTUnwrap(
            sessionSelectors(in: app.windows.firstMatch).allElementsBoundByIndex.first {
                ($0.value as? String)?.contains("Selected") == true
            }?.identifier
        )

        clickMenuItem("Close Window", in: "File", app: app)
        XCTAssertTrue(app.wait(for: \.windows.count, toEqual: 1, timeout: 10))
        XCTAssertEqual(sessionIdentifiers(in: app.windows.firstMatch), [survivorID])
        for identifier in closedSessionIDs {
            XCTAssertFalse(app.buttons[identifier].exists)
        }

        // Repeat the multi-tab cycle to catch redo changing the preferred
        // session to the first restored controller instead of the selected tab.
        for cycle in 0..<(sessionCount > 1 ? 2 : 1) {
            clickMenuItem("Undo Close Window", in: "Edit", app: app)
            XCTAssertTrue(app.wait(for: \.windows.count, toEqual: 2, timeout: 10))
            let restoredWindow = app.windows.containing(.button, identifier: closedSessionIDs[0]).firstMatch
            XCTAssertTrue(waitForSessionCount(sessionCount, in: restoredWindow))
            XCTAssertEqual(sessionIdentifiers(in: restoredWindow), closedSessionIDs)
            XCTAssertTrue(
                waitForSelectedSession(selectedSessionID, in: restoredWindow),
                "Undo cycle \(cycle + 1) must preserve the originally selected session"
            )
            XCTAssertTrue(app.buttons[survivorID].exists)

            // This menu item disappears in the regression when the undo group
            // targets a controller already released by the original close.
            clickMenuItem("Redo Close Window", in: "Edit", app: app)
            XCTAssertTrue(app.wait(for: \.windows.count, toEqual: 1, timeout: 10))
            XCTAssertEqual(sessionIdentifiers(in: app.windows.firstMatch), [survivorID])
            for identifier in closedSessionIDs {
                XCTAssertFalse(app.buttons[identifier].exists)
            }
        }
        XCTAssertTrue(
            [.runningForeground, .runningBackground].contains(app.state),
            "Redo must leave the application running with its unrelated window"
        )
    }

    @MainActor
    private func clickMenuItem(_ title: String, in menu: String, app: XCUIApplication) {
        app.menuBars.menuBarItems[menu].click()
        let item = app.menuItems[title]
        XCTAssertTrue(item.waitForExistence(timeout: 5), "Expected menu item: \(title)")
        XCTAssertTrue(item.isEnabled, "Expected enabled menu item: \(title)")
        item.click()
    }

    @MainActor
    private func waitForSessionCount(_ count: Int, in window: XCUIElement) -> Bool {
        let predicate = NSPredicate { _, _ in
            window.exists && self.sessionSelectors(in: window).count == count
        }
        return XCTWaiter.wait(
            for: [XCTNSPredicateExpectation(predicate: predicate, object: window)],
            timeout: 10
        ) == .completed
    }

    @MainActor
    private func waitForSelectedSession(_ identifier: String, in window: XCUIElement) -> Bool {
        let predicate = NSPredicate { _, _ in
            let selector = window.buttons[identifier]
            return selector.exists && (selector.value as? String)?.contains("Selected") == true
        }
        return XCTWaiter.wait(
            for: [XCTNSPredicateExpectation(predicate: predicate, object: window)],
            timeout: 10
        ) == .completed
    }

    @MainActor
    private func sessionIdentifiers(in window: XCUIElement) -> [String] {
        sessionSelectors(in: window).allElementsBoundByIndex.map(\.identifier)
    }

    @MainActor
    private func sessionSelectors(in window: XCUIElement) -> XCUIElementQuery {
        window.buttons.matching(
            NSPredicate(
                format: "identifier BEGINSWITH %@ AND identifier ENDSWITH %@",
                "terminal-session-sidebar.row.",
                ".select"
            )
        )
    }

    @MainActor
    private func isolatedApplication(bundleIdentifier: String) throws -> XCUIApplication {
        let defaultsSuite = "\(Self.defaultsSuiteName).WindowLifecycle.\(UUID().uuidString)"
        addTeardownBlock {
            UserDefaults.standard.removePersistentDomain(forName: defaultsSuite)
        }
        return try ghosttyApplication(defaultsSuite: defaultsSuite, bundleIdentifier: bundleIdentifier)
    }

    private func isolatedHostBundleIdentifier() throws -> String {
        let runnerID = try XCTUnwrap(Bundle(for: Self.self).bundleIdentifier)
        let suffix = ".uitests"
        let prefix = "com.flashghostty.app.debug.ui-tests.run-"
        guard runnerID.hasSuffix(suffix) else {
            throw NSError(domain: "GhosttyWindowLifecycleUITests", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Unexpected UI-test bundle identifier: \(runnerID)",
            ])
        }
        let hostID = String(runnerID.dropLast(suffix.count))
        let runID = hostID.dropFirst(prefix.count)
        guard hostID.hasPrefix(prefix), !runID.isEmpty,
              runID.utf8.allSatisfy({ $0 == 45 || (48...57).contains($0) ||
                  (65...90).contains($0) || (97...122).contains($0) }) else {
            throw XCTSkip("Window lifecycle UI tests require macos/build.nu --include-ui-tests")
        }
        return hostID
    }

    @MainActor
    private func scriptText(_ body: String, in bundleIdentifier: String) throws -> String {
        try XCTUnwrap(runScript(body, in: bundleIdentifier).stringValue)
    }

    @MainActor
    private func registeredScriptApplicationURL(in bundleIdentifier: String) throws -> URL {
        // XCTest can launch an app in a temporary build directory without
        // registering its bundle identifier with LaunchServices. Resolve the
        // sibling build product directly from this test bundle's runner.
        var runnerURL = Bundle(for: Self.self).bundleURL
        while runnerURL.pathExtension != "app", runnerURL.path != "/" {
            runnerURL.deleteLastPathComponent()
        }
        guard runnerURL.pathExtension == "app" else {
            throw NSError(domain: "GhosttyWindowLifecycleUITests.AppleScript", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "The UI-test bundle is not inside an application runner",
            ])
        }
        let buildProducts = try FileManager.default.contentsOfDirectory(
            at: runnerURL.deletingLastPathComponent(),
            includingPropertiesForKeys: nil,
            options: .skipsHiddenFiles
        )
        let matchingApplications = buildProducts.filter {
            $0.pathExtension == "app" && Bundle(url: $0)?.bundleIdentifier == bundleIdentifier
        }
        guard matchingApplications.count == 1 else {
            throw NSError(domain: "GhosttyWindowLifecycleUITests.AppleScript", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "Expected exactly one sibling application matching the isolated test bundle",
            ])
        }
        let applicationURL = try XCTUnwrap(
            matchingApplications.first,
            "The isolated application must exist beside the UI-test runner"
        )
        guard Bundle(url: applicationURL)?.bundleIdentifier == bundleIdentifier else {
            throw NSError(domain: "GhosttyWindowLifecycleUITests.AppleScript", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "Resolved application does not match the isolated test bundle",
            ])
        }
        // TCC resolves AppleEvent recipients through LaunchServices even when
        // the script targets an absolute path. Register only this verified
        // isolated build product without launching or activating its windows.
        let registrationStatus = LSRegisterURL(applicationURL as CFURL, false)
        guard registrationStatus == noErr else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(registrationStatus), userInfo: [
                NSLocalizedDescriptionKey: "Could not register the isolated AppleScript application",
            ])
        }
        return applicationURL
    }

    @MainActor
    @discardableResult
    private func runScript(_ body: String, in bundleIdentifier: String) throws -> NSAppleEventDescriptor {
        let applicationURL = try registeredScriptApplicationURL(in: bundleIdentifier)
        let escapedPath = applicationURL.path
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\r")
        let source = """
        with timeout of 10 seconds
            tell application "\(escapedPath)"
                \(body)
            end tell
        end timeout
        """
        let script = try XCTUnwrap(NSAppleScript(source: source))
        var error: NSDictionary?
        let result = script.executeAndReturnError(&error)
        if let error {
            throw NSError(domain: "GhosttyWindowLifecycleUITests.AppleScript", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "AppleScript failed: \(error)",
            ])
        }
        return result
    }
}

#if DEBUG && GHOSTTY_RUN_UI_TESTS && GHOSTTY_CI_AUTOMATION_CONSENT
@MainActor
private extension GhosttyWindowLifecycleUITests {
    func prepareCIAppleEventConsent(in bundleIdentifier: String) throws {
        guard bundleIdentifier == (try isolatedHostBundleIdentifier()),
              Bundle.main.bundleIdentifier == "\(bundleIdentifier).uitests.xctrunner",
              Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String == "GhosttyUITests-Runner" else {
            throw consentError("Automatic consent requires the isolated UI-test runner and its own host")
        }
        let applicationURL = try registeredScriptApplicationURL(in: bundleIdentifier).resolvingSymlinksInPath()
        let applications = NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).filter {
            $0.bundleURL?.resolvingSymlinksInPath() == applicationURL
        }
        guard applications.count == 1, let application = applications.first else {
            throw consentError("Expected exactly one running isolated host at the verified build-product path")
        }
        let applicationBundle = try XCTUnwrap(Bundle(url: applicationURL))
        let targetNames = ["CFBundleDisplayName", "CFBundleName", "CFBundleExecutable"].compactMap {
            applicationBundle.object(forInfoDictionaryKey: $0) as? String
        }
        let preflight = CIAppleEventPermissionRequest(processID: application.processIdentifier, askUser: false)
        let status = try waitForConsent(preflight, targetNames: targetNames, mayApprove: false, timeout: 10)
        if status == noErr { return }
        guard status == errAEEventWouldRequireUserConsent else {
            throw consentError("Automation preflight failed with OSStatus \(status); existing denials are respected")
        }

        let request = CIAppleEventPermissionRequest(processID: application.processIdentifier, askUser: true)
        let result = try waitForConsent(request, targetNames: targetNames, mayApprove: true, timeout: 30)
        guard result == noErr else {
            throw consentError("Automation consent failed with OSStatus \(result)")
        }
    }

    func waitForConsent(
        _ request: CIAppleEventPermissionRequest,
        targetNames: [String],
        mayApprove: Bool,
        timeout: TimeInterval
    ) throws -> OSStatus {
        var approved = false
        var promptError: Error?
        let predicate = NSPredicate { _, _ in
            if request.status != nil { return true }
            if mayApprove && !approved {
                do {
                    approved = try self.approveExpectedConsentPrompt(targetNames: targetNames)
                } catch {
                    promptError = error
                    return true
                }
            }
            return request.status != nil
        }
        let result = XCTWaiter.wait(
            for: [XCTNSPredicateExpectation(predicate: predicate, object: nil)],
            timeout: timeout
        )
        if let promptError { throw promptError }
        guard result == .completed, let status = request.status else {
            throw consentError("Timed out waiting for the isolated host's Automation authorization")
        }
        return status
    }

    func approveExpectedConsentPrompt(targetNames: [String]) throws -> Bool {
        let notifications = XCUIApplication(bundleIdentifier: "com.apple.UserNotificationCenter")
        for window in notifications.windows.allElementsBoundByIndex {
            let text = window.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator: " ")
                .replacingOccurrences(of: "“", with: "\"")
                .replacingOccurrences(of: "”", with: "\"")
            guard text.contains("\"GhosttyUITests-Runner\"") else { continue }
            let expectedRequest = targetNames.contains { name in
                text.contains("\"GhosttyUITests-Runner\" wants access to control \"\(name)\"") ||
                    text.contains("\"GhosttyUITests-Runner\" would like to control \"\(name)\"")
            }
            guard expectedRequest else {
                throw consentError("Unexpected permission prompt for the UI-test runner; no approval was sent")
            }
            let buttons = window.buttons.matching(NSPredicate(format: "label IN %@", ["Allow", "OK"]))
            guard buttons.count == 1, buttons.firstMatch.isEnabled else {
                throw consentError("The isolated host's Automation prompt has no unique enabled approval button")
            }
            buttons.firstMatch.click()
            return true
        }
        return false
    }

    func consentError(_ description: String) -> NSError {
        NSError(domain: "GhosttyWindowLifecycleUITests.AutomationConsent", code: 1, userInfo: [
            NSLocalizedDescriptionKey: description,
        ])
    }
}

/// The permission API may block for user input. Its worker never runs Cocoa
/// scripting or UI queries, and the test bounds its wait independently.
private final class CIAppleEventPermissionRequest: @unchecked Sendable {
    private let lock = NSLock()
    private var result: OSStatus?

    var status: OSStatus? {
        lock.lock()
        defer { lock.unlock() }
        return result
    }

    init(processID: pid_t, askUser: Bool) {
        DispatchQueue.global(qos: .userInitiated).async {
            let target = NSAppleEventDescriptor(processIdentifier: processID)
            let status = AEDeterminePermissionToAutomateTarget(target.aeDesc, kAECoreSuite, kAEGetData, askUser)
            self.lock.lock()
            self.result = status
            self.lock.unlock()
        }
    }
}
#endif
