import AppKit
import SwiftUI

struct TerminalPromptToggle: View {
    let controller: TerminalController
    @ObservedObject var draft: TerminalPromptDraft

    var body: some View {
        Button {
            if draft.isPresented {
                controller.closePrompt(draft)
            } else {
                controller.addPromptReferences([])
            }
        } label: {
            ViewThatFits(in: .horizontal) {
                Label("Prompt", systemImage: "square.and.pencil")
                    .labelStyle(.titleAndIcon)
                    .fixedSize()
                Image(systemName: "square.and.pencil")
            }
            .font(FlashTheme.font(12, weight: .medium))
            .padding(.horizontal, 6)
            .frame(minWidth: 24, minHeight: 24)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(draft.isPresented ? FlashTheme.accent : FlashTheme.secondaryText)
        .background(draft.isPresented ? FlashTheme.hover : .clear, in: RoundedRectangle(cornerRadius: 6))
        .help(draft.isPresented ? "Hide prompt and keep draft  ⇧⌘K" : "Compose a multiline prompt  ⇧⌘K")
        .accessibilityLabel(draft.isPresented ? "Hide Prompt" : "Show Prompt")
        .accessibilityIdentifier("terminal-prompt.toggle")
    }
}

/// Observe the binding separately so switching panes replaces only the editor.
/// The terminal itself stays mounted when the composer appears or disappears.
struct TerminalPromptDock: View {
    let controller: TerminalController
    @ObservedObject var metadata: TerminalSessionMetadataMonitor
    let fontSize: Double

    var body: some View {
        if let surface = metadata.boundSurface {
            TerminalPromptComposer(
                controller: controller,
                draft: surface.promptDraft,
                directory: metadata.workingDirectory,
                tool: metadata.tool,
                fontSize: fontSize
            )
            .id(surface.id)
        }
    }
}

private struct TerminalPromptComposer: View {
    let controller: TerminalController
    @ObservedObject var draft: TerminalPromptDraft
    let directory: URL?
    let tool: TerminalSessionTool
    let fontSize: Double
    @StateObject private var state = TerminalPromptEditorState()

    private var canInsert: Bool {
        draft.target?.tool == tool
    }

    var body: some View {
        if draft.isPresented {
            VStack(alignment: .leading, spacing: 6) {
                if !draft.content.files.isEmpty { references }
                editor
                if let notice = draft.notice {
                    Text(notice)
                        .font(FlashTheme.font(12))
                        .foregroundStyle(FlashTheme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("terminal-prompt.notice")
                }
                toolbar
            }
            .padding(10)
            .background(FlashTheme.elevatedSurface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(state.editing ? FlashTheme.selectionBorder : FlashTheme.border, lineWidth: 1)
                    .allowsHitTesting(false)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(FlashTheme.canvas)
            .overlay(alignment: .top) {
                if state.showingSuggestions {
                    suggestions.alignmentGuide(.top) { $0[.bottom] }
                }
            }
            .foregroundStyle(FlashTheme.text)
            .tint(FlashTheme.accent)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("terminal-prompt")
            .task(id: draft.focusRequest) {
                await Task.yield()
                guard !Task.isCancelled, draft.consumeFocusRequest() else { return }
                state.focus()
            }
            .onAppear { state.setDirectory(directory) }
            .onChange(of: directory) { state.setDirectory($0) }
            .onDisappear { state.dismiss() }
        }
    }

    private var editor: some View {
        TerminalPromptEditor(draft: draft, state: state, fontSize: max(13, fontSize + 1))
            .fixedSize(horizontal: false, vertical: true)
            .overlay(alignment: .topLeading) {
                if draft.content.text.isEmpty {
                    Text("Describe a task or type @ to find files")
                        .font(FlashTheme.font(max(13, fontSize + 1)))
                        .foregroundStyle(FlashTheme.secondaryText)
                        .padding(.horizontal, 5)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
    }

    private var suggestions: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let message = state.message {
                Text(message)
                    .foregroundStyle(FlashTheme.secondaryText)
                    .padding(6)
            } else {
                ForEach(Array(state.suggestions.enumerated()), id: \.element) { index, path in
                    let selected = state.selection == index
                    Button {
                        state.accept(path)
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "doc")
                            Text(verbatim: path)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer(minLength: 0)
                            if selected { Image(systemName: "arrow.right.to.line") }
                        }
                        .padding(.horizontal, 8)
                        .frame(height: 26)
                        .contentShape(Rectangle())
                        .background(selected ? FlashTheme.selection : .clear, in: RoundedRectangle(cornerRadius: 6))
                    }
                    .buttonStyle(.plain)
                    .help("Insert @\(path)  ⇥")
                    .accessibilityLabel(Text(verbatim: path))
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier("terminal-prompt.suggestion")
                }
            }
        }
        .font(FlashTheme.font(12))
        .fixedSize(horizontal: false, vertical: true)
        .padding(5)
        .background(FlashTheme.elevatedSurface, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(FlashTheme.selectionBorder).allowsHitTesting(false))
        .shadow(color: .black.opacity(0.15), radius: 6, y: 2)
        .padding(.horizontal, 12)
    }

