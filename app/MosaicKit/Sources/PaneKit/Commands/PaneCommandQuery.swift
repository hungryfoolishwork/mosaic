import Foundation

/// What was typed into the palette, made ready to be matched against any number of texts.
///
/// The palette ranks its commands with it, and a prompt that searches (`PaneCommandPrompt.search`) ranks its
/// own choices the same way:
///
/// ```swift
/// let query = PaneCommandQuery(typed)
/// let ranked = books
///     .compactMap { book in query.match(title: book.title, keywords: [book.author]).map { (book, $0) } }
///     .sorted { $0.1 > $1.1 }
/// ```
///
/// A text matches when the query's letters appear in it in order, whatever their case and whatever is between
/// them. White space in the query is left out, so "sp d" finds "Split Pane Down". Letters at the start of a
/// word and letters that follow one another score higher, a text that starts with the query higher still, and
/// a long text a little lower than a short one.
public struct PaneCommandQuery: Sendable {
    private let needle: Needle

    public init(_ text: String) {
        needle = Needle(Array(Self.folded(text.filter { !$0.isWhitespace }).utf8))
    }

    /// Whether nothing was typed but white space. An empty query matches every text, with a score of zero.
    public var isEmpty: Bool { needle.count == 0 }

    /// A text in the form it is matched in: lowercased, with each accented letter as one character. Keep texts
    /// this way to score a great many of them with `score(inFolded:)`.
    public static func folded(_ text: String) -> String {
        let lowercased = text.lowercased()
        return lowercased.utf8.allSatisfy { $0 < 0x80 } ? lowercased : lowercased.precomposedStringWithCanonicalMapping
    }

    /// Scores how well the query matches `text`, or nil when its letters do not appear in order.
    public func score(in text: String) -> Int? {
        var folded = Self.folded(text)
        return folded.withUTF8 { score(inFolded: $0) }
    }

    /// `score(in:)` for a text that is already folded (`folded(_:)`), as its UTF-8. This is the one to use on
    /// thousands of texts at each key: it reads the bytes where they are.
    ///
    /// - Parameter characters: How many characters the text has, when that is known, which saves counting
    ///   them. For a text that is all ASCII it is the number of bytes.
    public func score(inFolded text: UnsafeBufferPointer<UInt8>, characters: Int? = nil) -> Int? {
        guard needle.count > 0 else { return 0 }
        guard let start = text.baseAddress else { return nil }
        if needle.isASCII {
            return Self.score(ascii: needle.bytes, needle.count, in: start, text.count, characters: characters)
        }
        return Self.score(needle.bytes, needle.count, in: start, text.count)
    }

    /// How well the query matches something with a title and keywords, as a command has, or nil when it
    /// matches none of them.
    public func match(title: String, keywords: [String] = []) -> Match? {
        var best: Int?
        for keyword in keywords {
            if let score = score(in: keyword), score > best ?? .min { best = score }
        }
        return Match(title: score(in: title), keywords: best)
    }

    /// How well a query matched something with a title and keywords. The greater of two is the better match:
    /// the one with the higher score, and of two with the same score, the one whose title earned it.
    public struct Match: Comparable, Hashable, Sendable {
        /// The best of the scores of the title and the keywords.
        public let score: Int
        /// Whether the title scored as well as any keyword did.
        public let isInTitle: Bool

        /// The match for a title's score and the best of the keywords' scores. Nil when both are.
        public init?(title: Int?, keywords: Int?) {
            switch (title, keywords) {
            case (nil, nil): return nil
            case (let title?, nil): (score, isInTitle) = (title, true)
            case (nil, let keywords?): (score, isInTitle) = (keywords, false)
            case (let title?, let keywords?): (score, isInTitle) = (max(title, keywords), title >= keywords)
            }
        }

        public static func < (a: Match, b: Match) -> Bool {
            a.score != b.score ? a.score < b.score : !a.isInTitle && b.isInTitle
        }
    }

    // MARK: Scoring

    /// The query's bytes, kept where a score can read them without asking an array for them each time.
    private final class Needle: Sendable {
        nonisolated(unsafe) let bytes: UnsafeMutablePointer<UInt8>
        let count: Int
        let isASCII: Bool

        init(_ utf8: [UInt8]) {
            count = utf8.count
            isASCII = utf8.allSatisfy { $0 < 0x80 }
            bytes = .allocate(capacity: max(count, 1))
            bytes.initialize(from: utf8, count: count)
        }

        deinit {
            bytes.deallocate()
        }
    }

