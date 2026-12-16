import SwiftUI

struct CommandOption: Identifiable, Hashable {
    enum Kind { case session, action }
    let kind: Kind
    /// Unique identifier for this option.
    let id = UUID()
    /// The primary text displayed for this command.
    let title: String
    /// Secondary text displayed below the title.
    let subtitle: String?
    /// Tooltip text shown on hover.
    let description: String?
    /// An exact alias should win over incidental matches such as a shell title.
    fileprivate let aliases: [String]
    /// Keyboard shortcut symbols to display.
    let symbols: [String]?
    /// SF Symbol name for the leading icon.
    let leadingIcon: String?
    /// A session's tab color, used to tint its leading icon.
    let leadingColor: Color?
    /// A short status label such as Current.
    let badge: String?
    /// Whether to visually emphasize this option.
    let emphasis: Bool
    /// Sort key for stable ordering when titles are equal.
    let sortKey: ObjectIdentifier?
    /// Options stay immutable while the user types. Index each field once
    /// so scoring a miss doesn't split its entire contents on every key.
    fileprivate let titleInitials: [String]
    fileprivate let subtitleInitials: [String]
    fileprivate let descriptionInitials: [String]
    /// The action to perform when this option is selected.
    let action: () -> Void

    init(
        title: String,
        kind: Kind = .action,
        subtitle: String? = nil,
        description: String? = nil,
        aliases: [String] = [],
        symbols: [String]? = nil,
        leadingIcon: String? = nil,
        leadingColor: Color? = nil,
        badge: String? = nil,
        emphasis: Bool = false,
        sortKey: ObjectIdentifier? = nil,
        action: @escaping () -> Void
    ) {
        self.kind = kind
        self.title = title
        self.subtitle = subtitle
        self.description = description
        self.aliases = aliases
        self.symbols = symbols
        self.leadingIcon = leadingIcon
        self.leadingColor = leadingColor
        self.badge = badge
        self.emphasis = emphasis
        self.sortKey = sortKey
        self.titleInitials = title.paletteInitials
        self.subtitleInitials = subtitle?.paletteInitials ?? []
        self.descriptionInitials = description?.paletteInitials ?? []
        self.action = action
    }

    static func == (lhs: CommandOption, rhs: CommandOption) -> Bool {
        lhs.id == rhs.id
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }
}

struct PaletteSearch: Hashable {
    enum Scope: String, CaseIterable {
        case all = "All"
        case sessions = "Sessions"
        case actions = "Actions"

        var prefix: String { self == .all ? "" : rawValue.lowercased() + ":" }
    }

    let scope: Scope
    let query: String

    init(_ input: String, scope: Scope = .all) {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        // Only strip recognized prefixes at the beginning. Colons also occur in
        // command names, shell titles, and paths.
        if let prefix = Scope.allCases.first(where: {
            $0 != .all && trimmed.lowercased().hasPrefix($0.prefix)
        }) {
            self.scope = prefix
            query = trimmed.dropFirst(prefix.prefix.count).trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            self.scope = scope
            query = trimmed
        }
    }

    func results(in options: [CommandOption]) -> [CommandOption] {
        let candidates: [CommandOption]
        switch scope {
        case .all: candidates = options
        case .sessions: candidates = options.filter { $0.kind == .session }
        case .actions: candidates = options.filter { $0.kind == .action }
        }
        return query.isEmpty ? candidates : candidates.filteredAndSorted(query: query)
    }

    static func nextIndex(from selected: Int?, count: Int, backwards: Bool) -> Int? {
        guard count > 0 else { return nil }
        guard let selected, (0..<count).contains(selected) else { return backwards ? count - 1 : 0 }
        return (selected + (backwards ? count - 1 : 1)) % count
    }
}

struct CommandPaletteView: View {
    @Binding var isPresented: Bool
    let options: [CommandOption]
    @State private var rawQuery = ""
    @State private var selectedScope: PaletteSearch.Scope = .all
    @State private var selectedIndex: Int?
    @State private var hoveredScope: PaletteSearch.Scope?

