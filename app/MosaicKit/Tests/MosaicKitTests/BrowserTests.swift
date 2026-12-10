import AppKit
import Foundation
import Network
import Synchronization
import PaneKit
import Testing
import WebKit

@testable import MosaicKit

@Suite struct BrowserAddressTests {

    @Test(arguments: [
        ("example.com", "https://example.com"),
        ("  example.com  ", "https://example.com"),
        ("www.example.com/a/b?c=d#e", "https://www.example.com/a/b?c=d#e"),
        ("example.co.uk:8443/x", "https://example.co.uk:8443/x"),
        ("https://example.com/a b", nil),
        ("http://example.com", "http://example.com"),
        ("HTTPS://Example.com", "HTTPS://Example.com"),
        ("about:blank", "about:blank"),
        ("file:///tmp/page.html", "file:///tmp/page.html"),
    ] as [(String, String?)])
    func anAddressIsGoneTo(typed: String, address: String?) {
        let url = BrowserAddress.url(for: typed)
        if let address {
            #expect(url?.absoluteString == address)
        } else {
            #expect(url?.host() == "www.google.com", "Text with a space in it is searched for")
        }
    }

    @Test(arguments: [
        ("localhost", "http://localhost"),
        ("localhost:3000", "http://localhost:3000"),
        ("localhost:3000/admin", "http://localhost:3000/admin"),
        ("127.0.0.1:8418", "http://127.0.0.1:8418"),
        ("192.168.1.20/status", "http://192.168.1.20/status"),
        ("studio.local:8080", "http://studio.local:8080"),
        ("[::1]:8080", "http://[::1]:8080"),
    ])
    func aServerNearbyIsAskedOverHTTP(typed: String, address: String) {
        #expect(BrowserAddress.url(for: typed)?.absoluteString == address)
    }

    @Test(arguments: [
        "swift concurrency", "what is 1.5 + 2", "mosaic", "readme.m", "1.5", "999.1.1.1", "a..b", "mailto:someone@example.com",
        "ftp://example.com/file", "someone@example.com", "example.com:port", "localhost:99999999999999999999x",
    ])
    func anythingElseIsSearchedFor(typed: String) throws {
        let url = try #require(BrowserAddress.url(for: typed))
        #expect(url.host() == "www.google.com")
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "q" }
        #expect(query?.value == typed, "What is searched for is what was typed, whatever it has in it")
    }

    @Test func nothingTypedLeadsNowhere() {
        #expect(BrowserAddress.url(for: "") == nil)
        #expect(BrowserAddress.url(for: "  \n") == nil)
    }

    @Test(arguments: [
        ("https://www.example.com/a/b", "example.com"),
        ("https://example.com", "example.com"),
        ("http://localhost:3000/admin", "localhost:3000"),
        ("https://www.com/", "www.com"),
        ("file:///tmp/page.html", "page.html"),
        ("about:blank", "about:blank"),
    ])
    func aPageIsShownByItsSite(address: String, title: String) throws {
        #expect(BrowserAddress.title(for: try #require(URL(string: address))) == title)
    }
}

@Suite struct BrowserRouteTests {

    @Test func aBrowserIsSavedWithItsAddress() throws {
        let url = try #require(URL(string: "https://example.com/a?b=c"))
        for route in [Route.web(url), .web(nil)] {
            let data = try JSONEncoder().encode(route)
            #expect(try JSONDecoder().decode(Route.self, from: data) == route)
        }
        #expect(Route.web(url).workspacePath == nil)
        #expect(Route.web(url).id != Route.web(nil).id)
    }

    @Test func routesSavedBeforeThereWereBrowsersStillRead() throws {
        let saved = Data(#"[{"file":{"_0":"notes.txt"}},{"folder":{"_0":"Books"}},{"settings":{}},{"agent":{"_0":""}}]"#.utf8)
        let routes = try JSONDecoder().decode([Route].self, from: saved)
        #expect(routes == [.file("notes.txt"), .folder("Books"), .settings, .agent("")])
    }
}

/// A site that lives in the test, so that pages load with no network. It answers under a scheme of its own.
@MainActor
final class TestSite: URLSchemeHandler {
    static let scheme = "mosaictest"

