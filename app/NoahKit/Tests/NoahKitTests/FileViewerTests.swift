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

@MainActor
@Suite struct ViewerChoiceTests {

    private let markdown = FileInfo(type: .markdown, isText: true)

    @Test func aChoiceAppliesToEveryFileOfTheType() throws {
        let state = AppState(defaults: nil)
        let file = try #require(state.shownFile(at: "a.md", info: markdown))
        #expect(file.viewer.id == "markdown")

        state.show(file, with: "text")
        #expect(state.shownFile(at: "b.md", info: markdown)?.viewer.id == "text")
        // Other types are shown as they were.
        #expect(state.shownFile(at: "a.txt", info: FileInfo(type: .prose, isText: true))?.viewer.id == "text")
        #expect(state.shownFile(at: "a.png", info: FileInfo(type: .image, isText: false))?.viewer.id == "image")
    }

    @Test func choosingTheDefaultAgainForgetsTheChoice() throws {
        let state = AppState(defaults: nil)
        let file = try #require(state.shownFile(at: "a.md", info: markdown))
        state.show(file, with: "text")
        #expect(state.viewerChoices == ["markdown": "text"])
        state.show(file, with: "markdown")
        #expect(state.viewerChoices.isEmpty)
    }

    @Test func aViewerThatCantShowTheFileIsNotChosen() throws {
        let state = AppState(defaults: nil)
        let file = try #require(state.shownFile(at: "a.md", info: markdown))
        state.show(file, with: "image")
        #expect(state.viewerChoices.isEmpty)

        // A saved choice the file can't use, such as one for a file that turned out not to be text, is passed over.
        state.viewerChoices = ["markdown": "text"]
        #expect(state.shownFile(at: "broken.md", info: FileInfo(type: .markdown, isText: false))?.viewer.id == "quicklook")
    }

    @Test func choicesComeBackOnTheNextLaunch() throws {
        let suite = "NoahTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let first = AppState(restoringFrom: defaults)
        #expect(first.viewerChoices.isEmpty)
        let file = try #require(first.shownFile(at: "a.md", info: markdown))
        first.show(file, with: "quicklook")

        let second = AppState(restoringFrom: defaults)
        #expect(second.viewerChoices == ["markdown": "quicklook"])
    }

    @Test func theOldSettingForMarkdownSourceIsReadAsAChoice() throws {
        let suite = "NoahTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "markdown.showsSource")

        let state = AppState(restoringFrom: defaults)
        #expect(state.shownFile(at: "a.md", info: markdown)?.viewer.id == "text")

        // Once a choice is saved the old setting no longer counts.
        let file = try #require(state.shownFile(at: "a.md", info: markdown))
        state.show(file, with: "markdown")
        #expect(AppState(restoringFrom: defaults).viewerChoices.isEmpty)
    }

    @Test func theFocusedPanesFileOffersItsViewersCommandsAndTheOtherWaysToShowIt() async throws {
        let scratch = try Scratch()
        try scratch.write("# Hello", to: "a.md")
        let state = AppState(defaults: nil)
        await state.openWorkspace(at: scratch.url)
        let files = try #require(state.workspace)

        // A folder has no viewer, and a file has none until it has been looked at.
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
    }
}
