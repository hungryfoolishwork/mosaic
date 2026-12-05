import SwiftUI

/// Shows a file's text as it is written. Any file that reads as text can be shown this way, which makes it
/// the way to see the source of a file another viewer lays out.
struct TextViewer: FileViewer {
    let id = "text"
    let name = "Text"
    let symbol = "doc.plaintext"
    let keywords = ["source", "raw", "plain"]

    func fit(for file: FileInfo) -> FileViewerFit? {
        guard file.isText else { return nil }
        switch file.type.family {
        // Text behind something that is usually looked at, not read.
        case .image, .audio, .video, .document, .package: return .alternate
        case .prose, .code, .config, .table, .other: return .natural
        }
    }

    func view(for file: OpenFile) -> some View {
        TextFileView(file: file)
    }
}

private struct TextFileView: View {
    let file: OpenFile

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    var body: some View {
        FileLoader(file: file, load: FileText.load) { contents in
            FileTextView(
                text: contents.text, isMonospaced: file.info.type.isMonospaced,
                inset: FileMetrics.inset(for: horizontalSizeClass)
            )
            .truncationNotice(contents.isTruncated)
        }
    }
}
