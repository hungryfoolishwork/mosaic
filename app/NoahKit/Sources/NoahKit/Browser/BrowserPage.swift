import Observation
import SwiftUI
import WebKit

/// Where a page took its browser by itself, for the pane's history to follow.
enum BrowserMove: Equatable {
    /// On to a new address: a link was followed, a form was sent, or the page moved itself.
    case went(URL)
    /// Back to an address it was at before.
    case back(URL)
    /// Forward again to an address it had gone back from.
    case forward(URL)
}

/// A page that couldn't be opened.
struct BrowserFailure: Equatable {
    /// The address the pane's route has for the page.
    var url: URL
    var reason: String
}

/// Something a page asks of the person with `alert`, `confirm` or `prompt`.
struct BrowserDialog: Identifiable {
    enum Kind {
        case alert
        case confirm
        /// Asks for text, starting from what the page suggests.
        case prompt(String)
    }

    let id = UUID()
    var kind: Kind
    var message: String
    /// The site that is asking.
    var site: String
    fileprivate let answer: CheckedContinuation<String?, Never>
}

/// The web page in a browser pane, and how it keeps in step with the pane's route.
///
/// The page is WebKit's `WebPage`, which `BrowserView` shows in a `WebView`.
///
/// The pane's history is the browser's history. The route says which address the pane is at, and the page is
/// told to show it (`show`). When the page goes somewhere itself, because a link in it was followed, it says so
/// (`onMove`) and the route is made to follow. So back and forward are the pane's, and where a browser has
/// been is saved and shared as any other pane's is.
///
/// A page doesn't always end up at the address it was sent to. A site redirects, or rewrites its address as it
/// is used. Those are not moves: the route keeps the address that was asked for, and the page remembers where
/// that landed, so it knows it is where the route says and doesn't load again. Only a new entry in the page's
/// own history, or a step back or forward through it, is a move. A redirect that was written back to the route
/// would be sent to every device showing the workspace, each of which may be redirected somewhere else again.
@MainActor
@Observable
final class BrowserPage {
    @ObservationIgnored let webPage: WebPage

    private(set) var failure: BrowserFailure?
    private(set) var dialog: BrowserDialog?

    /// Called when the page has gone somewhere by itself. Whoever hears it changes the pane's route, and then
    /// calls `show` with the route's address.
    @ObservationIgnored var onMove: ((BrowserMove) -> Void)?
    /// Called with what a page calls itself, and the address the route has for it.
    @ObservationIgnored var onTitle: ((URL, String) -> Void)?

    /// The address the pane's route has, which the page is showing or on its way to.
    @ObservationIgnored private var address: URL?
    /// Where the page came to rest for an address it was sent to, when that is somewhere else.
    @ObservationIgnored private var landings: [URL: URL] = [:]
    /// Whether the page is on its way to `address` and hasn't got anywhere yet.
    @ObservationIgnored private var isArriving = false
    /// The address the page was last allowed to head for. WebKit doesn't say which address a load that
    /// failed was for.
    @ObservationIgnored private var heading: URL?
    /// How many entries were behind the page in its own history when it was last looked at, and the address
    /// of the entry ahead of it.
    @ObservationIgnored private var depth = 0
    @ObservationIgnored private var ahead: URL?
    /// The schemes the page's configuration answers itself, besides the web's own.
    @ObservationIgnored private let ownSchemes: Set<String>
    @ObservationIgnored private var watching: [Task<Void, Never>] = []

    init(configuration: WebPage.Configuration) {
        let hands = BrowserPageHands()
        ownSchemes = Set(configuration.urlSchemeHandlers.keys.map { $0.rawValue.lowercased() })
        webPage = WebPage(configuration: configuration, navigationDecider: hands, dialogPresenter: hands)
        // Lets Safari's Web Inspector look at the page.
        webPage.isInspectable = true
        hands.page = self
        watch()
    }

    isolated deinit {
        answerDialog(nil)
        for task in watching { task.cancel() }
    }

