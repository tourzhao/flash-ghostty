import SwiftUI
import GhosttyKit

func sortedTerminalPaletteOptions(_ options: [CommandOption]) -> [CommandOption] {
    // Normalize once per title. Sort indices so the comparator never
    // recreates strings or moves entire options through the sort.
    let titles = options.map { $0.title.replacingOccurrences(of: ":", with: "\t") }
    return options.indices.sorted { lhs, rhs in
        let comparison = titles[lhs].localizedCaseInsensitiveCompare(titles[rhs])
        if comparison != .orderedSame {
            return comparison == .orderedAscending
        }
        if let lhsKey = options[lhs].sortKey, let rhsKey = options[rhs].sortKey {
            return lhsKey < rhsKey
        }
        return false
    }.map { options[$0] }
}

@MainActor
enum TerminalWaitingPaneNavigation {
    static func command(action: @escaping () -> Void) -> CommandOption {
        CommandOption(
            title: "Jump to Next Session Needing Input",
            description: "Focus the next waiting Claude Code or Codex pane that needs input.",
            aliases: ["waiting", "needs input"],
            leadingIcon: "text.cursor",
            action: action
        )
    }

    /// Walk once in display order and wrap. Include the starting pane last so
    /// clicking the only waiting pane also gives focus back to the terminal.
    nonisolated static func next<Pane: AnyObject>(
        after current: Pane?,
        in panes: [Pane],
        canPresent: (Pane) -> Bool = { _ in true },
        needsInput: (Pane) -> Bool
    ) -> Pane? {
        let start = panes.firstIndex { $0 === current }.map { $0 + 1 } ?? 0
        func eligible(_ pane: Pane) -> Bool { needsInput(pane) && canPresent(pane) }
        return panes[start...].first(where: eligible) ?? panes[..<start].first(where: eligible)
    }

    /// The sidebar must stay within the clicked session, even if its last
    /// prompt has just disappeared and another tab still needs input.
    @discardableResult
    static func focusNext(in controller: TerminalController) -> Bool {
        guard !controller.flashSessionTabCoordinator.isClosing else { return false }
        let current = controller.window?.isKeyWindow == true ? controller.focusedSurface : nil
        return focusNext(after: current, in: Array(controller.surfaceTree))
    }

    static func focusNext(after current: Ghostty.SurfaceView) {
        // Window stacking changes after each jump. Keep groups in stable order
        // and use the same tab order as the sidebar inside each workspace.
        let controllers = NSApp.windows.compactMap { $0.windowController as? BaseTerminalController }
            .sorted { ($0.window?.windowNumber ?? 0) < ($1.window?.windowNumber ?? 0) }
        var seen = Set<ObjectIdentifier>()
        var panes: [Ghostty.SurfaceView] = []
        for controller in controllers where !seen.contains(ObjectIdentifier(controller)) {
            let group: [BaseTerminalController]
            if let terminal = controller as? TerminalController, terminal.usesSessionSidebarTitlebar {
                group = terminal.sessionSidebarControllers
            } else {
                group = controller.window?.tabGroup?.windows.compactMap {
                    $0.windowController as? BaseTerminalController
                } ?? [controller]
            }
            for member in group where seen.insert(ObjectIdentifier(member)).inserted {
                if let terminal = member as? TerminalController, terminal.flashSessionTabCoordinator.isClosing {
                    continue
                }
                panes.append(contentsOf: member.surfaceTree)
            }
        }

        if !focusNext(after: current, in: panes) {
            NSSound.beep()
        }
    }

    private static func focusNext(after current: Ghostty.SurfaceView?, in panes: [Ghostty.SurfaceView]) -> Bool {
        // Resolve at invocation time. The user may leave the palette open
        // while a pane closes, changes tabs, or resumes work.
        let target = next(
            after: current, in: panes,
            canPresent: { BaseTerminalController.controller(owning: $0)?.canPresentPane == true },
            needsInput: { SessionAttentionCoordinator.shared.needsInput(surfaceID: $0.id) }
        )
        guard let target, let controller = BaseTerminalController.controller(owning: target) else { return false }
        return controller.presentSurfaceForNavigation(target, requiresInput: true)
    }
}

