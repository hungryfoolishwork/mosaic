import SwiftUI

/// The field in a pane's title bar for a route that is typed (`PaneAddress`): a well that says where the pane
/// is, and is typed in once it is clicked.
///
/// The title bar keeps what is being typed and whether anything is. Both then outlast the field, which is made
/// again whenever the bar changes how much it shows.
struct PaneAddressField: View {
    let title: String
    let placeholder: String
    /// The least room the field asks for. A bar without that much to give shows less of everything else, and
    /// in the end goes without the field.
    let fittingWidth: CGFloat
    @Binding var draft: String
    @Binding var isEditing: Bool
    /// Called when the field is clicked, to start the typing.
    let begin: () -> Void
    /// Called when Return is pressed.
    let submit: () -> Void

    #if os(iOS)
    @FocusState private var isTyping: Bool
    @State private var selection: TextSelection?
    #endif

    var body: some View {
        ZStack {
            if isEditing {
                editor
            } else {
                label
            }
        }
        .frame(minWidth: fittingWidth, idealWidth: fittingWidth, maxWidth: .infinity)
        .frame(height: PaneMetrics.addressHeight)
        .background(Color.paneAddressWell, in: RoundedRectangle(cornerRadius: PaneMetrics.addressRadius))
        .padding(.horizontal, 4)
    }

    private var label: some View {
        Button(action: begin) {
            Text(title.isEmpty ? placeholder : title)
                .foregroundStyle(title.isEmpty ? Color.paneTertiaryLabel : Color.paneLabel)
                .lineLimit(1)
                .truncationMode(.tail)
                .padding(.horizontal, Self.inset)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
        }
        .buttonStyle(PaneAddressButtonStyle())
        #if os(macOS)
        .pointerStyle(.horizontalText)
        #endif
        .accessibilityLabel(placeholder)
        .accessibilityValue(title)
    }

    private var editor: some View {
        field
            .textFieldStyle(.plain)
            .multilineTextAlignment(.center)
            .autocorrectionDisabled()
            .background {
                if draft.isEmpty {
                    Text(placeholder)
                        .foregroundStyle(Color.paneTertiaryLabel)
                        .lineLimit(1)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, Self.inset)
            .onSubmit(submit)
            .onKeyPress(.escape) {
                isEditing = false
                return .handled
            }
            // A bar that narrows until it has no room for the field ends the typing with it.
            .onDisappear { isEditing = false }
    }

    /// The field draws no placeholder of its own. `editor` draws it as the label does, so the field looks the
    /// same when it starts being typed in. The system's is darker, and isn't centered once it has a color.
    private var prompt: Text {
        Text(verbatim: "")
    }

    @ViewBuilder
    private var field: some View {
        #if os(macOS)
        TextField(placeholder, text: $draft, prompt: prompt)
            .background {
                // A click somewhere else leaves the pane where it was.
                PaneAddressFocus { isEditing = false }
            }
        #else
        TextField(placeholder, text: $draft, selection: $selection, prompt: prompt)
            .textInputAutocapitalization(.never)
            .keyboardType(.webSearch)
            .submitLabel(.go)
            .focused($isTyping)
            .onAppear {
                selection = TextSelection(range: draft.startIndex..<draft.endIndex)
                isTyping = true
            }
            .onChange(of: isTyping) { _, isTyping in
                if !isTyping { isEditing = false }
            }
        #endif
    }

    private static var inset: CGFloat { 8 }
}

/// Draws the field's label as it is. The plain style dims a pressed label, and the field is about to hold
/// something else.
private struct PaneAddressButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
    }
}

#if os(macOS)
import AppKit

/// Sits behind the address field while it is typed in. It gives the field the keyboard when the field arrives,
/// with what it holds selected, and says when the keyboard has since gone somewhere else.
///
/// The field arrives as something else may be giving the keyboard up, such as the command palette whose
/// command opened the pane. A focus asked for through SwiftUI at that moment can be lost with it, so this
/// asks the window, and asks again until the field is there to be given it.
private struct PaneAddressFocus: NSViewRepresentable {
    /// Called when the field stops being typed in, or never could be.
    var onEnd: () -> Void

    func makeNSView(context: Context) -> HolderView {
        let view = HolderView()
        view.onEnd = onEnd
        return view
    }

    func updateNSView(_ view: HolderView, context: Context) {
        view.onEnd = onEnd
    }

    final class HolderView: NSView {
        var onEnd: (() -> Void)?
        private var observation: NSKeyValueObservation?
        /// Whether the field has been given the keyboard.
        private var hasClaimed = false

        /// How many times the field is looked for, a twentieth of a second apart.
        private static let attempts = 5

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observation = window?.observe(\.firstResponder) { [weak self] _, _ in
                // Focus passes through the window on its way from one view to another, so look once it settles.
                RunLoop.main.perform {
                    MainActor.assumeIsolated { self?.check() }
                }
            }
            if window != nil {
                claim(attempts: Self.attempts)
            }
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        /// The field may not be laid out on the first pass, so this tries again until it is found.
        private func claim(attempts: Int) {
            RunLoop.main.perform { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, let window = self.window, !self.hasClaimed else { return }
                    if let field = self.paneTextField, window.makeFirstResponder(field) {
                        self.hasClaimed = true
                    } else if attempts > 1 {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                            self?.claim(attempts: attempts - 1)
                        }
                    } else {
                        self.onEnd?()
                    }
                }
            }
        }

        private func check() {
            guard hasClaimed, window != nil, paneTextField?.currentEditor() == nil else { return }
            hasClaimed = false
            onEnd?()
        }
    }
}
#endif
