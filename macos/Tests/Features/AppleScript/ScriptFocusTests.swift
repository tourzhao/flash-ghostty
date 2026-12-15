#if DEBUG && GHOSTTY_RUN_UI_TESTS && GHOSTTY_HOSTED_SCRIPT_FOCUS
import AppKit
import XCTest
@testable import Ghostty

/// Run alone in the isolated UI-test host. Sending the public scripting
/// commands to this process exercises Cocoa scripting without asking a
/// different application to control the desktop on a hosted runner.
final class ScriptFocusTests: XCTestCase {
    @MainActor
    func testFocusRaisesSelectedBackgroundTabWithoutDetachingIt() async throws {
        let hostID = try XCTUnwrap(Bundle.main.bundleIdentifier)
        guard hostID.hasPrefix("\(FlashGhosttyProductProfile.uiTestBundleIdentifier).run-") else {
            return XCTFail("ScriptFocusTests requires an isolated UI test host")
        }
        let app = try XCTUnwrap((NSApp.delegate as? AppDelegate)?.ghostty)
        var config = Ghostty.SurfaceConfiguration()
        config.command = "/bin/cat"
        config.workingDirectory = "/private/tmp"

        // An active XCTest host may already have opened its startup window.
        // Reuse it so unexpected extra windows still fail the exact counts.
        let initial = TerminalController.all.first
        let first = initial ?? TerminalController.newWindow(app, withBaseConfig: config)
        defer { if initial == nil { first.window?.close() } }
        try await waitUntil { first.window?.isVisible == true }
        let selected = try XCTUnwrap(TerminalController.newTab(app, from: first.window, withBaseConfig: config))
        defer { selected.window?.close() }
        try await waitUntil { NSApp.orderedWindows.first === selected.window && selected.focusedSurface != nil }

        let sessions = [first.sessionID, selected.sessionID]
        XCTAssertEqual(selected.sessionWorkspace.orderedSessionIDs, sessions)
        XCTAssertEqual(try script("count of windows"), "1")
        let windowID = try script("get id of front window")
        XCTAssertEqual(windowID, try script("get id of window 1"))
        let tabID = try script("get id of selected tab of front window")
        let terminalID = try script("get id of focused terminal of selected tab of front window")
        XCTAssertEqual(terminalID, selected.focusedSurface?.id.uuidString)
        XCTAssertEqual(tabID, ScriptTab.stableID(controller: selected))

        let foreground = TerminalController.newWindow(app, withBaseConfig: config)
        defer { foreground.window?.close() }
        try await waitUntil { NSApp.orderedWindows.first === foreground.window }
        XCTAssertEqual(try script("count of windows"), "2")
        XCTAssertNotEqual(try script("get id of front window"), windowID)
        XCTAssertEqual(try script("get id of selected tab of window id \"\(windowID)\""), tabID)

        // Do not activate or click the target after sending the command.
        _ = try script("focus terminal id \"\(terminalID)\"")
        try await waitUntil { NSApp.orderedWindows.first === selected.window }
        XCTAssertEqual(try script("get id of front window"), windowID)
        XCTAssertEqual(try script("count of windows"), "2")
        XCTAssertEqual(try script("count of tabs of front window"), "2")
        XCTAssertEqual(try script("get id of selected tab of front window"), tabID)
        XCTAssertEqual(selected.sessionWorkspace.orderedSessionIDs, sessions)
        XCTAssertTrue(first.window?.tabGroup === selected.window?.tabGroup)
        XCTAssertTrue(foreground.window?.isVisible == true)
    }

    @MainActor
    private func waitUntil(file: StaticString = #filePath, line: UInt = #line, _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while !condition() && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertTrue(condition(), "Timed out waiting for terminal window presentation", file: file, line: line)
    }

    @MainActor
    private func script(_ command: String) throws -> String {
        let path = Bundle.main.bundlePath
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\r")
        let source = """
        with timeout of 10 seconds
            tell application "\(path)"
                \(command)
            end tell
        end timeout
        """
        let script = try XCTUnwrap(NSAppleScript(source: source))
        var error: NSDictionary?
        let result = script.executeAndReturnError(&error)
        if let error {
            throw NSError(domain: "ScriptFocusTests", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "AppleScript command \(command) failed: \(error)",
            ])
        }
        return result.stringValue ?? ""
    }
}
#endif
