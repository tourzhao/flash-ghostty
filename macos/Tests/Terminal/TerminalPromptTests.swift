import Foundation
import Testing
@testable import Ghostty

struct TerminalPromptTests {
    private let root = URL(fileURLWithPath: "/projects/flash", isDirectory: true)

    @Test func codexCompletesTheLastMentionWithoutSubmitting() {
        var draft = TerminalPromptContent(text: "检查")
        #expect(draft.insertion(in: root, tool: .codex) == "检查")
        draft.add([root.appendingPathComponent("sample.swift")])
        #expect(draft.insertion(in: root, tool: .codex) == "检查\n@sample.swift ")
        #expect(draft.insertion(in: root, tool: .claudeCode) == "检查\n@sample.swift")
        #expect(draft.rendered(in: root) == "检查\n@sample.swift")
    }

    @Test @MainActor func focusRequestOnlyAppliesOncePerOpen() {
        let draft = TerminalPromptDraft()
        #expect(!draft.consumeFocusRequest())
        draft.present(target: nil)
        #expect(draft.consumeFocusRequest())
        #expect(!draft.consumeFocusRequest())
        draft.present(target: nil, files: [root])
        #expect(draft.consumeFocusRequest())
    }

    @Test func rendersRelativePathsOnlyInsideCurrentWorkingDirectory() {
        var draft = TerminalPromptContent(text: "检查\r\nREADME\r和测试")
        let file = root.appendingPathComponent("src/main.swift")
        let other = URL(fileURLWithPath: "/projects/flash-copy/README.md")
        let quoted = root.appendingPathComponent("a folder/\"name\".swift")
        let accepted = draft.add([file, quoted, file, other])
        #expect(accepted)
        #expect(draft.files == [file, quoted, other])
        #expect(draft.rendered(in: root) ==
            "检查\nREADME\n和测试\n@src/main.swift @\"a folder/\\\"name\\\".swift\" @/projects/flash-copy/README.md")
        draft.remove(quoted)
        #expect(draft.rendered(in: nil) == "检查\nREADME\n和测试\n@/projects/flash/src/main.swift @/projects/flash-copy/README.md")
        #expect(draft.rendered(in: root.deletingLastPathComponent()).hasSuffix("@flash/src/main.swift @flash-copy/README.md"))
    }

    @Test func controlsAndNonFileReferencesNeverBecomeInstructions() throws {
        var draft = TerminalPromptContent(text: " \n\t")
        #expect(draft.isEmpty)
        let remote = try #require(URL(string: "https://example.org/file"))
        let network = try #require(URL(string: "file://external/README"))
        let good = root.appendingPathComponent("readme")
        let accepted = draft.add([root.appendingPathComponent("a\nsecond line"), remote, network, good])
        #expect(!accepted)
        #expect(draft.files == [good])
        #expect(!draft.isEmpty)
        draft.remove(good)
        #expect(draft.isEmpty)
    }

    @Test func onlyDirectAgentExecutablesCanReceiveDrafts() {
        #expect(TerminalPromptTarget(pid: 24, executable: "/bin/claude")?.tool == .claudeCode)
        #expect(TerminalPromptTarget(pid: 24, executable: "/x/share/claude/versions/2.1.5")?.tool == .claudeCode)
        #expect(TerminalPromptTarget(pid: 24, executable: "/bin/codex")?.tool == .codex)
        #expect(TerminalPromptTarget(pid: 0, executable: "/bin/codex") == nil)
        for path in ["/Users/claude/bin/zsh", "/bin/node", "/bin/not-claude", "/bin/codex-helper", "/bin/ssh"] {
            #expect(TerminalPromptTarget(pid: 24, executable: path) == nil)
        }
    }

    @Test @MainActor func draftsKeepTheirTargetUntilExplicitlyReopened() {
        let draft = TerminalPromptDraft()
        let first = TerminalPromptTarget(pid: 24, executable: "/bin/claude")
        let next = TerminalPromptTarget(pid: 25, executable: "/bin/claude")
        draft.present(target: first)
        draft.content.text = "draft"
        draft.present(target: next, files: [root])
        #expect(draft.target == first)
        draft.close()
        #expect(!draft.isPresented)
        draft.present(target: next)
        #expect(draft.target == next)
        #expect(draft.content.text == "draft")
        #expect(draft.content.files == [root])
        draft.didInsert()
        #expect(!draft.isPresented)
        #expect(draft.target == nil)
        #expect(draft.content.isEmpty)
    }
}