    /// What each path answers with. A path that isn't here fails to load.
    var pages: [String: String] = [
        "/start": #"<title>Start</title><a id="next" href="/next">next</a><a id="gone" href="/gone">gone</a><a id="window" target="_blank" href="/next">window</a>"#,
        "/next": "<title>Next</title><p>next</p>",
        "/landed": "<title>Landed</title>",
        // Sends the browser on once it has loaded, as a page does that has moved.
        "/moved": #"<title>Moved</title><meta http-equiv="refresh" content="0;url=/landed">"#,
        // Rewrites its own address in place, as a site does to tidy it or to record where the person is.
        "/rewrite": #"<title>Rewrite</title><script>history.replaceState(null, "", "/rewritten")</script>"#,
        // Moves from view to view without loading anything, as an app in a page does.
        "/app": #"<title>App</title><script>function go(path) { history.pushState(null, "", path); document.title = path }</script>"#,
    ]
    /// Every path that was asked for, in order.
    private(set) var asked: [String] = []

    func url(_ path: String) -> URL {
        URL(string: "\(Self.scheme)://site\(path)")!
    }

    func configuration() -> WebPage.Configuration {
        var configuration = WebPage.Configuration()
        configuration.urlSchemeHandlers[URLScheme(Self.scheme)!] = self
        // Nothing a test loads is kept for the next one.
        configuration.websiteDataStore = .nonPersistent()
        return configuration
    }

    nonisolated func reply(for request: URLRequest) -> AsyncThrowingStream<URLSchemeTaskResult, any Error> {
        AsyncThrowingStream { continuation in
            Task { @MainActor in
                guard let url = request.url else { return continuation.finish(throwing: URLError(.badURL)) }
                let path = url.path()
                asked.append(path)
                guard let page = pages[path] else { return continuation.finish(throwing: URLError(.fileDoesNotExist)) }
                let data = Data(page.utf8)
                continuation.yield(.response(HTTPURLResponse(
                    url: url, statusCode: 200, httpVersion: nil,
                    headerFields: ["Content-Type": "text/html; charset=utf-8", "Content-Length": "\(data.count)"]
                )!))
                continuation.yield(.data(data))
                continuation.finish()
            }
        }
    }
}

/// A web server on this machine, for the one thing a scheme of the app's own can't do: answer with a redirect,
/// as a site's server does. It listens only to this machine.
final class TestServer: Sendable {
    /// What was asked for, which the connections write and the test reads.
    private final class Log: Sendable {
        let paths = Mutex<[String]>([])
    }

    private let listener: NWListener
    private let log = Log()
    let port: UInt16

    /// - Parameters:
    ///   - redirects: Paths that send the browser on to another path.
    ///   - pages: What each of the other paths answers with.
    init(redirects: [String: String], pages: [String: String]) async throws {
        let parameters = NWParameters.tcp
        parameters.acceptLocalOnly = true
        parameters.requiredInterfaceType = .loopback
        let listener = try NWListener(using: parameters)
        self.listener = listener
        let log = log
        listener.newConnectionHandler = { connection in
            connection.start(queue: .global())
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, _, _ in
                // The first line of what a browser sends: `GET /path HTTP/1.1`.
                let line = data.flatMap { String(data: $0, encoding: .utf8) }?.split(separator: "\r\n").first ?? ""
                let path = line.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
                log.paths.withLock { $0.append(path) }
                let answer: String
                if let target = redirects[path] {
                    answer = "HTTP/1.1 302 Found\r\nLocation: \(target)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                } else if let page = pages[path] {
                    answer = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(page.utf8.count)\r\nConnection: close\r\n\r\n\(page)"
                } else {
                    answer = "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                }
                connection.send(content: Data(answer.utf8), completion: .contentProcessed { _ in connection.cancel() })
            }
        }
        port = try await withCheckedThrowingContinuation { continuation in
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    listener.stateUpdateHandler = nil
                    continuation.resume(returning: listener.port?.rawValue ?? 0)
                case .failed(let error):
                    listener.stateUpdateHandler = nil
                    continuation.resume(throwing: error)
                default:
                    break
                }
            }
            listener.start(queue: .global())
        }
    }

    deinit {
        listener.cancel()
    }

    /// Every path that was asked for, in order.
    var paths: [String] { log.paths.withLock { $0 } }

    func url(_ path: String) -> URL {
        URL(string: "http://127.0.0.1:\(port)\(path)")!
    }
}

