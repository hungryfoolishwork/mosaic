import SwiftUI

extension View {

    /// Calls `action` when a click lands anywhere inside the view, whatever the content does with the click.
    /// Used to focus a panel.
    @ViewBuilder
    func onPanelClick(isEnabled: Bool, perform action: @escaping () -> Void) -> some View {
        #if os(macOS)
        background {
            PanelClickMonitor(isEnabled: isEnabled, action: action)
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
    @ViewBuilder
    func onWindowControlsChange(leadingInset: CGFloat? = nil, perform action: @escaping (CGRect?) -> Void) -> some View {
        #if os(macOS)
        background {
            WindowControlsReader(leadingInset: leadingInset, onChange: action)
        }
        #else
        self
        #endif
    }
}

#if os(macOS)
import AppKit

/// Watches for mouse downs inside its bounds. A gesture would miss clicks that AppKit content such as a text
/// view or web view handles itself, so this listens at the event level instead.
private struct PanelClickMonitor: NSViewRepresentable {
    var isEnabled: Bool
    var action: () -> Void

    func makeNSView(context: Context) -> MonitorView {
        let view = MonitorView()
        view.isEnabled = isEnabled
        view.action = action
        return view
    }

    func updateNSView(_ view: MonitorView, context: Context) {
        view.isEnabled = isEnabled
        view.action = action
    }

    final class MonitorView: NSView {
        var isEnabled = true
        var action: (() -> Void)?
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
            if bounds.contains(convert(event.locationInWindow, from: nil)) {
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

    final class ReaderView: NSView {
        var leadingInset: CGFloat?
        var onChange: ((CGRect?) -> Void)?
        private var observers: [NSObjectProtocol] = []
        private var reported: CGRect?
        private var hasReported = false
        private var isUpdating = false
        /// The distance from one button's leading edge to the next.
        private var spacing: CGFloat?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            guard let window else { return }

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
            guard !isUpdating else { return }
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