    private var references: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(draft.content.files, id: \.self) { file in
                    let reference = TerminalPromptContent.reference(to: file, in: directory)
                    Button {
                        draft.content.remove(file)
                        draft.notice = nil
                        state.focus()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: file.hasDirectoryPath ? "folder" : "doc")
                            Text(verbatim: reference).lineLimit(1).truncationMode(.middle)
                            Image(systemName: "xmark").imageScale(.small)
                        }
                        .font(FlashTheme.font(12))
                        .frame(maxWidth: 270)
                        .padding(.horizontal, 8)
                        .frame(height: 25)
                        .background(FlashTheme.selection, in: RoundedRectangle(cornerRadius: 6))
                    }
                    .buttonStyle(.plain)
                    .help("Remove " + file.path)
                    .accessibilityLabel("Remove " + reference)
                    .accessibilityIdentifier("terminal-prompt.reference")
                }
            }
        }
        .frame(height: 26)
    }

    private var toolbar: some View {
        HStack(spacing: 6) {
            iconButton("paperclip", "Add files or folders", "add", action: chooseFiles)
            ViewThatFits(in: .horizontal) {
                Text(canInsert ? controller.sidebarLabel.toolName : "Draft only · Copy to use")
                    .fixedSize()
                Text("Draft").fixedSize()
                Color.clear.frame(width: 0, height: 0)
            }
            .font(FlashTheme.font(12))
            .foregroundStyle(FlashTheme.secondaryText)
            .layoutPriority(-1)
            Spacer(minLength: 0)
            iconButton("doc.on.doc", "Copy prompt", "copy", action: copy)
                .disabled(draft.content.isEmpty)
            iconButton("chevron.down", "Hide prompt and keep draft", "hide") {
                controller.closePrompt(draft)
            }
            if canInsert {
                Button {
                    controller.insertPrompt(draft)
                } label: {
                    Label("Insert", systemImage: "arrow.up")
                        .labelStyle(.titleAndIcon)
                        .font(FlashTheme.font(12, weight: .medium))
                        .foregroundStyle(FlashTheme.onAccent)
                        .padding(.horizontal, 10)
                        .frame(height: 26)
                        .background(FlashTheme.accent, in: Capsule())
                        .fixedSize()
                }
                .buttonStyle(.plain)
                .opacity(draft.content.isEmpty ? 0.5 : 1)
                .disabled(draft.content.isEmpty)
                .help("Insert into this pane without submitting  ⇧⌘↩")
                .accessibilityIdentifier("terminal-prompt.insert")
            }
        }
    }

    private func iconButton(_ symbol: String, _ label: String, _ id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13))
                .frame(width: 24, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(FlashTheme.secondaryText)
        .help(label)
        .accessibilityLabel(Text(label))
        .accessibilityIdentifier("terminal-prompt." + id)
    }

    private func chooseFiles() {
        guard let window = controller.window else { return }
        let panel = NSOpenPanel()
        panel.directoryURL = directory
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "Add to Prompt"
        panel.beginSheetModal(for: window) { [weak draft] result in
            guard result == .OK, let draft else { return }
            draft.present(target: draft.target, files: panel.urls)
        }
    }

    private func copy() {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        let copied = pasteboard.setString(draft.content.rendered(in: directory), forType: .string)
        draft.notice = copied ? "Prompt copied" : "Couldn’t copy prompt"
    }
}
