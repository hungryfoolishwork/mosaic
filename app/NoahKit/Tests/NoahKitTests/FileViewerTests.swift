import Foundation
import NoahCore
import NoahProtocol
import PaneKit
import Testing

@testable import NoahKit

@Suite struct FileTypeTests {

    @Test func noahsOwnTypesGoByExtensionWhateverItsCase() {
        #expect(FileType(name: "Notes.md") == .markdown)
        #expect(FileType(name: "Notes.MDOWN") == .markdown)
        #expect(FileType(name: "notes.txt") == .prose)
        #expect(FileType(name: "App.SWIFT") == .code)
        #expect(FileType(name: "Package.resolved") == .config)
        #expect(FileType(name: "people.csv") == .table)
        #expect(FileType(name: "photo.jpeg") == .image)
        #expect(FileType(name: "song.flac") == .audio)
    }

    @Test func theSystemAnswersForEverythingElse() {
        #expect(FileType(name: "paper.pdf").family == .document)
        #expect(FileType(name: "letter.rtf").family == .document)
        #expect(FileType(name: "clip.mov").family == .video)
        #expect(FileType(name: "scan.psd").family == .image)
        #expect(FileType(name: "paper.pdf").id == "com.adobe.pdf")
        // Asking twice gives the same answer.
        #expect(FileType(name: "paper.PDF") == FileType(name: "paper.pdf"))
    }

    @Test func aFileNothingIsKnownAboutIsOther() {
        #expect(FileType(name: "Makefile") == .other)
        #expect(FileType(name: "data.zzqqx") == .other)
    }

    @Test func aFolderShownAsAFileIsAPackageUnlessNoahHasATypeForIt() {
        #expect(FileType(name: "Noah.app", isDirectory: true) == .package)
        #expect(FileType(name: "Plain Folder", isDirectory: true) == .package)
        #expect(FileType(name: "Notes.md", isDirectory: true) == .markdown)
    }

    @Test func onlyProseIsSetInTheTextFontAndMarkdownAsWrittenIsSource() {
        #expect(!FileType.prose.isMonospaced)
        #expect(FileType.markdown.isMonospaced)
        #expect(FileType.code.isMonospaced)
        #expect(FileType.other.isMonospaced)
    }
}

@Suite struct FileInfoTests {

    @Test func aFileIsTextWhenItsStartReadsAsText() throws {
        let scratch = try Scratch()
        try scratch.write("# Hello", to: "a.md")
        try scratch.write("", to: "empty.txt")
        try scratch.write("Hello".data(using: .utf16)!, to: "wide.txt")
        try scratch.write(Data([0x89, 0x50, 0x4E, 0x47, 0x00, 0x01, 0x02]), to: "image.png")
        try scratch.write(Data([0x00, 0x01, 0x02]), to: "broken.md")

        func info(_ name: String) -> FileInfo? { FileInfo.inspect(scratch.url.appending(path: name)) }
        #expect(info("a.md") == FileInfo(type: .markdown, isText: true))
        #expect(info("empty.txt") == FileInfo(type: .prose, isText: true))
        #expect(info("wide.txt") == FileInfo(type: .prose, isText: true))
        #expect(info("image.png") == FileInfo(type: .image, isText: false))
        #expect(info("broken.md") == FileInfo(type: .markdown, isText: false))
    }

    @Test func aFolderIsAPackageAndAMissingFileIsNothing() throws {
        let scratch = try Scratch()
        try scratch.makeFolder("Thing.bundle")
        #expect(FileInfo.inspect(scratch.url.appending(path: "Thing.bundle")) == FileInfo(type: .package, isText: false))
        #expect(FileInfo.inspect(scratch.url.appending(path: "nope.txt")) == nil)
    }

    @MainActor
    @Test func aWorkspaceRemembersWhatItFound() async throws {
        let scratch = try Scratch()
        try scratch.write("Hello", to: "a.txt")
        let files = try await Opened(scratch.url).files

        #expect(files.info(for: "a.txt") == nil)
        await files.inspect("a.txt")
        #expect(files.info(for: "a.txt") == FileInfo(type: .prose, isText: true))

        // A file that has gone is forgotten.
        try FileManager.default.removeItem(at: scratch.url.appending(path: "a.txt"))
        await files.inspect("a.txt")
        #expect(files.info(for: "a.txt") == nil)
    }
}

@MainActor
@Suite struct FileViewerTests {

    private func viewers(_ name: String, isText: Bool) -> [String] {
        FileViewers.viewers(for: FileInfo(type: FileType(name: name), isText: isText)).map(\.id)
    }

