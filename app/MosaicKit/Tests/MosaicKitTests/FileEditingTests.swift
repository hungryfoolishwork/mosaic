import Foundation
import Testing

@testable import MosaicKit

@Suite struct FileEditingReadTests {

    private func read(_ name: String, in scratch: Scratch, limit: Int = FileContents.limit) -> FileEditing.Read {
        FileEditing.read(scratch.url.appending(path: name), limit: limit)
    }

    @Test func plainUTF8TextCanBeEdited() throws {
        let scratch = try Scratch()
        try scratch.write("# Hello\r\nWörld\n", to: "a.md")
        try scratch.write("", to: "empty.txt")
        #expect(read("a.md", in: scratch) == .file(.init(text: "# Hello\r\nWörld\n")))
        #expect(read("empty.txt", in: scratch) == .file(.init(text: "")))
    }

    @Test func textThatWouldNotBeWrittenBackAsItWasReadIsReadOnly() throws {
        let scratch = try Scratch()
        try scratch.write("Hello".data(using: .utf16)!, to: "wide.txt")
        try scratch.write(Data([0xEF, 0xBB, 0xBF]) + Data("Hello".utf8), to: "marked.txt")
        try scratch.write(Data("caf".utf8) + Data([0xE9]), to: "latin.txt")
        try scratch.write("0123456789", to: "long.txt")

        #expect(read("wide.txt", in: scratch) == .file(.init(text: "Hello", readOnly: .encoding)))
        #expect(read("marked.txt", in: scratch) == .file(.init(text: "Hello", readOnly: .encoding)))
        #expect(read("latin.txt", in: scratch) == .file(.init(text: "caf\u{FFFD}", readOnly: .encoding)))
        #expect(read("long.txt", in: scratch, limit: 4) == .file(.init(text: "0123", readOnly: .truncated)))
        // Exactly as long as the limit is all of it.
        #expect(read("long.txt", in: scratch, limit: 10) == .file(.init(text: "0123456789")))
    }

    @Test func aFileThatMayNotBeWrittenToIsReadOnly() throws {
        let scratch = try Scratch()
        try scratch.write("Hello", to: "locked.txt")
        let path = scratch.url.appending(path: "locked.txt").path(percentEncoded: false)
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: path)
        #expect(read("locked.txt", in: scratch) == .file(.init(text: "Hello", readOnly: .locked)))
    }

    @Test func whatIsNotTextIsUnreadableAndNothingIsMissing() throws {
        let scratch = try Scratch()
        try scratch.write(Data([0x89, 0x50, 0x00, 0x01]), to: "image.png")
        try scratch.makeFolder("Folder")
        #expect(read("image.png", in: scratch) == .unreadable)
        #expect(read("Folder", in: scratch) == .unreadable)
        #expect(read("nope.txt", in: scratch) == .missing)
    }

    @Test func whatToDoAboutTheDiskGoesByWhoChanged() {
        typealias Editing = FileEditing
        // Nothing new on disk, whether or not there are edits here.
        #expect(Editing.decide(saved: "a", buffer: "a", disk: "a") == .none)
        #expect(Editing.decide(saved: "a", buffer: "b", disk: "a") == .none)
        // The disk already has what the editor holds.
        #expect(Editing.decide(saved: "a", buffer: "b", disk: "b") == .none)
        #expect(Editing.decide(saved: "a", buffer: "a", disk: "b") == .reload)
        #expect(Editing.decide(saved: "a", buffer: "b", disk: "c") == .conflict)
        #expect(Editing.decide(saved: "a", buffer: "b", disk: nil) == .missing)
        #expect(Editing.decide(saved: "a", buffer: "a", disk: nil) == .missing)
    }

    @Test func aCopyOfUnsavedEditsGoesBesideTheFile() throws {
        let scratch = try Scratch()
        let plan = scratch.url.appending(path: "plan.md")
        #expect(FileEditing.asideURL(for: plan).lastPathComponent == "plan (unsaved).md")
        try scratch.write("", to: "plan (unsaved).md")
        #expect(FileEditing.asideURL(for: plan).lastPathComponent == "plan (unsaved 2).md")
        #expect(FileEditing.asideURL(for: scratch.url.appending(path: "Makefile")).lastPathComponent == "Makefile (unsaved)")
    }
}

@MainActor
@Suite struct FileEditingTests {

    private let scratch: Scratch
    private let url: URL

    init() throws {
        scratch = try Scratch()
        url = scratch.url.appending(path: "a.md")
        try scratch.write("one", to: "a.md")
    }

    private func onDisk(_ name: String = "a.md") -> String? {
        try? String(contentsOf: scratch.url.appending(path: name), encoding: .utf8)
    }

    /// An editor that has read the file.
    private func opened(saveDelay: Duration = .seconds(60)) async -> FileEditing {
        let editing = FileEditing(url: url, saveDelay: saveDelay)
        await editing.diskCheck()
        return editing
    }

    @Test func theFirstLookShowsTheFile() async {
        let editing = FileEditing(url: url, saveDelay: .seconds(60))
        #expect(!editing.isLoaded)
        #expect(!editing.hasText)

        await editing.diskCheck()
        #expect(editing.isLoaded)
        #expect(editing.hasText)
        #expect(editing.text == "one")
        #expect(editing.isEditable)
        #expect(!editing.isDirty)
        #expect(editing.status == .editing)
    }

    @Test func aFileThatIsNotTextHasNoneToShow() async throws {
        try scratch.write(Data([0x00, 0x01]), to: "a.md")
        let editing = await opened()
        #expect(editing.isLoaded)
        #expect(!editing.hasText)
        #expect(!editing.isEditable)

        // Text that turns up there later is shown.
        try scratch.write("text now", to: "a.md")
        await editing.diskCheck()
        #expect(editing.text == "text now")
        #expect(editing.isEditable)
    }