    var body: some View {
        let search = PaletteSearch(rawQuery, scope: selectedScope)
        let results = search.results(in: options)
        VStack(alignment: .leading, spacing: 0) {
            CommandPaletteQuery(query: $rawQuery) { event in
                switch event {
                case .exit:
                    isPresented = false
                case .submit:
                    isPresented = false
                    if let selectedIndex, results.indices.contains(selectedIndex) {
                        results[selectedIndex].action()
                    }
                case .move(.up), .move(.down):
                    selectedIndex = PaletteSearch.nextIndex(
                        from: selectedIndex, count: results.count, backwards: event == .move(.up)
                    )
                case .move:
                    break
                }
            }
            filters(search, count: results.count)
            FlashTheme.border.frame(height: 1)
            CommandTable(
                options: results,
                query: search.query,
                selectedIndex: selectedIndex
            ) { option in
                isPresented = false
                option.action()
            }
            .id(search)
        }
        .onChange(of: search) { newSearch in
            // Never keep a stale index when narrowing the search, especially
            // when the next result at that index is a destructive command.
            let isUnfiltered = newSearch.query.isEmpty && newSearch.scope == .all
            selectedIndex = results.isEmpty || isUnfiltered ? nil : 0
        }
        .frame(maxWidth: 560)
        .font(FlashTheme.font(12))
        .foregroundStyle(FlashTheme.text)
        .tint(FlashTheme.accent)
        .background(FlashTheme.surface)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(FlashTheme.selectionBorder)
                .allowsHitTesting(false)
        }
        .shadow(color: Color.black.opacity(0.32), radius: 20, y: 8)
        .padding(12)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("command-palette")
    }

    private func filters(_ search: PaletteSearch, count: Int) -> some View {
        HStack(spacing: 2) {
            ForEach(PaletteSearch.Scope.allCases, id: \.self) { scope in
                let active = search.scope == scope
                Button {
                    selectedScope = scope
                    rawQuery = search.query
                } label: {
                    Text(scope.rawValue)
                        .font(FlashTheme.font(11, weight: active ? .medium : .regular))
                        .foregroundStyle(active ? FlashTheme.text : FlashTheme.secondaryText)
                        .padding(.horizontal, 8)
                        .frame(height: 22)
                        .contentShape(Rectangle())
                        .background(
                            active ? FlashTheme.selection : (hoveredScope == scope ? FlashTheme.hover : .clear),
                            in: RoundedRectangle(cornerRadius: FlashTheme.cornerRadius)
                        )
                }
                .buttonStyle(.plain)
                .focusable(false)
                .onHover { hoveredScope = $0 ? scope : nil }
                .help(scope == .all ? "Search all commands and sessions" : "Filter with \(scope.prefix)")
                .accessibilityAddTraits(active ? .isSelected : [])
                .accessibilityIdentifier("command-palette.scope.\(scope.rawValue.lowercased())")
            }
            Spacer(minLength: 0)
            Text("\(count)")
                .font(FlashTheme.font(11))
                .monospacedDigit()
                .foregroundStyle(FlashTheme.secondaryText)
                .accessibilityLabel("\(count) results")
        }
        .lineLimit(1)
        .padding(.horizontal, 10)
        .padding(.bottom, 8)
    }
}

/// The text field for building the query for the command palette.
private struct CommandPaletteQuery: View {
    @Binding var query: String
    var onEvent: ((KeyboardEvent) -> Void)?
    @FocusState private var isTextFieldFocused: Bool

    init(query: Binding<String>, onEvent: ((KeyboardEvent) -> Void)? = nil) {
        _query = query
        self.onEvent = onEvent
    }

    enum KeyboardEvent: Equatable {
        case exit
        case submit
        case move(MoveCommandDirection)
    }

    var body: some View {
        ZStack {
            Group {
                Button { onEvent?(.move(.up)) } label: { Color.clear }
                    .buttonStyle(PlainButtonStyle())
                    .keyboardShortcut(.upArrow, modifiers: [])
                Button { onEvent?(.move(.down)) } label: { Color.clear }
                    .buttonStyle(PlainButtonStyle())
                    .keyboardShortcut(.downArrow, modifiers: [])

                Button { onEvent?(.move(.up)) } label: { Color.clear }
                    .buttonStyle(PlainButtonStyle())
                    .keyboardShortcut(.init("p"), modifiers: [.control])
                Button { onEvent?(.move(.down)) } label: { Color.clear }
                    .buttonStyle(PlainButtonStyle())
                    .keyboardShortcut(.init("n"), modifiers: [.control])
            }
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)

            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 13))
                    .foregroundStyle(FlashTheme.secondaryText)
                    .accessibilityHidden(true)
                queryField
                Button {
                    onEvent?(.exit)
                } label: {
                    Text("esc")
                        .font(FlashTheme.font(10))
                        .foregroundStyle(FlashTheme.secondaryText)
                        .padding(.horizontal, 5)
                        .frame(height: 17)
                        .background(FlashTheme.selection, in: RoundedRectangle(cornerRadius: 3))
                }
                .buttonStyle(.plain)
                .focusable(false)
                .accessibilityLabel("Dismiss Command Palette")
            }
            .padding(.horizontal, 14)
            .frame(height: 42)
        }
    }

    private var queryField: some View {
        TextField("Search…", text: $query)
            .textFieldStyle(.plain)
            .font(FlashTheme.font(14))
            .accessibilityLabel("Search sessions and actions")
            .accessibilityIdentifier("command-palette.search")
            .focused($isTextFieldFocused)
            .onChange(of: isTextFieldFocused) { focused in
                if !focused {
                    onEvent?(.exit)
                }
            }
            .onExitCommand { onEvent?(.exit) }
            .onMoveCommand { onEvent?(.move($0)) }
            .onSubmit { onEvent?(.submit) }
            .onAppear {
                // Grab focus on the first appearance.
                // Debug and Release build using Xcode 26.4,
                // has same issue again
                // Fixes: https://github.com/ghostty-org/ghostty/issues/8497
                // SearchOverlay works magically as expected, I don't know
                // why it's different here, but dispatching to next loop fixes it
                DispatchQueue.main.async {
                    isTextFieldFocused = true
                }
            }
    }
}

