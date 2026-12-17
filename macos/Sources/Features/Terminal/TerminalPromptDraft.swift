import AppKit
import Combine
import Foundation

/// A prompt is plain text plus path references. It never contains file data.
struct TerminalPromptContent: Equatable {
    var text = ""
    private(set) var files: [URL] = []

    var isEmpty: Bool {
        files.isEmpty && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Keep the selected paths absolute until insertion. A later cd must
    /// never make a chip point at a different file with the same name.
    @discardableResult
    mutating func add(_ urls: [URL]) -> Bool {
        var paths = Set(files.map(\.path))
        var accepted = true
        for url in urls {
            guard url.isFileURL, url.host.map({ $0.isEmpty || $0 == "localhost" }) ?? true,
                  url.path.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil else {
                accepted = false
                continue
            }
            if paths.insert(url.path).inserted { files.append(url) }
        }
        return accepted
    }

    mutating func remove(_ url: URL) {
        files.removeAll { $0 == url }
    }

    static func reference(to url: URL, in directory: URL?) -> String {
        var path = url.path
        if let directory, directory.isFileURL {
            let prefix = directory.path == "/" ? "/" : directory.path + "/"
            if path.hasPrefix(prefix) {
                path = String(path.dropFirst(prefix.count))
            }
        }
        // A colon in a relative path can be interpreted as an MCP resource.
        if path.contains(":") && !path.hasPrefix("/") { path = "./" + path }
        let special = CharacterSet.whitespaces.union(CharacterSet(charactersIn: "\"\\"))
        if path.rangeOfCharacter(from: special) != nil {
            let quoted = path.replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
            return "@\"\(quoted)\""
        }
        return "@" + path
    }

    func rendered(in directory: URL?) -> String {
        let body = text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let references = files.map { Self.reference(to: $0, in: directory) }.joined(separator: " ")
        return [body, references].filter { !$0.isEmpty }.joined(separator: "\n")
    }

    func insertion(in directory: URL?, tool: TerminalSessionTool) -> String {
        let body = rendered(in: directory)
        // Codex keeps its mention picker open if the caret is still inside
        // the last reference. Finish the token without sending a Return.
        return tool == .codex && !files.isEmpty ? body + " " : body
    }
}

/// Check the immediate foreground executable, never just the user-controlled
/// window title or a parent process. Shared runtimes can still use Copy.
struct TerminalPromptTarget: Equatable {
    let pid: Int32
    let tool: TerminalSessionTool

    init?(pid: Int32, executable: String) {
        guard pid > 1 else { return nil }
        self.pid = pid
        let url = URL(fileURLWithPath: executable, isDirectory: false)
        switch url.lastPathComponent.lowercased() {
        case "claude", "claude-code": tool = .claudeCode
        case "codex": tool = .codex
        #if DEBUG && GHOSTTY_RUN_UI_TESTS
        case "tee" where executable == "/usr/bin/tee" &&
            ProcessInfo.processInfo.environment["GHOSTTY_TEST_PROMPT_SINK"] == "true":
            // A local byte recorder in isolated UI test builds only.
            tool = .terminal
        #endif
        default:
            let parent = url.deletingLastPathComponent().pathComponents.suffix(3)
            guard url.lastPathComponent.first?.isNumber == true else { return nil }
            switch Array(parent) {
            case ["share", "claude", "versions"]: tool = .claudeCode
            case ["share", "codex", "versions"]: tool = .codex
            default: return nil
            }
        }
    }

    @MainActor
    static func current(_ surface: Ghostty.SurfaceView) -> Self? {
        guard let pid = surface.sessionMetadataForegroundPID,
              let path = TerminalSessionProcessResolver.processExecutablePath(pid) else { return nil }
        return Self(pid: pid, executable: path)
    }
}

@MainActor
final class TerminalPromptDraft: ObservableObject {
    @Published var content = TerminalPromptContent()
    @Published private(set) var isPresented = false
    @Published private(set) var focusRequest: UInt = 0
    private var lastFocusedRequest: UInt = 0
    @Published var notice: String?
    private(set) var target: TerminalPromptTarget?

    func consumeFocusRequest() -> Bool {
        guard lastFocusedRequest != focusRequest else { return false }
        lastFocusedRequest = focusRequest
        return true
    }

    func present(target: TerminalPromptTarget?, files: [URL] = []) {
        if !isPresented || content.isEmpty {
            self.target = target
        }
        notice = content.add(files) ? nil : "Only local paths without control characters can be added."
        isPresented = true
        focusRequest &+= 1
    }

    func close() {
        isPresented = false
        notice = nil
    }

    func didInsert() {
        content = TerminalPromptContent()
        target = nil
        close()
    }
}

extension TerminalController {
    func addPromptReferences(_ urls: [URL]) {
        guard let surface = sessionMetadata.boundSurface, surfaceTree.contains(surface),
              isSessionSelectedFromSidebar(self) else { return }
        surface.promptDraft.present(target: .current(surface), files: urls)
    }

    func closePrompt(_ draft: TerminalPromptDraft) {
        draft.close()
        guard let surface = sessionMetadata.boundSurface, surface.promptDraft === draft,
              let window, window.isKeyWindow, surface.window === window else { return }
        window.makeFirstResponder(surface)
    }

    func insertPrompt(_ draft: TerminalPromptDraft) {
        guard !draft.content.isEmpty, draft.isPresented,
              let window, window.isKeyWindow, isSessionSelectedFromSidebar(self),
              let surface = sessionMetadata.boundSurface, surface.promptDraft === draft,
              surface.window === window, surfaceTree.contains(surface),
              focusedSurface == nil || focusedSurface === surface,
              !surface.readonly, !surface.passwordInput, !surface.processExited,
              let model = surface.surfaceModel else {
            draft.notice = "Select the original writable pane to insert this draft."
            return
        }
        guard sessionMetadata.activityStatus != .paused else {
            draft.notice = "Respond to the pending question in the terminal first."
            return
        }
        let text = draft.content.insertion(in: sessionMetadata.workingDirectory, tool: sessionMetadata.tool)
        guard let target = draft.target, target.tool == sessionMetadata.tool,
              TerminalPromptTarget.current(surface) == target else {
            draft.notice = "The foreground app changed. Reopen the draft to confirm the new target."
            return
        }
        guard model.insertPrompt(text) else {
            draft.notice = "Paste unavailable. Check the input mode and remove any control characters."
            return
        }
        draft.didInsert()
        window.makeFirstResponder(surface)
    }
}
