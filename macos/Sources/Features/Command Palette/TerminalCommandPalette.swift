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
        TerminalController.all.flatMap { controller -> [CommandOption] in
            guard let window = controller.window else { return [] }

            let color = (window as? TerminalWindow)?.tabColor
            let displayColor = color != TerminalTabColor.none ? color : nil

            let label = controller.sidebarLabel
            let usesSidebar = controller.usesSessionSidebarTitlebar
            return controller.surfaceTree.enumerated().map { index, surface in
                let terminalTitle = surface.title.isEmpty ? window.title : surface.title
                let displayTitle: String
                if usesSidebar {
                    displayTitle = label.title
                } else if let override = controller.titleOverride, !override.isEmpty {
                    displayTitle = override
                } else if !terminalTitle.isEmpty {
                    displayTitle = terminalTitle
                } else {
                    displayTitle = "Untitled"
                }
                let pwd = surface.pwd?.abbreviatedPath ?? (usesSidebar ? label.path?.abbreviatedPath : nil)
                let pane = controller.surfaceTree.isSplit ? "Pane \(index + 1)" : nil
                let subtitle = [pane, pwd].compactMap { $0 }.joined(separator: " · ")
                let details = [terminalTitle, usesSidebar ? label.toolName : nil, surface.pwd]
                    .compactMap { $0 }.joined(separator: " · ")

                return CommandOption(
                    title: "Focus: \(displayTitle)",
                    kind: .session,
                    subtitle: subtitle.isEmpty ? nil : subtitle,
                    description: details,
                    leadingIcon: "terminal",
                    leadingColor: displayColor?.displayColor.map { Color($0) },
                    badge: surface === surfaceView ? "Current" : nil,
                    sortKey: ObjectIdentifier(surface)
                ) { [weak surface] in
                    guard let surface else { return }
                    NotificationCenter.default.post(
                        name: Ghostty.Notification.ghosttyPresentTerminal,
                        object: surface
                    )
                }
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