    // What a match earns. Each of the query's characters that is found earns a point, 8 more at the start of
    // a word, and 4 more right after the one before it. A text that starts with the query earns 16, and every
    // 8 characters of the text cost a point.
    //
    // A score is worked out for every text at every key, and as often in a build that isn't optimized, so
    // both ways of doing it below use pointers and plain loops, and call nothing for each byte.

    /// Scores `count` bytes of query against `length` bytes of text, both folded and both UTF-8, for a query
    /// that is all ASCII, which nearly every one is. The query's characters are a byte each and no byte of
    /// theirs is part of a longer character, so `memchr` can go from one to the next, which is many times
    /// faster than stepping through the text.
    private static func score(
        ascii needle: UnsafePointer<UInt8>, _ count: Int, in text: UnsafePointer<UInt8>, _ length: Int,
        characters: Int?
    ) -> Int? {
        var total = 0
        var isPrefix = true
        var next = 0
        // Where the text goes on after the last character that was found.
        var index = 0
        while next < count {
            guard let found = memchr(text + index, Int32(needle[next]), length - index) else { return nil }
            let position = UnsafePointer(found.assumingMemoryBound(to: UInt8.self)) - text
            total += 1
            if position == 0 {
                total += 8
            } else if !isWordCharacter(before: position, in: text) {
                total += 8
            }
            if next > 0, position == index { total += 4 }
            if position != next { isPrefix = false }
            index = position + 1
            next += 1
        }
        if isPrefix { total += 16 }

        if let characters { return total - characters / 8 }
        // Every byte starts a character but the ones that carry on a longer one.
        var counted = 0
        index = 0
        while index < length {
            if text[index] & 0xC0 != 0x80 { counted += 1 }
            index += 1
        }
        return total - counted / 8
    }

    /// Scores `count` bytes of query against `length` bytes of text, both folded and both UTF-8, a character
    /// at a time. This is for a query with characters outside ASCII, whose bytes mean nothing one by one.
    private static func score(
        _ needle: UnsafePointer<UInt8>, _ count: Int, in text: UnsafePointer<UInt8>, _ length: Int
    ) -> Int? {
        var total = 0
        var characters = 0
        // Where the last character that was found ends, to tell when the next one follows it.
        var matchEnd = -1
        var next = 0
        var index = 0
        while index < length {
            let size = size(ofCharacterAt: index, in: text, length)
            characters += 1
            if next + size <= count {
                var same = 0
                while same < size, text[index + same] == needle[next + same] { same += 1 }
                if same == size {
                    total += 1
                    if index == 0 {
                        total += 8
                    } else if !isWordCharacter(before: index, in: text) {
                        total += 8
                    }
                    if matchEnd == index { total += 4 }
                    matchEnd = index + size
                    next += size
                }
            }
            index += size
        }
        guard next == count else { return nil }

        if length >= count {
            var same = 0
            while same < count, text[same] == needle[same] { same += 1 }
            if same == count { total += 16 }
        }
        return total - characters / 8
    }

    /// How many bytes the character starting at `index` takes, which its first byte says.
    private static func size(ofCharacterAt index: Int, in text: UnsafePointer<UInt8>, _ length: Int) -> Int {
        let byte = text[index]
        guard byte >= 0xC0 else { return 1 }
        let size = byte < 0xE0 ? 2 : byte < 0xF0 ? 3 : 4
        return index + size > length ? length - index : size
    }

    /// Whether the character that ends just before `index` is a letter or a number, which makes what follows
    /// it the middle of a word. `index` is past the start of the text.
    private static func isWordCharacter(before index: Int, in text: UnsafePointer<UInt8>) -> Bool {
        let byte = text[index - 1]
        if byte < 0x80 {
            // Folded text has no capitals.
            if byte &- 0x61 < 26 { return true }
            return byte &- 0x30 < 10
        }
        // A longer character: back over the bytes that carry it on, to the byte that starts it.
        var start = index - 1
        while start > 0, index - start < 4, text[start] & 0xC0 == 0x80 { start -= 1 }
        var value: UInt32
        switch index - start {
        case 2: value = UInt32(text[start] & 0x1F)
        case 3: value = UInt32(text[start] & 0x0F)
        case 4: value = UInt32(text[start] & 0x07)
        default: return false
        }
        var offset = start + 1
        while offset < index {
            value = value << 6 | UInt32(text[offset] & 0x3F)
            offset += 1
        }
        guard let scalar = Unicode.Scalar(value) else { return false }
        return scalar.properties.isAlphabetic || scalar.properties.numericType != nil
    }
}
