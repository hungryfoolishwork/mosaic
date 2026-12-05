import SwiftUI

/// A file's text: scrollable and selectable, but not editable.
///
/// This wraps the platform's text view, which lays out only the part of a long file that is on screen.
struct FileTextView {
    let text: String
    let isMonospaced: Bool
    /// The space around the text.
    var inset: CGFloat = 32

    #if os(macOS)
    private var attributes: [NSAttributedString.Key: Any] {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = isMonospaced ? 2 : 4
        let font: NSFont = isMonospaced ? .monospacedSystemFont(ofSize: 13, weight: .regular) : .systemFont(ofSize: 16)
        return [.font: font, .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph]
    }
    #else
    private var attributes: [NSAttributedString.Key: Any] {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = isMonospaced ? 2 : 4
        let font: UIFont = isMonospaced ? .monospacedSystemFont(ofSize: 13, weight: .regular) : .systemFont(ofSize: 16)
        return [.font: font, .foregroundColor: UIColor.label, .paragraphStyle: paragraph]
    }
    #endif

    /// What the text view is showing, so an update that changes nothing leaves the scroll position alone.
    final class Coordinator {
        var text: String?
        var isMonospaced: Bool?
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    private func needsUpdate(_ coordinator: Coordinator) -> Bool {
        guard coordinator.text != text || coordinator.isMonospaced != isMonospaced else { return false }
        coordinator.text = text
        coordinator.isMonospaced = isMonospaced
        return true
    }
}

#if os(macOS)
extension FileTextView: NSViewRepresentable {

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSTextView.scrollableTextView()
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        if let textView = scrollView.documentView as? NSTextView {
            textView.isEditable = false
            textView.isSelectable = true
            textView.drawsBackground = false
            textView.usesFindBar = true
            textView.isIncrementalSearchingEnabled = true
            // The text container pads each line by 5 points on its own.
            textView.textContainerInset = NSSize(width: inset - 5, height: inset)
        }
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard needsUpdate(context.coordinator), let textView = scrollView.documentView as? NSTextView else { return }
        textView.textStorage?.setAttributedString(NSAttributedString(string: text, attributes: attributes))
    }
}
#else
extension FileTextView: UIViewRepresentable {

    func makeUIView(context: Context) -> UITextView {
        let textView = UITextView()
        textView.isEditable = false
        textView.isSelectable = true
        textView.backgroundColor = .clear
        return textView
    }

    func updateUIView(_ textView: UITextView, context: Context) {
        // The text container pads each line by 5 points on its own.
        let insets = UIEdgeInsets(top: inset, left: inset - 5, bottom: inset, right: inset - 5)
        if textView.textContainerInset != insets {
            textView.textContainerInset = insets
        }
        guard needsUpdate(context.coordinator) else { return }
        textView.attributedText = NSAttributedString(string: text, attributes: attributes)
    }
}
#endif
