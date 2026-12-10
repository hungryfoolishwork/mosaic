import SwiftUI
import MosaicProtocol
import PaneKit

extension AppState {

    // MARK: Pages

    /// The page of the browser in a pane, which is made the first time the pane shows one. It stays the same
    /// page for as long as the pane is a browser, wherever the pane goes and however often its view is made.
    func browser(in pane: UUID) -> BrowserPage {
        if let page = browsers[pane] { return page }
        let page = BrowserPage(configuration: browserConfiguration())
        page.onMove = { [weak self, weak page] move in
            guard let self, let page else { return }
            self.follow(move, of: page, in: pane)
        }
        page.onTitle = { [weak self] url, title in
            guard let self, self.pageTitles[url] != title else { return }
            self.pageTitles[url] = title
        }
        browsers[pane] = page
        return page
    }

    /// What the page at an address calls itself, once a browser has shown it.
    func pageTitle(for url: URL) -> String? {
        pageTitles[url]
    }

    /// Makes a pane's history follow a page that went somewhere by itself.
    ///
    /// The pane's focus is left where it is: a page can move with nobody looking at it.
    private func follow(_ move: BrowserMove, of page: BrowserPage, in paneID: UUID) {
        // The store changes the workspace that is showing. A page in another is left where its route has it.
        guard let pane = browserPane(paneID) else { return }
        let history = pane.history
        func address(at index: Int) -> URL? {
            guard history.entries.indices.contains(index), case .web(let url?) = history.entries[index] else { return nil }
            return url
        }

        switch move {
        case .went(let url):
            panes.pushRoute(.web(url), in: paneID)
        case .back(let url):
            // A step back in the page is a step back in the pane, when that is where the pane was.
            if let earlier = address(at: history.index - 1), page.stands(url, for: earlier) {
                panes.goBack(paneID)
            } else {
                panes.replaceRoute(.web(url), in: paneID)
            }
        case .forward(let url):
            if let later = address(at: history.index + 1), page.stands(url, for: later) {
                panes.goForward(paneID)
            } else {
                panes.pushRoute(.web(url), in: paneID)
            }
        }
        // The page is told at once where the route now is, so it knows it is already there.
        if case .web(let url?) = browserPane(paneID)?.route {
            page.show(url)
        }
    }

    /// A pane of the workspace that is showing, when it is a browser.
    private func browserPane(_ id: UUID) -> Pane<Route>? {
        guard let pane = panes.workspace?.tab(containing: id)?.pane(id), case .web = pane.route else { return nil }
        return pane
    }

    /// Lets go of the pages whose panes have closed or gone on to show something else. Called whenever the
    /// layout changes.
    func closeUnusedBrowsers() {
        guard !browsers.isEmpty else { return }
        let workspaces = panes.state.workspaces
        for (id, page) in browsers {
            let route = workspaces.lazy.compactMap { $0.tab(containing: id)?.pane(id)?.route }.first
            if case .web = route { continue }
            page.close()
            browsers[id] = nil
        }
        // Titles are kept for the addresses a pane could still go back to.
        if pageTitles.count > 500 {
            var kept = Set<URL>()
            for pane in workspaces.flatMap(\.tabs).flatMap(\.panes) {
                for case .web(let url?) in pane.history.entries { kept.insert(url) }
            }
            pageTitles = pageTitles.filter { kept.contains($0.key) }
        }
    }

    // MARK: Opening a browser

    /// The browser in the focused pane: its pane, the address it is at, and its page once it has one.
    var focusedBrowser: (pane: UUID, url: URL?, page: BrowserPage?)? {
        guard let pane = panes.focusedPane, case .web(let url) = pane.route else { return nil }
        return (pane.id, url, browsers[pane.id])
    }

    /// Opens a browser. An empty pane is filled. Anything else keeps what it shows, and the browser goes
    /// beside it.
    ///
    /// - Parameter url: Where the browser starts. Nil starts it nowhere, with its address field ready to be
    ///   typed in.
    func openBrowser(at url: URL? = nil) {
        if panes.focusedPane?.isEmpty == false {
            panes.open(.web(url), in: .split(.right))
        } else {
            panes.open(.web(url))
        }
    }

    /// Sends the focused pane's browser to an address, or opens a browser there when the pane shows something
    /// else.
    func browse(to url: URL) {
        if focusedBrowser != nil {
            panes.open(.web(url))
        } else {
            openBrowser(at: url)
        }
    }

    // MARK: Commands

    /// Open Location, which gets to an address field from anywhere: the focused browser's, or a new browser's
    /// when the focused pane shows something else.
    ///
    /// - Parameter typesInPalette: Asks for the address in the palette's prompt instead. A phone has no title
    ///   bar for the field to be in.
    func openLocationCommand(typesInPalette: Bool) -> PaneCommand {
        let id = "browser.location"
        let title = "Open Location…"
        let shortcut = KeyboardShortcut("l", modifiers: .command)
        let keywords = ["address", "url", "website", "web", "search", "browser", "go"]
        guard typesInPalette else {
            return PaneCommand(id: id, title: title, icon: FileEntry.browserIcon, shortcut: shortcut, keywords: keywords) {
                if self.focusedBrowser != nil {
                    self.panes.editAddress()
                } else {
                    self.openBrowser()
                }
            }
        }
        // A phone starts a browser from here, so this is among what an empty tab suggests.
        return PaneCommand(
            id: id, title: title, icon: FileEntry.browserIcon, shortcut: shortcut, keywords: keywords, isSuggested: true
        ) {
            PaneCommandPrompt(
                placeholder: BrowserAddress.placeholder, text: self.focusedBrowser?.url?.absoluteString ?? ""
            ) { typed in
                guard let url = BrowserAddress.url(for: typed) else { throw PaneCommandRefusal() }
                self.browse(to: url)
            }
        }
    }

    /// What the palette lists for browsers: the ways to open one, and what the focused pane's can do.
    func browserCommands(typesInPalette: Bool) -> [PaneCommand] {
        var commands = [openLocationCommand(typesInPalette: typesInPalette)]
        if !typesInPalette {
            commands.append(PaneCommand(
                id: "browser.new", title: "New Browser", icon: FileEntry.browserIcon,
                keywords: ["web", "website", "internet", "page", "safari"], isSuggested: true
            ) {
                self.openBrowser()
            })
        }
        return commands + pageCommands
    }

    /// What the page in the focused pane can do. Empty when the pane isn't a browser, or is one that hasn't
    /// been sent anywhere.
    var pageCommands: [PaneCommand] {
        guard let browser = focusedBrowser, let url = browser.url else { return [] }
        return [
            PaneCommand(
                id: "browser.reload", title: "Reload Page", icon: .symbol("arrow.clockwise"),
                shortcut: KeyboardShortcut("r", modifiers: .command), keywords: ["refresh"]
            ) {
                self.browser(in: browser.pane).reload()
            },
            PaneCommand(
                id: "browser.elsewhere", title: "Open in Default Browser", icon: .symbol("arrow.up.forward.square"),
                keywords: ["safari", "external", "system"]
            ) {
                BrowserPage.openElsewhere(url)
            },
            PaneCommand(
                id: "browser.copy", title: "Copy Link", icon: .symbol("link"), keywords: ["address", "url"]
            ) {
                Pasteboard.copy(url.absoluteString)
            },
        ]
    }
}