    @Test func everyViewerHasItsOwnID() {
        let ids = FileViewers.all.map(\.id)
        #expect(Set(ids).count == ids.count)
    }

    @Test func theViewerMadeForAFileComesFirstAndOtherWaysToLookFollow() {
        #expect(viewers("Notes.md", isText: true) == ["markdown", "text", "quicklook"])
        #expect(viewers("App.swift", isText: true) == ["text", "quicklook"])
        #expect(viewers("Makefile", isText: true) == ["text", "quicklook"])
        #expect(viewers("photo.png", isText: false) == ["image", "quicklook"])
        #expect(viewers("paper.pdf", isText: false) == ["quicklook"])
        #expect(viewers("song.mp3", isText: false) == ["quicklook"])
        // Rich text is laid out by the system, and can still be read as it is written.
        #expect(viewers("letter.rtf", isText: true) == ["quicklook", "text"])
    }

    @Test func aFileThatIsNotWhatItsNameSaysFallsToQuickLook() {
        #expect(viewers("broken.md", isText: false) == ["quicklook"])
        #expect(viewers("data.zzqqx", isText: false) == ["quicklook"])
        // A picture written as text isn't one the image viewer can read.
        #expect(viewers("drawing.png", isText: true) == ["text", "quicklook"])
    }

    @Test func aPackageIsShownByQuickLook() {
        let info = FileInfo(type: FileType(name: "Noah.app", isDirectory: true), isText: false)
        #expect(FileViewers.viewers(for: info).map(\.id) == ["quicklook"])
    }
}

