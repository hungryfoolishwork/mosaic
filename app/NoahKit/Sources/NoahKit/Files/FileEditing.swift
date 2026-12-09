import Foundation
import Observation

/// A text file open in the editor: the text being edited, what is on disk, and saving between them.
///
/// Saving waits a second after the last keystroke, and happens at once when the editor goes away. A save
/// never writes over something it hasn't seen. It looks at the disk first, and when the file changed there
/// since it was read (another app, an agent, a checkout), the editor shows the disk's version if nothing is
/// unsaved here, and otherwise stops saving and asks. The same look is taken whenever the file may have
/// changed under it.
///
/// Only a file that can be written back as it was read is edited: all of it was read, it is UTF-8, and it
/// may be written to. Any other text is shown and can't be changed (`readOnly`).
@MainActor
@Observable
final class FileEditing {

    /// Where the editor stands with the file on disk.
    enum Status: Equatable, Sendable {
        /// Saved, or saving as the person types.
        case editing
        /// Changed on disk while there were unsaved edits here. Nothing is saved until the person picks a
        /// side.
        case changedOnDisk
        /// No longer on disk: renamed, moved or deleted elsewhere. Nothing is saved until the person asks
        /// for it to be written back.
        case missing
    }

    /// What to do about the disk, given what was last read or written there, what the editor holds, and
    /// what is there now (nil when the file is gone).
    enum DiskDecision: Equatable, Sendable {
        /// Nothing new on disk, or it already matches the editor.
        case none
        /// Changed on disk with nothing unsaved here: show the disk's version.
        case reload
        /// Changed on disk and here: ask.
        case conflict
        /// Gone from disk.
        case missing
    }

    /// Why a file's text can't be changed.
    enum ReadOnly: Equatable, Sendable {
        /// The file is longer than what is read, so writing the text back would cut it short.
        case truncated
        /// The file isn't UTF-8, or starts with a byte order mark, so the text written back wouldn't be the
        /// same bytes.
        case encoding
        /// The file may not be written to.
        case locked
        /// The file is on another device, and what is here is a copy of it.
        case copy
    }

    /// A file's text as it was read from disk.
    struct Disk: Equatable, Sendable {
        var text: String
        /// Nil for a file that can be edited.
        var readOnly: ReadOnly?
    }

    /// What a look at the disk found.
    enum Read: Equatable, Sendable {
        case file(Disk)
        case missing
        /// Something is there that isn't text.
        case unreadable
    }

    let url: URL

    /// The text in the editor.
    var text = "" {
        didSet {
            guard text != oldValue else { return }
            contentDidChange()
        }
    }
    private(set) var status: Status = .editing
    /// Whether the disk has been looked at yet.
    private(set) var isLoaded = false
    /// Why the last save failed, cleared by the next one that lands.
    private(set) var saveError: String?

    /// Called after each write, for whoever shows the folder to hear of it.
    @ObservationIgnored var onSave: () -> Void = {}

    /// The file as last read from or written to disk. Nil when there was no text to read.
    private var saved: Disk?
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    /// Set while the text is replaced from disk, so that isn't taken for an edit.
    @ObservationIgnored private var isReloading = false
    /// Goes up with every look at the disk and every write. A look taken off the main thread is dropped when
    /// this has moved on by the time it lands: what it read may already be out of date.
    @ObservationIgnored private var epoch = 0

    private let isCopy: Bool
    /// How long typing has to pause before a save.
    private let saveDelay: Duration
    /// How long a failed save waits before trying again.
    static let retryDelay: Duration = .seconds(5)

    /// - Parameters:
    ///   - isCopy: Whether the file at `url` is a copy of one on another device. A copy is shown and can't be
    ///     changed: nothing written to it would reach the file it was made from.
    ///   - saveDelay: How long typing has to pause before a save (`AppState.saveDelay`).
    init(url: URL, isCopy: Bool = false, saveDelay: Duration) {
        self.url = url
        self.isCopy = isCopy
        self.saveDelay = saveDelay
    }

    /// Whether there is text to show. False until the disk has been looked at, and when what is there isn't
    /// text.
    var hasText: Bool { saved != nil }

    /// Why the text can't be changed, or nil when it can.
    var readOnly: ReadOnly? { saved?.readOnly }

    /// Whether edits are taken and saved.
    var isEditable: Bool { saved != nil && saved?.readOnly == nil }

    /// Whether there are edits not yet on disk.
    var isDirty: Bool {
        guard let saved else { return false }
        return text != saved.text
    }

    /// Whether leaving now would throw edits away: there are some, and saving has stopped until the person
    /// picks a side, which `flush` won't do for them.
    var hasHeldEdits: Bool { isEditable && isDirty && status != .editing }

    nonisolated static func decide(saved: String?, buffer: String, disk: String?) -> DiskDecision {
        guard let disk else { return .missing }
        if disk == saved || disk == buffer { return .none }
        return buffer == saved ? .reload : .conflict
    }

    // MARK: Reading

    /// Looks at the disk, off the main thread: the first time to read the file, and again after anything that
    /// may have changed it, such as the folder changing or the app coming back to the front.
    func diskCheck() async {
        epoch += 1
        let started = epoch
        let read = await Self.load(url)
        // A write or a later look has happened since. Whatever is on disk now, this isn't it.
        guard started == epoch else { return }
        take(read)
    }

    /// `diskCheck`, on the calling thread, for when what follows can't wait.
    func diskCheckNow() {
        epoch += 1
        take(Self.read(url))
    }

    /// The disk's version wins: unsaved edits here are dropped.
    func reload() {
        saveTask?.cancel()
        epoch += 1
        show(marked(Self.read(url)))
    }

