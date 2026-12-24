// SPDX-License-Identifier: Apache-2.0

import Foundation

/// Lines keep their own line ending, so joining them gives the file back byte for byte.
enum NoteLines {
    static func split(_ s: String) -> [String] {
        var out: [String] = [], start = s.startIndex
        while let newline = s.utf8[start...].firstIndex(of: 10) {
            let next = s.utf8.index(after: newline)
            out.append(String(s[start..<next]))
            start = next
        }
        if start < s.endIndex { out.append(String(s[start...])) }
        return out
    }

    /// The line without its ending. `\r\n` is one Character.
    static func content(_ line: String) -> String {
        line.last == "\n" || line.last == "\r\n" ? String(line.dropLast()) : line
    }

    static func ending(_ line: String) -> String { String(line.dropFirst(content(line).count)) }

    /// Text from outside a file, where any line ending may occur
    static func contents(ofText s: String) -> [String] {
        split(s.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")).map(content)
    }

    static func isBlank(_ s: some StringProtocol) -> Bool { s.allSatisfy(\.isWhitespace) }

    static func trimmedEnd(_ s: String) -> String {
        String(s.reversed().drop(while: \.isWhitespace).reversed())
    }

    static func trimmingBlankEnds(_ lines: [String]) -> [String] {
        Array(lines.drop(while: isBlank).reversed().drop(while: isBlank).reversed())
    }
}

/// A pattern that is part of the code. A dot matches every character.
struct NotePattern: Sendable {
    private let regex: NSRegularExpression

    init(_ pattern: String) { regex = try! NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]) }

    /// The whole match and its groups, for each match
    func groups(in s: String) -> [[Range<String.Index>?]] {
        regex.matches(in: s, range: NSRange(s.startIndex..., in: s)).map { m in
            (0..<m.numberOfRanges).map { Range(m.range(at: $0), in: s) }
        }
    }

    /// The text without the matches
    func replacing(in s: String) -> String { regex.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "") }
}
