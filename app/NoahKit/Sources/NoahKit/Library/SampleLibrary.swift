import SwiftUI
import PanelKit

/// Stand-in content so the panel interface has something to show until Noah reads from a real server.
/// Everything here is made up and meant to be replaced.
@MainActor
enum SampleLibrary {

    static let servers = ["nathan.run", "studio.local"]

    enum Kind {
        case notebook, folder, file
    }

    struct Item: Identifiable, Hashable {
        let path: String
        let kind: Kind

        var id: String { path }
        var name: String { path.split(separator: "/").last.map(String.init) ?? path }

        var route: Route {
            kind == .file ? .file(path) : .folder(path)
        }

        var icon: PanelIcon {
            switch kind {
            case .notebook: .image(Image("Package/Package", bundle: .module))
            case .folder: .image(Image("Folder/Folder", bundle: .module))
            case .file: .image(Image("File/File", bundle: .module))
            }
        }
    }

    static var items: [Item] { builtIn + created }

    /// What New File and New Folder have made. Nothing is saved, so these are gone when the app quits.
    private static var created: [Item] = []

    private static let builtIn: [Item] = [
        Item(path: "Books", kind: .notebook),
        Item(path: "Books/World Brain", kind: .folder),
        Item(path: "Books/World Brain/Forward.md", kind: .file),
        Item(path: "Books/World Brain/Chapter 1.md", kind: .file),
        Item(path: "Books/World Brain/Chapter 2.md", kind: .file),
        Item(path: "Books/World Brain/Chapter 11.md", kind: .file),
        Item(path: "Books/World Brain/Chapter 21.md", kind: .file),
        Item(path: "Books/Shaping Things", kind: .folder),
        Item(path: "Books/Shaping Things/Notes.md", kind: .file),
        Item(path: "Meetings", kind: .folder),
        Item(path: "Meetings/Weekly.md", kind: .file),
        Item(path: "Meetings/Planning.md", kind: .file),
    ]

    static let recents = ["Books", "Books/World Brain", "Books/World Brain/Chapter 1.md", "Meetings"].compactMap { item($0) }

    static func item(_ path: String) -> Item? {
        items.first { $0.path == path }
    }

    static var folders: [Item] {
        items.filter { $0.kind != .file }
    }

    /// Adds an untitled file or folder at the top level and returns it.
    static func create(_ kind: Kind) -> Item {
        let base = kind == .file ? "Untitled" : "Untitled Folder"
        let suffix = kind == .file ? ".md" : ""
        var name = base + suffix
        var count = 2
        while item(name) != nil {
            name = "\(base) \(count)\(suffix)"
            count += 1
        }
        let item = Item(path: name, kind: kind)
        created.append(item)
        return item
    }

    static func children(of path: String) -> [Item] {
        let depth = path.split(separator: "/").count + 1
        return items.filter { $0.path.hasPrefix(path + "/") && $0.path.split(separator: "/").count == depth }
    }

    /// Everything in the same folder as `item`, including the item itself.
    static func siblings(of item: Item) -> [Item] {
        let parent = item.path.split(separator: "/").dropLast().joined(separator: "/")
        return parent.isEmpty ? items.filter { !$0.path.contains("/") } : children(of: parent)
    }

    /// A breadcrumb menu entry. Folders get a submenu of their contents.
    static func menuItem(_ item: Item) -> PanelMenuItem<Route> {
        var result = PanelMenuItem<Route>(item.name, icon: item.icon, route: item.route)
        if item.kind != .file {
            result.children = { children(of: item.path).map { menuItem($0) } }
        }
        return result
    }

    /// The folders leading to `path`, outermost first.
    static func ancestors(of path: String) -> [Item] {
        let parts = path.split(separator: "/")
        return (1..<max(parts.count, 1)).compactMap { item(parts.prefix($0).joined(separator: "/")) }
    }

    static func paragraphs(for item: Item) -> [String] {
        [
            "This is sample text standing in for \(item.name). Noah does not load real files yet, so every document shows the same few paragraphs.",
            "Use it to try the window: split this panel to the right or down, jump somewhere else from the breadcrumb above, then step back and forward through where you have been.",
            "Each panel keeps its own history. Each tab keeps its own arrangement of panels, and each server keeps its own tabs.",
        ]
    }
}

/// Lists a folder's contents. Clicking an item opens it in the same panel.
struct SampleFolderView: View {
    let item: SampleLibrary.Item
    let context: PanelContext<Route>

    var body: some View {
        ScrollView {
            VStack.leading(spacing: 2) {
                ForEach(SampleLibrary.children(of: item.path)) { child in
                    Button {
                        context.navigate(to: child.route)
                    } label: {
                        HStack(spacing: 8) {
                            PanelIconView(child.icon)
                            Text(child.name)
                                .font(.small)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button("Open in New Tab") { context.open(child.route, in: .newTab) }
                        Button("Open to the Right") { context.open(child.route, in: .split(.right)) }
                        Button("Open Below") { context.open(child.route, in: .split(.down)) }
                    }
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct SampleFileView: View {
    let item: SampleLibrary.Item

    var body: some View {
        ScrollView {
            VStack.leading(spacing: 16) {
                Text(item.name.replacingOccurrences(of: ".md", with: ""))
                    .font(.system(size: 20, weight: .medium))
                ForEach(SampleLibrary.paragraphs(for: item), id: \.self) { paragraph in
                    Text(paragraph)
                        .font(.medium)
                        .lineSpacing(4)
                }
            }
            .textSelection(.enabled)
            .padding(32)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
