import Foundation

/// The one replacement that turns a text into another: what lies between the end they share
/// and, before that, the start they share. The editor makes it when its text is replaced from
/// outside (a reload from disk, a stretch shown or put away above the rest), so that a caret
/// in the part that didn't change stays with the text it was in.
///
/// The shared end is found first. Text put in above a document that happens to open with the
/// same letters is then an insertion at the very start, and a caret at the start of the
/// document comes out after it, still in front of what it was in front of.
struct TextReplacement: Equatable {
    /// The stretch of the old text that goes, in UTF-16 units.
    var range: NSRange
    /// What takes its place.
    var text: String

    /// Nil when the two are the same text.
    init?(from old: String, to new: String) {
        let old = Array(old.utf16), new = Array(new.utf16)
        let shorter = min(old.count, new.count)
        var suffix = 0
        while suffix < shorter, old[old.count - suffix - 1] == new[new.count - suffix - 1] { suffix += 1 }
        var prefix = 0
        while prefix < shorter - suffix, old[prefix] == new[prefix] { prefix += 1 }
        // Neither cut may fall inside a surrogate pair: half of one isn't text to put in.
        if suffix > 0, UTF16.isTrailSurrogate(old[old.count - suffix]) { suffix -= 1 }
        if prefix > 0, UTF16.isLeadSurrogate(old[prefix - 1]) { prefix -= 1 }
        guard prefix + suffix < max(old.count, new.count) else { return nil }
        range = NSRange(location: prefix, length: old.count - suffix - prefix)
        text = String(decoding: new[prefix..<(new.count - suffix)], as: UTF16.self)
    }

    /// Where a selection in the old text belongs in the new: where it was when it is before
    /// the change, moved along with its text when it is after, and at the end of what was
    /// put in when the text it was in is gone.
    func selection(_ selected: NSRange) -> NSRange {
        let start = position(selected.location)
        return NSRange(location: start, length: max(position(NSMaxRange(selected)), start) - start)
    }

    private func position(_ position: Int) -> Int {
        let inserted = text.utf16.count
        if position >= NSMaxRange(range) { return position + inserted - range.length }
        if position <= range.location { return position }
        return range.location + inserted
    }
}