/// A tab title override names the whole session. Every other searchable field
/// belongs to the individual pane, including panes hidden by split zoom.
struct TerminalPalettePane {
    let titleOverride: String?
    let terminalTitle: String
    let pwd: String?
    let paneNumber: Int?
    let sidebarLabel: TerminalSessionSidebarLabel?

    init(
        titleOverride: String?,
        terminalTitle: String,
        pwd: String?,
        paneNumber: Int?,
        usesSidebar: Bool,
        tool: TerminalSessionTool?
    ) {
        self.titleOverride = TerminalSessionName.customName(titleOverride)
        self.terminalTitle = terminalTitle
        let path = pwd.flatMap { $0.isEmpty ? nil : $0 }
        self.pwd = path
        self.paneNumber = paneNumber
        self.sidebarLabel = usesSidebar ? TerminalSessionSidebarLabel(
            name: titleOverride, tool: tool ?? .detect(fromDynamicTitle: terminalTitle), instruction: nil,
            directory: path.map { URL(fileURLWithPath: $0, isDirectory: true) }
        ) : nil
    }

    func option(
        projectTitles: [String: String],
        color: Color? = nil,
        isCurrent: Bool = false,
        sortKey: ObjectIdentifier? = nil,
        action: @escaping () -> Void
    ) -> CommandOption {
        let title = sidebarLabel?.title(projectTitles: projectTitles) ?? titleOverride ??
            (terminalTitle.isEmpty ? "Untitled" : terminalTitle)
        let pane = paneNumber.map { "Pane \($0)" }
        let subtitle = [pane, pwd?.abbreviatedPath].compactMap { $0 }.joined(separator: " · ")
        let details = [terminalTitle, sidebarLabel?.toolName, pwd].compactMap { $0 }.joined(separator: " · ")
        return CommandOption(
            title: "Focus: \(title)", kind: .session, subtitle: subtitle.isEmpty ? nil : subtitle,
            description: details, leadingIcon: "terminal", leadingColor: color,
            badge: isCurrent ? "Current" : nil, sortKey: sortKey, action: action
        )
    }
}

struct TerminalCommandPaletteView: View {
    /// The surface that this command palette represents.
    let surfaceView: Ghostty.SurfaceView

    /// Set this to true to show the view, this will be set to false if any actions
    /// result in the view disappearing.
    @Binding var isPresented: Bool

    /// The configuration so we can lookup keyboard shortcuts.
    @ObservedObject var ghosttyConfig: Ghostty.Config

    /// The update view model for showing update commands.
    var updateViewModel: UpdateViewModel?

    /// The callback when an action is submitted.
    var onAction: ((String) -> Void)

    var body: some View {
        ZStack {
            if isPresented {
                GeometryReader { geometry in
                    VStack(spacing: 0) {
                        Spacer().frame(height: geometry.size.height * 0.05)

                        ResponderChainInjector(responder: surfaceView)
                            .frame(width: 0, height: 0)

                        CommandPaletteView(
                            isPresented: $isPresented,
                            options: commandOptions
                        )
                        .zIndex(1) // Ensure it's on top

                        Spacer()
                    }
                    .frame(width: geometry.size.width, height: geometry.size.height, alignment: .top)
                }
            }
        }
        .onChange(of: isPresented) { newValue in
            // When the command palette disappears we need to send focus back to the
            // surface view we were overlaid on top of. There's probably a better way
            // to handle the first responder state here but I don't know it.
            if !newValue {
                // Has to be on queue because onChange happens on a user-interactive
                // thread and Xcode is mad about this call on that.
                DispatchQueue.main.async {
                    guard let window = surfaceView.window,
                          window.isKeyWindow, window.attachedSheet == nil,
                          !isPresented else { return }
                    // A jump within this window can already have focused a
                    // different split by the time palette cleanup runs.
                    if window.firstResponder is Ghostty.SurfaceView { return }
                    window.makeFirstResponder(surfaceView)
                }
            }
        }
    }

