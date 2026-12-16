import SwiftUI

struct SettingsView: View {
    @ObservedObject var model: FlashSettingsModel
    @Environment(\.colorScheme) private var colorScheme
    @State private var selection: FlashSettingsSection
    @State private var query = ""
    @FocusState private var isSearchFocused: Bool
    @State private var hoveredSection: FlashSettingsSection?

    init(model: FlashSettingsModel, initialSection: FlashSettingsSection = .appearance) {
        self.model = model
        _selection = State(initialValue: initialSection)
    }

    var body: some View {
        let filter = FlashSettingsFilter(query: query)
        let active = filter.sections.contains(selection) ? selection : filter.sections.first
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                sidebar(filter, active: active)
                FlashTheme.border.frame(width: 1)
                content(filter, active: active)
            }
            separator
            footer
        }
        .frame(minWidth: 700, idealWidth: 820, minHeight: 540, idealHeight: 640)
        .font(FlashTheme.font(12))
        .foregroundStyle(FlashTheme.text)
        .tint(FlashTheme.accent)
        .background(FlashTheme.canvas)
        .onAppear { model.colorScheme = colorScheme }
        .onChange(of: colorScheme) { model.colorScheme = $0 }
        .accessibilityIdentifier("settings.window")
    }

    private var separator: some View {
        FlashTheme.border.frame(height: 1)
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Button {
                isSearchFocused = true
            } label: {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12))
                    .frame(width: 16, height: 20)
            }
            .buttonStyle(.plain)
            .keyboardShortcut("f", modifiers: .command)
            .accessibilityLabel("Find Settings")

            TextField("Search", text: $query, prompt: Text("Search").foregroundColor(FlashTheme.secondaryText))
                .textFieldStyle(.plain)
                .focused($isSearchFocused)
                .accessibilityLabel("Search Settings")
                .accessibilityIdentifier("settings.search")
                .onExitCommand {
                    if query.isEmpty { isSearchFocused = false } else { query = "" }
                }
            if !query.isEmpty {
                Button {
                    query = ""
                    isSearchFocused = true
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(FlashTheme.secondaryText)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear Search")
                .accessibilityIdentifier("settings.search.clear")
            } else if !isSearchFocused {
                Text("⌘F").font(FlashTheme.font(11)).foregroundStyle(FlashTheme.secondaryText)
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 28)
        .background(isSearchFocused ? FlashTheme.field : .clear, in: RoundedRectangle(cornerRadius: FlashTheme.cornerRadius))
        .overlay {
            RoundedRectangle(cornerRadius: FlashTheme.cornerRadius)
                .strokeBorder(isSearchFocused ? FlashTheme.accent : .clear)
        }
        .padding(.bottom, 8)
    }

    private func sidebar(_ filter: FlashSettingsFilter, active: FlashSettingsSection?) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            searchField
            ForEach(filter.sections) { section in
                let selected = active == section
                Button {
                    selection = section
                } label: {
                    HStack {
                        Text(section.title)
                        Spacer()
                        if filter.isSearching {
                            Text("\(filter.count(in: section))").monospacedDigit()
                        }
                    }
                    .foregroundStyle(selected ? FlashTheme.canvas :
                        (hoveredSection == section ? FlashTheme.text : FlashTheme.secondaryText))
                    .padding(8)
                    .contentShape(Rectangle())
                    .background(
                        selected ? FlashTheme.accent : (hoveredSection == section ? FlashTheme.hover : .clear),
                        in: RoundedRectangle(cornerRadius: FlashTheme.cornerRadius)
                    )
                }
                .buttonStyle(.plain)
                .onHover { hoveredSection = $0 ? section : nil }
                .help(section.subtitle)
                .accessibilityIdentifier("settings.section.\(section.rawValue)")
                .accessibilityAddTraits(selected ? .isSelected : [])
            }

            Spacer()
            Menu {
                Button("Open Configuration File…") { model.openConfigurationFile() }
                Button("Open Settings File…") { model.openOverridesFile() }
            } label: {
                Label("Advanced", systemImage: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .font(FlashTheme.font(12))
            .foregroundStyle(FlashTheme.secondaryText)
            .fixedSize()
            .padding(8)
            .accessibilityIdentifier("settings.advanced")
        }
        .padding(.horizontal, 12)
        .padding(.top, 15)
        .padding(.bottom, 12)
        .frame(width: 200)
        .frame(maxHeight: .infinity)
        .background(FlashTheme.sidebar)
    }

    private var groupRule: some View {
        FlashTheme.border.frame(height: 2)
    }

    private func heading(_ title: String) -> some View {
        Text(title)
            .font(FlashTheme.font(16, weight: .bold))
            .accessibilityAddTraits(.isHeader)
            .padding(.bottom, 4)
    }

    private func content(_ filter: FlashSettingsFilter, active: FlashSettingsSection?) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if model.didLoad, let active {
                ScrollView {
                    VStack(alignment: .leading, spacing: 15) {
                        if active == .workspace {
                            workspaceSettings(filter)
                        } else {
                            let groups = FlashSetting.Group.allCases.filter { group in
                                group.section == active && filter.settings.contains { $0.group == group }
                            }
                            ForEach(groups) { group in
                                if group != groups.first { groupRule }
                                heading(group.rawValue)
                                let settings = filter.settings.filter { $0.group == group }
                                let fonts = settings.filter { ["font-family", "font-size"].contains($0.key) }
                                if !fonts.isEmpty {
                                    fontControls(fonts)
                                }
                                ForEach(settings) { setting in
                                    if setting.key == "theme" {
                                        themeControl(setting)
                                    } else if setting.key != "font-family" && setting.key != "font-size" {
                                        settingRow(setting)
                                    }
                                }
                            }
                        }
                        Label {
                            Text(active == .workspace
                                 ? "Reset restores the default sidebar and file browser settings."
                                 : "Saved settings override configuration files and command-line options. Use the reset arrow to inherit a setting again.")
                                .fixedSize(horizontal: false, vertical: true)
                        } icon: {
                            Image(systemName: "info.circle")
                        }
                        .foregroundStyle(FlashTheme.secondaryText)
                    }
                    .frame(maxWidth: 800, alignment: .leading)
                    .padding(28)
                    .frame(maxWidth: .infinity)
                }
                .id(active.rawValue + ":" + query)
            } else if model.didLoad {
                VStack(spacing: 12) {
                    Text("No settings match your search.").foregroundStyle(FlashTheme.secondaryText)
                    Button("Clear Search") {
                        query = ""
                        isSearchFocused = true
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(FlashTheme.accent)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityIdentifier("settings.search.empty")
            } else if model.error != nil {
                VStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(FlashTheme.font(24))
                        .foregroundStyle(FlashTheme.mutedText)
                    Text("Settings could not be loaded.").font(FlashTheme.font(13, weight: .medium))
                    Text("Review the error below or open your configuration from the Advanced menu.")
                        .foregroundStyle(FlashTheme.secondaryText)
                        .multilineTextAlignment(.center)
                    Button("Reload Settings") { model.discard() }
                        .accessibilityIdentifier("settings.reload")
                }
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ProgressView("Loading settings…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func settingTitle(_ setting: FlashSetting) -> some View {
        HStack(spacing: 4) {
            Text(setting.title).fixedSize(horizontal: false, vertical: true)
            Button {
                model.reset(setting)
            } label: {
                Image(systemName: "arrow.uturn.backward")
                    .font(.system(size: 10))
                    .frame(width: 18, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(FlashTheme.secondaryText)
            .disabled(!model.isOverridden(setting))
            .help("Reset \(setting.title.lowercased()) to the configuration file value")
            .accessibilityLabel("Reset \(setting.title)")
            .accessibilityIdentifier("settings.\(setting.key).reset")
        }
    }

    private func description(_ help: String) -> some View {
        Text(help)
            .foregroundStyle(FlashTheme.secondaryText)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func settingRow(_ setting: FlashSetting) -> some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                settingTitle(setting)
                description(setting.help)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            settingControl(setting)
                .controlSize(.small)
                .frame(width: 225, alignment: .trailing)
        }
    }

    private func themeControl(_ setting: FlashSetting) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            settingTitle(setting)
            settingControl(setting)
            description(setting.help)
        }
    }

    private func fontControls(_ settings: [FlashSetting]) -> some View {
        HStack(alignment: .top, spacing: 12) {
            ForEach(settings) { setting in
                VStack(alignment: .leading, spacing: 6) {
                    settingTitle(setting)
                    settingControl(setting)
                        .controlSize(.small)
                    description(setting.help)
                }
                .frame(maxWidth: 225, alignment: .leading)
            }
        }
    }

    @ViewBuilder
    private func settingControl(_ setting: FlashSetting) -> some View {
        let value = Binding(
            get: { model.value(for: setting) },
            set: { model.set($0, for: setting) }
        )
        switch setting.kind {
        case .text(let placeholder):
            if setting.key == "font-family" || setting.key == "theme" {
                searchField(for: setting, value: value, placeholder: placeholder)
            } else {
                TextField(placeholder, text: value)
                    .modifier(FlashSettingsFieldStyle())
                    .accessibilityLabel(setting.title)
                    .accessibilityIdentifier("settings.\(setting.key)")
            }
        case .choice(let options):
            Picker(setting.title, selection: value) {
                if !options.contains(where: { $0.value == value.wrappedValue }) {
                    Text(setting.key == "window-theme" && value.wrappedValue == "auto"
                         ? "Match terminal theme" : "Custom: \(value.wrappedValue)").tag(value.wrappedValue)
                }
                ForEach(options, id: \.value) { option in
                    Text(option.title).tag(option.value)
                }
            }
            .labelsHidden()
            .frame(maxWidth: .infinity, alignment: .trailing)
            .accessibilityIdentifier("settings.\(setting.key)")
        case .number(let range, let step, let unit):
            HStack(spacing: 8) {
                Slider(value: numericBinding(for: setting, range: range), in: range, step: step)
                    .accessibilityLabel(setting.title)
                    .accessibilityIdentifier("settings.\(setting.key).slider")
                TextField(setting.title, text: value)
                    .modifier(FlashSettingsFieldStyle())
                    .multilineTextAlignment(.trailing)
                    .frame(width: 80)
                    .accessibilityIdentifier("settings.\(setting.key)")
                if !unit.isEmpty {
                    Text(unit).foregroundStyle(FlashTheme.secondaryText)
                }
            }
        case .toggle:
            Toggle("Enabled", isOn: Binding(
                get: { FlashSetting.toggleIsOn(value.wrappedValue) },
                set: { value.wrappedValue = $0 ? "true" : "false" }
            ))
            .toggleStyle(.switch)
            .labelsHidden()
            .controlSize(.small)
            .accessibilityLabel(setting.title)
            .accessibilityIdentifier("settings.\(setting.key)")
        }
    }

    private func searchField(for setting: FlashSetting, value: Binding<String>, placeholder: String) -> some View {
        var preview: ((String) -> FlashThemeSample?)?
        if setting.key == "theme" { preview = { model.sample(for: $0) } }
        return FlashSettingsSearchField(
            title: setting.title,
            placeholder: placeholder,
            identifier: "settings.\(setting.key)",
            suggestions: setting.key == "font-family" ? model.fontNames : model.themeNames,
            value: value,
            themePreview: preview,
            sampleView: preview == nil ? nil : FlashSettingsSampleView(
                sample: model.themeSample,
                family: model.value(forKey: "font-family"),
                size: model.value(forKey: "font-size")
            )
        )
    }

    private func numericBinding(for setting: FlashSetting, range: ClosedRange<Double>) -> Binding<Double> {
        Binding(
            get: {
                guard let value = Double(model.value(for: setting)), value.isFinite else {
                    return range.lowerBound
                }
                return min(max(value, range.lowerBound), range.upperBound)
            },
            set: { model.set(String(format: "%g", $0), for: setting) }
        )
    }

    private func workspaceSettings(_ filter: FlashSettingsFilter) -> some View {
        let sidebar = filter.workspace.filter(\.isSidebar)
        let browser = filter.workspace.filter { !$0.isSidebar }
        return VStack(alignment: .leading, spacing: 15) {
            if !sidebar.isEmpty {
                workspaceHeading("Session Sidebar", systemImage: "sidebar.left") {
                    if sidebar.contains(.fontSize) { model.sidebarFontSize = TerminalSessionSidebarPreferences.defaultSessionFontSize }
                    if sidebar.contains(.cardHeight) { model.sidebarRowHeight = TerminalSessionSidebarPreferences.defaultSessionRowHeight }
                    if sidebar.contains(.sidebarWidth) { model.sidebarWidth = TerminalSessionSidebarPreferences.defaultSidebarWidth }
                }
                ForEach(sidebar) { workspaceRow($0) }
            }
            if !browser.isEmpty {
                if !sidebar.isEmpty { groupRule }
                workspaceHeading("File Browser", systemImage: "folder") {
                    if browser.contains(.browserWidth) { model.fileBrowserWidth = FlashFileBrowserPreferences.defaultWidth }
                    if browser.contains(.hiddenFiles) { model.showHiddenFiles = false }
                }
                ForEach(browser) { workspaceRow($0) }
            }
        }
    }

    @ViewBuilder
    private func workspaceRow(_ setting: FlashWorkspaceSetting) -> some View {
        switch setting {
        case .fontSize:
            workspaceSlider(setting, value: $model.sidebarFontSize,
                            range: TerminalSessionSidebarPreferences.sessionFontSizeRange,
                            step: TerminalSessionSidebarPreferences.fontSizeStep)
        case .cardHeight:
            workspaceSlider(setting, value: $model.sidebarRowHeight,
                            range: TerminalSessionSidebarPreferences.sessionRowHeightRange,
                            step: TerminalSessionSidebarPreferences.rowHeightStep)
        case .sidebarWidth:
            workspaceSlider(setting, value: $model.sidebarWidth, range: TerminalSessionSidebarPreferences.sidebarWidthRange)
        case .browserWidth:
            workspaceSlider(setting, value: $model.fileBrowserWidth, range: FlashFileBrowserPreferences.widthRange)
        case .hiddenFiles:
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(setting.title)
                    if let help = setting.help { description(help) }
                }
                Spacer(minLength: 0)
                Toggle(setting.title, isOn: $model.showHiddenFiles)
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .controlSize(.small)
                    .accessibilityIdentifier("settings.\(setting.id)")
            }
        }
    }

    private func workspaceHeading(_ title: String, systemImage: String, reset: @escaping () -> Void) -> some View {
        HStack {
            heading(title)
            Spacer()
            Button("Reset", action: reset)
                .buttonStyle(.borderless)
                .font(FlashTheme.font(11))
                .foregroundStyle(FlashTheme.secondaryText)
                .help("Reset visible \(title.lowercased()) settings to their defaults")
                .accessibilityIdentifier("settings.\(systemImage).reset")
        }
    }

    private func workspaceSlider(
        _ setting: FlashWorkspaceSetting,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double = 1
    ) -> some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(setting.title)
                if let help = setting.help { description(help) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 10) {
                Slider(value: value, in: range, step: step)
                    .controlSize(.small)
                    .accessibilityLabel(setting.title)
                    .accessibilityIdentifier("settings.\(setting.id)")
                Text("\(TerminalSessionSidebarPreferences.label(for: value.wrappedValue)) pt")
                    .font(FlashTheme.monoFont(12))
                    .foregroundStyle(FlashTheme.secondaryText)
                    .frame(width: 56, alignment: .trailing)
            }
            .frame(width: 225)
        }
    }

    private var footer: some View {
        HStack(spacing: 12) {
            if let error = model.error {
                Label(error, systemImage: "exclamationmark.circle.fill")
                    .foregroundColor(.red)
                    .font(FlashTheme.font(11))
                    .textSelection(.enabled)
                    .accessibilityIdentifier("settings.error")
            } else {
                Text(model.isDirty ? "You have unapplied changes." : (model.status ?? "Your settings are up to date."))
                    .font(FlashTheme.font(11))
                    .foregroundStyle(FlashTheme.secondaryText)
                    .accessibilityIdentifier("settings.status")
            }
            Spacer(minLength: 4)
            Button("Revert") { model.discard() }
                .disabled(!model.isDirty)
                .help("Discard changes made since you last clicked Apply")
                .accessibilityIdentifier("settings.revert")
            Button("Apply") { _ = model.apply() }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(!model.didLoad || !model.isDirty)
                .accessibilityIdentifier("settings.apply")
        }
        .controlSize(.small)
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(FlashTheme.sidebar)
    }
}

