import SwiftUI

/// Where the window's close, minimize and zoom buttons sit, in the coordinates of the bar that holds them. Nil
/// when they don't overlap the content.
///
/// The top bar and the pane title bar that stands in for it share this. Both start at the same corner of the
/// window, so the one that appears next leaves the right room from its first frame, before it has measured the
/// buttons for itself.
@MainActor
@Observable
final class PaneWindowControls {
    var frame: CGRect?
}

extension View {

    /// Calls `action` when a click lands anywhere inside the view, whatever the content does with the click.
    /// Used to focus a pane.
    ///
    /// - Parameter covered: Parts of the view that something else is drawn over, in the view's own coordinates.
    ///   A click there belongs to what is on top.
    @ViewBuilder
    func onPaneClick(isEnabled: Bool, covered: [CGRect] = [], perform action: @escaping () -> Void) -> some View {
        #if os(macOS)
        background {
            PaneClickMonitor(isEnabled: isEnabled, covered: covered, action: action)
        }
        #else
        simultaneousGesture(TapGesture().onEnded { if isEnabled { action() } })
        #endif
    }

    /// Reports the frame of the window's close, minimize and zoom buttons in this view's coordinates. Reports nil
    /// when the buttons don't overlap the content, as in full screen or on iOS.
    ///
    /// With a `leadingInset`, the buttons are first moved onto this view: centered on it vertically, and starting
    /// that far in from its leading edge.
    ///
    /// Only one view in a window should do this at a time. While disabled, nothing is moved or reported.
    @ViewBuilder
    func onWindowControlsChange(
        isEnabled: Bool = true, leadingInset: CGFloat? = nil, perform action: @escaping (CGRect?) -> Void
    ) -> some View {
        #if os(macOS)
        background {
            if isEnabled {
                WindowControlsReader(leadingInset: leadingInset, onChange: action)
            }
        }
        #else
        self
        #endif
    }

    /// Stops a drag that starts on this view from moving the window, so content in the title bar can be dragged
    /// itself.
    @ViewBuilder
    func blocksWindowDrag(isEnabled: Bool = true) -> some View {
        #if os(macOS)
        background {
            if isEnabled {
                PaneWindowDragBlocker()
            }
        }
        #else
        self
        #endif
    }

    /// Lets a drag that starts on the bare parts of this view move the window, as a title bar does. Controls
    /// drawn over it keep their own clicks.
    @ViewBuilder
    func movesWindow(isEnabled: Bool = true) -> some View {
        #if os(macOS)
        background {
            if isEnabled {
                Color.clear
                    .contentShape(Rectangle())
                    .gesture(WindowDragGesture())
                    // A window in the background can be moved without a first click to bring it forward.
                    .allowsWindowActivationEvents(true)
            }
        }
        #else
        self
        #endif
    }

    /// Keeps keyboard focus on the text field this is attached to for as long as the field is in the window.
    ///
    /// The field takes focus when it appears, and takes it back whenever focus moves to anything but another
    /// field being edited. `@FocusState` alone asks once and can't tell when focus has since gone elsewhere.
    @ViewBuilder
    func holdsKeyboardFocus(isEnabled: Bool = true) -> some View {
        #if os(macOS)
        background {
            if isEnabled {
                PaneFocusHolder()
            }
        }
        #else
        self
        #endif
    }
}

/// The window background that shows in the gutters: a solid color, or a blur of what is behind the window.
struct PaneBackdrop: View {
    let isFrosted: Bool

    var body: some View {
        #if os(macOS)
        if isFrosted {
            PaneFrostedBackground()
        } else {
            Color.paneGutter
        }
        #else
        Color.paneGutter
        #endif
    }
}

#if os(macOS)
import AppKit

/// Blurs whatever is behind the window. SwiftUI's materials only blur what is inside it.
///
/// The system dims the effect while the window is in the background, and replaces it with a solid color when
/// Reduce Transparency is on.
private struct PaneFrostedBackground: NSViewRepresentable {

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .sidebar
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

/// Makes the window immovable for as long as the pointer is over this view.
///
/// The system moves a window by its title bar on its own, before the app is told about the mouse down, so a
/// gesture there never gets the chance to claim a drag. The window has to be told ahead of the press, which is
/// why this follows the pointer rather than the click.
private struct PaneWindowDragBlocker: NSViewRepresentable {

    func makeNSView(context: Context) -> BlockerView {
        BlockerView()
    }

