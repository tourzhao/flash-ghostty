import GhosttyKit

extension Ghostty {
    /// Represents a single surface within Ghostty.
    ///
    /// NOTE(mitchellh): This is a work-in-progress class as part of a general refactor
    /// of our Ghostty data model. At the time of writing there's still a ton of surface
    /// functionality that is not encapsulated in this class. It is planned to migrate that
    /// all over.
    ///
    /// Wraps a `ghostty_surface_t`
    final class Surface: Sendable {
        /// A coherent, renderer-locked sample used by history bookmarks.
        /// Normal scrollbar presentation must use the geometry already
        /// carried by `ghostty_action_scrollbar_s` instead of calling this.
        struct ScrollbarSnapshot: Equatable, Sendable {
            let total: UInt64
            let offset: UInt64
            let len: UInt64
            let contentGeneration: UInt64
            let screenIdentity: UInt64

            fileprivate init(c: ghostty_surface_scrollbar_s) {
                total = c.total
                offset = c.offset
                len = c.len
                contentGeneration = c.content_generation
                screenIdentity = c.screen_identity
            }
        }

        /// A surface is sendable because it is just a reference type. Using the surface in parameters
        /// may be unsafe but the value itself is safe to send across threads.
        nonisolated(unsafe) private let surface: ghostty_surface_t

        /// Read the underlying C value for this surface. This is unsafe because the value will be
        /// freed when the Surface class is deinitialized.
        var unsafeCValue: ghostty_surface_t {
            surface
        }

        /// Initialize from the C structure.
        init(cSurface: ghostty_surface_t) {
            self.surface = cSurface
        }

        deinit {
            guard !Thread.isMainThread else {
                // The surface remains registered with the app and holds unretained
                // userdata until it is freed. When already on the main thread, free
                // it synchronously so teardown completes before we disappear.
                ghostty_surface_free(surface)
                return
            }
            // deinit is not guaranteed to happen on the main actor and our API
            // calls into libghostty must happen there so we capture the surface
            // value so we don't capture `self` and then we detach it in a task.
            // We can't wait for the task to succeed so this will happen sometime
            // but that's okay.
            let surface = self.surface
            Task.detached { @MainActor in
                ghostty_surface_free(surface)
            }
        }

        /// Send text to the terminal using paste semantics. This doesn't send key events, so keyboard
        /// shortcuts and other encodings do not take effect. Bracketed paste framing is applied when
        /// the terminal has enabled it.
        @MainActor
        func sendText(_ text: String) {
            let len = text.utf8CString.count
            if len == 0 { return }

            text.withCString { ptr in
                // len includes the null terminator so we do len - 1
                ghostty_surface_text(surface, ptr, UInt(len - 1))
            }
        }

        /// Queue a single bracketed paste without pressing Return. Keep the
        /// draft on failure so it cannot be lost or sent as raw input.
        @MainActor
        func insertPrompt(_ text: String) -> Bool {
            text.withCString { ptr in
                ghostty_surface_insert_prompt(surface, ptr, UInt(text.utf8.count))
            }
        }

        /// Returns the modifiers that participate in text translation for key
        /// events on this surface. This honors configuration such as
        /// `macos-option-as-alt`, which may exclude option from translation.
        ///
        /// - Parameter mods: The full set of modifiers for the key event.
        /// - Returns: The subset of `mods` to use for keyboard layout translation.
        @MainActor
        func keyTranslationMods(_ mods: Input.Mods) -> Input.Mods {
            Input.Mods(cMods: ghostty_surface_key_translation_mods(surface, mods.cMods))
        }

        /// Send a key event to the terminal.
        ///
        /// This sends the full key event including modifiers, action type, and text to the terminal.
        /// Unlike `sendText`, this method processes keyboard shortcuts, key bindings, and terminal
        /// encoding based on the complete key event information.
        ///
        /// - Parameter event: The key event to send to the terminal
        @MainActor
        func sendKeyEvent(_ event: Input.KeyEvent) {
            event.withCValue { cEvent in
                ghostty_surface_key(surface, cEvent)
            }
        }

