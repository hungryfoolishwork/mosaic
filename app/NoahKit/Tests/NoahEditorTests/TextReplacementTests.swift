import Foundation
import Testing
@testable import NoahEditor

#if os(macOS)
import AppKit
#endif

/// Replacing the editor's text from outside: the one stretch that changes, and where a
/// selection in the old text belongs in the new.
@Suite struct TextReplacementTests {

    private let headers = "Content-Type: text/markdown\nDate: today\n\n"

    private func replace(_ old: String, _ new: String) throws -> TextReplacement {
        let edit = try #require(TextReplacement(from: old, to: new))
        // Whatever it found, making it gives the new text.
        #expect((old as NSString).replacingCharacters(in: edit.range, with: edit.text) == new)
        return edit
    }

    @Test func theSameTextIsNoReplacement() {
        #expect(TextReplacement(from: "", to: "") == nil)
        #expect(TextReplacement(from: "# Tides\n", to: "# Tides\n") == nil)
    }

    @Test func aBlockShownAboveTheTextIsPutInAtItsStart() throws {
        let body = "# Tides\n\nLow at six.\n"
        let edit = try replace(body, headers + body)
        #expect(edit.range == NSRange(location: 0, length: 0) && edit.text == headers)
        let length = (headers as NSString).length
        // A caret anywhere in the body, its start included, is where it was in the body.
        #expect(edit.selection(NSRange(location: 0, length: 0)) == NSRange(location: length, length: 0))
        #expect(edit.selection(NSRange(location: 9, length: 3)) == NSRange(location: length + 9, length: 3))
        #expect(edit.selection(NSRange(location: 21, length: 0)) == NSRange(location: length + 21, length: 0))

        // A body that opens as the block does is still the body, after the block.
        let alike = "Content with a C.\n"
        let other = try replace(alike, headers + alike)
        #expect(other.range == NSRange(location: 0, length: 0) && other.text == headers)
        // And an empty one.
        #expect(try replace("", headers).selection(NSRange(location: 0, length: 0)) == NSRange(location: length, length: 0))
    }

    @Test func aBlockPutAwayTakesTheCaretInItToTheStart() throws {
        let body = "# Tides\n\nLow at six.\n"
        let edit = try replace(headers + body, body)
        let length = (headers as NSString).length
        #expect(edit.range == NSRange(location: 0, length: length) && edit.text.isEmpty)
        // In the body: where it was. In the block, or selecting across its end: the body's start.
        #expect(edit.selection(NSRange(location: length + 9, length: 3)) == NSRange(location: 9, length: 3))
        #expect(edit.selection(NSRange(location: length, length: 0)) == NSRange(location: 0, length: 0))
        #expect(edit.selection(NSRange(location: 5, length: 0)) == NSRange(location: 0, length: 0))
        #expect(edit.selection(NSRange(location: 5, length: length)) == NSRange(location: 0, length: 5))
        #expect(edit.selection(NSRange(location: 0, length: length + 21)) == NSRange(location: 0, length: 21))
    }

    @Test func aChangeInTheMiddleLeavesBothSidesWhereTheyWere() throws {
        let edit = try replace("one\ntwo\nthree\n", "one\n2\nthree\n")
        #expect(edit.range == NSRange(location: 4, length: 3) && edit.text == "2")
        #expect(edit.selection(NSRange(location: 2, length: 0)) == NSRange(location: 2, length: 0))
        #expect(edit.selection(NSRange(location: 4, length: 0)) == NSRange(location: 4, length: 0))
        // Inside what went: after what came.
        #expect(edit.selection(NSRange(location: 6, length: 0)) == NSRange(location: 5, length: 0))
        #expect(edit.selection(NSRange(location: 10, length: 2)) == NSRange(location: 8, length: 2))
    }

    @Test func aCharacterOutsideTheBasicPlaneIsNeverCutInTwo() throws {
        // 😀 and 😁 share their first half; 🌊 and 🐟 share nothing.
        let swapped = try replace("a😀b", "a😁b")
        #expect(swapped.range == NSRange(location: 1, length: 2) && swapped.text == "😁")
        #expect(try replace("😀", "😀😁").text == "😁")
        #expect(try replace("😁😀", "😀").text.isEmpty)
        #expect(try replace("🌊 tides", "🐟 tides").range == NSRange(location: 0, length: 2))
        #expect(try replace("tides 😀", "tides 😁").range == NSRange(location: 6, length: 2))
    }