    func updateNSView(_ view: BlockerView, context: Context) {}

    static func dismantleNSView(_ view: BlockerView, coordinator: ()) {
        view.release()
    }

    final class BlockerView: NSView {
        private var tracking: NSTrackingArea?
        /// The window this view is holding still.
        private weak var held: NSWindow?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil, tracking == nil else { return }
            // Always active, so a window in the background is held still before the click that brings it forward.
            // The area follows the view's visible bounds by itself.
            let area = NSTrackingArea(
                rect: .zero, options: [.mouseEnteredAndExited, .enabledDuringMouseDrag, .activeAlways, .inVisibleRect],
                owner: self
            )
            addTrackingArea(area)
            tracking = area
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            // No event arrives when the view appears or grows under a pointer that is already there.
            if let window, bounds.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil)) {
                hold()
            } else {
                release()
            }
        }

        override func mouseEntered(with event: NSEvent) {
            hold()
        }

        override func mouseExited(with event: NSEvent) {
            release()
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            release()
            super.viewWillMove(toWindow: newWindow)
        }

        private func hold() {
            guard held == nil, let window, window.isMovable else { return }
            window.isMovable = false
            held = window
        }

        func release() {
            held?.isMovable = true
            held = nil
        }
    }
}

/// Sits behind a text field and makes that field the window's first responder: once when it appears, and again
/// whenever the first responder changes to something that isn't a field being edited.
///
/// It only takes focus back while its window is the key window. Windows share the editor that a text field
/// types into, so a field in one window loses focus when a field in another starts editing. Two windows that
/// each took it back would pass it between them without end. A window that lost focus that way takes it back
/// when it next becomes key.
private struct PaneFocusHolder: NSViewRepresentable {

    func makeNSView(context: Context) -> HolderView {
        HolderView()
    }

    func updateNSView(_ view: HolderView, context: Context) {}

    final class HolderView: NSView {
        private var observation: NSKeyValueObservation?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observation = window?.observe(\.firstResponder) { [weak self] _, _ in
                // Focus passes through the window on its way from one view to another, so look once it settles.
                RunLoop.main.perform {
                    MainActor.assumeIsolated { self?.claim(force: false) }
                }
            }
            NotificationCenter.default.removeObserver(self, name: NSWindow.didBecomeKeyNotification, object: nil)
            if let window {
                NotificationCenter.default.addObserver(
                    self, selector: #selector(windowDidBecomeKey), name: NSWindow.didBecomeKeyNotification, object: window
                )
                claimOnAppear(attempts: 5)
            }
        }

        @objc private func windowDidBecomeKey(_ notification: Notification) {
            // The click that brings the window forward may be about to move focus, so look once it has.
            RunLoop.main.perform { [weak self] in
                MainActor.assumeIsolated { self?.claim(force: false) }
            }
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        /// The field may not be laid out on the first pass, so this tries again until it is found.
        private func claimOnAppear(attempts: Int) {
            RunLoop.main.perform { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.window != nil, attempts > 0 else { return }
                    if self.field == nil {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                            self?.claimOnAppear(attempts: attempts - 1)
                        }
                    } else {
                        self.claim(force: true)
                    }
                }
            }
        }

        /// Focuses the field. Unless forced, a field being edited elsewhere keeps the focus it has, so renaming
        /// a tab works while the field is on screen, and a window that isn't key leaves focus where it is.
        private func claim(force: Bool) {
            guard let window, let field, field.currentEditor() == nil else { return }
            if !force {
                guard window.isKeyWindow else { return }
                if let text = window.firstResponder as? NSTextView, text.isEditable { return }
            }
            guard window.makeFirstResponder(field) else { return }
            // Taking focus selects the text. Put the insertion point at the end so typing adds to it.
            field.currentEditor()?.selectedRange = NSRange(location: (field.stringValue as NSString).length, length: 0)
        }

        /// The text field drawn over this view.
        private var field: NSTextField? { paneTextField }
    }
}

extension NSView {

    /// The text field drawn over this view, for a view that sits behind one to look after its keyboard focus.
    var paneTextField: NSTextField? {
        guard let window, let root = window.contentView else { return nil }
        let frame = convert(bounds, to: nil)
        guard !frame.isEmpty else { return nil }

        func find(in view: NSView) -> NSTextField? {
            if let field = view as? NSTextField, field.isEditable {
                let center = field.convert(field.bounds, to: nil)
                return frame.contains(NSPoint(x: center.midX, y: center.midY)) ? field : nil
            }
            for subview in view.subviews {
                if let found = find(in: subview) { return found }
            }
            return nil
        }
        return find(in: root)
    }
}

