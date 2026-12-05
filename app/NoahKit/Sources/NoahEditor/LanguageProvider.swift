import Foundation
import SwiftTreeSitter
import SwiftTreeSitterLayer
import TreeSitterMarkdownInline

/// Resolves nested-language grammars for `LanguageLayer`.
///
/// Tree-sitter documents can inject one language into another — most visibly,
/// Markdown injects `markdown_inline` for spans and the fenced-code info string
/// (e.g. ```` ```swift ````) for code blocks. `LanguageLayer` asks this provider
/// to map those injection names to a loaded `LanguageConfiguration`. Names that
/// aren't backed by a bundled grammar resolve to `nil`, leaving that region
/// unhighlighted rather than failing.
public final class LanguageProvider {

    private var cache: [String: LanguageConfiguration] = [:]

    public init() {}

    /// A closure suitable for `LanguageLayer.Configuration(languageProvider:)`.
    ///
    /// The closure retains the provider strongly so it stays alive for as long as
    /// the owning `LanguageLayer` does. There's no retain cycle: the provider
    /// doesn't hold a reference back to the closure.
    public var languageProvider: LanguageLayer.LanguageProvider {
        { name in self.configuration(for: name) }
    }

    public func configuration(for name: String) -> LanguageConfiguration? {
        let key = name.lowercased()
        if let cached = cache[key] {
            return cached
        }
        guard let config = makeConfiguration(for: key) else {
            return nil
        }
        cache[key] = config
        return config
    }

    private func makeConfiguration(for name: String) -> LanguageConfiguration? {
        switch name {
        case "markdown_inline", "markdown-inline":
            // The inline grammar ships inside the Markdown package, so its bundle
            // doesn't follow the `TreeSitter<Name>_TreeSitter<Name>` convention.
            return try? LanguageConfiguration(
                tree_sitter_markdown_inline(),
                name: "MarkdownInline",
                bundleName: "TreeSitterMarkdown_TreeSitterMarkdownInline"
            )
        default:
            // `?? nil` flattens the double optional from `try?` on a method
            // that itself returns an optional (nil for grammarless kinds).
            return DocumentKind(injectionName: name).flatMap { (try? $0.configuration()) ?? nil }
        }
    }
}