    /// All commands available in the command palette, combining update and terminal options.
    private var commandOptions: [CommandOption] {
        var options: [CommandOption] = []
        // Updates always appear first
        options.append(contentsOf: updateOptions)

        // Sort the rest. We replace ":" with a character that sorts before space
        // so that "Foo:" sorts before "Foo Bar:". Use sortKey as a tie-breaker
        // for stable ordering when titles are equal.
        options.append(contentsOf: sortedTerminalPaletteOptions(jumpOptions + terminalOptions + workspaceOptions))
        return options
    }

    /// Actions for the current workspace, including controls outside the terminal keymap.
    private var workspaceOptions: [CommandOption] {
        var options = [
            TerminalWaitingPaneNavigation.command { [weak surfaceView] in
                guard let surfaceView else { return }
                TerminalWaitingPaneNavigation.focusNext(after: surfaceView)
            },
            CommandOption(
                title: "Open Settings",
                description: "Edit appearance, terminal and workspace preferences.",
                symbols: ghosttyConfig.keyboardShortcut(for: "open_config")?.keyList,
                leadingIcon: "gearshape"
            ) {
                (NSApp.delegate as? AppDelegate)?.showSettings()
            },
            CommandOption(
                title: "Copy Last Command",
                description: "Copy the most recent shell command.",
                leadingIcon: "terminal"
            ) {
                surfaceView.copyLastBlock(output: false)
            },
            CommandOption(
                title: "Copy Last Output",
                description: "Copy the most recent command’s output.",
                leadingIcon: "doc.on.doc"
            ) {
                surfaceView.copyLastBlock(output: true)
            },
        ]

        if let controller = surfaceView.window?.windowController as? TerminalController,
           controller.usesSessionSidebarTitlebar {
            options.append(CommandOption(
                title: controller.sessionSidebarIsVisible ? "Hide Session Sidebar" : "Show Session Sidebar",
                description: "Toggle the session list on the left.",
                symbols: ["⌃", "⌘", "S"],
                leadingIcon: "sidebar.left"
            ) { [weak controller] in
                controller?.toggleSessionSidebar(nil)
            })
            options.append(CommandOption(
                title: controller.fileBrowserIsVisible ? "Hide File Browser" : "Show File Browser",
                description: "Toggle the file sidebar for the working directory.",
                leadingIcon: "sidebar.right"
            ) { [weak controller] in
                controller?.toggleFileBrowser()
            })
        }

        let navigation = FlashSurfaceNavigationRegistry.shared.model(for: surfaceView)
        if navigation.canAddPin && navigation.presentation.isPinningAvailable {
            options.append(CommandOption(
                title: "Pin Current Position",
                description: "Mark the current position in terminal history.",
                leadingIcon: "pin"
            ) {
                navigation.addPin()
            })
        }
        for pin in navigation.pins where pin.isAvailable {
            options.append(CommandOption(
                title: "Go to Pin \(pin.number)",
                description: "Jump to this saved position in terminal history.",
                leadingIcon: "pin.fill"
            ) {
                guard navigation.pins.contains(where: { $0.bookmarkID == pin.bookmarkID }) else { return }
                navigation.scrollToPin(number: pin.number)
            })
        }
        return options
    }

    /// Commands for installing or canceling available updates.
    private var updateOptions: [CommandOption] {
        var options: [CommandOption] = []

        guard let updateViewModel else {
            return options
        }

        if updateViewModel.state.isInstallable {
            // We override the update available one only because we want to properly
            // convey it'll go all the way through.
            let title: String
            if case .updateAvailable = updateViewModel.state {
                title = "Update Ghostty and Restart"
            } else {
                title = updateViewModel.text
            }

            options.append(CommandOption(
                title: title,
                description: updateViewModel.description,
                leadingIcon: updateViewModel.iconName ?? "shippingbox.fill",
                badge: updateViewModel.badge,
                emphasis: true
            ) {
                (NSApp.delegate as? AppDelegate)?.updateController.viewModel.state.confirm()
            })
        }

        if updateViewModel.state.isCancellable {
            options.append(CommandOption(
                title: "Cancel or Skip Update",
                description: "Dismiss the current update process"
            ) {
                updateViewModel.state.cancel()
            })
        }

        return options
    }

