import AppKit
import XCTest

final class GhosttyPromptUITests: GhosttyCustomConfigCase {
    private var directory: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("prompt-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("swift-demo", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data().write(to: directory.appendingPathComponent("example.swift"))
        try setupTerminal("exec /bin/cat")
    }

    private func setupTerminal(_ body: String) throws {
        let script = directory.appendingPathComponent("fixture.sh")
        try #"""
            printf '\033]7;file://localhost%s\007' "$PWD"
            \#(body)
            """#.write(to: script, atomically: true, encoding: .utf8)
        try updateConfig("""
            command = direct:/bin/sh \(script.path)
            working-directory = \(directory.path)
            window-save-state = never
            """)
    }

    override func tearDown() async throws {
        if let directory { try? FileManager.default.removeItem(at: directory.deletingLastPathComponent()) }
        try await super.tearDown()
    }

    @MainActor
    private func launch(recordInput: Bool = false) throws -> XCUIApplication {
        let app = try ghosttyApplication(defaultsSuite: "\(Self.defaultsSuiteName).Prompt.\(UUID())")
        if recordInput { app.launchEnvironment["GHOSTTY_TEST_PROMPT_SINK"] = "true" }
        app.launch()
        XCTAssertTrue(app.buttons["terminal-prompt.toggle"].waitForExistence(timeout: 8))
        return app
    }

    @MainActor
    func testFileReferenceStaysInItsOwnDraft() throws {
        let app = try launch()
        let editor = app.textViews["terminal-prompt.editor"]
        XCTAssertFalse(editor.exists)
        let file = app.buttons["example.swift"]
        XCTAssertTrue(file.waitForExistence(timeout: 8))
        file.rightClick()
        let add = app.menuItems["Add to Prompt"]
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        add.click()
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        let reference = app.buttons["terminal-prompt.reference"]
        XCTAssertTrue(reference.waitForExistence(timeout: 5))
        XCTAssertEqual(reference.label, "Remove @example.swift")
        XCTAssertFalse(app.buttons["terminal-prompt.insert"].exists, "Never insert into a generic shell or cat")
        editor.click()
        editor.typeText("144")
        app.buttons["terminal-prompt.hide"].click()
        XCTAssertTrue(editor.waitForNonExistence(timeout: 4))
        app.groups["Terminal pane"].typeKey("d", modifierFlags: .command)
        let right = app.groups["Right pane"]
        XCTAssertTrue(right.waitForExistence(timeout: 5))
        right.textViews.firstMatch.click()
        app.buttons["terminal-prompt.toggle"].click()
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        XCTAssertFalse(reference.exists)
        XCTAssertEqual(editor.value as? String, "")
        app.groups["Left pane"].textViews.firstMatch.click()
        let show = app.buttons["terminal-prompt.toggle"]
        XCTAssertTrue(editor.waitForNonExistence(timeout: 5))
        show.click()
        XCTAssertTrue(reference.waitForExistence(timeout: 5))
        XCTAssertEqual(editor.value as? String, "144")
        reference.click()
        XCTAssertTrue(reference.waitForNonExistence(timeout: 5))
        XCTAssertEqual(editor.value as? String, "144")
    }

    #if GHOSTTY_RUN_UI_TESTS
    @MainActor
    func testMultilinePromptIsOneBracketedPasteWithNoReturn() throws {
        // Capture the exact PTY input without running an agent or using credentials.
        let capture = directory.appendingPathComponent("received")
        try setupTerminal(#"""
            # Job control gives tee its own foreground process group, like
            # launching an interactive CLI from a shell prompt.
            set -m
            /bin/stty raw -echo || exit 1
            printf '\033[?2004h'
            /usr/bin/tee received
            wait
            """#)
        let app = try launch(recordInput: true)
        let running = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            FileManager.default.fileExists(atPath: capture.path)
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [running], timeout: 6), .completed)
        XCTAssertTrue(app.buttons["example.swift"].waitForExistence(timeout: 8))
        app.buttons["example.swift"].rightClick()
        app.menuItems["Add to Prompt"].click()
        let editor = app.textViews["terminal-prompt.editor"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        let insert = app.buttons["terminal-prompt.insert"]
        XCTAssertTrue(insert.waitForExistence(timeout: 5))
        editor.click()
        let firstLine = "检查文件列表的刷新逻辑，"
        let secondLine = "补一条切换项目的回归测试。"
        let original = savePasteboard()
        defer { restorePasteboard(original) }
        func paste(_ line: String, expected: String) throws {
            XCTAssertTrue(app.dialogs.firstMatch.waitForNonExistence(timeout: 5))
            let board = NSPasteboard.general
            board.clearContents()
            XCTAssertTrue(board.setString(line, forType: .string))
            editor.typeKey("v", modifierFlags: .command)
            let changed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", expected), object: editor)
            let result = XCTWaiter.wait(for: [changed], timeout: 3)
            XCTAssertEqual(try Data(contentsOf: capture).count, 0, "Draft input was routed into the PTY")
            XCTAssertEqual(result, .completed, "Pasting should only change the prompt")
            XCTAssertTrue(app.dialogs.firstMatch.waitForNonExistence(timeout: 5))
        }
        try paste(firstLine, expected: firstLine)
        editor.typeKey(.return, modifierFlags: [])
        let draft = firstLine + "\n" + secondLine
        try paste(secondLine, expected: draft)
        XCTAssertEqual(editor.value as? String, draft)
        XCTAssertEqual(try Data(contentsOf: capture), Data())
        insert.click()
        XCTAssertTrue(editor.waitForNonExistence(timeout: 5))
        let expected = Data("\u{1b}[200~\(draft)\n@example.swift\u{1b}[201~".utf8)
        XCTAssertEqual(try Data(contentsOf: capture), expected)
        app.buttons["terminal-prompt.toggle"].click()
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        XCTAssertEqual(editor.value as? String, "")
        XCTAssertFalse(app.buttons["terminal-prompt.reference"].exists)
    }
    #endif

    @MainActor
    func testNewSessionsGroupAndCanReturnToFlatList() throws {
        let app = try launch()
        let project = app.staticTexts["terminal-session-sidebar.project"]
        let label = NSPredicate(format: "label == %@", directory.lastPathComponent)
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: label, object: project)], timeout: 8), .completed)
        app.buttons["terminal-session-sidebar.new-session"].click()
        let rows = app.buttons.matching(NSPredicate(format: "identifier ENDSWITH '.select'"))
        let both = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            rows.count == 2 && app.staticTexts.matching(identifier: "terminal-session-sidebar.project").count == 1
        }, object: app)
        XCTAssertEqual(XCTWaiter.wait(for: [both], timeout: 8), .completed)
        app.buttons["terminal-session-sidebar.font-size"].click()
        let grouped = app.checkBoxes["terminal-session-sidebar.group-by-project"]
        XCTAssertTrue(grouped.waitForExistence(timeout: 5))
        grouped.click()
        app.buttons["terminal-session-sidebar.font-size.done"].click()
        XCTAssertTrue(project.waitForNonExistence(timeout: 5))
        XCTAssertEqual(rows.count, 2)
    }
}

extension GhosttyPromptUITests {
    @MainActor
    func testProjectControlsAndGitChangesFromSubdirectory() throws {
        try setupTerminal(#"""
            set -e
            export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
            if [ ! -d .git ]; then
                /usr/bin/git init -q -b feature/review
                printf 'fixture.sh\n' > .git/info/exclude
                printf 'original\n' > example.swift
                /usr/bin/git add example.swift
                printf 'revision\n' > example.swift
                mkdir src
                cd src
                printf '\033]7;file://localhost%s\007' "$PWD"
            fi
            exec /bin/cat
            """#)
        let app = try launch()
        let title = app.staticTexts["terminal-session-sidebar.project"]
        let root = directory.resolvingSymlinksInPath().path
        let cwd = app.descendants(matching: .any).matching(identifier: "terminal-session-working-directory.text").firstMatch
        func waitForDirectory(_ path: String) -> Bool {
            let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", path), object: cwd)
            return XCTWaiter.wait(for: [expectation], timeout: 8) == .completed
        }
        XCTAssertTrue(waitForDirectory(root + "/src"))
        let heading = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", root), object: title)
        XCTAssertEqual(XCTWaiter.wait(for: [heading], timeout: 8), .completed)
        let pin = app.buttons["terminal-session-sidebar.project.pin"]
        pin.click()
        XCTAssertEqual(pin.value as? String, "Pinned")
        let rows = app.buttons.matching(NSPredicate(format: "identifier ENDSWITH '.select'"))
        let toggle = app.buttons["terminal-session-sidebar.project.toggle"]
        toggle.click()
        XCTAssertTrue(rows.firstMatch.waitForNonExistence(timeout: 5))
        title.click()
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 5))
        let changes = app.buttons["terminal-file-sidebar.changes"]
        let fileCount = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == '1'"), object: changes)
        XCTAssertEqual(XCTWaiter.wait(for: [fileCount], timeout: 8), .completed, "Count a partially staged file once")
        changes.click()
        let changed = app.buttons["Unstaged · example.swift"]
        XCTAssertTrue(changed.waitForExistence(timeout: 8))
        XCTAssertEqual(app.staticTexts["terminal-git.branch"].value as? String, "feature/review")
        XCTAssertTrue(app.buttons["Staged · example.swift"].exists)
        changed.click()
        XCTAssertTrue(app.buttons["terminal-git.expand"].waitForExistence(timeout: 6))
        XCTAssertTrue(app.staticTexts["+revision"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons["Staged · example.swift"].exists, "Keep the other patches visible")
        try Data("updated\n".utf8).write(to: directory.appendingPathComponent("example.swift"))
        XCTAssertTrue(app.staticTexts["+updated"].waitForExistence(timeout: 8), "Reload the open diff after a file edit")
        app.buttons["terminal-git.add-to-prompt"].click()
        let reference = app.buttons["terminal-prompt.reference"]
        XCTAssertTrue(reference.waitForExistence(timeout: 5))
        XCTAssertEqual(reference.label, "Remove @" + root + "/example.swift")
        app.buttons["terminal-prompt.hide"].click()
        changed.click()
        XCTAssertTrue(app.buttons["terminal-git.expand"].waitForNonExistence(timeout: 4))
        let staged = app.buttons["Staged · example.swift"]
        XCTAssertTrue(staged.waitForExistence(timeout: 4))
        staged.click()
        XCTAssertTrue(app.staticTexts["+original"].waitForExistence(timeout: 5))
        app.buttons["terminal-git.back"].click()
        app.buttons["terminal-file-sidebar.files"].click()
        app.buttons["terminal-session-sidebar.project.new-session"].click()
        let both = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            rows.count == 2 && app.staticTexts.matching(identifier: "terminal-session-sidebar.project").count == 1
        }, object: app)
        XCTAssertEqual(XCTWaiter.wait(for: [both], timeout: 8), .completed)
        XCTAssertTrue(waitForDirectory(root))
        XCTAssertTrue(app.buttons["example.swift"].waitForExistence(timeout: 6))
    }

    @MainActor
    func testPromptShortcutCompletionAndHeight() throws {
        let app = try launch()
        XCTAssertTrue(app.buttons["example.swift"].waitForExistence(timeout: 8))
        let terminal = app.groups["Terminal pane"].textViews.firstMatch
        terminal.click()
        app.typeKey("k", modifierFlags: [.command, .shift])
        let editor = app.textViews["terminal-prompt.editor"]
        XCTAssertTrue(editor.waitForExistence(timeout: 4))
        let height = editor.frame.height
        XCTAssertTrue(app.dialogs.firstMatch.waitForNonExistence(timeout: 5))
        pasteText("Check @exa", into: editor)
        let suggestion = app.buttons.matching(identifier: "terminal-prompt.suggestion").firstMatch
        XCTAssertTrue(suggestion.waitForExistence(timeout: 5))
        XCTAssertTrue(app.dialogs.firstMatch.waitForNonExistence(timeout: 5))
        editor.typeKey(.tab, modifierFlags: [])
        XCTAssertTrue(suggestion.waitForNonExistence(timeout: 5))
        XCTAssertEqual(editor.value as? String, "Check @example.swift ")
        XCTAssertTrue(app.dialogs.firstMatch.waitForNonExistence(timeout: 5))
        let lines = "\n2\n3\n4\n5\n6\n7 "
        pasteText(lines + "@fix", into: editor)
        XCTAssertTrue(suggestion.waitForExistence(timeout: 5))
        XCTAssertTrue(app.dialogs.firstMatch.waitForNonExistence(timeout: 5))
        suggestion.click()
        XCTAssertTrue(suggestion.waitForNonExistence(timeout: 5))
        XCTAssertEqual(editor.value as? String, "Check @example.swift " + lines + "@fixture.sh ")
        let taller = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in editor.frame.height > height }, object: editor)
        XCTAssertEqual(XCTWaiter.wait(for: [taller], timeout: 5), .completed)
        XCTAssertTrue(app.dialogs.firstMatch.waitForNonExistence(timeout: 5))
        editor.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(editor.waitForNonExistence(timeout: 4))
    }
}

// Opt in by pointing the test runner at installed CLI executables. Run the
// actual TUI with temporary settings, dummy credentials and loopback URLs.
extension GhosttyPromptUITests {
    @MainActor
    func testRealClaude() throws {
        try checkCLI("CLAUDE", arguments: "--bare --strict-mcp-config --tools '' --permission-mode plan",
                     ready: "plan mode on")
    }

    @MainActor
    func testRealCodex() throws {
        try checkCLI("CODEX", arguments: "--no-daemon --sandbox read-only -a never", ready: "for shortcuts")
    }

    private func prepareCLI(_ name: String, arguments: String) throws {
        let key = "FLASH_TEST_\(name)_PATH"
        guard let path = ProcessInfo.processInfo.environment[key], !path.isEmpty else {
            throw XCTSkip("Set \(key) to run the installed CLI.")
        }
        guard path.hasPrefix("/"), FileManager.default.isExecutableFile(atPath: path) else {
            throw XCTSkip("No executable at \(path)")
        }
        let executable = path.replacingOccurrences(of: "'", with: "'\\''")
        try setupTerminal(#"""
            set -em
            export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
            /usr/bin/git init -q
            /usr/bin/git add example.swift
            root="$(pwd -P)"
            mkdir -p ../home ../cc ../cx
            cat > ../cc/.claude.json <<EOF
            {"hasCompletedOnboarding":true,"theme":"dark","customApiKeyResponses":{"approved":["offline-test"]},
             "projects":{"$root":{"hasTrustDialogAccepted":true}}}
            EOF
            echo '{"auth_mode":"apikey","OPENAI_API_KEY":"offline-test"}' > ../cx/auth.json
            cat > ../cx/config.toml <<EOF
            model = "gpt-5.4"
            model_provider = "fixture"
            check_for_update_on_startup = false
            [model_providers.fixture]
            name = "Fixture"
            base_url = "http://127.0.0.1:1/v1"
            wire_api = "responses"
            [projects."$root"]
            trust_level = "trusted"
            EOF
            /usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin HOME="$root/../home" TMPDIR="$root/../" \
                TERM=xterm-256color COLORTERM=truecolor LANG=en_US.UTF-8 SHELL=/bin/zsh USER=test \
                CLAUDE_CONFIG_DIR="$root/../cc" CODEX_HOME="$root/../cx" \
                ANTHROPIC_API_KEY=offline-test ANTHROPIC_BASE_URL=http://127.0.0.1:1 DISABLE_AUTOUPDATER=1 \
                CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1 CLAUDE_CODE_DISABLE_ALTERNATE_SCREEN=1 \
                OPENAI_BASE_URL=http://127.0.0.1:1/v1 NO_PROXY=localhost,127.0.0.1 \
                HTTP_PROXY=http://127.0.0.1:1 HTTPS_PROXY=http://127.0.0.1:1 \
                '\#(executable)' \#(arguments)
            wait
            """#)
    }

    @MainActor
    private func checkCLI(_ name: String, arguments: String, ready: String) throws {
        try prepareCLI(name, arguments: arguments)
        let app = try launch()
        defer { app.terminate() }
        let terminal = app.groups["Terminal pane"].textViews.firstMatch
        func waitForText(_ text: String) -> Bool {
            let visible = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value CONTAINS[c] %@", text), object: terminal)
            return XCTWaiter.wait(for: [visible], timeout: 12) == .completed
        }
        XCTAssertTrue(waitForText(ready), "Did not reach the \(name) input field")
        let file = app.buttons["example.swift"]
        XCTAssertTrue(file.waitForExistence(timeout: 8))
        file.rightClick()
        app.menuItems["Add to Prompt"].click()
        let editor = app.textViews["terminal-prompt.editor"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        let insert = app.buttons["terminal-prompt.insert"]
        XCTAssertTrue(insert.waitForExistence(timeout: 5), "The running CLI must be recognized without a test override")
        editor.click()
        XCTAssertTrue(app.dialogs.firstMatch.waitForNonExistence(timeout: 5))
        pasteText("检查 13409\n27654", into: editor)
        XCTAssertEqual(editor.value as? String, "检查 13409\n27654")
        XCTAssertFalse((terminal.value as? String)?.contains("13409") == true)
        XCTAssertTrue(app.dialogs.firstMatch.waitForNonExistence(timeout: 5))
        if name == "CODEX" {
            editor.typeKey(.return, modifierFlags: [.command, .shift])
        } else {
            insert.click()
        }
        XCTAssertTrue(editor.waitForNonExistence(timeout: 5))
        XCTAssertTrue(waitForText("example.swift"))
        let content = try XCTUnwrap(terminal.value as? String)
        for token in ["检查", "13409", "27654", "@example.swift"] {
            XCTAssertTrue(content.contains(token), "Missing \(token) in \(name)")
        }
        // Typing continues in the same CLI draft. Never press Return here.
        terminal.typeText("789")
        XCTAssertTrue(waitForText("789"))
        XCTAssertTrue((terminal.value as? String)?.contains("13409") == true)
    }
}
