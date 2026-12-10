import SwiftUI

#if os(iOS)
import QuickLook
#endif

/// Shows a file the way the system's Quick Look does. That covers PDFs, pictures, sound, video, office
/// documents and whatever else the system has a preview for, so it is the viewer for everything Mosaic has no
/// viewer of its own for, and another way to look at everything else.
struct QuickLookViewer: FileViewer {
    let id = "quicklook"
    let name = "Quick Look"
    let symbol = "eye"
    let keywords = ["preview"]

    func fit(for file: FileInfo) -> FileViewerFit? {
        // One of Mosaic's own packages is only a folder to the system, which has nothing to show for it.
        guard !file.type.isOwnPackage else { return nil }
        return switch file.type.family {
        case .document, .audio, .video, .package: .natural
        case .prose, .code, .config, .table, .image, .other: .alternate
        }
    }

    @ViewBuilder
    func view(for file: OpenFile) -> some View {
        if QuickLookPreview.isAvailable {
            QuickLookPreview(version: file.version)
                .accessibilityLabel(file.name)
        } else {
            FileUnavailableView(name: file.name)
        }
    }
}

#if os(macOS)
/// The system's preview view, found when it is first needed.
///
/// Linking QuickLookUI loads Quartz, PDFKit, Contacts and AddressBook when the app launches, whether or not a
/// preview is ever shown, and has the test runner reaching for the contacts database. So nothing here names
/// the framework's types. It is loaded the first time a preview shows, and its view is driven by name.
@MainActor
private enum QuickLookUI {

    /// `QLPreviewView`, or nil on a system that has none.
    static let viewClass: NSView.Type? = {
        dlopen("/System/Library/Frameworks/QuickLookUI.framework/QuickLookUI", RTLD_LAZY)
        return NSClassFromString("QLPreviewView") as? NSView.Type
    }()

    static let setPreviewItem = NSSelectorFromString("setPreviewItem:")
    static let refreshPreviewItem = NSSelectorFromString("refreshPreviewItem")
    static let setShouldCloseWithWindow = NSSelectorFromString("setShouldCloseWithWindow:")
    static let close = NSSelectorFromString("close")
}

private struct QuickLookPreview: NSViewRepresentable {
    let version: OpenFile.Version

    static var isAvailable: Bool { QuickLookUI.viewClass != nil }

    final class Coordinator {
        var version: OpenFile.Version?
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> NSView {
        guard let view = QuickLookUI.viewClass?.init(frame: .zero) else { return NSView() }
        // The pane decides when the preview goes away, not the window.
        if view.responds(to: QuickLookUI.setShouldCloseWithWindow) {
            view.setValue(false, forKey: "shouldCloseWithWindow")
        }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        let shown = context.coordinator.version
        guard shown != version else { return }
        context.coordinator.version = version
        if shown?.url == version.url, view.responds(to: QuickLookUI.refreshPreviewItem) {
            // The same file, changed on disk.
            view.perform(QuickLookUI.refreshPreviewItem)
        } else if view.responds(to: QuickLookUI.setPreviewItem) {
            view.perform(QuickLookUI.setPreviewItem, with: version.url as NSURL)
        }
    }

    static func dismantleNSView(_ view: NSView, coordinator: Coordinator) {
        if view.responds(to: QuickLookUI.close) {
            view.perform(QuickLookUI.close)
        }
    }
}
#else
private struct QuickLookPreview: UIViewControllerRepresentable {
    let version: OpenFile.Version

    static let isAvailable = true

    final class Coordinator: NSObject, QLPreviewControllerDataSource {
        var version: OpenFile.Version?

        func numberOfPreviewItems(in controller: QLPreviewController) -> Int {
            version == nil ? 0 : 1
        }

        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> any QLPreviewItem {
            (version?.url ?? URL(filePath: "/")) as NSURL
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIViewController(context: Context) -> QLPreviewController {
        let controller = QLPreviewController()
        controller.dataSource = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: QLPreviewController, context: Context) {
        guard context.coordinator.version != version else { return }
        context.coordinator.version = version
        controller.reloadData()
    }
}
#endif
