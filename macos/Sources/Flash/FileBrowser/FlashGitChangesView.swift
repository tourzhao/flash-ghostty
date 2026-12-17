import AppKit
import SwiftUI

/// Diff output is bounded by the reader. Also cap the number of text rows so
/// that a generated patch with thousands of tiny lines stays inexpensive.
struct FlashGitPatch: Equatable, Sendable {
    let lines: [String]
    let added: Int
    let removed: Int
    let firstHunk: Int

    /// Skip the path headers and start with the first hunk's content. A
    /// binary, rename-only or mode change may have no hunks at all.
    var preview: (lines: ArraySlice<String>, hasMore: Bool) {
        let start = firstHunk < lines.endIndex ? firstHunk + 1 : lines.startIndex
        let content = lines[start...]
        let body = content.dropLast(content.last == "" ? 1 : 0)
        let visible = body.prefix(8)
        return (visible, visible.count < body.count)
    }

    init(_ text: String) throws {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        guard lines.count <= 5_000, !lines.contains(where: { $0.utf8.count > 16_384 }) else {
            throw FlashGitError.tooLarge
        }
        self.lines = lines
        let firstHunk = lines.firstIndex(where: { $0.hasPrefix("@@") }) ?? lines.endIndex
        self.firstHunk = firstHunk
        let patch = lines[firstHunk...]
        added = patch.filter { $0.hasPrefix("+") }.count
        removed = patch.filter { $0.hasPrefix("-") }.count
    }
}