/// Waits for something to become true, looking every so often, and fails the test if it never does.
@MainActor
func wait(
    for what: Comment, timeout: Duration = .seconds(10), sourceLocation: SourceLocation = #_sourceLocation,
    until isTrue: () -> Bool
) async throws {
    let deadline = ContinuousClock.now + timeout
    while !isTrue() {
        guard ContinuousClock.now < deadline else {
            Issue.record("Timed out waiting for \(what)", sourceLocation: sourceLocation)
            throw CancellationError()
        }
        try await Task.sleep(for: .milliseconds(20))
    }
}

/// A page by itself: what it says about where it went, with the test standing in for the pane.
@MainActor
@Suite(.serialized) struct BrowserPageTests {
    let site = TestSite()

    /// A page whose moves are followed as a pane's history follows them: the route goes where the page says,
    /// and the page is told so.
    final class Followed {
        let page: BrowserPage
        var moves: [BrowserMove] = []
        var titles: [URL: String] = [:]
        /// Whether moves are followed. With nobody following, the route stays where it was.
        var follows = true

        @MainActor init(_ site: TestSite) {
            page = BrowserPage(configuration: site.configuration())
            page.onMove = { [unowned self] move in
                moves.append(move)
                guard follows else { return }
                switch move {
                case .went(let url), .back(let url), .forward(let url): page.show(url)
                }
            }
            page.onTitle = { [unowned self] url, title in titles[url] = title }
        }

        @MainActor var shown: URL? { page.shown }

        @MainActor func run(_ script: String) async throws {
            _ = try await page.webPage.callJavaScript(script)
        }

        /// Sends the page somewhere and waits for it to get there.
        @MainActor func show(_ url: URL, landing: URL? = nil) async throws {
            page.show(url)
            try await wait(for: "the page to load \(url)") { shown == (landing ?? url) && !page.isLoading }
        }
    }

    @Test func aPageSentToAnAddressShowsItAndSaysWhatItIsCalled() async throws {
        let followed = Followed(site)
        try await followed.show(site.url("/start"))
        try await wait(for: "the title") { followed.titles[site.url("/start")] == "Start" }
        #expect(followed.moves.isEmpty, "Going where it was sent is not a move")
        #expect(followed.page.failure == nil)
    }

