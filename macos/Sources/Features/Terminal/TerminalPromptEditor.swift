import AppKit
import GhosttyKit
import SwiftUI

/// This runs only in the key window. Text fields elsewhere in the app and
/// shortcuts already claimed by the focused terminal keep their behavior.
@MainActor
enum TerminalPromptShortcuts {
    static func handle(_ event: NSEvent, in window: NSWindow) -> Bool {
        guard event.type == .keyDown,
              event.modifierFlags.intersection([.command, .control, .option, .shift]) == [.command, .shift],
              window.isKeyWindow, window.attachedSheet == nil,
              let controller = window.windowController as? TerminalController,
              controller.usesSessionSidebarTitlebar, !controller.commandPaletteIsShowing,
              let surface = controller.sessionMetadata.boundSurface else { return false }
        let draft = surface.promptDraft
        let editor = window.firstResponder as? TerminalPromptTextView
        // Some input sources report an empty or translated character for
        // command shortcuts. Ghostty also supports the physical ANSI K key.
        let toggle = event.keyCode == 0x28 || event.charactersIgnoringModifiers?.lowercased() == "k"
        if let editor, editor.draft === draft, !editor.hasMarkedText() {
            if event.keyCode == 36 || event.keyCode == 76 {
                if !event.isARepeat, draft.target?.tool == controller.sessionMetadata.tool {
                    controller.insertPrompt(draft)
                }
                return true
            }
        } else {
            guard toggle, window.firstResponder === surface, !surface.hasMarkedText(),
                  surface.keySequence.isEmpty, surface.keyTables.isEmpty else { return false }
            var key = event.ghosttyKeyEvent(GHOSTTY_ACTION_PRESS)
            let claimed = (event.characters ?? "").withCString { ptr in
                key.text = ptr
                return surface.surfaceModel?.keyIsBinding(key) != nil
            }
            guard !claimed else { return false }
        }
        guard toggle else { return false }
        if !event.isARepeat {
            if draft.isPresented { controller.closePrompt(draft) } else { controller.addPromptReferences([]) }
        }
        return true
    }
}

/// Keep autocorrection, marked text, selection, paste and undo on AppKit's
/// normal text system. Only unmodified completion commands are intercepted.
private final class TerminalPromptTextView: NSTextView {
    weak var draft: TerminalPromptDraft?
    weak var state: TerminalPromptEditorState?

    override func keyDown(with event: NSEvent) {
        if !hasMarkedText(), event.modifierFlags.isDisjoint(with: [.command, .control, .option, .shift]),
           state?.handle(keyCode: event.keyCode) == true { return }
        super.keyDown(with: event)
    }
}

@MainActor
final class TerminalPromptEditorState: NSObject, ObservableObject, NSTextViewDelegate {
    @Published private(set) var editing = false
    @Published private(set) var suggestions: [String] = []
    @Published private(set) var selection = 0
    @Published private(set) var message: String?
    fileprivate weak var editor: TerminalPromptTextView?
    private var directory: URL?
    private var mention: TerminalPromptMention?
    private var search: TerminalPromptFileSearch?
    private var lookup: Task<Void, Never>?

    var showingSuggestions: Bool { !suggestions.isEmpty || message != nil }

    func setDirectory(_ directory: URL?) {
        guard self.directory != directory else { return }
        dismiss()
        self.directory = directory
        updateMention()
    }

    func focus() {
        guard let editor, let window = editor.window, window.isKeyWindow else { return }
        window.makeFirstResponder(editor)
    }

    func textDidBeginEditing(_ notification: Notification) {
        editing = true
        updateMention()
    }

    func textDidEndEditing(_ notification: Notification) {
        editing = false
        dismiss()
    }

    func textDidChange(_ notification: Notification) {
        guard let editor, let draft = editor.draft else { return }
        draft.content.text = editor.string
        if draft.notice != nil { draft.notice = nil }
        updateMention()
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        updateMention()
    }

    private func currentMention() -> TerminalPromptMention? {
        guard let editor, editor.window?.firstResponder === editor,
              !editor.hasMarkedText(), editor.selectedRanges.count == 1 else { return nil }
        return TerminalPromptMention(text: editor.string, selection: editor.selectedRange())
    }