    @Test func editsAreWrittenOnFlush() async {
        let editing = await opened()
        var saves = 0
        editing.onSave = { saves += 1 }

        editing.text = "one two"
        #expect(editing.isDirty)
        #expect(onDisk() == "one")

        editing.flush()
        #expect(!editing.isDirty)
        #expect(onDisk() == "one two")
        #expect(saves == 1)

        // Nothing to save is nothing written.
        editing.flush()
        #expect(saves == 1)
    }

    @Test func editsAreSavedOnceTypingPauses() async throws {
        let editing = await opened(saveDelay: .milliseconds(20))
        editing.text = "one two"
        #expect(onDisk() == "one")
        try await Task.sleep(for: .milliseconds(300))
        #expect(onDisk() == "one two")
        #expect(!editing.isDirty)
    }

    @Test func textThatCantBeEditedIsNeverWritten() async throws {
        try scratch.write("Hello".data(using: .utf16)!, to: "a.md")
        let before = try Data(contentsOf: url)
        let editing = await opened()
        #expect(editing.text == "Hello")
        #expect(editing.readOnly == .encoding)
        #expect(!editing.isEditable)

        editing.text = "Changed"
        editing.leave()
        #expect(try Data(contentsOf: url) == before)
        #expect(onDisk("a (unsaved).md") == nil)
    }

    @Test func aChangeOnDiskIsShownWhenNothingIsUnsaved() async throws {
        let editing = await opened()
        try scratch.write("two", to: "a.md")
        await editing.diskCheck()
        #expect(editing.text == "two")
        #expect(!editing.isDirty)
        #expect(editing.status == .editing)
    }

    @Test func aChangeOnDiskUnderUnsavedEditsStopsSavingUntilASideIsPicked() async throws {
        let editing = await opened()
        editing.text = "mine"
        try scratch.write("theirs", to: "a.md")

        // The save looks first, and doesn't write over what it finds.
        editing.flush()
        #expect(editing.status == .changedOnDisk)
        #expect(editing.hasHeldEdits)
        #expect(onDisk() == "theirs")
        #expect(editing.text == "mine")

        editing.keepMine()
        #expect(editing.status == .editing)
        #expect(onDisk() == "mine")
        #expect(!editing.isDirty)
    }

    @Test func theDisksVersionCanBeTakenInstead() async throws {
        let editing = await opened()
        editing.text = "mine"
        try scratch.write("theirs", to: "a.md")
        await editing.diskCheck()
        #expect(editing.status == .changedOnDisk)

        editing.reload()
        #expect(editing.status == .editing)
        #expect(editing.text == "theirs")
        #expect(!editing.isDirty)
        #expect(onDisk() == "theirs")
    }

    @Test func aConflictEndsWhenTheDiskComesToMatch() async throws {
        let editing = await opened()
        editing.text = "mine"
        try scratch.write("theirs", to: "a.md")
        await editing.diskCheck()
        #expect(editing.status == .changedOnDisk)

        try scratch.write("mine", to: "a.md")
        await editing.diskCheck()
        #expect(editing.status == .editing)
        #expect(!editing.isDirty)
    }

    @Test func aFileThatIsGoneIsWrittenBackOnlyWhenAsked() async throws {
        let editing = await opened()
        editing.text = "mine"
        try FileManager.default.removeItem(at: url)

        editing.flush()
        #expect(editing.status == .missing)
        #expect(onDisk() == nil)

        editing.keepMine()
        #expect(editing.status == .editing)
        #expect(onDisk() == "mine")
    }

    @Test func leavingSavesAndPutsHeldEditsBesideTheFile() async throws {
        let saved = await opened()
        saved.text = "one two"
        saved.leave()
        #expect(onDisk() == "one two")
        #expect(onDisk("a (unsaved).md") == nil)

        let held = await opened()
        held.text = "mine"
        try scratch.write("theirs", to: "a.md")
        held.leave()
        #expect(onDisk() == "theirs")
        #expect(onDisk("a (unsaved).md") == "mine")
        // Nothing is held afterwards: the editor shows what is on disk.
        #expect(held.text == "theirs")
        #expect(!held.hasHeldEdits)
    }

    @Test func aFileThatStopsBeingTextIsNotWrittenOverUnasked() async throws {
        let editing = await opened()
        editing.text = "mine"
        try scratch.write(Data([0x00, 0x01, 0x02]), to: "a.md")
        editing.flush()
        #expect(editing.status == .changedOnDisk)
        #expect(try Data(contentsOf: url) == Data([0x00, 0x01, 0x02]))
    }

    @Test func aLookBegunBeforeAWriteDoesNotBringTheOldTextBack() async {
        let editing = await opened()
        let look = Task { await editing.diskCheck() }
        // Lets the look start, and stop to read the disk off the main thread.
        await Task.yield()
        editing.text = "one two"
        editing.flush()
        await look.value
        #expect(editing.text == "one two")
        #expect(onDisk() == "one two")
        #expect(!editing.isDirty)
    }

    @Test func aLinkIsWrittenThroughToItsFile() async throws {
        let link = scratch.url.appending(path: "link.md")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: url)
        let editing = FileEditing(url: link, saveDelay: .seconds(60))
        await editing.diskCheck()
        #expect(editing.text == "one")

        editing.text = "through"
        editing.flush()
        #expect(onDisk() == "through")
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: link.path(percentEncoded: false))) != nil)
    }
}