    @Test func followingALinkIsAMove() async throws {
        let followed = Followed(site)
        try await followed.show(site.url("/start"))
        try await followed.run(#"document.getElementById("next").click()"#)
        try await wait(for: "the link to be followed") { followed.moves == [.went(site.url("/next"))] }
        try await wait(for: "the next page's title") { followed.titles[site.url("/next")] == "Next" }
        #expect(followed.titles[site.url("/start")] == "Start", "The page left behind keeps its own title")
        #expect(site.asked == ["/start", "/next"], "The page isn't loaded again when the route catches up")
    }

    @Test func goingBackUsesThePagesOwnHistory() async throws {
        let followed = Followed(site)
        try await followed.show(site.url("/start"))
        try await followed.run(#"window.kept = "yes"; document.getElementById("next").click()"#)
        try await wait(for: "the link to be followed") { followed.moves.count == 1 && !followed.page.isLoading }

        // The pane goes back: its route has the first address again.
        try await followed.show(site.url("/start"))
        #expect(followed.page.webPage.backForwardList.forwardList.first?.url == site.url("/next"), "A step back, not a new load")
        #expect(followed.moves.count == 1, "Going where the route says is not a move")

        // And forward again.
        try await followed.show(site.url("/next"))
        #expect(followed.page.webPage.backForwardList.backList.last?.url == site.url("/start"))
        #expect(followed.page.webPage.backForwardList.forwardList.isEmpty)
        #expect(followed.moves.count == 1)
    }

    @Test func aRedirectIsNotAMove() async throws {
        let server = try await TestServer(redirects: ["/hop": "/landed"], pages: ["/landed": "<title>Landed</title>"])
        let followed = Followed(site)
        try await followed.show(server.url("/hop"), landing: server.url("/landed"))
        try await wait(for: "the title") { followed.titles[server.url("/hop")] == "Landed" }
        #expect(followed.moves.isEmpty, "The route keeps the address that was asked for")
        #expect(followed.page.stands(followed.shown, for: server.url("/hop")))

        // Told again to show the address it was sent to, the page knows it is already there.
        #expect(server.paths == ["/hop", "/landed"])
        followed.page.show(server.url("/hop"))
        try await Task.sleep(for: .milliseconds(200))
        #expect(server.paths == ["/hop", "/landed"])
        #expect(followed.shown == server.url("/landed"))
    }

    @Test func aPageThatSendsTheBrowserOnHasNotMoved() async throws {
        let followed = Followed(site)
        try await followed.show(site.url("/moved"), landing: site.url("/landed"))
        try await wait(for: "the title") { followed.titles[site.url("/moved")] == "Landed" }
        #expect(followed.moves.isEmpty)
        #expect(followed.page.webPage.backForwardList.backList.isEmpty, "The page it left is not one to go back to")
    }

    @Test func aLinkThatAsksForAWindowOpensInThePane() async throws {
        let followed = Followed(site)
        try await followed.show(site.url("/start"))
        try await followed.run(#"document.getElementById("window").click()"#)
        try await wait(for: "the link to be followed") { followed.moves == [.went(site.url("/next"))] }
        #expect(followed.shown == site.url("/next"))
    }

    @Test func aPageThatRewritesItsAddressHasNotMoved() async throws {
        let followed = Followed(site)
        try await followed.show(site.url("/rewrite"), landing: site.url("/rewritten"))
        try await wait(for: "the title") { followed.titles[site.url("/rewrite")] == "Rewrite" }
        #expect(followed.moves.isEmpty)
        #expect(followed.page.stands(followed.shown, for: site.url("/rewrite")))
    }

    @Test func aPageThatMovesWithoutLoadingHasMoved() async throws {
        let followed = Followed(site)
        try await followed.show(site.url("/app"))
        try await followed.run(#"go("/app/two")"#)
        try await wait(for: "the first move") { followed.moves == [.went(site.url("/app/two"))] }
        try await followed.run(#"go("/app/three")"#)
        try await wait(for: "the second move") { followed.moves.count == 2 }
        #expect(followed.moves.last == .went(site.url("/app/three")))
        try await wait(for: "the title") { followed.titles[site.url("/app/three")] == "/app/three" }

        // The page's own way back, as a button in it would go.
        try await followed.run("history.back()")
        try await wait(for: "the step back") { followed.moves.count == 3 }
        #expect(followed.moves.last == .back(site.url("/app/two")))
        try await followed.run("history.forward()")
        try await wait(for: "the step forward") { followed.moves.count == 4 }
        #expect(followed.moves.last == .forward(site.url("/app/three")))
        #expect(site.asked == ["/app"])
    }

    @Test func aPageNobodyFollowsIsTakenToBeWhereItsRouteSays() async throws {
        let followed = Followed(site)
        followed.follows = false
        try await followed.show(site.url("/start"))
        try await followed.run(#"document.getElementById("next").click()"#)
        try await wait(for: "the link to be followed") { followed.moves == [.went(site.url("/next"))] && !followed.page.isLoading }
        #expect(followed.shown == site.url("/next"))

        // The route still has the first address. Shown it again, the page stays where it went.
        followed.page.show(site.url("/start"))
        try await Task.sleep(for: .milliseconds(200))
        #expect(followed.shown == site.url("/next"))
        #expect(site.asked == ["/start", "/next"])
    }

    @Test func aPageThatCannotBeOpenedSaysSoAndCanBeTriedAgain() async throws {
        let followed = Followed(site)
        followed.page.show(site.url("/missing"))
        try await wait(for: "the failure") { followed.page.failure != nil }
        #expect(followed.page.failure?.url == site.url("/missing"))
        #expect(followed.moves.isEmpty)

        // Shown the same address again, it doesn't try by itself.
        followed.page.show(site.url("/missing"))
        try await Task.sleep(for: .milliseconds(200))
        #expect(site.asked == ["/missing"])

        site.pages["/missing"] = "<title>Found</title>"
        followed.page.reload()
        try await wait(for: "the page to open") { followed.shown == site.url("/missing") && !followed.page.isLoading }
        #expect(followed.page.failure == nil)
    }

    @Test func aLinkThatCannotBeFollowedTakesThePaneToItsAddress() async throws {
        let followed = Followed(site)
        try await followed.show(site.url("/start"))
        try await followed.run(#"document.getElementById("gone").click()"#)
        try await wait(for: "the failure") { followed.page.failure != nil }
        #expect(followed.moves == [.went(site.url("/gone"))])
        #expect(followed.page.failure?.url == site.url("/gone"))

        // Going back returns to the page the link was on, which never went away.
        followed.page.show(site.url("/start"))
        #expect(followed.page.failure == nil)
        try await Task.sleep(for: .milliseconds(200))
        #expect(site.asked == ["/start", "/gone"])
    }

    @Test func aPagesQuestionIsAnsweredOnce() async throws {
        let followed = Followed(site)
        try await followed.show(site.url("/start"))
        let asking = Task { try await followed.run(#"window.answer = confirm("Sure?")"#) }
        try await wait(for: "the question") { followed.page.dialog != nil }
        #expect(followed.page.dialog?.message == "Sure?")
        #expect(followed.page.dialog?.site == "site")
        followed.page.answerDialog("")
        #expect(followed.page.dialog == nil)
        try await asking.value
        try await wait(for: "the answer") { !followed.page.isLoading }
        let answer = try await followed.page.webPage.callJavaScript("return window.answer") as? Bool
        #expect(answer == true)
    }
}

/// Browsers in the app: a pane's history following its page.
@MainActor
@Suite(.serialized) struct BrowserPaneTests {
    let site = TestSite()

    /// An app with a workspace open, whose browsers load the test's site.
    private func makeState() async throws -> (AppState, Scratch) {
        let scratch = try Scratch()
        try scratch.write("notes\n", to: "notes.txt")
        let state = AppState(defaults: nil)
        state.browserConfiguration = { [site] in site.configuration() }
        await state.openWorkspace(at: scratch.url)
        return (state, scratch)
    }

    /// Does what the pane's view does when its route changes: tells the page where the route is.
    private func sync(_ state: AppState) -> BrowserPage? {
        guard let pane = state.panes.focusedPane, case .web(let url?) = pane.route else { return nil }
        let page = state.browser(in: pane.id)
        page.show(url)
        return page
    }

    @Test func aNewBrowserGoesBesideWhatIsShowingAndFillsAnEmptyPane() async throws {
        let (state, scratch) = try await makeState()
        _ = scratch
        #expect(state.panes.tab?.panes.count == 1)
        state.openBrowser()
        #expect(state.panes.tab?.panes.count == 2, "The folder keeps its pane")
        #expect(state.panes.focusedPane?.route == .web(nil))
        #expect(state.focusedBrowser?.url == nil)

        state.panes.newTab()
        state.openBrowser(at: site.url("/start"))
        #expect(state.panes.tab?.panes.count == 1)
        #expect(state.panes.focusedPane?.route == .web(site.url("/start")))
    }

    @Test func aLinkFollowedInAPageIsAStepInThePanesHistory() async throws {
        let (state, scratch) = try await makeState()
        _ = scratch
        state.openBrowser(at: site.url("/start"))
        let paneID = try #require(state.panes.focusedPane?.id)
        let page = try #require(sync(state))
        try await wait(for: "the page") { page.shown == site.url("/start") && !page.isLoading }
        try await wait(for: "the title") { state.pageTitle(for: site.url("/start")) == "Start" }

        // Focus is somewhere else when the page moves, and stays there.
        state.panes.focusNeighbor(.left)
        let focused = state.panes.focusedPane?.id
        #expect(focused != paneID)
        _ = try await page.webPage.callJavaScript(#"document.getElementById("next").click()"#)
        try await wait(for: "the pane to follow") { state.panes.tab?.pane(paneID)?.route == .web(site.url("/next")) }
        #expect(state.panes.focusedPane?.id == focused)
        let history = try #require(state.panes.tab?.pane(paneID)?.history)
        #expect(history.entries.suffix(2) == [.web(site.url("/start")), .web(site.url("/next"))])
        #expect(history.canGoBack)

        // Back is the pane's, and the page goes with it without loading again.
        state.panes.focus(paneID)
        state.panes.goBack()
        #expect(state.panes.focusedPane?.route == .web(site.url("/start")))
        _ = sync(state)
        try await wait(for: "the page to go back") { page.shown == site.url("/start") && !page.isLoading }
        #expect(page.webPage.backForwardList.forwardList.first?.url == site.url("/next"))
        #expect(site.asked == ["/start", "/next"])

        // A step the page takes through its own history is the pane's step too.
        _ = try await page.webPage.callJavaScript("history.forward()")
        try await wait(for: "the pane to go forward") { state.panes.focusedPane?.route == .web(site.url("/next")) }
        #expect(state.panes.focusedPane?.history.entries.count == history.entries.count, "Forward, not a new entry")
        #expect(state.panes.focusedPane?.history.canGoForward == false)
    }

    @Test func aPageIsLetGoWhenItsPaneClosesOrShowsSomethingElse() async throws {
        let (state, scratch) = try await makeState()
        _ = scratch
        state.openBrowser(at: site.url("/start"))
        let paneID = try #require(state.panes.focusedPane?.id)
        let page = try #require(sync(state))
        #expect(state.browsers[paneID] === page)

        state.panes.open(.file("notes.txt"))
        state.panesChanged()
        #expect(state.browsers[paneID] == nil, "A pane that went on to a file has no page")

        state.panes.goBack()
        let again = try #require(sync(state))
        #expect(again !== page)
        state.panes.closePane()
        state.panesChanged()
        #expect(state.browsers.isEmpty)
    }

    @Test func theCommandsFollowWhatTheFocusedPaneShows() async throws {
        let (state, scratch) = try await makeState()
        _ = scratch
        func ids() -> [String] { state.browserCommands(typesInPalette: false).map(\.id) }
        #expect(ids() == ["browser.location", "browser.new"])

        // Open Location from a pane that isn't a browser opens one.
        state.panes.run(state.openLocationCommand(typesInPalette: false))
        #expect(state.panes.focusedPane?.route == .web(nil))
        #expect(ids() == ["browser.location", "browser.new"], "A browser that is nowhere has no page to reload")

        state.panes.open(.web(site.url("/start")))
        #expect(ids() == ["browser.location", "browser.new", "browser.reload", "browser.elsewhere", "browser.copy"])

        // A phone types the address into the search, starting from where the browser is.
        let prompt = try #require(state.openLocationCommand(typesInPalette: true).prompt?())
        #expect(prompt.text == site.url("/start").absoluteString)
        try prompt.submit?("example.com")
        #expect(state.panes.focusedPane?.route == .web(URL(string: "https://example.com")))
        #expect(state.panes.focusedPane?.history.canGoBack == true)
        #expect(throws: PaneCommandRefusal.self) { try prompt.submit?("  ") }
    }
}

extension TextViewerTests {

    /// A browser in the app's window. It is a part of `TextViewerTests` because it types, and tests that type
    /// share one window and run one at a time.
    @MainActor
    @Suite(.serialized) struct BrowserWindow {
        let site = TestSite()

        private func fields(in view: NSView?) -> [NSTextField] {
            guard let view else { return [] }
            return ((view as? NSTextField).map { [$0] } ?? []) + view.subviews.flatMap(fields)
        }

        @Test func anAddressTypedInTheTitleBarIsGoneToAndThePageTakesTheKeyboard() async throws {
            // The pages are on this machine's own server, so that whatever the field is left holding is an
            // address here. Text that isn't an address would be searched for on the web.
            let server = try await TestServer(redirects: [:], pages: ["/start": "<title>Start</title>", "/next": "<title>Next</title>"])
            let scratch = try Scratch()
            try scratch.write("notes\n", to: "notes.txt")
            let state = AppState(defaults: nil)
            state.browserConfiguration = { [site] in site.configuration() }
            await state.openWorkspace(at: scratch.url)
            state.openBrowser()
            let hosted = TextViewerTests().show(state, scratch: scratch)
            let paneID = try #require(state.panes.focusedPane?.id)

            // A browser that is nowhere yet starts with its address being typed.
            try await wait(for: "the address field") { fields(in: hosted.window.contentView).first?.currentEditor() != nil }
            // An address that needs no network.
            try await hosted.type("about:blank")
            try await hosted.press(TextViewerTests.return)
            #expect(state.panes.focusedPane?.route == .web(URL(string: "about:blank")))

            let page = state.browser(in: paneID)
            try await wait(for: "the page to have the keyboard") {
                hosted.window.firstResponder is WKWebView
            }

            // The pane's route says where the page is, wherever that came from.
            state.panes.open(.web(server.url("/start")))
            try await wait(for: "the page") { page.shown == server.url("/start") && !page.isLoading }
            #expect(state.browsers[paneID] === page, "One page shows every address the pane goes to")

            // Open Location takes the keyboard back to the title bar, with the address ready to be replaced.
            state.panes.run(state.openLocationCommand(typesInPalette: false))
            try await wait(for: "the address field") { fields(in: hosted.window.contentView).first?.currentEditor() != nil }
            let field = try #require(fields(in: hosted.window.contentView).first)
            #expect(field.stringValue == server.url("/start").absoluteString)
            #expect(field.currentEditor()?.selectedRange.length == (field.stringValue as NSString).length)

            // Escape leaves the address as it was and gives the keyboard back to the page.
            try await hosted.press(TextViewerTests.escape)
            try await wait(for: "the page to have the keyboard again") { hosted.window.firstResponder is WKWebView }
            #expect(state.panes.focusedPane?.route == .web(server.url("/start")))

            // The keyboard goes with the focus from one browser to the next, and leaves a page whose pane
            // lost it.
            state.panes.open(.web(server.url("/next")), in: .split(.right))
            try await wait(for: "the new page to have the keyboard") {
                (hosted.window.firstResponder as? WKWebView)?.url == server.url("/next")
            }
            state.panes.focusNeighbor(.left)
            try await wait(for: "the first page to have the keyboard") {
                (hosted.window.firstResponder as? WKWebView)?.url == server.url("/start")
            }
        }
    }
}