    private func updateMention() {
        guard let directory, let token = currentMention() else { dismiss(); return }
        guard token != mention else { return }
        lookup?.cancel()
        let search = search ?? TerminalPromptFileSearch(directory: directory)
        self.search = search
        mention = token
        selection = 0
        suggestions = []
        message = nil
        lookup = Task { [weak self] in
            do {
                try await Task.sleep(nanoseconds: 120_000_000)
                let paths = try await search.matches(token.query)
                guard !Task.isCancelled, let self, self.mention == token else { return }
                self.suggestions = paths
                self.message = paths.isEmpty ? "No matching files" : nil
            } catch {
                guard !Task.isCancelled else { return }
                self?.message = "File search unavailable. Use the paperclip to choose a file."
            }
        }
    }

    func dismiss() {
        guard mention != nil else { return }
        lookup?.cancel()
        lookup = nil
        search = nil
        mention = nil
        suggestions = []
        message = nil
    }

    fileprivate func handle(keyCode: UInt16) -> Bool {
        switch keyCode {
        case 53:
            if mention != nil {
                dismiss()
            } else if let editor, let draft = editor.draft,
                      let controller = editor.window?.windowController as? TerminalController {
                controller.closePrompt(draft)
            }
        case 125, 126:
            guard !suggestions.isEmpty else { return false }
            selection = (selection + (keyCode == 125 ? 1 : -1) + suggestions.count) % suggestions.count
        case 48:
            guard !suggestions.isEmpty else { return false }
            accept(suggestions[selection])
        default: return false
        }
        return true
    }

    func accept(_ path: String) {
        guard let token = mention, token == currentMention(), let editor, let directory,
              suggestions.contains(path) else { return }
        let file = directory.appendingPathComponent(path, isDirectory: false)
        let reference = TerminalPromptContent.reference(to: file, in: directory)
        editor.insertText(reference + (token.needsSpace ? " " : ""), replacementRange: token.range)
        // A caret before existing whitespace can still look like a query.
        // Clear completions after AppKit has delivered its edit notifications.
        dismiss()
        editor.scrollRangeToVisible(editor.selectedRange())
    }
}

struct TerminalPromptEditor: NSViewRepresentable {
    @ObservedObject var draft: TerminalPromptDraft
    let state: TerminalPromptEditorState
    let fontSize: CGFloat

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        let editor = TerminalPromptTextView(frame: .zero)
        editor.drawsBackground = false
        editor.isRichText = false
        editor.importsGraphics = false
        editor.allowsUndo = true
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.isVerticallyResizable = true
        editor.isHorizontallyResizable = false
        editor.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        editor.autoresizingMask = [.width]
        editor.textContainer?.widthTracksTextView = true
        editor.textContainer?.containerSize = NSSize(width: scroll.contentSize.width, height: CGFloat.greatestFiniteMagnitude)
        editor.setAccessibilityLabel("Prompt draft")
        editor.setAccessibilityIdentifier("terminal-prompt.editor")
        editor.font = FlashTheme.interfaceFont(fontSize)
        editor.string = draft.content.text
        editor.setSelectedRange(NSRange(location: editor.string.utf16.count, length: 0))
        editor.draft = draft
        editor.state = state
        editor.delegate = state
        state.editor = editor
        scroll.documentView = editor
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let editor = scroll.documentView as? TerminalPromptTextView, !editor.hasMarkedText() else { return }
        if editor.font?.pointSize != fontSize { editor.font = FlashTheme.interfaceFont(fontSize) }
        if editor.string != draft.content.text { editor.string = draft.content.text }
    }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: ()) {
        (scroll.documentView as? NSTextView)?.delegate = nil
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 10 else { return nil }
        let font = FlashTheme.interfaceFont(fontSize)
        let minHeight = max(52, 3 * fontSize)
        let maxHeight = max(144, 8 * fontSize)
        let text = draft.content.text
        // Include the otherwise invisible empty line after a final Return.
        let measured = (text.hasSuffix("\n") ? text + " " : text) as NSString
        let bounds = measured.boundingRect(
            with: NSSize(width: width - 10, height: maxHeight),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font]
        )
        return NSSize(width: width, height: min(maxHeight, max(minHeight, ceil(bounds.height) + 4)))
    }
}