/// Watches for mouse downs inside its bounds. A gesture would miss clicks that AppKit content such as a text
/// view or web view handles itself, so this listens at the event level instead.
private struct PaneClickMonitor: NSViewRepresentable {
    var isEnabled: Bool
    var covered: [CGRect] = []
    var action: () -> Void

    func makeNSView(context: Context) -> MonitorView {
        let view = MonitorView()
        view.isEnabled = isEnabled
        view.covered = covered
        view.action = action
        return view
    }

    func updateNSView(_ view: MonitorView, context: Context) {
        view.isEnabled = isEnabled
        view.covered = covered
        view.action = action
    }

    final class MonitorView: NSView {
        var isEnabled = true
        /// Measured from the view's top leading corner, as SwiftUI does.
        var covered: [CGRect] = []
        var action: (() -> Void)?

        override var isFlipped: Bool { true }
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
                self?.handle(event)
                return event
            }
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        private func handle(_ event: NSEvent) {
            guard isEnabled, event.window === window else { return }
            let point = convert(event.locationInWindow, from: nil)
            if bounds.contains(point), !covered.contains(where: { $0.contains(point) }) {
                action?()
            }
        }
    }
}

private struct WindowControlsReader: NSViewRepresentable {
    var leadingInset: CGFloat?
    var onChange: (CGRect?) -> Void

    func makeNSView(context: Context) -> ReaderView {
        let view = ReaderView()
        view.leadingInset = leadingInset
        view.onChange = onChange
        return view
    }

    func updateNSView(_ view: ReaderView, context: Context) {
        view.onChange = onChange
        if view.leadingInset != leadingInset {
            view.leadingInset = leadingInset
            view.scheduleUpdate()
        }
    }

    static func dismantleNSView(_ view: ReaderView, coordinator: ()) {
        view.retire()
    }

    final class ReaderView: NSView {
        var leadingInset: CGFloat?
        var onChange: ((CGRect?) -> Void)?
        private var observers: [NSObjectProtocol] = []
        private var reported: CGRect?
        private var hasReported = false
        private var isUpdating = false
        /// True once this view has given up the buttons: SwiftUI has let go of it, or another reader has come
        /// into the window. A view on its way out stays in the window a little longer, and would otherwise move
        /// the buttons back from wherever its successor puts them.
        private var isRetired = false
        /// The distance from one button's leading edge to the next.
        private var spacing: CGFloat?

        private static let didClaim = Notification.Name("PaneKit.WindowControlsReader.didClaim")
        private nonisolated static let claimant = "claimant"

        func retire() {
            isRetired = true
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            guard let window, !isRetired else { return }

            // The newest reader in a window has the buttons. Any other gives them up.
            NotificationCenter.default.post(name: Self.didClaim, object: window, userInfo: [Self.claimant: self])
            let center = NotificationCenter.default
            let claim = center.addObserver(forName: Self.didClaim, object: window, queue: nil) { [weak self] note in
                let claimant = note.userInfo?[Self.claimant] as? ReaderView
                MainActor.assumeIsolated {
                    if let self, claimant !== self { self.retire() }
                }
            }
            observers.append(claim)

            let names = [
                NSWindow.didEnterFullScreenNotification,
                NSWindow.didExitFullScreenNotification,
                NSWindow.didResizeNotification,
            ]
            for name in names {
                observe(name, object: window)
            }
            // AppKit puts the buttons back whenever it lays out the title bar, so watch them and move them again.
            for button in buttons(in: window) {
                button.postsFrameChangedNotifications = true
                observe(NSView.frameDidChangeNotification, object: button)
            }
            scheduleUpdate()
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func setFrameOrigin(_ newOrigin: NSPoint) {
            super.setFrameOrigin(newOrigin)
            scheduleUpdate()
        }

        override func setFrameSize(_ newSize: NSSize) {
            super.setFrameSize(newSize)
            scheduleUpdate()
        }

        /// Updates on the next turn of the run loop: the buttons may not be in place yet, and this can be called
        /// in the middle of a view update.
        func scheduleUpdate() {
            RunLoop.main.perform { [weak self] in
                MainActor.assumeIsolated { self?.update() }
            }
        }

        private func observe(_ name: Notification.Name, object: AnyObject) {
            let observer = NotificationCenter.default.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.update() }
            }
            observers.append(observer)
        }

