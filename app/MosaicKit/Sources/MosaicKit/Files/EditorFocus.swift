import SwiftUI
import MosaicEditor

extension View {

    /// Keeps the caret in an editor's text for as long as `isEnabled`, with no click in it. Used by the file
    /// in the focused pane, so that what is typed there goes into the file.
    ///
    /// The editor takes the keyboard when this is turned on, when the editor arrives in the window, when the
    /// window becomes the key window, and whenever the keyboard is left with nothing in the window: a tab's
    /// name has stopped being edited, a field has gone away. Which pane is focused is the pane store's to
    /// say, and nothing else makes the window's keyboard focus follow it. A folder's list does without, and
    /// reads its keys as they arrive in the window (`onFolderKey`). Text needs the caret.
    ///
    /// Text being edited somewhere else in the window keeps the keyboard: the command palette's field, a
    /// tab's name, the editor's own find bar. So does any view the person has moved the keyboard to since the
    /// editor took it, such as a control reached with Full Keyboard Access, until the window next becomes the
    /// key window. A sheet or another window has a keyboard focus of its own, which this doesn't touch.
    ///
    /// Text in another pane is that pane's to give up when it stops being the focused one, as a
    /// conversation's message does (`AgentChatView`). The editor then picks up the keyboard it left.
    ///
    /// Turning it off takes nothing away. Whoever turns it off says whether the caret goes too.
    @ViewBuilder
    func holdsEditorFocus(_ editor: EditorState, isEnabled: Bool) -> some View {
        #if os(macOS)
        background {
            EditorFocusHolder(editor: editor, isEnabled: isEnabled)
        }
        #else
        // The keyboard here covers half the file, so it comes up when the text is tapped and not before.
        self
        #endif
    }
}

#if os(macOS)
import AppKit

/// Sits behind an editor and has it take the window's keyboard focus (`holdsEditorFocus`).
private struct EditorFocusHolder: NSViewRepresentable {
    let editor: EditorState
    var isEnabled: Bool

    func makeNSView(context: Context) -> HolderView {
        let view = HolderView()
        view.editor = editor
        view.isEnabled = isEnabled
        return view
    }

    func updateNSView(_ view: HolderView, context: Context) {
        view.editor = editor
        view.isEnabled = isEnabled
    }

    final class HolderView: NSView {
        var editor: EditorState?
        var isEnabled = false {
            didSet {
                if isEnabled, !oldValue { claimOnArrival(attempts: Self.attempts) }
            }
        }
        private var observation: NSKeyValueObservation?
        /// Goes up when the editor comes into use and when it takes the keyboard, which ends whatever
        /// looking was still going on from before.
        private var arrival = 0

        /// How many times the keyboard is looked at when the editor comes into use, a twentieth of a second
        /// apart.
        private static let attempts = 5

        /// Why the keyboard is being looked at.
        private enum Occasion {
            /// The editor has come into use: it was turned on, it arrived, or its window became the key one.
            case arrival
            /// The window's keyboard focus moved.
            case change
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observation = window?.observe(\.firstResponder) { [weak self] _, _ in
                // Focus passes through the window on its way from one view to another, so look once it settles.
                RunLoop.main.perform {
                    MainActor.assumeIsolated { _ = self?.claim(on: .change) }
                }
            }
            NotificationCenter.default.removeObserver(self, name: NSWindow.didBecomeKeyNotification, object: nil)
            if let window {
                NotificationCenter.default.addObserver(
                    self, selector: #selector(windowDidBecomeKey), name: NSWindow.didBecomeKeyNotification, object: window
                )
                claimOnArrival(attempts: Self.attempts)
            }
        }

        @objc private func windowDidBecomeKey(_ notification: Notification) {
            // The click that brings the window forward may be about to move focus, so look once it has.
            RunLoop.main.perform { [weak self] in
                MainActor.assumeIsolated { _ = self?.claim(on: .arrival) }
            }
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        /// Looks on the next turn of the run loop, since this is called in the middle of a view update, and
        /// then a few times more until the editor has the keyboard. Its own view may not be in the window on
        /// the first pass, and a field that had the keyboard, such as the palette's, may still be on its way
        /// out.
        private func claimOnArrival(attempts: Int) {
            arrival += 1
            claimOnArrival(attempts: attempts, arrival: arrival)
        }

        private func claimOnArrival(attempts: Int, arrival: Int) {
            RunLoop.main.perform { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.arrival == arrival, self.isEnabled, self.window != nil else { return }
                    guard !self.claim(on: .arrival), attempts > 1 else { return }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                        self?.claimOnArrival(attempts: attempts - 1, arrival: arrival)
                    }
                }
            }
        }

        /// Has the editor take the keyboard, unless something else should keep it. Returns whether it took
        /// it.
        @discardableResult
        private func claim(on occasion: Occasion) -> Bool {
            guard isEnabled, let window, let editor else { return false }
            // Text being edited keeps the keyboard, the editor's own included.
            if isEditingText(in: window) { return false }
            // Once the editor is in use, only a keyboard left with nothing is picked up. Anything else that
            // has it was given it by the person.
            if occasion == .change, window.firstResponder !== window { return false }
            editor.takeFocus()
            guard isEditingText(in: window) else { return false }
            arrival += 1
            return true
        }

        private func isEditingText(in window: NSWindow) -> Bool {
            (window.firstResponder as? NSTextView)?.isEditable == true
        }
    }
}
#endif
