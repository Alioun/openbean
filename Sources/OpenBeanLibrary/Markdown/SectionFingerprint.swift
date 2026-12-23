// SPDX-License-Identifier: Apache-2.0

import CryptoKit
import Foundation

/// Tells an edited section from an untouched one. Three things don't count as an edit: what a to-do line says beyond its id,
/// how a link spells its target, and trailing spaces, line endings and blank lines that change nothing on the page.
///
/// The to-do ids stand beside the hash of the other lines, not in it. That way a line the user added or removed can be told
/// apart from an edit of the text around it.
public struct SectionFingerprint: Codable, Equatable, Sendable {
    struct Todo: Codable, Equatable, Sendable {
        /// Nil for a new checkbox line in a section that holds to-dos
        var id: TodoID?
        var indent: Int
        /// How many other lines come before it
        var position: Int
        /// Text follows without a blank line, which makes it a part of the to-do.
        var isContinued: Bool
        /// Two spaces at the end of the line keep that text on a line of its own.
        var isBroken: Bool
    }

    let digest: String
    let todos: [Todo]

    init(_ lines: [String], holdsTodos: Bool, resolve: NoteLink.Resolver) {
        var todos: [Todo] = [], other: [String] = [], position = 0
        for (i, line) in lines.enumerated() {
            if let todo = Self.todo(line, holdsTodos: holdsTodos) {
                todos.append(Todo(id: todo.id, indent: todo.indent.count, position: position,
                                  isContinued: Self.isContinued(i, in: lines, holdsTodos: holdsTodos),
                                  isBroken: Self.isBroken(i, in: lines, holdsTodos: holdsTodos)))
            } else {
                other.append(line)
                if !NoteLines.isBlank(line) { position += 1 }
            }
        }
        self.todos = todos
        let text = Self.significant(other, holdsTodos: holdsTodos).map { NoteLink.reduce($0, resolve) }.joined(separator: "\n")
        digest = SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    var ids: Set<TodoID> { Set(todos.compactMap(\.id)) }

    /// A checkbox line that is a to-do. One without an id is a new to-do in a section that holds them, and only text elsewhere.
    static func todo(_ line: String, holdsTodos: Bool) -> TodoLine? {
        TodoLine(parsing: line).flatMap { $0.id != nil || holdsTodos ? $0 : nil }
    }

    /// Text follows the line in the same paragraph.
    private static func isContinued(_ i: Int, in lines: [String], holdsTodos: Bool) -> Bool {
        guard i + 1 < lines.count, NoteLines.heading(lines[i]) == nil else { return false }
        return !NoteLines.isBlank(lines[i + 1]) && NoteLines.heading(lines[i + 1]) == nil && todo(lines[i + 1], holdsTodos: holdsTodos) == nil
    }

    /// Two spaces break the line where the paragraph goes on.
    private static func isBroken(_ i: Int, in lines: [String], holdsTodos: Bool) -> Bool {
        lines[i].hasSuffix("  ") && isContinued(i, in: lines, holdsTodos: holdsTodos)
    }

    /// True when the user did nothing to `written` but add or remove whole to-do lines
    func keepsArrangement(of written: Self) -> Bool {
        guard digest == written.digest else { return false }
        let known = written.ids
        var left = written.todos[...]
        for todo in todos {
            guard let id = todo.id, known.contains(id) else {
                guard todo.indent == 0 else { return false }
                continue
            }
            guard let i = left.firstIndex(of: todo) else { return false }
            left = left[(i + 1)...]
        }
        return true
    }

    /// Lines without the trailing spaces that do nothing, with their blank lines reduced to what they do on the page: a blank line begins a new
    /// paragraph. One beside a heading, before a to-do or after another blank line does nothing. In code each one counts.
    static func significant(_ lines: [String], holdsTodos: Bool) -> [String] {
        // The start of the section and a heading begin a paragraph too.
        var out: [String] = [], blanks = 1, fence: Character?
        for (i, raw) in lines.enumerated() {
            let line = NoteLines.trimmedEnd(raw)
            let words = line.drop(while: \.isWhitespace)
            let mark = words.hasPrefix("```") || words.hasPrefix("~~~") ? words.first : nil
            if fence != nil {
                out.append(line)
                if mark == fence { fence = nil }
                continue
            }
            if line.isEmpty { blanks += 1; continue }
            let isHeading = NoteLines.heading(line) != nil
            if blanks > 0, !isHeading, todo(line, holdsTodos: holdsTodos) == nil {
                // An indented line may be code.
                out += Array(repeating: "", count: line.first!.isWhitespace ? blanks : 1)
            }
            out.append(isBroken(i, in: lines, holdsTodos: holdsTodos) ? line + "  " : line)
            blanks = isHeading ? 1 : 0
            fence = mark
        }
        return out
    }
}
