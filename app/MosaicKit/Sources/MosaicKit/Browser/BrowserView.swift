import SwiftUI
import WebKit
import PaneKit

/// A browser: the web page at the address its pane's route has.
///
/// The page belongs to the pane, not to this view (`AppState.browser(in:)`), so it is the same page when the
/// pane's route changes, when the pane moves, and when the view is made again. The address field is the
/// pane's title bar's (`PaneAddress`). A browser that hasn't been sent anywhere shows nothing.
struct BrowserView: View {
    /// The address the pane's route has. Nil for a browser that hasn't been sent anywhere.
    let url: URL?
    let context: PaneContext<Route>

    @Environment(AppState.self) private var state
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif

    /// What decides whether the page is told where to be.
    private struct Showing: Equatable {
        var url: URL?
        var isVisible: Bool
    }

    var body: some View {
        let page = state.browser(in: context.paneID)

        ZStack {
            if url == nil {
                start
            } else {
                if hostsPage {
                    BrowserWebView(page: page, takesKeyboard: takesKeyboard)
                }
                if let failure = page.failure {
                    BrowserFailureView(failure: failure) { page.reload() }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .top) {
            BrowserProgress(progress: page.progress, isLoading: page.isLoading && url != nil)
        }
        .onChange(of: Showing(url: url, isVisible: context.isVisible), initial: true) {
            show(page)
        }
        .modifier(BrowserDialogs(page: page))
    }

    /// Tells the page where the route says it should be.
    private func show(_ page: BrowserPage) {
        // A browser in a tab that isn't showing waits to be looked at before it loads anything.
        guard context.isVisible || page.hasBegun else { return }
        // The route as it is now. The one this view was drawn with may be a step behind a page that has
        // moved twice since.
        guard case .web(let url?) = context.store.workspace?.tab(context.tabID)?.pane(context.paneID)?.route else { return }
        page.show(url)
    }

    /// Whether this view is the one the page's web view sits in. A web view can be in one place, and a phone
    /// draws a pane a second time for the card that stands for its tab.
    private var hostsPage: Bool {
        #if os(iOS)
        context.isVisible
        #else
        true
        #endif
    }

    /// Whether what is typed goes to the page: it is in the focused pane, and nothing is being typed over the
    /// panes.
    private var takesKeyboard: Bool {
        let store = context.store
        return context.isFocused && context.isVisible && !store.isPalettePresented && store.renamingTabID == nil
    }

    /// What a browser shows before it has been sent anywhere. Where there is a title bar, its field is where
    /// to type. A phone has none, so it has a button that asks in the search.
    @ViewBuilder
    private var start: some View {
        #if os(iOS)
        if horizontalSizeClass == .compact {
            Button(BrowserAddress.placeholder, systemImage: "magnifyingglass") {
                context.store.run(state.openLocationCommand(typesInPalette: true))
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
        }
        #endif
    }
}

/// A line along the top of the pane that fills as the page loads.
private struct BrowserProgress: View {
    let progress: Double
    let isLoading: Bool

    var body: some View {
        Color.accentColor
            .frame(height: 2)
            // Something shows from the moment a page is asked for.
            .scaleEffect(x: max(progress, 0.1), anchor: .leading)
            .opacity(isLoading ? 1 : 0)
            .animation(.easeOut(duration: 0.2), value: progress)
            .animation(.easeOut(duration: 0.3), value: isLoading)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// Stands in for a page that couldn't be opened, over whatever the browser was showing.
private struct BrowserFailureView: View {
    let failure: BrowserFailure
    let retry: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label("Can’t Open This Page", systemImage: "globe")
        } description: {
            Text(failure.reason)
        } actions: {
            Button("Try Again", action: retry)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.background)
    }
}

/// Shows what a page asks with `alert`, `confirm` and `prompt`.
private struct BrowserDialogs: ViewModifier {
    let page: BrowserPage

    @State private var text = ""

    func body(content: Content) -> some View {
        let dialog = page.dialog
        content
            .alert(
                dialog?.site ?? "",
                isPresented: Binding {
                    page.dialog != nil
                } set: { isPresented in
                    // A button's own answer comes first. This is for a dialog that went some other way.
                    guard !isPresented, let id = dialog?.id else { return }
                    Task { page.cancelDialog(id) }
                },
                presenting: dialog
            ) { dialog in
                switch dialog.kind {
                case .alert:
                    Button("OK") { page.answerDialog("") }
                case .confirm:
                    Button("OK") { page.answerDialog("") }
                    Button("Cancel", role: .cancel) { page.answerDialog(nil) }
                case .prompt:
                    TextField("", text: $text)
                    Button("OK") { page.answerDialog(text) }
                    Button("Cancel", role: .cancel) { page.answerDialog(nil) }
                }
            } message: { dialog in
                Text(dialog.message)
            }
            .onChange(of: dialog?.id) {
                if case .prompt(let suggested) = dialog?.kind { text = suggested }
            }
    }
}

// MARK: The web view

/// A page's web view in the pane.
private struct BrowserWebView: View {
    let page: BrowserPage
    var takesKeyboard: Bool

    var body: some View {
        WebView(page.webPage)
            // A swipe goes through the page's own history, which the pane's follows.
            .webViewBackForwardNavigationGestures(.enabled)
            .webViewMagnificationGestures(.enabled)
            .holdsBrowserKeyboard(takesKeyboard)
    }
}

extension View {

    /// Has the web view this is on take the keyboard while `isEnabled`, which is while its pane is the focused
    /// one, and give it up when it stops being.
    @ViewBuilder
    fileprivate func holdsBrowserKeyboard(_ isEnabled: Bool) -> some View {
        #if os(macOS)
        background {
            BrowserKeyboardHolder(takesKeyboard: isEnabled)
        }
        #else
        // The keyboard here comes up when something in the page is tapped, and not before.
        self
        #endif
    }
}

#if os(macOS)
import AppKit

/// Sits behind a web view and has it take the window's keyboard focus (`holdsBrowserKeyboard`).
private struct BrowserKeyboardHolder: NSViewRepresentable {
    var takesKeyboard: Bool

    func makeNSView(context: Context) -> BrowserKeyboardView {
        let view = BrowserKeyboardView()
        view.takesKeyboard = takesKeyboard
        return view
    }

    func updateNSView(_ view: BrowserKeyboardView, context: Context) {
        view.takesKeyboard = takesKeyboard
    }
}

/// Which pane is focused is the pane store's to say, and nothing else makes the window's keyboard focus follow
/// it. So while its pane is the focused one, this gives the web view the keyboard: when the pane gets the
/// focus, when the window becomes the key window, and whenever the keyboard is left with nothing in the
/// window, as when the address has been typed. Text being edited somewhere else keeps the keyboard. When the
/// pane loses the focus, a web view that has the keyboard gives it up.
///
/// SwiftUI's `WebView` keeps its view to itself, so this finds it: the web view in the window that covers the
/// place this does.
final class BrowserKeyboardView: NSView {
    private weak var found: WKWebView?
    private var observation: NSKeyValueObservation?

    var takesKeyboard = false {
        didSet {
            guard takesKeyboard != oldValue else { return }
            if takesKeyboard {
                claimSoon(onlyIfUnused: false)
            } else if holdsKeyboard {
                window?.makeFirstResponder(nil)
            }
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        observation = window?.observe(\.firstResponder) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.claimSoon(onlyIfUnused: true) }
        }
        NotificationCenter.default.removeObserver(self, name: NSWindow.didBecomeKeyNotification, object: nil)
        if let window {
            NotificationCenter.default.addObserver(
                self, selector: #selector(windowDidBecomeKey), name: NSWindow.didBecomeKeyNotification, object: window
            )
            claimSoon(onlyIfUnused: false)
        }
    }

    @objc private func windowDidBecomeKey(_ notification: Notification) {
        claimSoon(onlyIfUnused: false)
    }

    /// The web view this sits behind.
    private var webView: WKWebView? {
        guard let window else { return nil }
        let place = convert(bounds, to: nil)
        func covers(_ view: NSView) -> Bool {
            let other = view.convert(view.bounds, to: nil)
            return abs(other.minX - place.minX) < 1 && abs(other.minY - place.minY) < 1
                && abs(other.width - place.width) < 1 && abs(other.height - place.height) < 1
        }
        if let found, found.window === window, covers(found) { return found }
        func find(in view: NSView) -> WKWebView? {
            if let web = view as? WKWebView { return covers(web) ? web : nil }
            return view.subviews.lazy.compactMap(find).first
        }
        found = window.contentView.flatMap(find)
        return found
    }

    /// Whether the web view, or something in it, has the keyboard.
    private var holdsKeyboard: Bool {
        guard let webView, let responder = window?.firstResponder as? NSView else { return false }
        return responder === webView || responder.isDescendant(of: webView)
    }

    /// Looks once focus has settled: it passes through the window on its way from one view to another, and
    /// this may be called in the middle of a view update.
    ///
    /// - Parameter onlyIfUnused: Takes the keyboard only if it was left with nothing. Anything else that has
    ///   it was given it by the person.
    private func claimSoon(onlyIfUnused: Bool, attempts: Int = 5) {
        RunLoop.main.perform { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.takesKeyboard, self.window != nil else { return }
                // The web view may not be in the window yet when this is.
                guard self.webView == nil, attempts > 1 else { return self.claim(onlyIfUnused: onlyIfUnused) }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                    self?.claimSoon(onlyIfUnused: onlyIfUnused, attempts: attempts - 1)
                }
            }
        }
    }

    private func claim(onlyIfUnused: Bool) {
        guard takesKeyboard, let window, let webView, !holdsKeyboard else { return }
        if let text = window.firstResponder as? NSTextView, text.isEditable { return }
        if onlyIfUnused, window.firstResponder !== window { return }
        window.makeFirstResponder(webView)
    }
}
#endif