private struct CommandTable: View {
    let options: [CommandOption]
    let query: String
    let selectedIndex: Int?
    let action: (CommandOption) -> Void

    var body: some View {
        if options.isEmpty {
            Text("No matches")
                .foregroundStyle(FlashTheme.secondaryText)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 24)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(options.enumerated()), id: \.element.id) { index, option in
                            CommandRow(option: option, query: query, isSelected: selectedIndex == index) {
                                action(option)
                            }
                            .id(option.id)
                        }
                    }
                    .padding(6)
                }
                .frame(maxHeight: CGFloat(min(options.count, 7)) * 44 + 10)
                .onChange(of: selectedIndex) { index in
                    guard let index, options.indices.contains(index) else { return }
                    proxy.scrollTo(options[index].id)
                }
            }
        }
    }
}

/// A single row in the command palette.
private struct CommandRow: View {
    let option: CommandOption
    var query: String
    var isSelected: Bool
    @State private var isHovered = false
    var action: () -> Void

    private var highlightedTitle: Text {
        guard !query.isEmpty,
              let indices = option.title.matchedIndices(for: query) else {
            return Text(option.title)
                .font(FlashTheme.font(12, weight: option.emphasis ? .medium : .regular))
        }

        var attributed = AttributedString(option.title)
        attributed[attributed.startIndex...].font = FlashTheme.font(12, weight: option.emphasis ? .medium : .regular)

        for idx in indices {
            let offset = option.title.distance(from: option.title.startIndex, to: idx)
            let attrStart = attributed.index(attributed.startIndex, offsetByCharacters: offset)
            let attrEnd = attributed.index(attrStart, offsetByCharacters: 1)
            attributed[attrStart..<attrEnd].font = FlashTheme.font(12, weight: .medium)
            attributed[attrStart..<attrEnd].foregroundColor = FlashTheme.accent
        }

        return Text(attributed)
    }

    private func highlightedSubtitle(_ subtitle: String) -> Text {
        guard !query.isEmpty,
              option.title.matchedIndices(for: query) == nil,
              let indices = subtitle.matchedIndices(for: query) else {
            return Text(subtitle)
        }

        var attributed = AttributedString(subtitle)

        for idx in indices {
            let offset = subtitle.distance(from: subtitle.startIndex, to: idx)
            let attrStart = attributed.index(attributed.startIndex, offsetByCharacters: offset)
            let attrEnd = attributed.index(attrStart, offsetByCharacters: 1)
            attributed[attrStart..<attrEnd].font = FlashTheme.font(11, weight: .medium)
            attributed[attrStart..<attrEnd].foregroundColor = FlashTheme.accent
        }

        return Text(attributed)
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: option.leadingIcon ?? "command")
                    .font(.system(size: 12))
                    .frame(width: 16)
                    .foregroundStyle(option.leadingColor ?? (option.emphasis ? FlashTheme.accent : FlashTheme.secondaryText))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    highlightedTitle
                    if let subtitle = option.subtitle ?? option.description, !subtitle.isEmpty {
                        highlightedSubtitle(subtitle)
                            .font(FlashTheme.font(11))
                            .foregroundStyle(FlashTheme.secondaryText)
                            .truncationMode(option.kind == .session ? .middle : .tail)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .lineLimit(1)

                if let badge = option.badge, !badge.isEmpty {
                    Text(badge)
                        .font(FlashTheme.font(10, weight: .medium))
                        .lineLimit(1)
                        .foregroundStyle(FlashTheme.accent)
                }
                if let symbols = option.symbols, !symbols.isEmpty {
                    Text(symbols.joined())
                        .font(.system(size: 11))
                        .foregroundStyle(FlashTheme.secondaryText)
                        .padding(.horizontal, 5)
                        .frame(height: 18)
                        .background(FlashTheme.elevatedSurface, in: RoundedRectangle(cornerRadius: 3))
                        .fixedSize()
                }
            }
            .padding(.horizontal, 9)
            .frame(height: 42)
            .contentShape(Rectangle())
            .background(
                isSelected ? FlashTheme.selection : (isHovered ? FlashTheme.hover : .clear),
                in: RoundedRectangle(cornerRadius: FlashTheme.cornerRadius)
            )
        }
        .help(option.description ?? option.subtitle ?? option.title)
        .buttonStyle(.plain)
        .focusable(false)
        .onHover { isHovered = $0 }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

