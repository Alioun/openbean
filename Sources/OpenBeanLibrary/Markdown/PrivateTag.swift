// SPDX-License-Identifier: Apache-2.0

import Foundation

/// `#private` in the text of a note. Only the user writes it as a tag. OpenBean puts a backslash before the `#`, which looks
/// the same on the page and is no tag, so its own text never makes a note private.
enum PrivateTag {
    private static let pattern = NotePattern(#"(?i)(?<![\p{L}\p{N}_/#\\])(?<!\]\()(\\*)#private(?![\p{L}\p{M}\p{N}_\-])"#)

    /// Whether each `#private` on the line is a tag
    static func tags(in line: String) -> [Bool] { places(in: line).map { isTag(line[$0]) } }

    static func isIn(_ line: String) -> Bool { tags(in: line).contains(true) }

    /// Backslashes that are there already are escaped too, so that `unescape` gives them back. `keeping` names the tags that
    /// stay, in the order of `tags`.
    static func escape(_ line: String, keeping: [Bool] = []) -> String {
        replacing(line) { i, slashes in
            i < keeping.count && keeping[i] && isTag(slashes) ? String(slashes) : String(repeating: "\\", count: 2 * slashes.count + 1)
        }
    }

    /// `isOwn` gets the place of each tag with its backslashes, as offsets in UTF-8. Those it wants stay as they are.
    static func escape(_ line: String, unless isOwn: (Range<Int>) -> Bool) -> String {
        replacing(line) { _, slashes in
            let start = line.utf8.distance(from: line.startIndex, to: slashes.startIndex), end = start + slashes.utf8.count + "#private".utf8.count
            return isOwn(start..<end) ? String(slashes) : String(repeating: "\\", count: 2 * slashes.count + 1)
        }
    }

    static func unescape(_ line: String) -> String {
        replacing(line) { _, slashes in String(isTag(slashes) ? slashes : slashes.prefix(slashes.count / 2)) }
    }

    /// Backslashes escape each other in pairs. One that is left over escapes the `#`.
    private static func isTag(_ slashes: Substring) -> Bool { slashes.count.isMultiple(of: 2) }

    private static func replacing(_ line: String, _ new: (Int, Substring) -> String) -> String {
        var out = "", last = line.startIndex
        for (i, range) in places(in: line).enumerated() {
            out += line[last..<range.lowerBound] + new(i, line[range])
            last = range.upperBound
        }
        return out + line[last...]
    }

    /// The backslashes before each `#`. A part of a link that names a note is not text.
    private static func places(in line: String) -> [Range<String.Index>] {
        guard line.contains("#") else { return [] }
        let found = pattern.groups(in: line).compactMap { $0[1] }
        guard !found.isEmpty else { return [] }
        let names = NoteLink.all(in: line).map { range, link in
            link.style == .wikilink ? range : (line.range(of: "](", options: .backwards, range: range)?.lowerBound ?? range.lowerBound)..<range.upperBound
        }
        return found.filter { place in !names.contains { $0.contains(place.lowerBound) } }
    }
}
