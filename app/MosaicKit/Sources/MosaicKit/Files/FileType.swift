import Foundation
import MosaicProtocol
import Synchronization
import UniformTypeIdentifiers

/// What kind of file something is. A file's icon, the viewers that can show it and how its text is set all go
/// by this one answer.
///
/// Mosaic's own list of extensions is asked first, so a kind Mosaic cares about is the same on every system. The
/// system's types answer for everything else.
public struct FileType: Hashable, Sendable {

    /// The broad sort of thing a file is.
    public enum Family: Sendable {
        case prose, code, config, table, image, audio, video
        /// Laid-out pages, such as a PDF or a word processor's file.
        case document
        /// A folder presented as one file, such as an app or one of Mosaic's own kinds of package.
        case package
        case other
    }

    /// The same for every file of the type. A type the system named goes by the system's identifier.
    public let id: String
    public let family: Family

    public init(id: String, family: Family) {
        self.id = id
        self.family = family
    }

    public static let markdown = FileType(id: "markdown", family: .prose)
    public static let prose = FileType(id: "prose", family: .prose)
    public static let code = FileType(id: "code", family: .code)
    public static let config = FileType(id: "config", family: .config)
    public static let table = FileType(id: "table", family: .table)
    public static let image = FileType(id: "image", family: .image)
    public static let audio = FileType(id: "audio", family: .audio)
    /// A package the system knows and Mosaic has no viewer of its own for.
    public static let package = FileType(id: "package", family: .package)
    /// A live video feed: a package whose `config.json` says where the feed comes from.
    public static let stream = FileType(id: "stream", family: .package)
    /// A file nothing is known about.
    public static let other = FileType(id: "other", family: .other)

    /// The extensions Mosaic knows for itself. A type of Mosaic's own is added here. One in the package family is
    /// a folder with that extension, which Mosaic then shows as one file.
    private static let known: [(type: FileType, extensions: [String])] = [
        (.markdown, ["md", "markdown", "mdown", "mkd"]),
        (.prose, ["txt", "text", "org", "rst"]),
        (.code, [
            "swift", "c", "h", "m", "mm", "cpp", "hpp", "cc", "go", "rs", "py", "rb", "js", "jsx", "ts", "tsx",
            "java", "kt", "cs", "php", "lua", "sh", "zsh", "bash", "fish", "sql", "html", "htm", "css", "scss",
            "xml", "svg", "vue", "zig", "ex", "exs", "hs", "ml", "clj", "dart", "r", "pl", "metal", "glsl",
        ]),
        (.config, [
            "json", "yaml", "yml", "toml", "plist", "xcconfig", "ini", "cfg", "conf", "env", "lock",
            "entitlements", "gitignore", "editorconfig", "resolved",
        ]),
        (.table, ["csv", "tsv"]),
        (.image, ["png", "jpg", "jpeg", "gif", "heic", "webp", "tiff", "tif", "bmp", "ico", "icns"]),
        (.audio, ["mp3", "wav", "aac", "m4a", "flac", "aiff", "aif", "ogg"]),
        (.stream, ["stream"]),
    ]

    private static let byExtension: [String: FileType] = {
        var types: [String: FileType] = [:]
        for (type, extensions) in known {
            for name in extensions { types[name] = type }
        }
        return types
    }()

    /// What the system said about extensions Mosaic doesn't know for itself. A folder asks about every row it
    /// lists, so each extension is looked up once.
    private static let systemTypes = Mutex<[String: FileType]>([:])

    /// The type of a file, going by its name.
    ///
    /// - Parameter isDirectory: Whether the file is a folder on disk. One that Mosaic has no type of its own for
    ///   is a package.
    public init(name: String, isDirectory: Bool = false) {
        let pathExtension = (name as NSString).pathExtension.lowercased()
        if let known = Self.byExtension[pathExtension] {
            self = known
        } else if isDirectory {
            self = .package
        } else if pathExtension.isEmpty {
            self = .other
        } else {
            self = Self.systemTypes.withLock { types in
                if let type = types[pathExtension] { return type }
                let type = Self.systemType(for: pathExtension)
                types[pathExtension] = type
                return type
            }
        }
    }

