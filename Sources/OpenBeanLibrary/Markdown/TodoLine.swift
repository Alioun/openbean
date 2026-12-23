// SPDX-License-Identifier: Apache-2.0

import Foundation

/// One checkbox line: `- [ ] Send the offer ([[Note#^ob-7k3f9a|mentioned again]]) 📅 2026-12-24 ^ob-7k3f9a`
public struct TodoLine: Equatable, Sendable, CustomStringConvertible {
    /// Spaces or tabs before the bullet
    public var indent = ""
    /// `-`, `*`, `+` or a number such as `1.`
    public var bullet = "-"
    /// The character in the brackets
    public var mark: Character
    public var text: String
    /// Where this to-do began, for a copy that mentions it again. It is told apart from the links in the text by its
    /// fragment, `^` and the to-do's own id.
    public var origin: NoteLink?
    public var due: CalendarDay?
    /// A done or cancelled date another app added, such as `✅ 2026-12-23`, as it is written
    public var closedStamp: String?
    public var id: TodoID?

    public init(text: String, status: TodoStatus = .open, due: CalendarDay? = nil, id: TodoID? = nil, origin: NoteLink? = nil) {
        self.text = text
        self.due = due
        self.id = id
        self.origin = origin
        mark = switch status {
        case .open: " "
        case .done: "x"
        case .cancelled: "-"
        }
    }

    public var status: TodoStatus {
        switch mark {
        case "x", "X": .done
        case "-": .cancelled
        default: .open
        }
    }

    public var description: String {
        // A block id only works at the end of the line, so one the user set stays there.
        let line = text.split(whereSeparator: \.isNewline).joined(separator: " ")
        let own = Self.userBlockID.groups(in: line).first?[0]
        var parts = ["\(indent)\(bullet) [\(mark)]"]
        let words = String(line[..<(own?.lowerBound ?? line.endIndex)]).trimmingCharacters(in: .whitespaces)
        if !words.isEmpty { parts.append(words) }
        if var origin, let id {
            origin.fragment = "^\(id)"
            parts.append("(\(origin))")
        }
        if let due { parts.append("📅 \(due)") }
        if let closedStamp { parts.append(closedStamp) }
        if let id { parts.append("^\(id)") }
        if let own { parts.append(line[own].trimmingCharacters(in: .whitespaces)) }
        return parts.joined(separator: " ")
    }

    // MARK: Reading

    private static let head = NotePattern(#"^([ \t]*)([-*+]|\d{1,9}[.)])[ \t]+\[(\X)\](?:[ \t]+(.*))?\z"#)
    /// The id counts anywhere in the line, because people type on after it.
    private static let blockID = NotePattern(#"(?<!\S)\^(ob-[a-z0-9]{6})(?![A-Za-z0-9\-])"#)
    private static let userBlockID = NotePattern(#"(?<!\S)\^[A-Za-z0-9\-]+\z"#)
    private static let dueDay = NotePattern(#"📅\x{FE0F}?[ \t]*(\d{4}-\d{2}-\d{2})(?!\d)"#)
    private static let closedDay = NotePattern(#"[✅❌]\x{FE0F}?[ \t]*\d{4}-\d{2}-\d{2}(?!\d)"#)

    /// Nil when the line is no checkbox line
    public init?(parsing line: String) {
        let line = NoteLines.content(line)
        guard let first = line.first(where: { !$0.isWhitespace }), "-*+0123456789".contains(first), let g = Self.head.groups(in: line).first,
              let indent = g[1], let bullet = g[2], let mark = g[3] else { return nil }
        self.init(text: "")
        self.indent = String(line[indent])
        self.bullet = String(line[bullet])
        self.mark = Character(String(line[mark]))
        var rest = g[4].map { String(line[$0]) } ?? ""

        if let m = Self.blockID.groups(in: rest).last, let whole = m[0], let id = m[1].flatMap({ TodoID(String(rest[$0])) }) {
            self.id = id
            rest = Self.removing(whole, from: rest)
        }
        for (range, link) in NoteLink.all(in: rest) {
            guard let id, link.fragment == "^\(id)" else { continue }
            origin = link
            let before = rest[..<range.lowerBound], after = rest[range.upperBound...]
            let bracketed = before.last == "(" && after.first == ")"
            rest = Self.removing(bracketed ? rest.index(before: range.lowerBound)..<rest.index(after: range.upperBound) : range, from: rest)
            break
        }
        if let m = Self.dueDay.groups(in: rest).last, let whole = m[0], let day = m[1].flatMap({ CalendarDay(String(rest[$0])) }) {
            due = day
            rest = Self.removing(whole, from: rest)
        }
        if let whole = Self.closedDay.groups(in: rest).last?[0] {
            closedStamp = String(rest[whole])
            rest = Self.removing(whole, from: rest)
        }
        text = PrivateTag.unescape(rest.trimmingCharacters(in: .whitespaces))
    }

    private static func removing(_ range: Range<String.Index>, from s: String) -> String {
        let left = NoteLines.trimmedEnd(String(s[..<range.lowerBound])), right = s[range.upperBound...]
        guard right.first?.isWhitespace == true else { return left + right }
        return left + " " + right.drop(while: \.isWhitespace)
    }

    // MARK: Changing the id of a line in place

    /// Before a block id the user set, which only works at the end of the line
    static func adding(_ id: TodoID, to line: String) -> String {
        guard let own = userBlockID.groups(in: line).first?[0] else { return line + " ^\(id)" }
        return line[..<own.lowerBound] + "^\(id) " + line[own]
    }

    static func removingID(_ id: TodoID, from line: String) -> String {
        guard let range = line.range(of: "^\(id)", options: .backwards) else { return line }
        return removing(range, from: line)
    }
}
