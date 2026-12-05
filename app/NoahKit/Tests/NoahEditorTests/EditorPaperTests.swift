import Foundation
import SwiftUI
import Testing
@testable import NoahEditor

/// The sheet of paper the editor's text sits on (`EditorPaper`): where it goes across an
/// editor, and that the Mac's editor draws it under the text, on the surround. And the jump
/// an outline makes into the text (`EditorState.reveal`), which the strip under the sheet asks for.
@Suite struct EditorPaperTests {

    @Test func theSheetKeepsItsMarginsUntilItIsWideEnoughAndIsCenteredFromThere() {
        let paper = EditorPaper(margin: 32, maxWidth: 704)
        // The mockup's own numbers: a 605 point pane, a 541 point sheet.
        #expect(paper.span(in: 605) == .init(x: 32, width: 541))
        #expect(paper.span(in: 768) == .init(x: 32, width: 704))
        #expect(paper.span(in: 1000) == .init(x: 148, width: 704))
        // Whole points, whatever the width.
        #expect(paper.span(in: 1001) == .init(x: 148, width: 704))
        #expect(paper.span(in: 600.5) == .init(x: 32, width: 536))
        // Too narrow for any sheet: none, and nothing negative.
        #expect(paper.span(in: 40) == .init(x: 20, width: 0))
        #expect(paper.span(in: 0) == .init(x: 0, width: 0))
    }

    #if os(macOS)
    /// The Mac's editor in a window nobody sees, in the light appearance, laid out.
    @MainActor private func editor(_ text: String, width: CGFloat = 605, height: CGFloat = 400, paper: EditorPaper?) -> (EditorView, NSWindow) {
        let frame = NSRect(x: 0, y: 0, width: width, height: height)
        let view = EditorView(
            frame: frame, theme: .defaultTheme, language: nil,
            layerConfiguration: EditorConfig(kind: .plaintext).layerConfiguration, outlineQuery: nil, state: nil,
            padding: EdgeInsets(top: 32, leading: 32, bottom: 32, trailing: 32), paper: paper,
            isSpellCheckingEnabled: false, isGrammarCheckingEnabled: false
        )
        view.appearance = NSAppearance(named: .aqua)
        view.textView.string = text
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        // Closed by the test, and let go of by it.
        window.isReleasedWhenClosed = false
        window.contentView = view
        view.layoutSubtreeIfNeeded()
        return (view, window)
    }

    /// What the editor draws, and the color at a point of it, measured from the top left.
    @MainActor private func picture(_ view: EditorView) -> NSBitmapImageRep {
        let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
        view.cacheDisplay(in: view.bounds, to: bitmap)
        return bitmap
    }

    private func white(_ bitmap: NSBitmapImageRep, x: CGFloat, y: CGFloat) -> CGFloat {
        let scale = CGFloat(bitmap.pixelsWide) / bitmap.size.width
        let color = bitmap.colorAt(x: Int(x * scale), y: Int(y * scale))!.usingColorSpace(.genericGray)!
        return color.whiteComponent
    }

    @MainActor @Test func theTextIsLaidOutInsideTheSheet() {
        let (view, window) = editor("Low at six.", paper: EditorPaper(margin: 32, maxWidth: 704))
        defer { window.close() }
        let textView = view.textView
        #expect(textView.sheetRect == NSRect(x: 32, y: 32, width: 541, height: 368))
        // The margin and the padding together, on every side but the bottom.
        #expect(textView.insets == EdgeInsets(top: 64, leading: 64, bottom: 32, trailing: 64))
        #expect(textView.textContainerOrigin == NSPoint(x: 64, y: 64))
        #expect(abs(view.textContainer.size.width - 477) < 0.5)
    }

    @MainActor @Test func aSheetThatHasStoppedWideningKeepsTheTextInIt() {
        let (view, window) = editor("Low at six.", width: 1000, paper: EditorPaper(margin: 32, maxWidth: 704))
        defer { window.close() }
        #expect(view.textView.sheetRect?.minX == 148)
        #expect(view.textView.insets.leading == 180)
        #expect(view.textView.insets.trailing == 180)
        #expect(abs(view.textContainer.size.width - 640) < 0.5)
    }