        /// Check if a key event matches a keybinding.
        ///
        /// This checks whether the given key event would trigger a keybinding in the terminal.
        /// If it matches, returns the binding flags indicating properties of the matched binding.
        ///
        /// - Parameter event: The key event to check
        /// - Returns: The binding flags if a binding matches, or nil if no binding matches
        @MainActor
        func keyIsBinding(_ event: ghostty_input_key_s) -> Input.BindingFlags? {
            var flags = ghostty_binding_flags_e(0)
            guard ghostty_surface_key_is_binding(surface, event, &flags) else { return nil }
            return Input.BindingFlags(cFlags: flags)
        }

        /// See `keyIsBinding(_ event: ghostty_input_key_s)`.
        @MainActor
        func keyIsBinding(_ event: Input.KeyEvent) -> Input.BindingFlags? {
            event.withCValue { keyIsBinding($0) }
        }

        /// Whether the terminal has captured mouse input.
        ///
        /// When the mouse is captured, the terminal application is receiving mouse events
        /// directly rather than the host system handling them. This typically occurs when
        /// a terminal application enables mouse reporting mode.
        @MainActor
        var mouseCaptured: Bool {
            ghostty_surface_mouse_captured(surface)
        }

        /// The PID of the foreground process group attached to the PTY.
        @MainActor
        var foregroundPID: Int? {
            let pid = ghostty_surface_foreground_pid(surface)
            guard pid != 0 else { return nil }
            return Int(exactly: pid)
        }

        /// The PTY device name for this surface.
        @MainActor
        var ttyName: String? {
            let ttyName = AllocatedString(ghostty_surface_tty_name(surface)).string
            return ttyName.isEmpty ? nil : ttyName
        }

        /// Send a mouse button event to the terminal.
        ///
        /// This sends a complete mouse button event including the button state (press/release),
        /// which button was pressed, and any modifier keys that were held during the event.
        /// The terminal processes this event according to its mouse handling configuration.
        ///
        /// - Parameter event: The mouse button event to send to the terminal
        @MainActor
        func sendMouseButton(_ event: Input.MouseButtonEvent) {
            ghostty_surface_mouse_button(
                surface,
                event.action.cMouseState,
                event.button.cMouseButton,
                event.mods.cMods)
        }

        /// Send a mouse position event to the terminal.
        ///
        /// This reports the current mouse position to the terminal, which may be used
        /// for mouse tracking, hover effects, or other position-dependent features.
        /// The terminal will only receive these events if mouse reporting is enabled.
        ///
        /// - Parameter event: The mouse position event to send to the terminal
        @MainActor
        func sendMousePos(_ event: Input.MousePosEvent) {
            ghostty_surface_mouse_pos(
                surface,
                event.x,
                event.y,
                event.mods.cMods)
        }

        /// Send a mouse scroll event to the terminal.
        ///
        /// This sends scroll wheel input to the terminal with delta values for both
        /// horizontal and vertical scrolling, along with precision and momentum information.
        /// The terminal processes this according to its scroll handling configuration.
        ///
        /// - Parameter event: The mouse scroll event to send to the terminal
        @MainActor
        func sendMouseScroll(_ event: Input.MouseScrollEvent) {
            ghostty_surface_mouse_scroll(
                surface,
                event.x,
                event.y,
                event.mods.cScrollMods)
        }

        /// Perform a keybinding action.
        ///
        /// The action can be any valid keybind parameter. e.g. `keybind = goto_tab:4`
        /// you can perform `goto_tab:4` with this.
        ///
        /// Returns true if the action was performed. Invalid actions return false.
        @MainActor
        func perform(action: String) -> Bool {
            let len = action.utf8CString.count
            if len == 0 { return false }
            return action.withCString { cString in
                ghostty_surface_binding_action(surface, cString, UInt(len - 1))
            }
        }