    /// Custom commands from the command-palette-entry configuration.
    private var terminalOptions: [CommandOption] {
        guard let appDelegate = NSApp.delegate as? AppDelegate else { return [] }
        return appDelegate.ghostty.config.commandPaletteEntries
            .filter(\.isSupported)
            .map { c in
                let symbols = appDelegate.ghostty.config.keyboardShortcut(for: c.action)?.keyList
                return CommandOption(
                    title: c.title,
                    description: c.description,
                    symbols: symbols,
                    leadingIcon: Self.icon(for: c.actionKey)
                ) {
                    onAction(c.action)
                }
            }
    }

    private static func icon(for action: String) -> String? {
        switch action {
        case "new_window": return "macwindow.badge.plus"
        case "new_tab": return "plus.square"
        case "new_split", "goto_split", "equalize_splits": return "rectangle.split.2x1"
        case "toggle_split_zoom": return "arrow.up.left.and.arrow.down.right"
        case "open_config", "reload_config": return "gearshape"
        case "scroll_to_bottom": return "arrow.down.to.line"
        case "scroll_to_top": return "arrow.up.to.line"
        case "copy_to_clipboard": return "doc.on.doc"
        case "paste_from_clipboard": return "doc.on.clipboard"
        case "start_search": return "magnifyingglass"
        default: return nil
        }
    }

    /// Commands for jumping to other terminal surfaces.
    private var jumpOptions: [CommandOption] {
        struct Jump {
            let pane: TerminalPalettePane
            let surface: Ghostty.SurfaceView
            let color: Color?
        }
        var jumps: [Jump] = []
        for controller in TerminalController.all {
            guard let window = controller.window else { continue }
            let color = (window as? TerminalWindow)?.tabColor
            let displayColor = color != TerminalTabColor.none ? color : nil
            let usesSidebar = controller.usesSessionSidebarTitlebar
            let isSplit = controller.surfaceTree.isSplit
            for (index, surface) in controller.surfaceTree.enumerated() {
                let tool = controller.sessionMetadata.boundSurface === surface
                    ? controller.sessionTool
                    : SessionAttentionCoordinator.shared.tool(surfaceID: surface.id)
                let pane = TerminalPalettePane(
                    titleOverride: controller.titleOverride,
                    terminalTitle: surface.title.isEmpty && !isSplit ? window.title : surface.title,
                    pwd: surface.pwd,
                    paneNumber: isSplit ? index + 1 : nil,
                    usesSidebar: usesSidebar,
                    tool: tool
                )
                jumps.append(Jump(pane: pane, surface: surface, color: displayColor?.displayColor.map { Color($0) }))
            }
        }
        let titles = TerminalSessionSidebarLabel.projectTitles(for: jumps.compactMap(\.pane.sidebarLabel))
        return jumps.map { jump in
            let surface = jump.surface
            return jump.pane.option(
                projectTitles: titles, color: jump.color,
                isCurrent: surface === surfaceView, sortKey: ObjectIdentifier(surface)
            ) { [weak surface] in
                guard let surface else { return }
                NotificationCenter.default.post(name: Ghostty.Notification.ghosttyPresentTerminal, object: surface)
            }
        }
    }

}

/// This is done to ensure that the given view is in the responder chain.
private struct ResponderChainInjector: NSViewRepresentable {
    let responder: NSResponder

    func makeNSView(context: Context) -> NSView {
        let dummy = NSView()
        DispatchQueue.main.async {
            dummy.nextResponder = responder
        }
        return dummy
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}