    @MainActor @Test func theSheetIsDrawnUnderTheTextOnTheSurround() {
        // A block of ink, so where the text starts is a pixel to find.
        let (view, window) = editor("████\n████", paper: EditorPaper(margin: 32, maxWidth: 704))
        defer { window.close() }
        let bitmap = picture(view)
        // The surround above the sheet and beside it, which is the mockup's gray.
        #expect(abs(white(bitmap, x: 300, y: 8) - 0.97) < 0.02)
        #expect(abs(white(bitmap, x: 8, y: 200) - 0.97) < 0.02)
        #expect(abs(white(bitmap, x: 597, y: 200) - 0.97) < 0.02)
        // The sheet, to the bottom of the editor: white.
        #expect(white(bitmap, x: 300, y: 200) > 0.99)
        #expect(white(bitmap, x: 40, y: 40) > 0.99)
        #expect(white(bitmap, x: 300, y: 396) > 0.99)
        // The text, a padding in from the sheet's corner, and nothing before it.
        #expect(white(bitmap, x: 68, y: 72) < 0.5)
        #expect(white(bitmap, x: 60, y: 72) > 0.99)
        #expect(white(bitmap, x: 68, y: 60) > 0.99)
    }

    @MainActor @Test func aPressOnTheSurroundIsTheWindowsAndPutsTheCaretNowhere() throws {
        let (view, window) = editor("Tides\nLow at six.\n", paper: EditorPaper(margin: 32, maxWidth: 704))
        defer { window.close() }
        let text = view.textView
        // Above the sheet and at each side of it is surround; the sheet is not, down to
        // the bottom of the editor.
        #expect(text.isOnSurround(NSPoint(x: 300, y: 8)))
        #expect(text.isOnSurround(NSPoint(x: 8, y: 200)))
        #expect(text.isOnSurround(NSPoint(x: 597, y: 200)))
        #expect(!text.isOnSurround(NSPoint(x: 300, y: 40)))
        #expect(!text.isOnSurround(NSPoint(x: 40, y: 390)))

        // A press there leaves the caret where it was.
        text.setSelectedRange(NSRange(location: 3, length: 0))
        let place = text.convert(NSPoint(x: 300, y: 8), to: nil)
        let press = try #require(NSEvent.mouseEvent(
            with: .leftMouseDown, location: place, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        text.mouseDown(with: press)
        #expect(text.selectedRange() == NSRange(location: 3, length: 0))

        // Without paper there is no surround: the editor is text to its edges.
        let (plain, plainWindow) = editor("Tides\n", paper: nil)
        defer { plainWindow.close() }
        #expect(!plain.textView.isOnSurround(NSPoint(x: 2, y: 2)))
    }

    @MainActor @Test func revealPutsTheCaretThereAndNowherePastTheText() {
        let text = "# Tides\n\n" + (1...200).map { "Line \($0) of the tide table.\n" }.joined() + "## Evening\n"
        let (view, window) = editor(text, paper: EditorPaper(margin: 32, maxWidth: 704))
        defer { window.close() }
        let heading = (text as NSString).range(of: "Evening")
        view.reveal(heading)
        // The caret at the start of what was asked for, with the keyboard's attention, in view.
        #expect(view.textView.selectedRange() == NSRange(location: heading.location, length: 0))
        #expect(window.firstResponder === view.textView)
        #expect(view.scrollView.contentView.bounds.minY > 0)
        // A range from an outline the text has since outgrown lands at the end.
        view.reveal(NSRange(location: 1_000_000, length: 4))
        #expect(view.textView.selectedRange() == NSRange(location: (text as NSString).length, length: 0))
        // A covered editor is left as it is.
        view.isCovered = true
        view.reveal(NSRange(location: 0, length: 0))
        #expect(view.textView.selectedRange() == NSRange(location: (text as NSString).length, length: 0))
    }
    #endif
}