        /// Read geometry and history identity atomically for Pin creation or
        /// active-bookmark validation. This enters the renderer mutex and is
        /// intentionally absent from the ordinary pinless scrollbar path.
        @MainActor
        func scrollbarSnapshot() -> ScrollbarSnapshot {
            ScrollbarSnapshot(c: ghostty_surface_scrollbar(surface))
        }

        @MainActor
        func commandBlock(at y: Double) -> ghostty_command_block_s? {
            var block = ghostty_command_block_s()
            guard ghostty_surface_command_block(surface, y, &block) else { return nil }
            return block
        }

        @MainActor
        func pinBlock(_ target: ghostty_command_block_s) -> UInt64 {
            var block = target
            return ghostty_surface_bookmark_block(surface, &block)
        }

        @MainActor
        func blockText(_ target: ghostty_command_block_s?, part: FlashBlockPart) -> String? {
            var command = ghostty_string_s()
            var output = ghostty_string_s()
            func read(_ block: UnsafePointer<ghostty_command_block_s>?) -> Bool {
                if part == .command {
                    return ghostty_surface_read_block(surface, block, &command, nil)
                }
                return ghostty_surface_read_block(surface, block, &command, &output)
            }
            if var block = target {
                guard read(&block) else { return nil }
            } else {
                guard read(nil) else { return nil }
            }
            return part.text(command: AllocatedString(command).string, output: AllocatedString(output).string)
        }

        /// Scroll to a saved history row only if pruning, reflow, and active
        /// screen identity still match the snapshot that created the pin.
        @MainActor
        func scrollToHistoryRow(
            _ row: UInt64,
            contentGeneration: UInt64,
            screenIdentity: UInt64
        ) -> Bool {
            ghostty_surface_scroll_to_row_if_history_matches(
                surface,
                row,
                contentGeneration,
                screenIdentity
            )
        }
    }
}

extension Ghostty.Surface: FlashSurfaceBookmarkSource {
    /// The core owns the tracked position and releases it when this surface
    /// closes. UI consumers hold only this opaque ID and a weak Surface.
    @MainActor
    func createBookmark() -> UInt64 {
        ghostty_surface_bookmark_create(surface)
    }

    @MainActor
    func resolveBookmark(_ bookmarkID: UInt64) -> FlashSurfaceBookmarkResolution {
        var row: UInt64 = 0
        switch ghostty_surface_bookmark_resolve(surface, bookmarkID, &row) {
        case GHOSTTY_SURFACE_BOOKMARK_VALID:
            return .valid(row: row)
        case GHOSTTY_SURFACE_BOOKMARK_INACTIVE:
            return .inactive
        default:
            return .invalid
        }
    }

    @MainActor
    func refreshBookmarks(
        _ pins: [FlashSurfacePin],
        update: (FlashSurfacePin, FlashSurfaceBookmarkStatus) -> Void
    ) {
        guard !pins.isEmpty else { return }
        withUnsafeTemporaryAllocation(of: ghostty_surface_bookmark_status_s.self, capacity: pins.count) { statuses in
            statuses.initialize(repeating: .init())
            defer { statuses.deinitialize() }
            for (index, pin) in pins.enumerated() {
                statuses[index].id = pin.bookmarkID
            }
            ghostty_surface_bookmark_refresh(surface, statuses.baseAddress, statuses.count)
            for (index, pin) in pins.enumerated() {
                switch statuses[index].state {
                case GHOSTTY_SURFACE_BOOKMARK_VALID: update(pin, .valid)
                case GHOSTTY_SURFACE_BOOKMARK_INACTIVE: update(pin, .inactive)
                default: update(pin, .invalid)
                }
            }
        }
    }

    @MainActor
    func scrollToBookmark(_ bookmarkID: UInt64) -> Bool {
        ghostty_surface_bookmark_scroll(surface, bookmarkID)
    }

    @MainActor
    func releaseBookmark(_ bookmarkID: UInt64) {
        ghostty_surface_bookmark_release(surface, bookmarkID)
    }
}
