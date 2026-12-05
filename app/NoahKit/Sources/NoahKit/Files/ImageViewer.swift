import SwiftUI

/// Shows a picture, at one point to the pixel and scaled down when it is bigger than the pane. A picture that
/// moves shows its first frame.
struct ImageViewer: FileViewer {
    let id = "image"
    let name = "Image"
    let symbol = "photo"
    let keywords = ["picture", "photo"]

    func fit(for file: FileInfo) -> FileViewerFit? {
        // A picture that is written as text is one the system's decoders don't read.
        file.type.family == .image && !file.isText ? .natural : nil
    }

    func view(for file: OpenFile) -> some View {
        ImageFileView(file: file)
    }
}

private struct ImageFileView: View {
    let file: OpenFile

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    /// The most pixels read along a picture's longer side.
    private static let limit = 4096

    var body: some View {
        FileLoader(file: file, load: { await LoadedImage.load($0, limit: Self.limit) }) { picture in
            Image(picture.image, scale: 1, label: Text(file.name))
                .resizable()
                .scaledToFit()
                .frame(maxWidth: CGFloat(picture.image.width), maxHeight: CGFloat(picture.image.height))
                .padding(FileMetrics.inset(for: horizontalSizeClass))
        }
    }
}