    /// What was read, as the editor is to treat it: a copy of a file on another device is never changed.
    private func marked(_ read: Read) -> Read {
        guard isCopy, case .file(var disk) = read, disk.readOnly == nil else { return read }
        disk.readOnly = .copy
        return .file(disk)
    }

    private func take(_ read: Read) {
        let read = marked(read)
        // With nothing shown yet, whatever is there is what to show.
        guard isLoaded, saved != nil else { return show(read) }
        let disk: Disk?
        switch read {
        case .file(let file):
            disk = file
        case .missing:
            disk = nil
        case .unreadable:
            // Not text any more. Edits here aren't written over it unasked.
            if isDirty { hold(.changedOnDisk) } else { show(read) }
            return
        }
        switch Self.decide(saved: saved?.text, buffer: text, disk: disk?.text) {
        case .none:
            guard let disk else { return }
            saved = disk
            if status != .editing {
                status = .editing
                if isDirty { saveLater(after: saveDelay) }
            }
        case .reload:
            replace(with: disk)
            status = .editing
        case .conflict:
            hold(.changedOnDisk)
        case .missing:
            hold(.missing)
        }
    }

    /// Shows what was read in place of whatever the editor held.
    private func show(_ read: Read) {
        if case .file(let disk) = read {
            replace(with: disk)
        } else {
            replace(with: nil)
        }
        status = .editing
        isLoaded = true
    }

    /// Stops saving until the person says which version wins.
    private func hold(_ status: Status) {
        saveTask?.cancel()
        self.status = status
    }

    private func replace(with disk: Disk?) {
        isReloading = true
        text = disk?.text ?? ""
        isReloading = false
        saved = disk
    }

    @concurrent
    private static func load(_ url: URL) async -> Read {
        read(url)
    }

    /// Reads a file as the editor would show it.
    nonisolated static func read(_ url: URL, limit: Int = FileContents.limit) -> Read {
        let path = url.path(percentEncoded: false)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) else { return .missing }
        guard !isDirectory.boolValue, let handle = try? FileHandle(forReadingFrom: url) else { return .unreadable }
        defer { try? handle.close() }
        let data: Data
        do {
            data = try handle.read(upToCount: limit + 1) ?? Data()
        } catch {
            return .unreadable
        }
        let isTruncated = data.count > limit
        let bytes = data.prefix(limit)
        guard case .text(let text, _) = FileContents.decode(bytes, isTruncated: isTruncated) else { return .unreadable }

        let readOnly: ReadOnly? = if isTruncated {
            .truncated
        } else if Data(text.utf8) != bytes {
            .encoding
        } else if !FileManager.default.isWritableFile(atPath: path) {
            .locked
        } else {
            nil
        }
        return .file(Disk(text: text, readOnly: readOnly))
    }

    // MARK: Saving

    /// Writes unsaved edits now, unless the disk changed under them.
    func flush() {
        saveTask?.cancel()
        saveTask = nil
        guard isEditable, isDirty, status == .editing else { return }
        diskCheckNow()
        guard isEditable, isDirty, status == .editing else { return }
        write()
    }

    /// This version wins: written over what changed on disk, or written back where the file was when it is
    /// gone.
    func keepMine() {
        guard isEditable else { return }
        saveTask?.cancel()
        status = .editing
        write()
    }

    /// The editor is going, with no more chances to ask. Edits are saved, and held ones, which a save leaves
    /// alone, are written beside the file.
    func leave() {
        flush()
        setAside()
    }

    /// Writes held edits beside the file, as `plan (unsaved).md`, for when the editor goes away with nobody
    /// to ask. Afterwards nothing is held: the editor shows what is on disk. Returns where the copy went, or
    /// nil when there was nothing held or it couldn't be written, in which case the edits stay held.
    @discardableResult
    func setAside() -> URL? {
        guard hasHeldEdits else { return nil }
        let copy = Self.asideURL(for: url)
        do {
            try FileManager.default.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: copy, options: .atomic)
        } catch {
            saveError = error.localizedDescription
            return nil
        }
        reload()
        onSave()
        return copy
    }

    /// `plan (unsaved).md` beside `plan.md`, numbered from 2 when that is taken.
    nonisolated static func asideURL(for url: URL) -> URL {
        let folder = url.deletingLastPathComponent()
        let ext = url.pathExtension
        let stem = ext.isEmpty ? url.lastPathComponent : String(url.lastPathComponent.dropLast(ext.count + 1))
        for number in 1... {
            let name = "\(stem) (unsaved\(number == 1 ? "" : " \(number)"))" + (ext.isEmpty ? "" : ".\(ext)")
            let candidate = folder.appending(path: name, directoryHint: .notDirectory)
            if !FileManager.default.fileExists(atPath: candidate.path(percentEncoded: false)) { return candidate }
        }
        return url
    }

    // MARK: Helpers

    /// The text changed under the person's hands.
    private func contentDidChange() {
        guard !isReloading, isEditable, status == .editing else { return }
        guard isDirty else {
            saveTask?.cancel()
            return
        }
        saveLater(after: saveDelay)
    }

    private func saveLater(after delay: Duration) {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.flush()
        }
    }

    private func write() {
        let written = text
        // A link is written through to the file it names. Written in place, it would become a file itself.
        let target = url.resolvingSymlinksInPath()
        epoch += 1
        do {
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(written.utf8).write(to: target, options: .atomic)
            saved = Disk(text: written)
            saveError = nil
            onSave()
        } catch {
            saveError = error.localizedDescription
            saveLater(after: Self.retryDelay)
        }
    }
}