/// The viewer a pane chose for its file. The choice is that pane's alone, and is kept in what the pane shows
/// (`Route.file`), so it goes with the pane's history, the saved layout and what other devices are shown.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct ViewerChoiceTests {

    private let markdown = FileInfo(type: .markdown, isText: true)

    /// A workspace with two Markdown files, a text file and a Markdown file that isn't text. Nothing is open.
    private func open(in state: AppState = AppState(defaults: nil)) async throws -> (state: AppState, scratch: Scratch) {
        let scratch = try Scratch()
        try scratch.write("# A\n", to: "a.md")
        try scratch.write("# B\n", to: "b.md")
        try scratch.write("plain\n", to: "a.txt")
        try scratch.write(Data([0x00, 0x01, 0x02]), to: "broken.md")
        try #require(await state.openWorkspace(at: scratch.url))
        return (state, scratch)
    }

    /// The viewer showing a pane's file, as the pane's view works it out once it has looked at the file.
    private func viewer(in pane: Pane<Route>?, of state: AppState) async throws -> String? {
        guard case .file(let path, let viewer) = pane?.route else { return nil }
        let info = try #require(await state.workspace?.inspect(path))
        return state.shownFile(at: path, info: info, viewer: viewer)?.viewer.id
    }

    /// Chooses a viewer for the focused pane's file, as "Show as" does.
    private func show(as viewer: String, in state: AppState) async throws {
        let showing = try await self.viewer(in: state.panes.focusedPane, of: state)
        try #require(showing != nil)
        state.show(try #require(state.focusedFile), with: viewer)
    }

    @Test func aChoiceChangesOnePaneAndNothingElse() async throws {
        let (state, scratch) = try await open()
        // The folder is removed when its scratch goes.
        defer { withExtendedLifetime(scratch) {} }
        // The same file in two panes, another Markdown file beside them, and the first again in a second tab.
        state.panes.open(.file("a.md"))
        state.panes.open(.file("a.md"), in: .split(.right))
        state.panes.open(.file("b.md"), in: .split(.right))
        let first = try #require(state.panes.tab)
        state.panes.open(.file("a.md"), in: .newTab)
        let second = try #require(state.panes.tab)
        state.panes.selectTab(first.id)
        let panes = first.panes.map(\.id)
        state.panes.focus(panes[1])

        try await show(as: "text", in: state)

        let tab = try #require(state.panes.workspace?.tab(first.id))
        #expect(tab.panes.map(\.route) == [.file("a.md"), .file("a.md", viewer: "text"), .file("b.md")])
        // One file, read in one pane and written in the pane beside it.
        #expect(try await viewer(in: tab.pane(panes[0]), of: state) == "markdown")
        #expect(try await viewer(in: tab.pane(panes[1]), of: state) == "text")
        #expect(try await viewer(in: tab.pane(panes[2]), of: state) == "markdown")
        // The other tab is as it was.
        #expect(state.panes.workspace?.tab(second.id) == second)
        #expect(try await viewer(in: second.panes.first, of: state) == "markdown")
        // Nothing was added to the pane's history, and nothing else about the tab moved.
        #expect(tab.pane(panes[1])?.history.entries.count == 1)
        #expect(tab.focusedPaneID == panes[1])
        #expect(tab.layout == first.layout)
    }

    @Test func aFileOpenedInAPaneIsShownByItsDefaultAndBackAndForwardReturnToEachAsItWasShown() async throws {
        let (state, scratch) = try await open()
        // The folder is removed when its scratch goes.
        defer { withExtendedLifetime(scratch) {} }
        func focused() async throws -> String? { try await viewer(in: state.panes.focusedPane, of: state) }

        // The pane starts on the workspace's folder, as a workspace that was just opened does.
        state.panes.open(.file("a.md"))
        try await show(as: "text", in: state)
        // Another file opened in the same pane starts with its own default, whatever the pane showed before.
        state.panes.open(.file("b.md"))
        #expect(state.panes.focusedPane?.route == .file("b.md"))
        #expect(try await focused() == "markdown")
        try await show(as: "quicklook", in: state)
        // So does the first file, opened again.
        state.panes.open(.file("a.md"))
        #expect(try await focused() == "markdown")
        #expect(state.panes.focusedPane?.history.entries == [
            .folder(""), .file("a.md", viewer: "text"), .file("b.md", viewer: "quicklook"), .file("a.md"),
        ])

        state.panes.goBack()
        #expect(try await focused() == "quicklook")
        state.panes.goBack()
        #expect(state.panes.focusedPane?.route == .file("a.md", viewer: "text"))
        #expect(try await focused() == "text")
        state.panes.goForward()
        #expect(try await focused() == "quicklook")
        state.panes.goForward()
        #expect(try await focused() == "markdown")

        // A choice made after going back changes that entry, and what is ahead of it stays ahead.
        state.panes.goBack()
        try await show(as: "text", in: state)
        #expect(state.panes.focusedPane?.history.entries == [
            .folder(""), .file("a.md", viewer: "text"), .file("b.md", viewer: "text"), .file("a.md"),
        ])
        #expect(state.panes.focusedPane?.history.canGoForward == true)
    }

    @Test func choosingTheDefaultAgainLeavesNoChoice() async throws {
        let (state, scratch) = try await open()
        // The folder is removed when its scratch goes.
        defer { withExtendedLifetime(scratch) {} }
        state.panes.open(.file("a.md"))
        try await show(as: "text", in: state)
        #expect(state.panes.focusedPane?.route == .file("a.md", viewer: "text"))
        try await show(as: "markdown", in: state)
        // The pane shows the file as one opened from a list is shown, so a later change to the defaults is
        // followed.
        #expect(state.panes.focusedPane?.route == .file("a.md"))
    }

    @Test func aViewerThatCantShowTheFileIsNotChosen() async throws {
        let (state, scratch) = try await open()
        // The folder is removed when its scratch goes.
        defer { withExtendedLifetime(scratch) {} }
        state.panes.open(.file("a.md"))
        try await show(as: "image", in: state)
        #expect(state.panes.focusedPane?.route == .file("a.md"))
        try await show(as: "no such viewer", in: state)
        #expect(state.panes.focusedPane?.route == .file("a.md"))
    }

    @Test func aChoiceThatNoLongerSuitsTheFileFallsBackToTheDefault() async throws {
        let (state, scratch) = try await open()
        // A choice the file can't use, such as one made before the file stopped being text.
        let broken = FileInfo(type: .markdown, isText: false)
        #expect(state.shownFile(at: "broken.md", info: broken, viewer: "text")?.viewer.id == "quicklook")
        // A viewer this build doesn't have, as a later build might name, or an earlier one have had.
        #expect(state.shownFile(at: "a.md", info: markdown, viewer: "outline")?.viewer.id == "markdown")
        #expect(state.shownFile(at: "a.md", info: markdown, viewer: "text")?.viewer.id == "text")
        #expect(state.shownFile(at: "a.md", info: markdown)?.viewer.id == "markdown")

        // In a pane, such a file is shown by its default and offers every other way to show it.
        state.panes.open(.file("a.md", viewer: "outline"))
        #expect(try await viewer(in: state.panes.focusedPane, of: state) == "markdown")
        let file = try #require(state.focusedFile)
        #expect(state.fileCommands(for: file).map(\.title) == ["Reading Theme", "Show as Text", "Show as Quick Look"])
        // The text that was Markdown changes under a pane that was showing it as text.
        state.panes.open(.file("a.md", viewer: "text"))
        #expect(try await viewer(in: state.panes.focusedPane, of: state) == "text")
        try scratch.write(Data([0x00, 0x01, 0x02]), to: "a.md")
        #expect(try await viewer(in: state.panes.focusedPane, of: state) == "quicklook")
    }

    @Test func choicesComeBackOnTheNextLaunchEachInItsOwnPane() async throws {
        let suite = "NoahTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let (first, scratch) = try await open(in: AppState(restoringFrom: defaults))
        // The folder is removed when its scratch goes.
        defer { withExtendedLifetime(scratch) {} }
        first.panes.open(.file("a.md"))
        first.panes.open(.file("b.md"))
        try await show(as: "quicklook", in: first)
        first.panes.open(.file("a.md"), in: .split(.right))
        try await show(as: "text", in: first)
        first.savePanesNow()

        let second = AppState(restoringFrom: defaults)
        await second.ready()
        #expect(second.panes.state == first.panes.state)
        let panes = try #require(second.panes.tab?.panes)
        #expect(panes.map(\.route) == [.file("b.md", viewer: "quicklook"), .file("a.md", viewer: "text")])
        #expect(try await viewer(in: panes[0], of: second) == "quicklook")
        #expect(try await viewer(in: panes[1], of: second) == "text")
        // The history behind a pane comes back with it.
        second.panes.goBack(panes[0].id)
        #expect(try await viewer(in: second.panes.tab?.pane(panes[0].id), of: second) == "markdown")
    }

    @Test func theOldSettingsForEveryFileOfATypeAreNoLongerRead() async throws {
        let suite = "NoahTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        // As the builds before this one saved them: a viewer for each type, and before that a switch for
        // Markdown shown as written.
        defaults.set(["markdown": "text"], forKey: "viewers.choices")
        defaults.set(true, forKey: "markdown.showsSource")

        let (state, scratch) = try await open(in: AppState(restoringFrom: defaults))
        // The folder is removed when its scratch goes.
        defer { withExtendedLifetime(scratch) {} }
        state.panes.open(.file("a.md"))
        #expect(try await viewer(in: state.panes.focusedPane, of: state) == "markdown")
        // Choosing in a pane writes nothing there either.
        try await show(as: "text", in: state)
        try await show(as: "markdown", in: state)
        #expect(defaults.dictionary(forKey: "viewers.choices") as? [String: String] == ["markdown": "text"])
    }

    @Test func theFocusedPanesFileOffersItsViewersCommandsAndTheOtherWaysToShowIt() async throws {
        let (state, scratch) = try await open()
        // The folder is removed when its scratch goes.
        defer { withExtendedLifetime(scratch) {} }
        let files = try #require(state.workspace)

        // A folder has no viewer, and a file has none until it has been looked at.
        state.panes.open(.folder(""))
        #expect(state.focusedFile == nil)
        state.panes.open(.file("a.md"))
        #expect(state.focusedFile == nil)

        await files.inspect("a.md")
        let file = try #require(state.focusedFile)
        #expect(file.viewer.id == "markdown")
        #expect(state.fileCommands(for: file).map(\.title) == ["Reading Theme", "Show as Text", "Show as Quick Look"])

        try #require(state.fileCommands(for: file).first { $0.title == "Show as Text" }).action()
        let shown = try #require(state.focusedFile)
        #expect(shown.viewer.id == "text")
        #expect(state.fileCommands(for: shown).map(\.title) == ["Show as Markdown", "Show as Quick Look"])

        // The commands are the focused pane's. Beside a pane showing the file as text, a pane that reads it
        // offers what a reading pane does, and its command changes that pane.
        let written = try #require(state.panes.focusedPane?.id)
        state.panes.open(.file("a.md"), in: .split(.right))
        let reading = try #require(state.focusedFile)
        #expect(reading.viewer.id == "markdown")
        #expect(state.fileCommands(for: reading).map(\.title) == ["Reading Theme", "Show as Text", "Show as Quick Look"])
        try #require(state.fileCommands(for: reading).first { $0.title == "Show as Quick Look" }).action()
        #expect(state.panes.tab?.panes.map(\.route) == [.file("a.md", viewer: "text"), .file("a.md", viewer: "quicklook")])

        // A command kept from before the focus moved, as an open palette keeps one, changes nothing in the
        // pane that now has it when that pane shows another file.
        state.panes.open(.file("b.md"))
        await files.inspect("b.md")
        state.show(reading, with: "text")
        #expect(state.panes.focusedPane?.route == .file("b.md"))
        #expect(state.panes.tab?.pane(written)?.route == .file("a.md", viewer: "text"))
    }
}

