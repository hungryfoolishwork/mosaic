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

    /// Reports the frame of the window's close, minimize and zoom buttons, measured from the window's top left
    /// corner. Reports nil when the buttons don't overlap the content, as in full screen or on iOS.
    @ViewBuilder
    func onWindowControlsChange(perform action: @escaping (CGRect?) -> Void) -> some View {
        #if os(macOS)
        background {
            WindowControlsReader(onChange: action)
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
    var onChange: (CGRect?) -> Void

    func makeNSView(context: Context) -> ReaderView {
        let view = ReaderView()
        view.onChange = onChange
        return view
    }

    func updateNSView(_ view: ReaderView, context: Context) {
        view.onChange = onChange
    }

    final class ReaderView: NSView {
        var onChange: ((CGRect?) -> Void)?
        private var observers: [NSObjectProtocol] = []
        private var reported: CGRect?
        private var hasReported = false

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
                let observer = NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.report() }
                }
                observers.append(observer)
            }
            // Wait a turn: the buttons may not be in place yet, and this can run in the middle of a view update.
            RunLoop.main.perform { [weak self] in
                MainActor.assumeIsolated { self?.report() }
            }
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        private func report() {
            let frame = measure()
            guard !hasReported || frame != reported else { return }
            hasReported = true
            reported = frame
            onChange?(frame)
        }

        private func measure() -> CGRect? {
            guard let window,
                  window.styleMask.contains(.fullSizeContentView),
                  !window.styleMask.contains(.fullScreen)
            else { return nil }

            let kinds: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
            let frames = kinds
                .compactMap { window.standardWindowButton($0) }
                .filter { !$0.isHidden && $0.window === window }
                .map { $0.convert($0.bounds, to: nil) }
            guard let first = frames.first else { return nil }

            let union = frames.dropFirst().reduce(first) { $0.union($1) }
            let height = window.contentView?.bounds.height ?? window.frame.height
            return CGRect(x: union.minX, y: height - union.maxY, width: union.width, height: union.height)
        }
    }
}
#endif
