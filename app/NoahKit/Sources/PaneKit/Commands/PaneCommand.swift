import SwiftUI

/// An action the user can run from the command palette, a keyboard shortcut or a menu.
///
/// A command with a `prompt` asks for something more before it does anything, such as a new name. The palette
/// marks it with a chevron and shows the prompt when the command is chosen.
public struct PaneCommand: Identifiable {
    public var id: String
    public var title: String
    public var icon: PaneIcon?
    public var shortcut: KeyboardShortcut?
    /// Other shortcuts that run the command. They work like `shortcut`, but only `shortcut` is shown beside
    /// the command.
    public var alternateShortcuts: [KeyboardShortcut]
    /// Extra words the palette matches against, besides the title.
    public var keywords: [String]
    public var isEnabled: Bool
    /// Whether the palette in an empty tab lists the command before anything is typed. That palette is the
    /// starting point for a tab, so suggest what creates or opens something.
    public var isSuggested: Bool
    /// Whether the command is the one in use among the choices it is listed with, such as the theme a file is
    /// read in. A list draws a tick for its icon, and a menu ticks it.
    public var isChosen = false
    /// What tells the command from others with the same title, such as the folder a file is in. A list draws
    /// it beside the title, quieter than the title, and gives it up first where there isn't room for both. A
    /// menu leaves it out.
    public var detail: String?
    /// The text the command stands for, such as a file's path, for a prompt whose field is completed with
    /// the Tab key (`PaneCommandPrompt.completes`). Tab puts it in the field in place of what was typed, with
    /// the caret after it. Nil for a command there is nothing to complete to.
    public var completion: String?
    public var action: @MainActor () -> Void
    /// The further input the command needs. Read when the command is chosen. Run a command with
    /// `PaneStore.run` so its prompt is shown; `action` is not called for a command that has one.
    public var prompt: (@MainActor () -> PaneCommandPrompt)?

    public init(
        id: String,
        title: String,
        icon: PaneIcon? = nil,
        shortcut: KeyboardShortcut? = nil,
        alternateShortcuts: [KeyboardShortcut] = [],
        keywords: [String] = [],
        isEnabled: Bool = true,
        isSuggested: Bool = false,
        action: @escaping @MainActor () -> Void
    ) {
        self.id = id
        self.title = title
        self.icon = icon
        self.shortcut = shortcut
        self.alternateShortcuts = alternateShortcuts
        self.keywords = keywords
        self.isEnabled = isEnabled
        self.isSuggested = isSuggested
        self.action = action
    }

    /// A command that asks for further input before it acts.
    public init(
        id: String,
        title: String,
        icon: PaneIcon? = nil,
        shortcut: KeyboardShortcut? = nil,
        alternateShortcuts: [KeyboardShortcut] = [],
        keywords: [String] = [],
        isEnabled: Bool = true,
        isSuggested: Bool = false,
        prompt: @escaping @MainActor () -> PaneCommandPrompt
    ) {
        self.init(
            id: id, title: title, icon: icon, shortcut: shortcut, alternateShortcuts: alternateShortcuts,
            keywords: keywords, isEnabled: isEnabled, isSuggested: isSuggested, action: {}
        )
        self.prompt = prompt
    }

    /// The icon a list draws beside the command: a tick for the choice in use.
    var listIcon: PaneIcon? {
        isChosen ? .symbol("checkmark") : icon
    }

    /// What a menu lists under the command in place of showing its prompt, for a prompt that only offers
    /// choices. Nil for a command with no prompt, or one whose prompt takes text or searches: what a search
    /// offers depends on what is typed, and a menu has nowhere to type.
    @MainActor var submenu: [PaneCommandSection]? {
        guard let prompt = prompt?(), prompt.submit == nil, prompt.search == nil else { return nil }
        let sections = prompt.sections.filter { !$0.commands.isEmpty }
        return sections.isEmpty ? nil : sections
    }
}