        private func update() {
            guard !isUpdating, !isRetired else { return }
            isUpdating = true
            defer { isUpdating = false }

            // Where the buttons were just put, or failing that where they are. Reading them back after moving
            // them isn't reliable: making room can prompt AppKit to lay the title bar out again on the spot.
            let frame = (position() ?? measure()).flatMap(local)
            guard !hasReported || frame != reported else { return }
            hasReported = true
            reported = frame
            onChange?(frame)
        }

        private func buttons(in window: NSWindow) -> [NSButton] {
            let kinds: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
            return kinds
                .compactMap { window.standardWindowButton($0) }
                .filter { !$0.isHidden && $0.window === window }
        }

        /// Whether the buttons sit over the content, which is when they can be moved and need room made for them.
        private func overlapsContent(_ window: NSWindow) -> Bool {
            window.styleMask.contains(.fullSizeContentView) && !window.styleMask.contains(.fullScreen)
        }

        /// This view's frame in window coordinates. It is worked out from the top of the content view, because
        /// partway through a resize the window already has its new height while the views below still have
        /// their old frames.
        private func barFrame(in window: NSWindow) -> CGRect? {
            guard let content = window.contentView, bounds.height > 0 else { return nil }
            let bar = convert(bounds, to: content)
            let top = content.isFlipped ? bar.minY : content.bounds.height - bar.maxY
            return CGRect(x: bar.minX, y: window.frame.height - top - bar.height, width: bar.width, height: bar.height)
        }

        /// Moves the buttons onto this view, keeping the spacing between them. Returns the frame they now cover in
        /// window coordinates, or nil when they were left alone.
        private func position() -> CGRect? {
            guard let leadingInset, let window, overlapsContent(window),
                  window.windowTitlebarLayoutDirection == .leftToRight,
                  let bar = barFrame(in: window)
            else { return nil }
            let buttons = buttons(in: window)
            guard let first = buttons.first else { return nil }
            var covered: CGRect?

            // Read the spacing once, while the buttons are still where the system put them. Later calls can
            // arrive in the middle of a title bar layout, with some buttons reset and others not.
            if spacing == nil, buttons.count > 1 {
                spacing = buttons[1].convert(buttons[1].bounds, to: nil).minX - first.convert(first.bounds, to: nil).minX
            }

            for (index, button) in buttons.enumerated() {
                guard let container = button.superview else { continue }
                let size = button.bounds.size
                let target = CGRect(
                    x: (bar.minX + leadingInset + CGFloat(index) * (spacing ?? 0)).rounded(),
                    y: (bar.midY - size.height / 2).rounded(),
                    width: size.width, height: size.height
                )
                covered = covered?.union(target) ?? target
                makeRoom(for: target, in: container)
                let origin = container.convert(target, from: nil).origin
                if button.frame.origin != origin {
                    button.setFrameOrigin(origin)
                }
            }
            return covered
        }

        /// Grows the title bar views downward until they contain `rect`, given in window coordinates. A button
        /// that hangs outside the view holding it still draws, but can't be clicked there.
        private func makeRoom(for rect: CGRect, in container: NSView) {
            guard let window, let root = window.contentView?.superview else { return }
            var view: NSView? = container
            while let current = view, current !== root, let parent = current.superview {
                let frame = current.convert(current.bounds, to: nil)
                let shortfall = frame.minY - rect.minY
                if shortfall > 0 {
                    let grown = CGRect(x: frame.minX, y: frame.minY - shortfall, width: frame.width, height: frame.height + shortfall)
                    current.frame = parent.convert(grown, from: nil)
                }
                view = parent
            }
        }

        /// The frame the buttons cover, in window coordinates.
        private func measure() -> CGRect? {
            guard let window, overlapsContent(window) else { return nil }
            let frames = buttons(in: window).map { $0.convert($0.bounds, to: nil) }
            guard let first = frames.first else { return nil }
            return frames.dropFirst().reduce(first) { $0.union($1) }
        }

        /// Converts a frame in window coordinates to this view's, measured from its top left corner.
        private func local(_ frame: CGRect) -> CGRect? {
            guard let window, let bar = barFrame(in: window) else { return nil }
            return CGRect(x: frame.minX - bar.minX, y: bar.maxY - frame.maxY, width: frame.width, height: frame.height)
        }
    }
}
#endif
