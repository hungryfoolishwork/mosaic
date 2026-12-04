import SwiftUI

/// A key that works a folder's list.
enum FolderKey {
    case up
    case down
    /// Return, which opens the selected row.
    case open
}

extension View {

    /// Calls `action` when the up arrow, the down arrow or Return is pressed in this view's window, and takes
    /// the key so that nothing else sees it. Used by the folder list in the focused pane.
    ///
    /// The keys are taken as they arrive in the window, not through keyboard focus. Which pane is focused is
    /// the pane store's to say, and nothing in a pane holds the window's keyboard focus to match it. So the
    /// list answers without a click, with Keyboard Navigation off in System Settings, and with no focus ring.
    ///
    /// A key held with Command, Option, Control or Shift is left alone, so shortcuts keep their meaning. So is
    /// every key while text is being edited in the window, as in the command palette or a tab's name.
    @ViewBuilder
    func onFolderKey(isEnabled: Bool, perform action: @escaping (FolderKey) -> Void) -> some View {
        #if os(macOS)
        background {
            FolderKeyMonitor(isEnabled: isEnabled, action: action)
        }
        #else
        self
        #endif
    }
}

#if os(macOS)
import AppKit

/// Watches for key downs in its window. They are caught at the event level, ahead of the window's first
/// responder, because the folder list is never the first responder.
private struct FolderKeyMonitor: NSViewRepresentable {
    var isEnabled: Bool
    var action: (FolderKey) -> Void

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
        var action: ((FolderKey) -> Void)?
        private var monitor: Any?

        private static let modifiers: NSEvent.ModifierFlags = [.command, .option, .control, .shift]

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let key = self.key(for: event) else { return event }
                // Holding Return down opens one item, not a path of them.
                if key != .open || !event.isARepeat {
                    self.action?(key)
                }
                return nil
            }
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        /// The key an event is for the list, or nil when the event should go on to wherever it was headed.
        private func key(for event: NSEvent) -> FolderKey? {
            // A sheet or a panel over the window is a window of its own, and keeps its keys.
            guard isEnabled, let window, event.window === window else { return nil }
            guard event.modifierFlags.intersection(Self.modifiers).isEmpty else { return nil }
            if let text = window.firstResponder as? NSTextView, text.isEditable { return nil }

            switch event.keyCode {
            case 126: return .up
            case 125: return .down
            // Return, and Enter on a keypad.
            case 36, 76: return .open
            default: return nil
            }
        }
    }
}
#endif