    /// How a browser pane's pages are set up. Sites keep their cookies between launches, so a site that was
    /// signed in to stays signed in.
    static func configuration() -> WebPage.Configuration {
        var configuration = WebPage.Configuration()
        // A web view doesn't say which browser it is, and some sites then serve a lesser page. Safari's own
        // version follows the system's.
        let version = ProcessInfo.processInfo.operatingSystemVersion.majorVersion
        #if os(macOS)
        configuration.applicationNameForUserAgent = "Version/\(version).0 Safari/605.1.15"
        #else
        configuration.applicationNameForUserAgent = "Version/\(version).0 Mobile/15E148 Safari/604.1"
        configuration.mediaPlaybackBehavior = .allowsInlinePlayback
        #endif
        return configuration
    }

    // MARK: What the page is doing

    var isLoading: Bool { webPage.isLoading }

    /// How much of the page has loaded, from 0 to 1.
    var progress: Double { webPage.estimatedProgress }

    /// The address of the page that is showing. While another page loads, this is still the one it will
    /// replace: `WebPage.url` moves on to where a load is headed as soon as it starts, and the page's history
    /// only when it gets there.
    var shown: URL? { webPage.backForwardList.currentItem?.url }

    // MARK: Following the route

    /// Whether the page has been sent anywhere yet.
    var hasBegun: Bool { address != nil }

    /// Has the page show the address the pane's route has. A page that is already there stays as it is. One
    /// that was there a step ago in its own history goes back to it, which keeps where it was scrolled to.
    func show(_ url: URL) {
        // Already on its way there.
        guard !(isArriving && address == url) else { return }
        address = url
        // A page that couldn't be opened isn't tried again until the person asks.
        guard failure?.url != url else { return }
        failure = nil
        if stands(shown, for: url) {
            // A load that was on its way somewhere else is given up.
            if isArriving {
                isArriving = false
                webPage.stopLoading()
            }
            return
        }

        isArriving = true
        let list = webPage.backForwardList
        if let item = list.backList.last, stands(item.url, for: url) {
            webPage.load(item)
        } else if let item = list.forwardList.first, stands(item.url, for: url) {
            webPage.load(item)
        } else {
            webPage.load(URLRequest(url: url))
        }
    }

    /// Whether a page at `shown` is where a route with the address `url` says it should be.
    func stands(_ shown: URL?, for url: URL) -> Bool {
        guard let shown else { return false }
        return shown == url || landings[url] == shown
    }

    /// Loads the page again, or tries again to open one that couldn't be.
    func reload() {
        if let failure {
            self.failure = nil
            isArriving = true
            webPage.load(URLRequest(url: failure.url))
        } else if shown != nil {
            webPage.reload()
        } else if let address {
            isArriving = true
            webPage.load(URLRequest(url: address))
        }
    }

    /// Stops the page and whatever it is playing, when its pane has closed or gone on to show something else.
    func close() {
        answerDialog(nil)
        for task in watching { task.cancel() }
        watching = []
        onMove = nil
        onTitle = nil
        webPage.stopLoading()
        Task { [webPage] in await webPage.pauseAllMediaPlayback() }
    }

    /// What of a page is watched for changes.
    private struct Glimpse: Sendable {
        var url: URL?
        var title: String
        var isLoading: Bool
        var current: WebPage.BackForwardList.Item.ID?
        var behind: Int
        var ahead: Int
    }

    /// Looks again whenever the page's address, history or title changes, and hears of the loads that fail.
    private func watch() {
        watching = [
            Task { [weak self, webPage] in
                // What is read here only says when to look. The page is read as it stands by then, so that
                // what is made of it and what the route is then told agree. The address is read because a
                // step through the page's history doesn't by itself count as a change to the history.
                let changes = Observations {
                    let list = webPage.backForwardList
                    return Glimpse(
                        url: webPage.url, title: webPage.title, isLoading: webPage.isLoading,
                        current: list.currentItem?.id, behind: list.backList.count, ahead: list.forwardList.count
                    )
                }
                for await _ in changes {
                    self?.settle()
                }
            },
            Task { [weak self, webPage] in
                // The page's navigations end with the first that fails, so they are asked for again.
                while !Task.isCancelled {
                    do {
                        for try await _ in webPage.navigations {}
                        return
                    } catch WebPage.NavigationError.pageClosed {
                        return
                    } catch {
                        self?.fail(error)
                    }
                    await Task.yield()
                }
            },
        ]
    }

