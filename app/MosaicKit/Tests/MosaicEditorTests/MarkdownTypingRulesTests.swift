import Foundation
import Testing
@testable import MosaicEditor

/// Presses return at the "|" in `fixture` and renders the outcome
/// with "|" at the post-edit caret; nil means the rule let the plain
/// newline through.
private func pressReturn(_ fixture: String) -> String? {
    let ns = fixture as NSString
    let caret = ns.range(of: "|").location
    let text = ns.replacingCharacters(
        in: NSRange(location: caret, length: 1), with: ""
    ) as NSString
    let edit = PendingEdit(
        text: text,
        range: NSRange(location: caret, length: 0),
        replacement: "\n"
    )
    guard let r = MarkdownNewlineRule().rewrite(edit) else { return nil }
    let after = text.replacingCharacters(in: r.range, with: r.text) as NSString
    return after.replacingCharacters(
        in: NSRange(location: r.selection.location, length: 0), with: "|"
    )
}

// Continuation

@Test func continuesBullet() {
    #expect(pressReturn("- foo|") == "- foo\n- |")
}

@Test func continuesStarBullet() {
    #expect(pressReturn("* foo|") == "* foo\n* |")
}

@Test func continuesPlusBullet() {
    #expect(pressReturn("+ foo|") == "+ foo\n+ |")
}

@Test func incrementsOrderedList() {
    #expect(pressReturn("2. beta|") == "2. beta\n3. |")
}

@Test func incrementsParenOrderedList() {
    #expect(pressReturn("3) gamma|") == "3) gamma\n4) |")
}

@Test func continuesCheckedTaskAsUnchecked() {
    #expect(pressReturn("- [x] done|") == "- [x] done\n- [ ] |")
}

@Test func continuesUncheckedTask() {
    #expect(pressReturn("- [ ] todo|") == "- [ ] todo\n- [ ] |")
}

@Test func continuesBlockquote() {
    #expect(pressReturn("> quoted|") == "> quoted\n> |")
}

@Test func preservesNestedIndent() {
    #expect(pressReturn("  - inner|") == "  - inner\n  - |")
}

@Test func preservesWideMarkerGap() {
    #expect(pressReturn("-   foo|") == "-   foo\n-   |")
}

@Test func splitsMidContent() {
    #expect(pressReturn("- foo|bar") == "- foo\n- |bar")
}

@Test func consultsOnlyTheCaretLine() {
    #expect(pressReturn("alpha\n- beta|\ngamma") == "alpha\n- beta\n- |\ngamma")
}

// Exit

@Test func exitsEmptyItem() {
    #expect(pressReturn("- |") == "|")
}

@Test func exitsEmptyOrderedItem() {
    #expect(pressReturn("5. |") == "|")
}

@Test func exitsEmptyTaskItem() {
    #expect(pressReturn("- [ ] |") == "|")
}

@Test func exitsEmptyItemMidDocument() {
    #expect(pressReturn("alpha\n- |\ngamma") == "alpha\n|\ngamma")
}

@Test func exitsEmptyNestedItemFully() {
    #expect(pressReturn("  - |") == "|")
}

// Pass-through

@Test func passesPlainText() {
    #expect(pressReturn("plain text|") == nil)
}

@Test func passesCaretInsideMarker() {
    #expect(pressReturn("-| foo") == nil)
}

@Test func passesCaretBeforeMarker() {
    #expect(pressReturn("|- foo") == nil)
}

@Test func passesNumberedLookalike() {
    #expect(pressReturn("1.5 tablespoons|") == nil)
}

@Test func passesMarkerWithoutSpace() {
    #expect(pressReturn("-foo|") == nil)
}

@Test func passesSpacelessBlockquote() {
    #expect(pressReturn(">quote|") == nil)
}

@Test func passesNonNewlineReplacement() {
    let edit = PendingEdit(
        text: "- foo" as NSString,
        range: NSRange(location: 5, length: 0),
        replacement: "x"
    )
    #expect(MarkdownNewlineRule().rewrite(edit) == nil)
}

@Test func passesSelectionReplacement() {
    let edit = PendingEdit(
        text: "- foo" as NSString,
        range: NSRange(location: 2, length: 3),
        replacement: "\n"
    )
    #expect(MarkdownNewlineRule().rewrite(edit) == nil)
}