    /// The system's type for an extension, sorted into a family. An extension the system has never heard of
    /// is `other`.
    private static func systemType(for pathExtension: String) -> FileType {
        guard let type = UTType(filenameExtension: pathExtension), !type.isDynamic else { return .other }
        let families: [(UTType, Family)] = [
            (.image, .image), (.audio, .audio), (.audiovisualContent, .video),
            (.pdf, .document), (.rtf, .document), (.compositeContent, .document), (.presentation, .document),
            (.spreadsheet, .document), (.epub, .document), (.webArchive, .document),
            (.sourceCode, .code), (.script, .code),
            (.json, .config), (.yaml, .config), (.propertyList, .config),
        ]
        let family = families.first { type.conforms(to: $0.0) }?.1 ?? .other
        return FileType(id: type.identifier, family: family)
    }

    /// Whether a folder with this name is one of Mosaic's own kinds of package. It is shown as one file whatever
    /// the system makes of it.
    public static func claimsFolder(named name: String) -> Bool {
        // The host lists a folder's contents, so it is the one that has to know which folders these are.
        FileEntry.isPackage(folderNamed: name)
    }

    /// Whether the type is one of Mosaic's own kinds of package, which has a viewer made for it.
    public var isOwnPackage: Bool {
        family == .package && self != .package
    }

    /// Whether the file's text lines up in a fixed-width face when it is shown as written. Prose reads better
    /// in the text font, but Markdown as written is source like any other.
    public var isMonospaced: Bool {
        family != .prose || self == .markdown
    }
}

/// What is known about a file before it is shown: enough to choose how to show it.
public struct FileInfo: Hashable, Sendable {
    public var type: FileType
    /// Whether the start of the file reads as text.
    public var isText: Bool
    /// What the file is called where that isn't its file name. One of Mosaic's packages can name itself in its
    /// `config.json`.
    public var title: String?

    public init(type: FileType, isText: Bool, title: String? = nil) {
        self.type = type
        self.isText = isText
        self.title = title
    }

    /// Looks at a file on disk without reading more than its start. Nil when nothing is there.
    public static func inspect(_ url: URL) -> FileInfo? {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false), isDirectory: &isDirectory) else {
            return nil
        }
        let type = FileType(name: url.lastPathComponent, isDirectory: isDirectory.boolValue)
        if isDirectory.boolValue, type.isOwnPackage {
            return FileInfo(type: type, isText: false, title: PackageConfig.read(in: url)?.name)
        }
        guard !isDirectory.boolValue, let handle = try? FileHandle(forReadingFrom: url) else {
            return FileInfo(type: type, isText: false)
        }
        defer { try? handle.close() }
        let start = (try? handle.read(upToCount: FileContents.sniffLength)) ?? Data()
        return FileInfo(type: type, isText: FileContents.isText(start))
    }
}

/// What one of Mosaic's packages says about itself, in the `config.json` at its top. Each kind of package keeps
/// whatever else it needs in the same file.
public struct PackageConfig: Decodable, Hashable, Sendable {
    /// What the package is called, in place of its file name.
    public var name: String?

    public static let fileName = "config.json"

    /// Where a package keeps its config.
    public static func url(in package: URL) -> URL {
        package.appending(path: fileName, directoryHint: .notDirectory)
    }

    /// The config's bytes, or nil when the package has none. A config is small, so one that isn't is left
    /// unread.
    public static func data(in package: URL) -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: url(in: package)) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: limit + 1), data.count <= limit else { return nil }
        return data
    }

    /// Reads the part of a package's config every kind of package shares.
    public static func read(in package: URL) -> PackageConfig? {
        guard let data = data(in: package), let config = try? JSONDecoder().decode(PackageConfig.self, from: data) else {
            return nil
        }
        let name = config.name?.trimmingCharacters(in: .whitespacesAndNewlines)
        return PackageConfig(name: name?.isEmpty == false ? name : nil)
    }

    private static let limit = 1 << 16
}