/// How a route is written, which is how a pane's choice of viewer is saved and shared, and what a build from
/// before there was a choice makes of it.
@MainActor
@Suite struct ViewerChoiceCodingTests {

    /// `Route` as it was before a file's route had a viewer, which is how an older build reads a layout.
    private enum EarlierRoute: Hashable, Codable, Sendable {
        case settings
        case folder(String)
        case file(String)
        case agent(String)
    }

    private func json(_ value: some Encodable) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }

    @Test func aRouteWithoutAChoiceIsWrittenAsItAlwaysWas() throws {
        #expect(try json(Route.file("a.md")) == #"{"file":{"_0":"a.md"}}"#)
        #expect(try json(Route.file("a.md", viewer: "text")) == #"{"file":{"_0":"a.md","viewer":"text"}}"#)
        #expect(try json(Route.file("a.md")) == json(EarlierRoute.file("a.md")))
        #expect(try json(Route.folder("Books")) == json(EarlierRoute.folder("Books")))
        #expect(try json(Route.agent("")) == json(EarlierRoute.agent("")))
        #expect(try json(Route.settings) == json(EarlierRoute.settings))
        // A choice comes back as it was written.
        let coded = try JSONEncoder().encode([Route.file("a.md", viewer: "text"), .file("a.md")])
        #expect(try JSONDecoder().decode([Route].self, from: coded) == [.file("a.md", viewer: "text"), .file("a.md")])
    }

    @Test func aLayoutFromBeforeThereWasAChoiceStillLoads() throws {
        // A tab as an earlier build saved it and offered it to the host: two panes, the first with history.
        var tab = PaneTab<EarlierRoute>(route: .folder(""))
        let first = try #require(tab.focusedPaneID)
        tab.updateHistory(of: first) { $0.push(.file("a.md")) }
        tab.addPane(.agent("Books"))
        let earlier = PaneState(workspaces: [Workspace(id: "w", tabs: [tab])])

        // On disk, where the whole state is saved.
        let state = try JSONDecoder().decode(PaneState<Route>.self, from: try JSONEncoder().encode(earlier))
        #expect(state.workspaces.first?.tabs.first?.panes.map(\.route) == [.file("a.md"), .agent("Books")])
        #expect(state.workspaces.first?.tabs.first?.pane(first)?.history.entries == [.folder(""), .file("a.md")])
        #expect(state.workspaces.first?.tabs.first?.layout == tab.layout)
        // With the host, which holds what a workspace's `shared` gave.
        let held = try JSONEncoder().encode(earlier.workspaces[0].shared)
        let shared = try JSONDecoder().decode(Workspace<Route>.self, from: held)
        #expect(shared.tabs.first?.panes.map(\.route) == [.file("a.md"), .agent("Books")])
        // Taken in and offered again with nothing changed, it is byte for byte what the earlier build wrote.
        #expect(try json(shared.shared) == json(earlier.workspaces[0].shared))
    }

    @Test func anEarlierBuildReadsALayoutFromThisOneWithoutItsChoices() throws {
        var tab = PaneTab<Route>(route: .file("a.md"))
        tab.addPane(.file("a.md", viewer: "text"))
        let written = try #require(tab.focusedPaneID)
        tab.updateHistory(of: written) { $0.push(.file("b.md", viewer: "quicklook")) }
        let workspace = Workspace(id: "w", tabs: [tab])

        // The earlier build takes the layout, panes, history and split, and drops what it doesn't know.
        let held = try JSONEncoder().encode(workspace.shared)
        let earlier = try JSONDecoder().decode(Workspace<EarlierRoute>.self, from: held)
        #expect(earlier.tabs.first?.panes.map(\.route) == [.file("a.md"), .file("b.md")])
        #expect(earlier.tabs.first?.pane(written)?.history.entries == [.file("a.md"), .file("b.md")])
        #expect(earlier.tabs.first?.layout == tab.layout)

        // What it offers back after any change of its own has no choices in it, so adopting that puts every
        // pane of the workspace back to its file's default here.
        var mine = workspace
        mine.adopt(try JSONDecoder().decode(Workspace<Route>.self, from: try JSONEncoder().encode(earlier.shared)))
        #expect(mine.tabs.first?.panes.map(\.route) == [.file("a.md"), .file("b.md")])
        #expect(mine.tabs.first?.pane(written)?.history.entries == [.file("a.md"), .file("b.md")])
    }
}