    /// Looks at where the page is now, and works out what that means for the route.
    private func settle() {
        let list = webPage.backForwardList
        let before = (depth: depth, ahead: ahead)
        depth = list.backList.count
        ahead = list.forwardList.first?.url

        guard let shown = list.currentItem?.url, let address else { return }
        defer { noteTitle() }
        if stands(shown, for: address) {
            isArriving = false
            return
        }
        if isArriving {
            // The page it is leaving changed in the meantime. Where it arrives is looked at when it does.
            guard webPage.url == shown else { return }
            // Sent to one address and arrived at another: the site redirected.
            isArriving = false
            landings[address] = shown
            return
        }
        if depth > before.depth {
            move(depth == before.depth + 1 && before.ahead == shown ? .forward(shown) : .went(shown))
        } else if depth < before.depth {
            move(.back(shown))
        } else {
            // The same entry under another address: the page rewrote it.
            land(at: shown)
        }
    }

    private func move(_ move: BrowserMove) {
        let before = address
        onMove?(move)
        // With nobody to follow, the route is left where it was and the page is taken to be showing it.
        if address == before, let shown { land(at: shown) }
    }

    /// Notes that the page is at `shown` while its route has another address.
    private func land(at shown: URL) {
        guard let address, !stands(shown, for: address) else { return }
        // A page that rewrites its address as it is used would otherwise fill this without end.
        if landings.count > 200 { landings.removeAll() }
        landings[address] = shown
    }

    private func noteTitle() {
        let title = webPage.title
        guard !title.isEmpty, let address, !isArriving, stands(shown, for: address) else { return }
        onTitle?(address, title)
    }

    private func fail(_ error: any Error) {
        switch error {
        case WebPage.NavigationError.failedProvisionalNavigation(let reason):
            fail(loading: reason as NSError)
        case WebPage.NavigationError.webContentProcessTerminated:
            webPage.reload()
        default:
            break
        }
    }

    private func fail(loading error: NSError) {
        // A load that was stopped, or given up for another, hasn't failed. Nor has one handed to the system.
        if error.domain == NSURLErrorDomain, error.code == NSURLErrorCancelled { return }
        if error.domain == "WebKitErrorDomain", error.code == 102 { return }

        let wasArriving = isArriving
        isArriving = false
        guard let address else { return }
        let failed = error.userInfo[NSURLErrorFailingURLErrorKey] as? URL ?? heading
        heading = nil
        if !wasArriving, let failed, !stands(failed, for: address) {
            // A link that couldn't be followed. The pane goes to its address all the same, so that the address
            // shows what couldn't be opened and going back returns to the page the link was on.
            failure = BrowserFailure(url: failed, reason: error.localizedDescription)
            move(.went(failed))
            // Nobody followed, so the page the link was on is still the one showing.
            if self.address != failed { failure = nil }
        } else {
            failure = BrowserFailure(url: address, reason: error.localizedDescription)
        }
    }

    // MARK: What the page may load

    fileprivate func decide(_ action: WebPage.NavigationAction) -> WKNavigationActionPolicy {
        guard let url = action.request.url, let scheme = url.scheme?.lowercased() else { return .allow }
        guard BrowserAddress.schemes.contains(scheme) || ownSchemes.contains(scheme) else {
            // Something another app opens, such as a message to write. Only when it was asked for: a page
            // doesn't get to start other apps by itself.
            if action.navigationType == .linkActivated { Self.openElsewhere(url) }
            return .cancel
        }
        // A link the page marks as something to keep. The person's own browser downloads it.
        if action.shouldPerformDownload, scheme == "http" || scheme == "https" {
            Self.openElsewhere(url)
            return .cancel
        }
        // A link that asks for a window of its own opens here. A pane has one page.
        guard let frame = action.target else {
            isArriving = false
            webPage.load(action.request)
            return .cancel
        }
        if frame.isMainFrame {
            // Following a link while the page is still arriving is a move, not part of the arrival.
            if action.navigationType == .linkActivated || action.navigationType == .formSubmitted {
                isArriving = false
            }
            heading = url
        }
        return .allow
    }

