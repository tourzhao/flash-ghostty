import Combine
import Foundation
import GhosttyKit
import SwiftUI

/// FLASH-owned controls layered over a terminal surface.
///
/// Scrollbar notifications are observed here instead of publishing scrollbar
/// state from `SurfaceView`. This keeps frequent scroll updates from invalidating
/// the entire terminal SwiftUI hierarchy.
struct FlashSurfaceNavigationOverlay: View {
    let surfaceView: Ghostty.SurfaceView

    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @Environment(\.accessibilitySwitchControlEnabled) private var switchControlEnabled
    @ObservedObject private var navigationModel: FlashSurfaceNavigationModel
    @State private var isScrollToBottomHovered = false
    @State private var isNearPinControl = false
    @State private var isAddPinHovered = false
    @State private var hoveredPinNumber: Int?
    @State private var hoveredBlock: ghostty_command_block_s?
    @State private var hoveringActions = false

    init(surfaceView: Ghostty.SurfaceView) {
        self.surfaceView = surfaceView
        _navigationModel = ObservedObject(
            wrappedValue: FlashSurfaceNavigationRegistry.shared.model(
                for: surfaceView
            )
        )
    }

    var body: some View {
        ZStack {
            if let block = hoveredBlock, canShowActions {
                blockControls(block)
            }
            if navigationModel.presentation.isScrollToBottomEnabled {
                scrollToBottomControl
            }
            if showsAddPin || !navigationModel.pins.isEmpty {
                pinRail
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            updatePresentation(from: surfaceView.scrollbar)
        }
        .onReceive(scrollbarPublisher) { scrollbar in
            handleScrollbarUpdate(scrollbar)
            if hoveredBlock != nil { hoveredBlock = nil }
        }
        .onReceive(surfaceView.grid.$size.compactMap { $0 }) { gridSize in
            if navigationModel.updateGridSize(gridSize) { hoveredBlock = nil }
        }
        // Reuse the terminal's pointer tracking instead of placing a transparent
        // hit target over text. Only crossing the corner updates SwiftUI state.
        .onReceive(surfaceView.mouseLocationPublisher.combineLatest(surfaceView.$cursorVisible)) { point, visible in
            let near = visible && FlashSurfaceNavigationPolicy.isNearPinControl(point, in: surfaceView.bounds)
                && NSEvent.pressedMouseButtons == 0
            if near != isNearPinControl { isNearPinControl = near }
            if !visible && isAddPinHovered { isAddPinHovered = false }
        }
        .onReceive(surfaceView.mouseLocationPublisher
            .throttle(for: .milliseconds(60), scheduler: DispatchQueue.main, latest: true)
        ) { point in
            guard !hoveringActions else { return }
            guard let point, NSEvent.pressedMouseButtons == 0, canShowActions else {
                if hoveredBlock != nil { hoveredBlock = nil }
                return
            }
            // Keep the menu stable while moving across one block. Scrolling
            // and reflow invalidate the cached geometry above. The core
            // checks the identity again at the time of the action.
            let y = surfaceView.bounds.height - point.y
            if let current = hoveredBlock, y >= current.top, y < current.bottom { return }
            let next = surfaceView.surfaceModel?.commandBlock(at: y)
            if hoveredBlock != nil || next != nil { hoveredBlock = next }
        }
    }

    private var canShowActions: Bool {
        surfaceView.cursorVisible && !surfaceView.passwordInput && surfaceView.searchState == nil
    }

    private func blockControls(_ block: ghostty_command_block_s) -> some View {
        GeometryReader { proxy in
            let top = max(0, block.top)
            let height = max(0, min(block.bottom, proxy.size.height) - top)
            if height > 0 && proxy.size.width > 160 {
                RoundedRectangle(cornerRadius: FlashTheme.cornerRadius)
                    .strokeBorder(FlashTheme.selectionBorder)
                    .background(FlashTheme.accent.opacity(0.035))
                    .padding(.horizontal, 6)
                    .frame(height: height)
                    .offset(y: top)
                    .allowsHitTesting(false)

                Menu {
                    ForEach(FlashBlockPart.allCases, id: \.self) { part in
                        Button(part.title) {
                            surfaceView.copyBlock(block, part: part)
                        }
                    }
                    Divider()
                    Button("Pin Command") {
                        guard let model = surfaceView.surfaceModel else { return }
                        navigationModel.bindBookmarkSource(model)
                        if navigationModel.addPin(create: { model.pinBlock(block) }) == .unavailable {
                            NSSound.beep()
                        }
                        Ghostty.moveFocus(to: surfaceView)
                    }
                    .disabled(!navigationModel.canAddPin)
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 12, weight: .medium))
                        .frame(width: 26, height: 22)
                        .contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .foregroundStyle(FlashTheme.text)
                .background(FlashTheme.elevatedSurface, in: RoundedRectangle(cornerRadius: FlashTheme.cornerRadius))
                .position(x: proxy.size.width - 66, y: min(top + 14, max(12, proxy.size.height - 12)))
                .onHover { inside in
                    hoveringActions = inside
                    if !inside && !surfaceView.mouseOverSurface { hoveredBlock = nil }
                }
                .onDisappear { hoveringActions = false }
                .help("Copy or pin this command")
                .accessibilityLabel("Command Actions")
                .accessibilityIdentifier("terminal-surface.block-actions.\(surfaceView.id.uuidString)")
            }
        }
    }