/// The second step of a command: text to type, a list to choose from, or both.
///
/// While a prompt is showing, the palette's field holds the command's title as a token followed by what the user
/// types. Return runs the selected command from `sections`, or calls `submit` with the text when none is
/// selected.
///
/// A prompt can have a `note`, a line of its own under the field that says something the person should keep in
/// view while typing, such as where a new item will go. It stays whatever is typed.
///
/// A prompt with more to choose from than can be listed, such as every file under a folder, has a `search`
/// in place of `sections`. It is given what was typed and returns the few choices to list for it:
///
/// ```swift
/// PaneCommandPrompt(placeholder: "Title", search: { typed in
///     [PaneCommandSection(commands: library.best(20, matching: PaneCommandQuery(typed)).map(openCommand))]
/// })
/// ```
///
/// A prompt whose choices stand for text, as files stand for their paths, can have the Tab key complete what
/// is typed (`completes`). Each choice says what it completes to (`PaneCommand.completion`), and Tab puts the
/// selected choice's text in the field, where `search` is asked about it like any other text:
///
/// ```swift
/// PaneCommandPrompt(placeholder: "Path", search: { typed in
///     [PaneCommandSection(commands: shelf.books(under: typed).map { book in
///         var command = openCommand(book)
///         command.completion = book.path
///         return command
///     })]
/// }, completes: true)
/// ```
///
/// `submit` can refuse the text by throwing. The palette then stays on the prompt with the text as it was
/// typed, and shows what a `PaneCommandRefusal` says under the field, below the note, until the text is edited:
///
/// ```swift
/// PaneCommandPrompt(placeholder: "Name") { name in
///     guard !name.isEmpty else { throw PaneCommandRefusal() }
///     guard !names.contains(name) else { throw PaneCommandRefusal("“\(name)” is taken.") }
///     add(name)
/// }
/// ```
public struct PaneCommandPrompt {
    public var placeholder: String
    /// What the field starts with.
    public var text: String
    /// A line shown under the field for as long as the prompt is up. It is not one of the choices: it isn't
    /// narrowed by what is typed, and it can't be selected or run.
    public var note: PaneLabel?
    /// Commands to choose from, narrowed by what is typed.
    public var sections: [PaneCommandSection]
    /// Called with the typed text. Leave nil for a prompt that only offers `sections`.
    ///
    /// Returning takes the text, and the palette is dismissed. Throwing refuses it: nothing is dismissed or
    /// cleared, so the text can be put right where it stands and given again. Throw a `PaneCommandRefusal`
    /// to choose what the palette says. Any other error is shown by its `localizedDescription`.
    public var submit: (@MainActor (String) throws -> Void)?
    /// Finds the commands to choose from for the text typed so far, in place of narrowing `sections`. They
    /// are listed as they are returned, so return them narrowed, best first, and no more of them than are
    /// worth drawing. `PaneCommandQuery` ranks them the way the palette ranks its own. An empty text asks
    /// what to list before anything is typed.
    ///
    /// The palette asks each time it draws, which is several times for each key, so keep what was found for
    /// the text last asked about and hand that back. What is found may change while the text stays the same,
    /// as when what is searched is still being read.
    ///
    /// A command whose prompt searches is never a submenu.
    public var search: (@MainActor (String) -> [PaneCommandSection])?
    /// Whether the Tab key completes what is typed: it puts the selected choice's `completion` in the field,
    /// with the caret after it. The selected choice is the one return would run. While this is set the field
    /// keeps the key even when there is nothing to complete to, so Tab never moves the keyboard somewhere
    /// else. A prompt that leaves it unset has nothing to do with Tab, which is then the field's own.
    public var completes: Bool

    public init(
        placeholder: String = "",
        text: String = "",
        note: PaneLabel? = nil,
        sections: [PaneCommandSection] = [],
        submit: (@MainActor (String) throws -> Void)? = nil,
        search: (@MainActor (String) -> [PaneCommandSection])? = nil,
        completes: Bool = false
    ) {
        self.placeholder = placeholder
        self.text = text
        self.note = note
        self.sections = sections
        self.submit = submit
        self.search = search
        self.completes = completes
    }

    /// The commands to list for what has been typed: what `search` finds, or `sections` narrowed to it.
    @MainActor func results(matching query: String) -> [PaneCommandSection] {
        if let search { return search(query) }
        return PaneCommandFilter.results(in: sections, matching: query)
    }
}

/// A prompt's answer to text it can't use, thrown from `PaneCommandPrompt.submit`.
///
/// The message says what is wrong with the text, such as that a name is taken. The palette shows it under its
/// field, as a warning that can't be chosen, until the text is edited or the prompt is left. Leave it out when
/// there is nothing to say that the prompt doesn't already, as when nothing was typed: the prompt is then left
/// as it is.
public struct PaneCommandRefusal: Error, Equatable, Sendable {
    public var message: String?