    fileprivate func decide(_ response: WebPage.NavigationResponse) -> WKNavigationResponsePolicy {
        // A response doesn't say which frame it is for. While a page loads, `WebPage.url` is where its main
        // frame is headed, so a response from that address is the page's own.
        guard !response.canShowMimeType, let url = response.response.url, url == webPage.url else { return .allow }
        // Something to download. The person's own browser does that.
        Self.openElsewhere(url)
        if isArriving, let address {
            // The pane was sent to it. It says what became of it, and doesn't ask for it again.
            isArriving = false
            failure = BrowserFailure(url: address, reason: "It was opened in your browser instead.")
        }
        return .cancel
    }

    // MARK: Dialogs

    /// Answers what the page asked. Nil is the answer when the person cancels, or closes the pane.
    func answerDialog(_ text: String?) {
        guard let dialog else { return }
        self.dialog = nil
        dialog.answer.resume(returning: text)
    }

    /// Answers the dialog only if it is still the one showing.
    func cancelDialog(_ id: BrowserDialog.ID) {
        if dialog?.id == id { answerDialog(nil) }
    }

    fileprivate func ask(_ kind: BrowserDialog.Kind, _ message: String, from frame: WebPage.FrameInfo) async -> String? {
        // One question at a time. A page that asks again before it is answered has its first one cancelled.
        answerDialog(nil)
        let site = frame.request.url.map(BrowserAddress.title) ?? ""
        return await withCheckedContinuation { answer in
            dialog = BrowserDialog(kind: kind, message: message, site: site, answer: answer)
        }
    }

    static func openElsewhere(_ url: URL) {
        #if os(macOS)
        NSWorkspace.shared.open(url)
        #else
        UIApplication.shared.open(url)
        #endif
    }
}

/// What WebKit asks of a page's owner: whether it may load something, and what the person answers when the
/// page asks them. A `WebPage` is given these when it is made, before there is a `BrowserPage` to ask, so this
/// stands between the two.
@MainActor
private final class BrowserPageHands: WebPage.NavigationDeciding, WebPage.DialogPresenting {
    weak var page: BrowserPage?

    func decidePolicy(
        for action: WebPage.NavigationAction, preferences: inout WebPage.NavigationPreferences
    ) async -> WKNavigationActionPolicy {
        page?.decide(action) ?? .cancel
    }

    func decidePolicy(for response: WebPage.NavigationResponse) async -> WKNavigationResponsePolicy {
        page?.decide(response) ?? .cancel
    }

    func handleJavaScriptAlert(message: String, initiatedBy frame: WebPage.FrameInfo) async {
        _ = await page?.ask(.alert, message, from: frame)
    }

    func handleJavaScriptConfirm(message: String, initiatedBy frame: WebPage.FrameInfo) async -> WebPage.JavaScriptConfirmResult {
        await page?.ask(.confirm, message, from: frame) == nil ? .cancel : .ok
    }

    func handleJavaScriptPrompt(
        message: String, defaultText: String?, initiatedBy frame: WebPage.FrameInfo
    ) async -> WebPage.JavaScriptPromptResult {
        guard let text = await page?.ask(.prompt(defaultText ?? ""), message, from: frame) else { return .cancel }
        return .ok(text)
    }

    #if os(macOS)
    func handleFileInputPrompt(
        parameters: WKOpenPanelParameters, initiatedBy frame: WebPage.FrameInfo
    ) async -> WebPage.FileInputPromptResult {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        panel.canChooseDirectories = parameters.allowsDirectories
        let response = if let window = NSApp.keyWindow {
            await panel.beginSheetModal(for: window)
        } else {
            await panel.begin()
        }
        return response == .OK ? .selected(panel.urls) : .cancel
    }
    #endif
}
