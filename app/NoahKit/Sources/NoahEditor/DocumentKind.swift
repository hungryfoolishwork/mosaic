import Foundation
import SwiftTreeSitter

import TreeSitterBash
import TreeSitterJSON
import TreeSitterMarkdown
import TreeSitterSwift

/// The bundled grammars. Markdown is what people write; Swift, JSON and shell are the fences
/// that turn up most in it, and each is a single small package. Anything else opens, and
/// shows in a fence, as plain text.
public enum DocumentKind: String, CaseIterable, Sendable {
    case bash = "Bash"
    case json = "JSON"
    case markdown = "Markdown"
    case plaintext = "Plain Text"
    case swift = "Swift"

    public var language: OpaquePointer? {
        switch self {
        case .bash: unsafe tree_sitter_bash()
        case .json: unsafe tree_sitter_json()
        case .markdown: unsafe tree_sitter_markdown()
        case .plaintext: nil
        case .swift: unsafe tree_sitter_swift()
        }
    }

    /// Loads the bundled grammar and queries (highlights, injections, …) for this type.
    /// A `Queries/<Kind>` directory in this module's resources overrides the grammar
    /// package's own queries — it carries captures of our own (per-level heading
    /// titles in Markdown), and loading from `Bundle.module` also resolves under
    /// `swift test`, where the grammar bundles' `Bundle.main` lookup does not.
    public func configuration() throws -> LanguageConfiguration? {
        guard let language else { return nil }
        if let vendored = Bundle.module.resourceURL?.appending(path: "Queries/\(rawValue)"),
           FileManager.default.fileExists(atPath: vendored.path) {
            return try LanguageConfiguration(language, name: rawValue, queriesURL: vendored)
        }
        return try LanguageConfiguration(language, name: rawValue)
    }

    /// Kinds whose content is human language rather than code — the
    /// ones where spell checking helps instead of underlining every
    /// identifier.
    public var isProse: Bool {
        switch self {
        case .markdown, .plaintext: true
        default: false
        }
    }

    /// Resolves a tree-sitter injection language name (as it appears in injection
    /// queries and Markdown fence info strings) to a content type.
    public init?(injectionName name: String) {
        switch name.lowercased() {
        case "bash", "sh", "shell", "zsh": self = .bash
        case "json", "jsonc": self = .json
        case "markdown", "md": self = .markdown
        case "text", "txt", "plaintext": self = .plaintext
        case "swift": self = .swift
        default: return nil
        }
    }

    /// The kind for a file name's extension: Markdown and the bundled code grammars, plain
    /// text for anything else.
    public init(filename: String) {
        switch (filename as NSString).pathExtension.lowercased() {
        case "md", "markdown", "mdown", "mkd": self = .markdown
        case "swift": self = .swift
        case "json": self = .json
        case "sh", "bash", "zsh": self = .bash
        default: self = .plaintext
        }
    }
}