    public init(_ message: String? = nil) {
        self.message = message
    }
}

/// A group of commands in the palette. A section with an empty title is listed without a heading.
public struct PaneCommandSection: Identifiable {
    public var title: String
    public var commands: [PaneCommand]

    public var id: String { title }

    public init(_ title: String = "", commands: [PaneCommand]) {
        self.title = title
        self.commands = commands
    }

    /// The headings the palette lists the built-in commands under. A section of yours with one of these
    /// titles joins that section, after the built-in commands.
    public static let panesTitle = "Panes"
    public static let tabsTitle = "Tabs"
    public static let navigationTitle = "Navigation"
    /// The heading over the other workspaces to switch to, which is the palette's last section. A section of
    /// yours with this title joins it, before the workspaces.
    public static let workspacesTitle = "Workspaces"
}

/// Narrows the palette's commands to what the user typed.
enum PaneCommandFilter {

    /// What the palette lists before anything is typed.
    enum Listing {
        /// Every command that can run now.
        case available
        /// The suggested commands, for an empty tab or pane. Falls back to `available` when nothing is suggested.
        case suggested
    }

    /// With no query, the commands `listing` asks for, in their sections. With a query, one untitled section
    /// holding every match, best first. Matches that can't run now are kept so the user can see they exist.
    static func results(
        in sections: [PaneCommandSection], matching query: String, listing: Listing = .available
    ) -> [PaneCommandSection] {
        let query = PaneCommandQuery(query)
        guard !query.isEmpty else {
            let available = filter(sections) { $0.isEnabled }
            guard listing == .suggested else { return available }
            let suggested = filter(available) { $0.isSuggested }
            return suggested.isEmpty ? available : suggested
        }

        var seen = Set<String>()
        let ranked = sections
            .flatMap(\.commands)
            .filter { seen.insert($0.id).inserted }
            .enumerated()
            .compactMap { offset, command -> (command: PaneCommand, match: PaneCommandQuery.Match, offset: Int)? in
                guard let match = query.match(title: command.title, keywords: command.keywords) else { return nil }
                return (command, match, offset)
            }
            .sorted { ($0.match, -$0.offset) > ($1.match, -$1.offset) }
            .map(\.command)

        return ranked.isEmpty ? [] : [PaneCommandSection(commands: ranked)]
    }

    private static func filter(
        _ sections: [PaneCommandSection], _ isIncluded: (PaneCommand) -> Bool
    ) -> [PaneCommandSection] {
        sections
            .map { PaneCommandSection($0.title, commands: $0.commands.filter(isIncluded)) }
            .filter { !$0.commands.isEmpty }
    }

    /// Scores how well `query` matches `text`, or nil when its letters do not appear in order. See
    /// `PaneCommandQuery.score(in:)`.
    static func score(_ query: String, in text: String) -> Int? {
        PaneCommandQuery(query).score(in: text)
    }
}

/// Turns a keyboard shortcut into the glyphs shown beside a command, such as ⇧ ⌘ P.
enum PaneShortcutGlyphs {

    static func glyphs(for shortcut: KeyboardShortcut) -> [String] {
        var glyphs: [String] = []
        if shortcut.modifiers.contains(.control) { glyphs.append("⌃") }
        if shortcut.modifiers.contains(.option) { glyphs.append("⌥") }
        if shortcut.modifiers.contains(.shift) { glyphs.append("⇧") }
        if shortcut.modifiers.contains(.command) { glyphs.append("⌘") }
        glyphs.append(glyph(for: shortcut.key))
        return glyphs
    }

    private static func glyph(for key: KeyEquivalent) -> String {
        switch key.character {
        case KeyEquivalent.leftArrow.character: "←"
        case KeyEquivalent.rightArrow.character: "→"
        case KeyEquivalent.upArrow.character: "↑"
        case KeyEquivalent.downArrow.character: "↓"
        case KeyEquivalent.return.character: "↩"
        case KeyEquivalent.tab.character: "⇥"
        case KeyEquivalent.escape.character: "⎋"
        case KeyEquivalent.delete.character: "⌫"
        case KeyEquivalent.space.character: "␣"
        default: String(key.character).uppercased()
        }
    }
}
