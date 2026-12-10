import Foundation
import MosaicProtocol

/// A small folder of made-up files, written to the temporary directory, so previews and the `-preview` launch
/// option have a workspace to show without touching anything of the user's.
enum SampleWorkspace {

    static let files = [
        "Books/World Brain/Forward.md",
        "Books/World Brain/Chapter 1.md",
        "Books/World Brain/Chapter 2.md",
        "Books/World Brain/Chapter 11.md",
        "Books/World Brain/Chapter 21.md",
        "Books/Shaping Things/Notes.md",
        "Meetings/Weekly.md",
        "Meetings/Planning.md",
    ]

    /// Writes the sample files, replacing what an earlier run left, and returns the folder holding them.
    static func make() -> URL {
        let root = FileManager.default.temporaryDirectory.appending(path: "Mosaic Preview/Sample", directoryHint: .isDirectory)
        try? FileManager.default.removeItem(at: root)
        for path in files {
            let url = root.appending(path: path)
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? Data(text(for: path).utf8).write(to: url)
        }
        return root
    }

    private static func text(for path: String) -> String {
        let title = WorkspacePath.name(of: path).replacingOccurrences(of: ".md", with: "")
        return """
        # \(title)

        This is sample text standing in for \(title). It is a real file in a temporary folder, written when the preview starts.

        Use it to try the window: split this pane to the right or down, jump somewhere else from the breadcrumb above, then step back and forward through where you have been.

        Each pane keeps its own history. Each tab keeps its own arrangement of panes, and each workspace keeps its own tabs.

        """
    }
}
