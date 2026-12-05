import SwiftUI

/// A sheet of paper under the editor's text, on a surround. The surround fills
/// the editor and stays put; the sheet scrolls with the text. The sheet keeps
/// `margin` of surround above it and at its sides, stops widening at
/// `maxWidth` and is centered from there on, and runs down to the end of the
/// text, or to the bottom of the editor when the text is shorter than that.
/// The text's own padding (`EditorConfig.padding`) is measured from the
/// sheet's edges.
///
/// The Mac's editor draws it. iOS ignores it: a phone has no room for margins.
public struct EditorPaper: Sendable {
    /// The surround left showing above the sheet and at each side of it.
    public var margin: CGFloat
    /// The widest the sheet gets.
    public var maxWidth: CGFloat
    /// The sheet's color.
    public var sheet: ThemeColor
    /// The color behind the sheet.
    public var surround: ThemeColor
    /// The color of the shadow the sheet casts on the surround.
    public var shadow: ThemeColor
    /// How far the shadow spreads.
    public var shadowBlur: CGFloat
    /// How far below the sheet the shadow falls.
    public var shadowDrop: CGFloat

    public init(
        margin: CGFloat = 32,
        maxWidth: CGFloat = 704,
        sheet: ThemeColor = EditorPaper.defaultSheet,
        surround: ThemeColor = EditorPaper.defaultSurround,
        shadow: ThemeColor = EditorPaper.defaultShadow,
        shadowBlur: CGFloat = 32,
        shadowDrop: CGFloat = 2
    ) {
        self.margin = margin
        self.maxWidth = maxWidth
        self.sheet = sheet
        self.surround = surround
        self.shadow = shadow
        self.shadowBlur = shadowBlur
        self.shadowDrop = shadowDrop
    }

    /// The paper the app's text sits on.
    public static let standard = EditorPaper()

    /// The sheet's place across an editor: where it starts and how wide it is.
    public struct Span: Equatable, Sendable {
        public var x: CGFloat
        public var width: CGFloat
    }

    /// Where the sheet goes across an editor `width` wide. Whole points, so the
    /// sheet's edges are sharp, and so anything lined up with the sheet from
    /// outside the editor lands on the same edges.
    public func span(in width: CGFloat) -> Span {
        let sheet = max(0, min(width - 2 * margin, maxWidth)).rounded(.down)
        return Span(x: max(0, (width - sheet) / 2).rounded(.down), width: sheet)
    }

    /// The system's text background: white, and near black in the dark.
    public static var defaultSheet: ThemeColor {
        #if os(macOS)
        .textBackgroundColor
        #else
        .systemBackground
        #endif
    }

    /// A step darker than the sheet in either appearance.
    public static var defaultSurround: ThemeColor {
        dynamic(light: ThemeColor(white: 0.97, alpha: 1), dark: ThemeColor(white: 0.09, alpha: 1))
    }

    /// Faint in the light. The dark needs more of it to show at all.
    public static var defaultShadow: ThemeColor {
        dynamic(light: ThemeColor(white: 0, alpha: 0.07), dark: ThemeColor(white: 0, alpha: 0.4))
    }

    private static func dynamic(light: ThemeColor, dark: ThemeColor) -> ThemeColor {
        #if os(macOS)
        NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
        }
        #else
        UIColor { traits in
            traits.userInterfaceStyle == .dark ? dark : light
        }
        #endif
    }
}

extension EditorPaper {
    /// `sheet`, for SwiftUI views drawn to match the editor's.
    public var sheetColor: Color { Color(sheet) }
    /// `surround`, for SwiftUI views drawn to match the editor's.
    public var surroundColor: Color { Color(surround) }
    /// `shadow`, for SwiftUI views drawn to match the editor's.
    public var shadowColor: Color { Color(shadow) }
}