private struct FlashSettingsSampleView: View {
    let sample: FlashThemeSample?
    var family: String?
    var size: String?

    private var sampleFont: Font {
        let points = size.flatMap(Double.init).flatMap { $0.isFinite ? min(max($0, 8), 18) : nil } ?? 13
        if let family, !family.isEmpty, let font = NSFontManager.shared.font(
            withFamily: family, traits: [], weight: 5, size: points
        ) {
            return Font(font)
        }
        return FlashTheme.monoFont(points)
    }

    var body: some View {
        Group {
            if let sample {
                VStack(alignment: .leading, spacing: 2) {
                    Text("~/project").foregroundStyle(sample.directory)
                    HStack(spacing: 0) {
                        Text("❯ ").foregroundStyle(sample.prompt)
                        Text("git status").foregroundStyle(sample.foreground)
                    }
                }
                .font(sampleFont)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            } else {
                Text("Apply to preview custom colors")
                    .font(FlashTheme.font(11))
                    .foregroundStyle(FlashTheme.secondaryText)
            }
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
        .background(sample?.background ?? FlashTheme.field, in: RoundedRectangle(cornerRadius: FlashTheme.cornerRadius))
        .overlay {
            RoundedRectangle(cornerRadius: FlashTheme.cornerRadius)
                .strokeBorder(FlashTheme.border)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Terminal theme sample")
        .accessibilityIdentifier("settings.theme.sample")
    }
}

private struct FlashSettingsSearchField: View {
    let title: String
    let placeholder: String
    let identifier: String
    let suggestions: [String]
    @Binding var value: String
    let themePreview: ((String) -> FlashThemeSample?)?
    let sampleView: FlashSettingsSampleView?
    @State private var isPresented = false
    @State private var query = ""
    @State private var hoveredSuggestion: String?
    @State private var hoveredSample: FlashThemeSample?
    @FocusState private var isQueryFocused: Bool

    private var filteredSuggestions: [String] {
        query.isEmpty ? suggestions : suggestions.filter { $0.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        HStack(spacing: 12) {
            if let sampleView {
                Button(action: openPicker) { sampleView }
                    .buttonStyle(.plain)
                    .help("Browse terminal themes")
                    .accessibilityLabel("Preview Terminal Themes")
            }
            field.frame(width: sampleView == nil ? nil : 225)
        }
    }

    private func openPicker() {
        query = ""
        hoveredSuggestion = nil
        hoveredSample = themePreview?(value)
        isPresented = true
    }

    private var field: some View {
        HStack(spacing: 6) {
            TextField(placeholder, text: $value)
                .textFieldStyle(.plain)
                .accessibilityLabel(title)
                .accessibilityIdentifier(identifier)
            Button(action: openPicker) {
                Image(systemName: "chevron.down")
                    .font(FlashTheme.font(10, weight: .medium))
                    .frame(width: 16, height: 16)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(FlashTheme.secondaryText)
            .help("Browse \(title.lowercased()) choices")
            .accessibilityLabel("Browse \(title)")
            .accessibilityIdentifier("\(identifier).browse")
            .popover(isPresented: $isPresented, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Choose \(title.lowercased())").font(FlashTheme.font(13, weight: .medium))
                    TextField("Search…", text: $query)
                        .modifier(FlashSettingsFieldStyle())
                        .focused($isQueryFocused)
                        .onAppear { isQueryFocused = true }
                        .onChange(of: query) { _ in
                            hoveredSuggestion = filteredSuggestions.first
                            if let match = hoveredSuggestion { hoveredSample = themePreview?(match) }
                        }
                        .onSubmit {
                            if let match = hoveredSuggestion ?? filteredSuggestions.first {
                                value = match
                                isPresented = false
                            }
                        }
                        .accessibilityIdentifier("\(identifier).search")
                    if themePreview != nil && !filteredSuggestions.isEmpty {
                        FlashSettingsSampleView(sample: hoveredSample)
                    }
                    if filteredSuggestions.isEmpty {
                        Text("No matches. You can enter a custom value in the settings field.")
                            .foregroundStyle(FlashTheme.secondaryText)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 2) {
                                ForEach(filteredSuggestions, id: \.self) { suggestion in
                                    Button {
                                        value = suggestion
                                        isPresented = false
                                    } label: {
                                        HStack {
                                            Text(suggestion).lineLimit(1)
                                            Spacer()
                                            if themePreview == nil {
                                                Text("Aa 0").font(.custom(suggestion, size: 13)).accessibilityHidden(true)
                                            }
                                            if suggestion == value {
                                                Image(systemName: "checkmark").foregroundStyle(FlashTheme.accent)
                                            }
                                        }
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 6)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .contentShape(Rectangle())
                                        .background(
                                            hoveredSuggestion == suggestion ? FlashTheme.selection :
                                                (suggestion == value ? FlashTheme.hover : .clear),
                                            in: RoundedRectangle(cornerRadius: FlashTheme.cornerRadius)
                                        )
                                    }
                                    .buttonStyle(.plain)
                                    .onHover { hovering in
                                        guard hovering else { return }
                                        hoveredSuggestion = suggestion
                                        hoveredSample = themePreview?(suggestion)
                                    }
                                    .accessibilityIdentifier("\(identifier).option.\(suggestion)")
                                }
                            }
                            .id(query)
                        }
                    }
                }
                .padding(14)
                .frame(width: 308, height: 360)
                .font(FlashTheme.font(12))
                .foregroundStyle(FlashTheme.text)
                .background(FlashTheme.surface)
            }
        }
        .modifier(FlashSettingsFieldStyle())
    }
}

private struct FlashSettingsFieldStyle: ViewModifier {
    func body(content: Content) -> some View {
        content
            .textFieldStyle(.plain)
            .font(FlashTheme.font(12))
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(FlashTheme.surface, in: RoundedRectangle(cornerRadius: FlashTheme.cornerRadius))
            .overlay {
                RoundedRectangle(cornerRadius: FlashTheme.cornerRadius)
                    .strokeBorder(FlashTheme.border, lineWidth: 1)
            }
    }
}
