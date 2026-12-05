import SwiftUI

#if os(macOS)
public typealias ThemeColor = NSColor
public typealias ThemeFont = NSFont
#else
public typealias ThemeColor = UIColor
public typealias ThemeFont = UIFont
#endif

/// The visual treatment applied to a single syntax capture (e.g. `keyword`,
/// `text.title`). Color and underline/strikethrough render cheaply as
/// non-layout-affecting attributes; bold/italic change the font, which is only
/// safe to render without re-layout because the editor uses a monospaced font
/// (regular and bold share advance widths).
public struct Style: Sendable {
    public var color: ThemeColor?
    public var bold: Bool
    public var italic: Bool
    public var underline: Bool
    public var strikethrough: Bool

    public init(
        color: ThemeColor? = nil,
        bold: Bool = false,
        italic: Bool = false,
        underline: Bool = false,
        strikethrough: Bool = false
    ) {
        self.color = color
        self.bold = bold
        self.italic = italic
        self.underline = underline
        self.strikethrough = strikethrough
    }
}

public struct Theme {
    public var foreground: ThemeColor
    /// The color of text that stands apart from the document, such as a preamble
    /// (`EditorConfig.preamble`). The system's secondary text color unless set.
    public var secondary: ThemeColor
    public var font: ThemeFont

    /// Multiplier on the font's natural line height (1.0 = natural). Carried to
    /// the text via `paragraphStyle`, which the editor views apply to the whole
    /// document and to typing attributes.
    public var lineHeightMultiple: CGFloat

    /// Maps tree-sitter capture names to styles. Lookups fall back from the most
    /// specific name to the least, so `text.title.1` will match an entry for
    /// `text.title` or `text` if no exact entry exists.
    public var styles: [String: Style]

    /// Per-language style overrides, keyed by language name (e.g. "Swift",
    /// "Markdown"). A lookup tries the matching language map first, then falls
    /// back to `styles`. Injected languages count as their own language here, so
    /// a Swift fence inside Markdown is styled by the "Swift" map — that's how
    /// nested, content-type-specific styling works.
    public var languageStyles: [String: [String: Style]]

    public static var defaultFont: ThemeFont {
        .monospacedSystemFont(ofSize: 13, weight: .regular)
    }

    public static var defaultStyles: [String: Style] {
        [:]
    }

    public static var defaultSecondary: ThemeColor {
        #if os(macOS)
        .secondaryLabelColor
        #else
        .secondaryLabel
        #endif
    }

    public init(
        foreground: ThemeColor = .black,
        secondary: ThemeColor = Theme.defaultSecondary,
        font: ThemeFont = Theme.defaultFont,
        lineHeightMultiple: CGFloat = 1.0,
        styles: [String: Style] = Theme.defaultStyles,
        languageStyles: [String: [String: Style]] = [:]
    ) {
        self.foreground = foreground
        self.secondary = secondary
        self.font = font
        self.lineHeightMultiple = lineHeightMultiple
        self.styles = styles
        self.languageStyles = languageStyles
    }

    /// The paragraph style carrying `lineHeightMultiple`. Line height affects
    /// layout, so this must live on the text storage (like the bold/italic
    /// fonts), never as a TextKit 2 rendering attribute.
    var paragraphStyle: NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.lineHeightMultiple = lineHeightMultiple
        return style
    }

    /// The style for a capture, optionally scoped to the language that produced
    /// it. The language-specific map wins; otherwise it falls back to `styles`.
    public func style(for captureName: String?, language: String? = nil) -> Style? {
        guard let captureName else { return nil }
        if let language, let map = languageStyles[language],
           let style = Theme.resolve(captureName, in: map) {
            return style
        }
        return Theme.resolve(captureName, in: styles)
    }

    /// Resolves a capture name within a style map, falling back from the most
    /// specific name to the least (e.g. `text.title.1` → `text.title` → `text`).
    private static func resolve(_ captureName: String, in map: [String: Style]) -> Style? {
        var name = captureName
        while true {
            if let style = map[name] { return style }
            guard let dot = name.lastIndex(of: ".") else { return nil }
            name = String(name[..<dot])
        }
    }

    /// A variant of the base font with the requested traits applied. Returns the
    /// base font unchanged when no traits are requested or the variant can't be
    /// produced.
    public func font(bold: Bool, italic: Bool) -> ThemeFont {
        guard bold || italic else { return font }

        #if os(macOS)
        var traits: NSFontDescriptor.SymbolicTraits = []
        if bold { traits.insert(.bold) }
        if italic { traits.insert(.italic) }
        let descriptor = font.fontDescriptor.withSymbolicTraits(traits)
        return NSFont(descriptor: descriptor, size: font.pointSize) ?? font
        #else
        var traits: UIFontDescriptor.SymbolicTraits = []
        if bold { traits.insert(.traitBold) }
        if italic { traits.insert(.traitItalic) }
        guard let descriptor = font.fontDescriptor.withSymbolicTraits(traits) else { return font }
        return UIFont(descriptor: descriptor, size: font.pointSize)
        #endif
    }
}

extension Theme {

    /// The bundled default theme, compiled from `Themes/default_macos.json` on the Mac
    /// and `Themes/default_ios.json` on iOS. A failure here means the bundled resource
    /// is missing or malformed — a build/packaging error, not a runtime condition — so
    /// we trap with a clear message.
    nonisolated(unsafe) public static let defaultTheme: Theme = {
        do {
            #if os(macOS)
            return try Theme.load("default_macos")
            #else
            return try Theme.load("default_ios")
            #endif
        } catch {
            fatalError("Failed to load bundled default theme: \(error)")
        }
    }()
}
