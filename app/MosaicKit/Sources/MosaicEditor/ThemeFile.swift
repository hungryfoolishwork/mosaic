import Foundation

#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// On-disk theme format. Decoded once, then compiled into a render-ready `Theme`
/// via `resolve()`. Palette references here are strings; they become concrete
/// colors during resolution, so the per-frame lookup in `Theme.style(for:)`
/// never sees them.
struct ThemeFile: Decodable {
    var name: String
    var font: FontSpec?
    var palette: [String: ColorSpec]
    var foreground: String                       // a palette key
    var highlights: [String: StyleSpec]
    var languages: [String: [String: StyleSpec]]?

    struct FontSpec: Decodable {
        var size: Double?
        var lineHeight: Double?                  // multiplier, CSS-style (1.0 = natural)
    }

    struct StyleSpec: Decodable {
        var color: String?                       // a palette key
        var bold: Bool?
        var italic: Bool?
        var underline: Bool?
        var strikethrough: Bool?
    }
}

/// A palette entry: one hex string (shared by both appearances) or per-appearance
/// hexes. The custom initializer accepts both so authors aren't forced to spell
/// out `{light, dark}` for appearance-agnostic colors.
struct ColorSpec: Decodable {
    var light: String
    var dark: String

    init(from decoder: Decoder) throws {
        // Shorthand: "#859900" applies to both light and dark.
        if let single = try? decoder.singleValueContainer().decode(String.self) {
            light = single; dark = single; return
        }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        light = try c.decode(String.self, forKey: .light)
        dark  = try c.decode(String.self, forKey: .dark)
    }

    private enum CodingKeys: String, CodingKey { case light, dark }
}

enum ThemeError: Error {
    case missingFile(String)
    case unknownColor(String)
    case badHex(String)
}

extension ThemeColor {

    static func hex(_ hex: UInt, alpha: Double = 1.0) -> ThemeColor? {
        ThemeColor(cgColor: .hex(hex, alpha: alpha))
    }

    static func hex(_ string: String, alpha: Double = 1.0) -> ThemeColor? {
        ThemeColor(cgColor: .hex(string, alpha: alpha))
    }

    /// A color that resolves per the current appearance, lazily at draw time —
    /// the same mechanism Apple's system colors use, so it costs nothing in the
    /// theme lookup.
    static func dynamic(light: ThemeColor, dark: ThemeColor) -> ThemeColor {
        #if os(macOS)
        return NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
        }
        #else
        return UIColor { traits in
            traits.userInterfaceStyle == .dark ? dark : light
        }
        #endif
    }
}

extension ThemeFile {
    /// Compiles the on-disk format into a render-ready `Theme`. Every palette
    /// reference is resolved to a concrete (dynamic) color here, once — after
    /// this returns, no strings remain on the per-keystroke path.
    func resolve() throws -> Theme {
        // 1. Build the palette: name → dynamic ThemeColor.
        var colors: [String: ThemeColor] = [:]
        for (key, spec) in palette {
            guard let light = ThemeColor.hex(spec.light) else { throw ThemeError.badHex(spec.light) }
            guard let dark  = ThemeColor.hex(spec.dark)  else { throw ThemeError.badHex(spec.dark) }
            colors[key] = .dynamic(light: light, dark: dark)
        }

        func color(_ key: String?) throws -> ThemeColor? {
            guard let key else { return nil }
            guard let c = colors[key] else { throw ThemeError.unknownColor(key) }
            return c
        }

        func style(_ spec: ThemeFile.StyleSpec) throws -> Style {
            Style(
                color:         try color(spec.color),
                bold:          spec.bold ?? false,
                italic:        spec.italic ?? false,
                underline:     spec.underline ?? false,
                strikethrough: spec.strikethrough ?? false
            )
        }

        // 2. Compile the maps — this is where strings become colors, once.
        let styles         = try highlights.mapValues(style)
        let languageStyles = try (languages ?? [:]).mapValues { try $0.mapValues(style) }

        let foregroundColor = try color(foreground) ?? .black
        let size = CGFloat(font?.size ?? 13)
        let themeFont = ThemeFont.monospacedSystemFont(ofSize: size, weight: .regular)

        return Theme(
            foreground: foregroundColor,
            font: themeFont,
            lineHeightMultiple: CGFloat(font?.lineHeight ?? 1),
            styles: styles,
            languageStyles: languageStyles
        )
    }
}

extension Theme {
    /// Loads and compiles a theme JSON file from `bundle` (e.g. `load("default_macos")`
    /// reads `Themes/default_macos.json` from MosaicEditor's resource bundle).
    public static func load(_ name: String, in bundle: Bundle? = nil) throws -> Theme {
        let bundle = bundle ?? .module
        guard let url = bundle.url(forResource: name, withExtension: "json") else {
            throw ThemeError.missingFile(name)
        }
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode(ThemeFile.self, from: data).resolve()
    }
}