extension String {
    fileprivate var paletteInitials: [String] {
        split(whereSeparator: \.isWhitespace).compactMap { $0.first?.lowercased() }
    }

    /// Only visible rows need character indices. Match the same sequence of
    /// lowercased word initials as scoring, with substrings taking precedence.
    func matchedIndices(for query: String) -> [String.Index]? {
        guard !query.isEmpty else { return nil }
        if let range = range(of: query, options: .caseInsensitive) {
            return Array(self[range].indices)
        }

        let words = split(whereSeparator: \.isWhitespace)
        var matched: [String.Index] = []
        let found = query.matchesInitials(words.lazy.compactMap { $0.first?.lowercased() }) { index in
            matched.append(words[index].startIndex)
        }
        return found ? matched : nil
    }

    fileprivate func matchesInitials(
        _ initials: some Sequence<String>,
        onMatch: ((Int) -> Void)? = nil
    ) -> Bool {
        guard !isEmpty else { return false }
        var index = startIndex
        for (offset, initial) in initials.enumerated() where initial == self[index].lowercased() {
            onMatch?(offset)
            formIndex(after: &index)
            if index == endIndex { return true }
        }
        return false
    }
}

// MARK: - Match score

extension Collection where Element == CommandOption {
    /// Filters to the options matching `query` and ranks them best-first while
    /// maintaining original order: a closer leading color match always wins,
    /// then an exact alias, title, subtitle and description, in that order.
    func filteredAndSorted(query: String) -> [Element] {
        var matcher = PaletteMatcher(query: query)
        return compactMap { matcher.match($0) }
            .sorted {
                ($0.colorScore, $0.textScore) > ($1.colorScore, $1.textScore)
            }
            .map(\.option)
    }
}

/// A scored match of a command option against a palette query.
private struct CommandOptionMatch {
    let option: CommandOption
    /// How closely the option's leading color matches a color name in the
    /// query, from 0 (no match) to 1 (exact).
    let colorScore: Double
    /// Which text field matched, ranked: exact alias (4), title (3), subtitle (2),
    /// description (1), none (0).
    let textScore: Int
}

/// Prepare the shared query once per search. System color names can change
/// between presentations and are deliberately not cached across searches.
private struct PaletteMatcher {
    let query: String
    lazy var colors: [NSColor] = {
        let lowercased = query.lowercased()
        return NSColor.colorNames.compactMap { name in
            lowercased.contains(name) ? NSColor(named: name) : nil
        }
    }()

    mutating func match(_ option: CommandOption) -> CommandOptionMatch? {
        let colorScore = colorMatchScore(for: option.leadingColor)
        let textScore: Int = if option.aliases.contains(where: { $0.caseInsensitiveCompare(query) == .orderedSame }) {
            4
        } else if matches(option.title, initials: option.titleInitials) {
            3
        } else if matches(option.subtitle, initials: option.subtitleInitials) {
            2
        } else if matches(option.description, initials: option.descriptionInitials) ||
                    option.symbols?.joined().localizedCaseInsensitiveContains(query) == true {
            1
        } else {
            0
        }

        guard colorScore > 0 || textScore > 0 else { return nil }
        return CommandOptionMatch(option: option, colorScore: colorScore, textScore: textScore)
    }

    private func matches(_ text: String?, initials: [String]) -> Bool {
        guard let text else { return false }
        return text.range(of: query, options: .caseInsensitive) != nil || query.matchesInitials(initials)
    }

    private mutating func colorMatchScore(for color: Color?) -> Double {
        guard let color, !colors.isEmpty else { return 0 }
        let nsColor = NSColor(color)

        var bestScore: Double = 0
        for systemColor in colors {
            let distance = nsColor.distance(to: systemColor)
            // Max distance in weighted RGB space is ~3.0, so normalize and invert
            // Use a threshold to determine "close enough" matches
            let maxDistance: Double = 1.5
            if distance < maxDistance {
                let score = 1.0 - (distance / maxDistance)
                bestScore = max(bestScore, score)
            }
        }

        return bestScore
    }
}