    #if os(macOS)
    /// The Mac's editor view, with no window: its text and its selection are its own.
    @MainActor private func view(_ text: String, selected: NSRange, editable: Bool = true) -> EditorView {
        let view = EditorView(
            frame: NSRect(x: 0, y: 0, width: 600, height: 400), theme: .defaultTheme, language: nil,
            layerConfiguration: EditorConfig(kind: .plaintext).layerConfiguration, outlineQuery: nil, state: nil,
            padding: .init(), isSpellCheckingEnabled: false, isGrammarCheckingEnabled: false
        )
        view.textView.string = text
        view.textView.isEditable = editable
        view.textView.setSelectedRange(selected)
        return view
    }

    @MainActor @Test func theEditorKeepsItsCaretInTheBodyAsABlockComesAndGoes() {
        let body = "# Tides\n\nLow at six.\n"
        let length = (headers as NSString).length
        let editor = view(body, selected: NSRange(location: 9, length: 3))
        editor.replaceText(with: headers + body)
        #expect(editor.textView.string == headers + body)
        #expect(editor.textView.selectedRange() == NSRange(location: length + 9, length: 3))
        #expect((editor.textView.string as NSString).substring(with: editor.textView.selectedRange()) == "Low")
        editor.replaceText(with: body)
        #expect(editor.textView.string == body && editor.textView.selectedRange() == NSRange(location: 9, length: 3))

        // From inside the block, to the start of the body.
        editor.replaceText(with: headers + body)
        editor.textView.setSelectedRange(NSRange(location: 14, length: 4))
        editor.replaceText(with: body)
        #expect(editor.textView.string == body && editor.textView.selectedRange() == NSRange(location: 0, length: 0))

        // The same text is left alone, selection and all.
        editor.textView.setSelectedRange(NSRange(location: 2, length: 5))
        editor.replaceText(with: body)
        #expect(editor.textView.selectedRange() == NSRange(location: 2, length: 5))
    }

    @MainActor @Test func theEditorTakesTextItCannotEdit() {
        // A file opened read-only is still reloaded when it changes on disk.
        let editor = view("one\ntwo\n", selected: NSRange(location: 5, length: 0), editable: false)
        editor.replaceText(with: "zero\none\ntwo\n")
        #expect(editor.textView.string == "zero\none\ntwo\n" && editor.textView.selectedRange() == NSRange(location: 10, length: 0))

        // Into an empty document, and down to one.
        let empty = view("", selected: NSRange(location: 0, length: 0))
        empty.replaceText(with: "# Tides\n")
        #expect(empty.textView.string == "# Tides\n")
        #expect(empty.textView.textStorage?.attribute(.font, at: 0, effectiveRange: nil) as? NSFont == Theme.defaultTheme.font)
        empty.replaceText(with: "")
        #expect(empty.textView.string.isEmpty && empty.textView.selectedRange() == NSRange(location: 0, length: 0))
    }

    @MainActor @Test func textPutInAboveAHeadingIsNotBold() {
        let editor = view("# Tides\n", selected: NSRange(location: 0, length: 0))
        let bold = Theme.defaultTheme.font(bold: true, italic: false)
        editor.textView.textStorage?.addAttribute(.font, value: bold, range: NSRange(location: 0, length: 7))
        editor.replaceText(with: headers + "# Tides\n")
        let storage = editor.textView.textStorage
        #expect(storage?.attribute(.font, at: 0, effectiveRange: nil) as? NSFont == Theme.defaultTheme.font)
        #expect(storage?.attribute(.font, at: (headers as NSString).length, effectiveRange: nil) as? NSFont == bold)
        // The line height the whole document has.
        #expect(storage?.attribute(.paragraphStyle, at: 0, effectiveRange: nil) != nil)
    }
    #endif
}