struct FlashGitChangesView: View {
    let fontSize: Double
    @ObservedObject var model: FlashGitChangesModel
    let addToPrompt: (URL) -> Void
    @State private var expanded = false

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            if !model.sections.isEmpty {
                changeList
            } else if let message = model.message {
                notice(message)
            } else if model.isLoading {
                progress
            } else {
                notice("No changes in this working tree.")
            }
        }
        .onChange(of: model.selection) { if $0 == nil { expanded = false } }
        .sheet(isPresented: $expanded) {
            VStack(spacing: 0) {
                HStack {
                    Text(verbatim: model.selection?.displayPath ?? "Changes")
                        .font(FlashTheme.font(14, weight: .medium))
                        .lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button("Done") { expanded = false }.keyboardShortcut(.cancelAction)
                }
                .padding(12)
                Divider()
                if let selection = model.selection, let patch = model.patch {
                    diff(patch, for: selection)
                } else {
                    notice(model.message ?? "This change is no longer available.")
                }
            }
            .frame(minWidth: 480, idealWidth: 860, minHeight: 300, idealHeight: 560)
        }
    }

    private var toolbar: some View {
        HStack(spacing: 5) {
            if model.branchName != nil {
                Image(systemName: "arrow.triangle.branch")
                    .foregroundStyle(FlashTheme.secondaryText)
                    .accessibilityHidden(true)
            }
            Text(verbatim: model.branchName ?? model.root?.lastPathComponent ?? "Git")
                .font(FlashTheme.font(fontSize, weight: .medium))
                .lineLimit(1)
                .truncationMode(.middle)
                .help([model.branchName, model.root?.path].compactMap { $0 }.joined(separator: "\n"))
                .accessibilityLabel(model.branchName == nil ? "Project" : "Git branch")
                .accessibilityValue(Text(verbatim: model.branchName ?? model.root?.lastPathComponent ?? "Git"))
                .accessibilityIdentifier("terminal-git.branch")
            Spacer(minLength: 2)
            if model.selection != nil {
                action("chevron.up", "Collapse Diff", "back") { model.select(nil) }
            }
            action("arrow.clockwise", "Refresh Changes", "refresh") { model.refresh() }
                .disabled(model.isLoading)
        }
        .padding(.leading, 11)
        .padding(.trailing, 8)
        .frame(height: max(30, ceil(fontSize * 1.25) + 2))
    }

    private func action(
        _ symbol: String, _ label: String, _ identifier: String, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12))
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(FlashTheme.secondaryText)
        .help(label)
        .accessibilityLabel(Text(label))
        .accessibilityIdentifier("terminal-git." + identifier)
    }

    private var progress: some View {
        ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func notice(_ text: String) -> some View {
        Text(text)
            .foregroundStyle(FlashTheme.secondaryText)
            .multilineTextAlignment(.center)
            .padding(18)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityIdentifier("terminal-git.notice")
    }

    private var changeList: some View {
        let groups = model.sections
        let loaded = model.patch != nil || model.message != nil
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(FlashGitChange.Section.allCases, id: \.self) { section in
                        if let changes = groups[section] {
                            sectionHeader(section, count: changes.count)
                            ForEach(changes) { change in
                                changeRow(change)
                            }
                        }
                    }
                }
                .padding(.horizontal, 6)
            }
            .accessibilityIdentifier("terminal-git.status")
            .task(id: loaded ? model.selection?.id : nil) {
                // Only reveal a newly opened preview. A file edit should
                // never pull the user back to a row they have scrolled past.
                guard loaded, let selection = model.selection else { return }
                await Task.yield()
                guard !Task.isCancelled else { return }
                proxy.scrollTo(selection.id)
            }
        }
    }

    private func sectionHeader(_ section: FlashGitChange.Section, count: Int) -> some View {
        HStack {
            Text(section.rawValue)
            Spacer()
            Text("\(count)").monospacedDigit()
        }
        .font(FlashTheme.font(max(10, fontSize - 1), weight: .medium))
        .foregroundStyle(FlashTheme.secondaryText)
        .padding(.horizontal, 7)
        .padding(.top, 10)
        .padding(.bottom, 2)
    }

    private func changeRow(_ change: FlashGitChange) -> some View {
        let selected = model.selection?.id == change.id
        return VStack(spacing: 0) {
            Button { model.select(selected ? nil : change) } label: {
                HStack(spacing: 6) {
                    Image(systemName: selected ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(FlashTheme.secondaryText)
                        .frame(width: 12)
                    Text(verbatim: change.displayPath)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(String(change.code))
                        .font(FlashTheme.monoFont(fontSize))
                        .foregroundStyle(color(for: change.code))
                }
                .padding(.horizontal, 7)
                .frame(minHeight: max(28, ceil(fontSize * 1.25) + 6))
                .contentShape(Rectangle())
                .background(selected ? FlashTheme.selection : .clear, in: RoundedRectangle(cornerRadius: 6))
            }
            .buttonStyle(.plain)
            .help(change.displayPath)
            .accessibilityLabel(Text(verbatim: change.section.rawValue + " · " + change.path))
            .accessibilityValue(selected ? "Expanded" : "Collapsed")
            if selected {
                inlineDiff
            }
        }
    }

    private var inlineDiff: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 5) {
                if let patch = model.patch {
                    counts(patch)
                }
                Spacer(minLength: 0)
                if let url = model.referenceURL {
                    action("paperclip", "Add to Prompt", "add-to-prompt") { addToPrompt(url) }
                }
                if model.patch != nil {
                    action("arrow.up.left.and.arrow.down.right", "Expand Diff", "expand") { expanded = true }
                }
            }
            .font(FlashTheme.font(max(11, fontSize - 1), weight: .medium))
            .padding(.leading, 5)
            if let patch = model.patch {
                let preview = patch.preview
                ForEach(preview.lines.indices, id: \.self) { index in
                    previewLine(patch.lines[index], inHunk: index >= patch.firstHunk)
                }
                if preview.hasMore {
                    Button("Show Full Diff") { expanded = true }
                        .buttonStyle(.plain)
                        .foregroundStyle(FlashTheme.accent)
                        .padding(5)
                }
            } else if let message = model.message {
                notice(message)
            } else {
                progress.frame(height: 24)
            }
        }
        .padding(.horizontal, 4)
        .padding(.bottom, 6)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("terminal-git.diff")
    }

    private func previewLine(_ line: String, inHunk: Bool) -> some View {
        let symbol = inHunk ? line.first : nil
        let changed = symbol == "+" || symbol == "-"
        let tint = symbol.map { color(for: $0) } ?? FlashTheme.secondaryText
        return Text(verbatim: line.isEmpty ? " " : line)
            .font(FlashTheme.monoFont(max(11, fontSize - 1)))
            .foregroundStyle(tint)
            .lineLimit(2)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 4)
            .padding(.vertical, 2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(changed ? tint.opacity(0.10) : .clear)
            .textSelection(.enabled)
    }

    private func counts(_ patch: FlashGitPatch) -> some View {
        Group {
            Text("+\(patch.added)").foregroundStyle(FlashTheme.completed)
            Text("−\(patch.removed)").foregroundStyle(FlashTheme.failed)
        }
        .monospacedDigit()
    }

    private func color(for code: Character) -> Color {
        switch code {
        case "A", "?", "+": FlashTheme.completed
        case "D", "U", "-": FlashTheme.failed
        case "M", "R", "@": FlashTheme.accent
        default: FlashTheme.text
        }
    }

    private func diff(_ patch: FlashGitPatch, for change: FlashGitChange) -> some View {
        VStack(spacing: 0) {
            HStack {
                Text(change.section.rawValue)
                Spacer()
                counts(patch)
            }
            .font(FlashTheme.font(max(11, fontSize - 1), weight: .medium))
            .foregroundStyle(FlashTheme.secondaryText)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            ScrollView([.horizontal, .vertical]) {
                LazyVStack(alignment: .leading, spacing: 1) {
                    ForEach(patch.lines.indices, id: \.self) { index in
                        let line = patch.lines[index]
                        let symbol = index < patch.firstHunk ? nil : line.first
                        Text(verbatim: line.isEmpty ? " " : line)
                            .font(FlashTheme.monoFont(max(11, fontSize - 1)))
                            .foregroundStyle(symbol.map { color(for: $0) } ?? FlashTheme.secondaryText)
                            .textSelection(.enabled)
                            .fixedSize()
                    }
                }.padding(10)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(FlashTheme.canvas)
            .accessibilityIdentifier("terminal-git.diff")
        }
    }
}
