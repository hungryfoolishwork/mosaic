import SwiftUI

/// An action the user can run from the command palette, a keyboard shortcut or a menu.
public struct PanelCommand: Identifiable {
    public var id: String
    public var title: String
    public var icon: PanelIcon?
    public var shortcut: KeyboardShortcut?
    /// Extra words the palette matches against, besides the title.
    public var keywords: [String]
    public var isEnabled: Bool
    /// Whether the command is listed before the user types anything. Others only appear in search results.
    public var isSuggested: Bool
    public var action: @MainActor () -> Void

    public init(
        id: String,
        title: String,
        icon: PanelIcon? = nil,
        shortcut: KeyboardShortcut? = nil,
        keywords: [String] = [],
        isEnabled: Bool = true,
        isSuggested: Bool = true,
        action: @escaping @MainActor () -> Void
    ) {
        self.id = id
        self.title = title
        self.icon = icon
        self.shortcut = shortcut
        self.keywords = keywords
        self.isEnabled = isEnabled
        self.isSuggested = isSuggested
        self.action = action
    }
}

/// A titled group of commands in the palette.
public struct PanelCommandSection: Identifiable {
    public var title: String
    public var commands: [PanelCommand]

    public var id: String { title }

    public init(_ title: String, commands: [PanelCommand]) {
        self.title = title
        self.commands = commands
    }
}

/// Narrows the palette's commands to what the user typed.
enum PanelCommandFilter {

    static let resultLimit = 12

    /// With no query, the suggested commands in their sections. With a query, one untitled section holding the
    /// best matches first.
    static func results(in sections: [PanelCommandSection], matching query: String) -> [PanelCommandSection] {
        let query = query.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else {
            return sections
                .map { PanelCommandSection($0.title, commands: $0.commands.filter(\.isSuggested)) }
                .filter { !$0.commands.isEmpty }
        }

        var seen = Set<String>()
        let ranked = sections
            .flatMap(\.commands)
            .filter { seen.insert($0.id).inserted }
            .enumerated()
            .compactMap { offset, command -> (command: PanelCommand, score: Int, offset: Int)? in
                let scores = ([command.title] + command.keywords).compactMap { score(query, in: $0) }
                guard let best = scores.max() else { return nil }
                return (command, best, offset)
            }
            .sorted { ($0.score, -$0.offset) > ($1.score, -$1.offset) }
            .prefix(resultLimit)
            .map(\.command)

        return ranked.isEmpty ? [] : [PanelCommandSection("", commands: ranked)]
    }

    /// Scores how well `query` matches `text`, or nil when its letters do not appear in order. Matches at the
    /// start of a word and runs of consecutive letters score higher.
    static func score(_ query: String, in text: String) -> Int? {
        let needle = Array(query.lowercased().filter { !$0.isWhitespace })
        let haystack = Array(text.lowercased())
        guard !needle.isEmpty else { return 0 }

        var total = 0
        var next = 0
        var previousMatch: Int?
        for (index, character) in haystack.enumerated() where next < needle.count && character == needle[next] {
            total += 1
            if index == 0 || !(haystack[index - 1].isLetter || haystack[index - 1].isNumber) {
                total += 8
            }
            if let previousMatch, previousMatch == index - 1 {
                total += 4
            }
            previousMatch = index
            next += 1
        }
        guard next == needle.count else { return nil }
        if haystack.starts(with: needle) {
            total += 16
        }
        return total - haystack.count / 8
    }
}

/// Turns a keyboard shortcut into the glyphs shown beside a command, such as ⇧ ⌘ P.
enum PanelShortcutGlyphs {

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