    /// The model coalesces scrollbar samples into a one-shot display-frame
    /// drain. Keeping this publisher event-only avoids installing a periodic
    /// timer while the surface is idle.
    private var scrollbarPublisher:
        AnyPublisher<Ghostty.Action.Scrollbar, Never> {
        return NotificationCenter.default
            .publisher(for: .ghosttyDidUpdateScrollbar, object: surfaceView)
            .compactMap { notification in
                notification.userInfo?[
                    SwiftUI.Notification.Name.ScrollbarKey
                ] as? Ghostty.Action.Scrollbar
            }
            .receive(on: DispatchQueue.main)
            .eraseToAnyPublisher()
    }

    private var scrollToBottomControl: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)

            HStack(spacing: 0) {
                Spacer(minLength: 0)

                scrollToBottomButton
            }
        }
        .padding(.trailing, 12)
        .padding(.bottom, 12)
    }

    private var showsAddPin: Bool {
        isNearPinControl || isAddPinHovered || voiceOverEnabled ||
            switchControlEnabled || NSApplication.shared.isFullKeyboardAccessEnabled
    }

    private var pinRail: some View {
        HStack(alignment: .top, spacing: 0) {
            Spacer(minLength: 0)

            ViewThatFits(in: .vertical) {
                pinControls

                ScrollView(.vertical, showsIndicators: false) {
                    pinControls
                }
                .frame(width: 28)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        .padding(.trailing, 12)
        .padding(.top, 12)
        .padding(.bottom, navigationModel.presentation.isScrollToBottomEnabled ? 56 : 12)
    }

    private var pinControls: some View {
        VStack(spacing: 4) {
            if showsAddPin {
                addPinButton
            } else {
                // Keep saved pins stationary as the pointer approaches them.
                Spacer().frame(width: 28, height: 28)
            }

            ForEach(navigationModel.pins) { pin in
                pinButton(pin)
            }
        }
    }

    private var scrollToBottomButton: some View {
        Button(action: scrollToBottom) {
            Image(systemName: "arrow.down.to.line")
                .font(.system(size: 14, weight: .regular))
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(isScrollToBottomHovered ? FlashTheme.text : FlashTheme.secondaryText)
        .background(controlBackground(isHovered: isScrollToBottomHovered))
        .onHover { isScrollToBottomHovered = $0 }
        .onDisappear { isScrollToBottomHovered = false }
        .backport.pointerStyle(.link)
        .help("Scroll to Bottom")
        .accessibilityIdentifier(
            "terminal-surface.scroll-to-bottom.\(surfaceView.id.uuidString)"
        )
        .accessibilityLabel("Scroll to Bottom")
        .accessibilityHint("Moves to the newest terminal output.")
    }

    private var addPinButton: some View {
        Button(action: addPin) {
            Image(systemName: "pin")
                .font(.system(size: 13))
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(isAddPinHovered ? FlashTheme.text : FlashTheme.secondaryText)
        .background(controlBackground(isHovered: isAddPinHovered))
        .disabled(!isPinningAvailable || !navigationModel.canAddPin)
        .opacity(isPinningAvailable && navigationModel.canAddPin ? 1 : 0.48)
        .onHover { isAddPinHovered = $0 }
        .onDisappear { isAddPinHovered = false }
        .backport.pointerStyle(.link)
        .help(addPinHelp)
        .accessibilityIdentifier(
            "terminal-surface.add-pin.\(surfaceView.id.uuidString)"
        )
        .accessibilityLabel("Add Pin")
        .accessibilityHint(addPinHelp)
    }

    private func pinButton(_ pin: FlashSurfacePin) -> some View {
        let isHovered = hoveredPinNumber == pin.number

        return Button {
            scroll(to: pin)
        } label: {
            HStack(spacing: 3) {
                Image(systemName: "pin.fill")
                    .font(.system(size: 11, weight: .regular))

                Text(verbatim: "\(pin.number)")
                    .font(FlashTheme.font(11, weight: .medium))
            }
            .frame(width: 28, height: 24)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(isHovered ? FlashTheme.text : FlashTheme.secondaryText)
        .background(controlBackground(isHovered: isHovered))
        .opacity(pin.isAvailable ? 1 : 0.48)
        .onHover { hovering in
            hoveredPinNumber = hovering ? pin.number : nil
        }
        .backport.pointerStyle(.link)
        .help(pin.isAvailable
              ? "Go to Pin \(pin.number) · Right-click to remove"
              : "Pin \(pin.number) is on the other terminal screen · Right-click to remove")
        .contextMenu {
            Button("Remove Pin \(pin.number)", role: .destructive) {
                navigationModel.removePin(number: pin.number)
            }
        }
        .accessibilityIdentifier(
            "terminal-surface.pin.\(surfaceView.id.uuidString).\(pin.number)"
        )
        .accessibilityLabel("Pin \(pin.number)")
        .accessibilityHint(pin.isAvailable
                           ? "Moves to this saved terminal position."
                           : "Available when its terminal screen is active.")
        .accessibilityAction(named: Text("Remove Pin")) {
            navigationModel.removePin(number: pin.number)
        }
    }

    private func controlBackground(isHovered: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: FlashTheme.cornerRadius)
        return shape
            .fill(isHovered ? FlashTheme.selection : FlashTheme.surface.opacity(0.92))
            .overlay {
                shape.strokeBorder(isHovered ? FlashTheme.selectionBorder : FlashTheme.border, lineWidth: 1)
            }
    }

    private func scrollToBottom() {
        // Scrolling is queued; subsequent scrollbar notifications confirm
        // arrival at the bottom. Refresh current state without guessing it.
        if surfaceView.surfaceModel?.perform(
            action: FlashSurfaceNavigationAction.scrollToBottom.bindingAction
        ) == true, let snapshot = currentCoreNavigationSnapshot() {
            navigationModel.setSnapshot(snapshot)
        }
        Ghostty.moveFocus(to: surfaceView)
    }

    private func addPin() {
        defer { Ghostty.moveFocus(to: surfaceView) }
        navigationModel.bindBookmarkSource(surfaceView.surfaceModel)
        _ = navigationModel.addPin()
        if let snapshot = currentCoreNavigationSnapshot() {
            navigationModel.setSnapshot(snapshot)
        }
    }

    private func scroll(to pin: FlashSurfacePin) {
        defer { Ghostty.moveFocus(to: surfaceView) }
        if navigationModel.scrollToPin(number: pin.number),
           let snapshot = currentCoreNavigationSnapshot() {
            navigationModel.setSnapshot(snapshot)
        }
    }

    private var addPinHelp: String {
        if !isPinningAvailable {
            return "Terminal Position Unavailable"
        }
        if !navigationModel.canAddPin {
            return "Maximum of 5 Pins Reached"
        }
        return "Pin Current Position"
    }

    private func updatePresentation(from scrollbar: Ghostty.Action.Scrollbar?) {
        navigationModel.bindBookmarkSource(surfaceView.surfaceModel)
        if let snapshot = currentCoreNavigationSnapshot() {
            navigationModel.setSnapshot(snapshot)
            return
        }
        guard let scrollbar else {
            navigationModel.setSnapshot(.empty)
            return
        }
        navigationModel.setSnapshot(snapshot(from: scrollbar))
    }

    private var isPinningAvailable: Bool {
        navigationModel.presentation.isPinningAvailable
    }

    private func handleScrollbarUpdate(_ scrollbar: Ghostty.Action.Scrollbar) {
        navigationModel.enqueue(snapshot(from: scrollbar))
    }

    private func snapshot(
        from scrollbar: Ghostty.Action.Scrollbar
    ) -> FlashSurfaceNavigationSnapshot {
        FlashSurfaceNavigationSnapshot(
            history: FlashSurfaceHistoryShape(
                total: scrollbar.total,
                length: scrollbar.len
            ),
            offset: scrollbar.offset
        )
    }

    private func currentCoreNavigationSnapshot()
        -> FlashSurfaceNavigationSnapshot? {
        guard let scrollbar = surfaceView.surfaceModel?.scrollbarSnapshot() else {
            return nil
        }
        return FlashSurfaceNavigationSnapshot(
            history: historyShape(from: scrollbar),
            offset: scrollbar.offset
        )
    }

    private func historyShape(
        from scrollbar: Ghostty.Surface.ScrollbarSnapshot
    ) -> FlashSurfaceHistoryShape {
        FlashSurfaceHistoryShape(
            total: scrollbar.total,
            length: scrollbar.len
        )
    }
}

extension Ghostty.SurfaceView {
    func copyLastBlock(output: Bool) {
        copyBlock(nil, part: output ? .output : .command)
    }

    func copyBlock(_ target: ghostty_command_block_s?, part: FlashBlockPart) {
        // Never touch the pasteboard when there is no matching completed
        // command, when the output is empty or when the screen has changed.
        guard !passwordInput else { return }
        guard let text = surfaceModel?.blockText(target, part: part) else {
            let message = part == .output ? "No output available to copy" : "No completed command available"
            NotificationCenter.default.post(
                name: .flashBlockCopyFailed, object: self, userInfo: ["message": message]
            )
            return
        }
        let board = NSPasteboard.general
        board.clearContents()
        if board.setString(text, forType: .string) {
            NotificationCenter.default.post(name: .flashTerminalSelectionCopied, object: self)
        }
    }
}
