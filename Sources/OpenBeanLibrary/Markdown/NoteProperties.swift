// SPDX-License-Identifier: Apache-2.0

import Foundation

/// A property as text. Numbers, dates and times stay the characters in the file, so `10:15` never turns into 615.
public enum PropertyValue: Equatable, Sendable, Codable {
    case text(String)
    case list([String])

    /// A single text counts as a list of one.
    var items: [String] {
        switch self {
        case .text(let s): s.isEmpty ? [] : [s]
        case .list(let items): items
        }
    }
}

public struct NoteProperty: Equatable, Sendable {
    public var name: String
    public var value: PropertyValue

    public init(_ name: String, _ value: PropertyValue) {
        self.name = name
        self.value = value
    }
}

/// The YAML block at the top of a note. It keeps every line as it is and rewrites only the properties that are set.
struct NoteProperties: Sendable {
    /// A property with all its lines, or lines that belong to none
    struct Entry: Sendable {
        var name: String?
        var lines: [String]
        /// Nil when the value is one this reader doesn't handle, such as a map or a block scalar
        var value: PropertyValue?
    }

    var opening, closing: String
    var entries: [Entry]

    init(ending: String) {
        opening = "---" + ending
        closing = "---" + ending
        entries = []
    }

    /// Takes the block off the front of a file's lines. Without a closing `---` there is none.
    init?(takingFrom lines: inout ArraySlice<String>) {
        func isFence(_ line: String) -> Bool { NoteLines.trimmedEnd(line) == "---" }
        guard let first = lines.first, isFence(first), let end = lines.dropFirst().firstIndex(where: isFence) else { return nil }
        entries = Self.entries(Array(lines[(lines.startIndex + 1)..<end]))
        // Two horizontal rules with prose between them
        guard entries.contains(where: { $0.name != nil }) || entries.allSatisfy({ $0.lines.allSatisfy(NoteLines.isBlank) }) else { return nil }
        opening = first
        closing = lines[end]
        lines = lines[(end + 1)...]
    }

    var text: String { opening + entries.flatMap(\.lines).joined() + closing }

    func entry(_ name: String) -> Entry? { entries.first { $0.name == name } }

    func value(_ name: String) -> PropertyValue? { entry(name)?.value }

    func isUnreadable(_ name: String) -> Bool { entry(name).map { $0.value == nil } ?? false }

    /// Comments on the property's lines stay.
    mutating func remove(_ name: String) {
        guard let i = entries.firstIndex(where: { $0.name == name }) else { return }
        let lines = entries[i].lines, comment = (Self.read(lines)?.comments.joined() ?? "").trimmingCharacters(in: .whitespaces)
        let comments = (comment.isEmpty ? [] : [comment + NoteLines.ending(lines[0])]) + lines.dropFirst().filter(Self.isComment)
        entries.replaceSubrange(i...i, with: comments.map { Entry(name: nil, lines: [$0], value: nil) })
    }

    /// Leaves a value that can't be read alone. `places` is for a list from the user's template. A place's next item takes the line of the one
    /// before it with the comment there, so the order can be another one than in `value`. Returns the item that each place has a line for.
    @discardableResult
    mutating func set(_ name: String, _ value: PropertyValue, places: [ListPlace] = [], ending: String) -> [String?] {
        func plain(_ item: String) -> String { PropertyValue.plain(item, of: name) }
        let wanted = value.items
        guard let i = entries.firstIndex(where: { $0.name == name }) else {
            entries.append(Entry(name: name, lines: Self.render(name, value, ending: ending), value: value))
            return ListPlace.taking(wanted.map(plain), places, places.map { _ in nil })
        }
        guard let old = entries[i].value, old != value || !places.isEmpty else { return places.map(\.item) }
        let lines = entries[i].lines, inLines = Self.listLines(lines), list = inLines ?? old.items(of: name).map { (item: $0, comment: "") }
        let (items, taken) = ListPlace.arrange(list.map { (plain($0.item), $0.comment) }, to: Set(wanted.map(plain)), places.map { .init(item: $0.item.map(plain), next: $0.next) })
        let new = wanted.filter { !items.contains(plain($0)) }, filled = ListPlace.taking(new.map(plain), places, taken)
        // An item that stays keeps its spelling.
        let order = zip(list, items).compactMap { line, next in next.map { $0 == plain(line.item) ? line.item : $0 } } + new
        if case .list = value, inLines != nil, !order.isEmpty, !places.isEmpty || order == wanted {
            entries[i].lines = Self.editedList(lines, items.enumerated().map { n, next in next == plain(list[n].item) ? .stays : next.map { .becomes($0) } ?? .goes }, adding: new, ending: ending)
            entries[i].value = .list(order)
            return filled
        } else if old != value {
            var new = Self.render(Self.spelledKey(lines[0]), value, ending: ending)
            new[0] = NoteLines.content(new[0]) + (Self.read(lines)?.comments.joined() ?? "") + ending
            new.insert(contentsOf: lines.dropFirst().filter(Self.isComment), at: 1)
            entries[i].lines = new
        }
        entries[i].value = value
        return filled
    }

    /// Takes comments off an entry's lines, also those after a value.
    mutating func dropComments(at i: Int, where isGone: (String) -> Bool) {
        let lines = entries[i].lines, comments = Self.read(lines)?.comments ?? []
        let last = lines.lastIndex { !Self.isComment($0) && !NoteLines.isBlank($0) }
        entries[i].lines = lines.enumerated().compactMap { n, line in
            if Self.isComment(line) { return isGone(line) ? nil : line }
            // One can be beside the name, and one behind a value that starts on the next line.
            let beside = n == 0 && comments.first?.isEmpty == false ? comments.first : n == last ? comments.last : nil
            let comment = (Self.listItem(line).flatMap(Self.split)?.comment ?? beside ?? "").trimmingCharacters(in: .whitespaces)
            let text = NoteLines.trimmedEnd(line)
            guard !comment.isEmpty, isGone(comment), text.hasSuffix(comment) else { return line }
            return NoteLines.trimmedEnd(String(text.dropLast(comment.count))) + NoteLines.ending(line)
        }
    }

    // MARK: Writing

    /// `key` is the name as the file spells it, with its quotes.
    private static func render(_ key: String, _ value: PropertyValue, ending: String) -> [String] {
        switch value {
        case .text(let s): ["\(key): \(scalar(s))\(ending)"]
        case .list([]): ["\(key): []\(ending)"]
        case .list(let items): ["\(key):\(ending)"] + items.map { "  - \(scalar($0))\(ending)" }
        }
    }

    private static func spelledKey(_ line: String) -> String {
        let content = NoteLines.content(line)
        return NoteLines.trimmedEnd(String(content.dropLast((key(content)?.rest.count ?? 0) + 1)))
    }

    private enum LineChange { case stays, goes, becomes(String) }

    /// The items of a block list with the comments beside them, in the order of their lines
    private static func listLines(_ lines: [String]) -> [(item: String, comment: String)]? {
        let items = lines.compactMap { listItem($0).flatMap(split) }.map { (item: $0.value, comment: $0.comment) }
        return items.isEmpty ? nil : items
    }

    /// Changes only the lines of items that changed, which keeps the other comments and the quoting in a block list.
    private static func editedList(_ lines: [String], _ changes: [LineChange], adding new: [String], ending: String) -> [String] {
        let last = lines.lastIndex { listItem($0) != nil }!, indent = lines[last].prefix { $0 == " " }
        func line(_ item: String, _ comment: String = "") -> String { "\(indent)- \(scalar(item))\(comment)\(ending)" }
        var changes = changes[...]
        return lines[...last].compactMap { text in
            guard let (_, comment) = listItem(text).flatMap(split) else { return text }
            switch changes.removeFirst() {
            case .stays: return text
            case .goes: return nil
            case .becomes(let item): return line(item, comment)
            }
        } + new.map { line($0) } + lines[(last + 1)...]
    }

    /// Quotes a text that YAML would read as something else, in version 1.1 or 1.2. Whole numbers and dates stay plain,
    /// because every reader writes them back with the same characters.
    static func scalar(_ s: String) -> String {
        let plainNumber = !whole.groups(in: s).isEmpty || CalendarDay(s) != nil
        let risky = s.isEmpty || s.first!.isWhitespace || s.last!.isWhitespace || "-?:,[]{}#&*!|>'\"%@`".contains(s.first!)
            || s.contains(": ") || s.contains("#") || s.last == ":" || s.unicodeScalars.contains(where: needsEscape)
            || ["true", "false", "null", "~", "yes", "no", "on", "off", "y", "n"].contains(s.lowercased())
            || !numberLike.groups(in: s).isEmpty
        guard risky, !plainNumber else { return s }
        return "\"" + s.unicodeScalars.map { c in
            switch c {
            case "\\": "\\\\"
            case "\"": "\\\""
            case "\n": "\\n"
            case "\r": "\\r"
            case "\t": "\\t"
            default: needsEscape(c) ? String(format: "\\u%04X", c.value) : String(c)
            }
        }.joined() + "\""
    }

    private static let whole = NotePattern(#"^(?:0|-?[1-9]\d{0,14})\z"#)
    private static let numberLike = NotePattern(
        #"^(?:[+\-]?[\d.][\d_,.:a-fA-FxXoO+\-]*|[+\-]?\.(?:inf|Inf|INF|nan|NaN|NAN)|\d{4}-\d{1,2}-\d{1,2}[Tt \t].*)\z"#)

    private static func needsEscape(_ c: Unicode.Scalar) -> Bool {
        c.value < 0x20 || (0x7F...0x9F).contains(c.value) || [0x2028, 0x2029, 0xFEFF].contains(c.value)
    }

    // MARK: Reading

    private static func entries(_ lines: [String]) -> [Entry] {
        var out: [Entry] = []
        /// Blank lines and comments, which belong to the property above only when more of it follows
        var held: [String] = []
        func finish() { out += held.map { Entry(name: nil, lines: [$0], value: nil) }; held = [] }
        for line in lines {
            let content = NoteLines.content(line)
            if NoteLines.isBlank(content) || content.hasPrefix("#") {
                held.append(line)
            } else if let name = out.last?.name, content.first!.isWhitespace || listItem(line) != nil {
                out[out.count - 1] = Entry(name: name, lines: out[out.count - 1].lines + held + [line], value: nil)
                held = []
            } else {
                finish()
                out.append(Entry(name: key(content)?.name, lines: [line], value: nil))
            }
        }
        finish()
        for i in out.indices where out[i].name != nil { out[i].value = read(out[i].lines)?.value }
        return out
    }

    private static func key(_ content: String) -> (name: String, rest: String)? {
        if let quote = content.first, "\"'".contains(quote) {
            guard let (name, rest) = quoted(content[...]) else { return nil }
            let after = rest.drop(while: \.isWhitespace)
            return after.first == ":" ? (name, String(after.dropFirst())) : nil
        }
        guard let first = content.first, !first.isWhitespace, !"#[]{}&*!|>%@`".contains(first), listItem(content) == nil else { return nil }
        var i = content.startIndex
        while let colon = content[i...].firstIndex(of: ":") {
            let next = content.index(after: colon)
            if next == content.endIndex || content[next].isWhitespace {
                return colon == content.startIndex ? nil : (NoteLines.trimmedEnd(String(content[..<colon])), String(content[next...]))
            }
            i = next
        }
        return nil
    }

    /// What follows `- `
    private static func listItem(_ line: String) -> String? {
        let s = NoteLines.content(line).drop { $0 == " " }
        guard s.first == "-", s.dropFirst().first?.isWhitespace ?? true else { return nil }
        return s.dropFirst().trimmingCharacters(in: .whitespaces)
    }

    private static func isComment(_ line: String) -> Bool { line.first { !$0.isWhitespace } == "#" }

    /// The value on a property's lines, and the comments beside the name and after the value, each with the spaces before it
    private static func read(_ lines: [String]) -> (value: PropertyValue, comments: [String])? {
        guard var head = key(NoteLines.content(lines[0]))?.rest.trimmingCharacters(in: .whitespaces) else { return nil }
        var more = lines.dropFirst(), comment = ""
        if head.isEmpty || head.hasPrefix("#") {
            if !head.isEmpty { comment = " " + head }
            let filled = more.filter { !NoteLines.isBlank($0) && !isComment($0) }
            guard let first = filled.first else { return (.text(""), [comment, ""]) }
            let items = filled.compactMap(listItem)
            if !items.isEmpty {
                guard items.count == filled.count, Set(filled.map { $0.prefix { $0 == " " }.count }).count == 1 else { return nil }
                let values = items.compactMap { listItem($0) == nil && key($0) == nil ? plainValue($0) : nil }
                return values.count == items.count ? (.list(values), [comment, ""]) : nil
            }
            // The value starts on the next line.
            head = NoteLines.content(first).trimmingCharacters(in: .whitespaces)
            guard key(head) == nil else { return nil }
            more = more.drop { $0 != first }.dropFirst()
        }
        // A value over several lines: a line break is a space, a blank line a line break.
        var text = head, last = head, blanks = 0
        for line in more {
            let part = NoteLines.content(line).trimmingCharacters(in: .whitespaces)
            if part.isEmpty { blanks += 1; continue }
            // Behind the closing quote only comments can follow.
            if part.hasPrefix("#"), split(text) != nil { continue }
            // In quotes a `#` is text, and a backslash joins two lines without a space. This reader does neither.
            if "\"'".contains(head.first!), part.hasPrefix("#") || text.last == "\\" { return nil }
            if part.hasPrefix("#") { continue }
            text += (blanks == 0 ? " " : String(repeating: "\n", count: blanks)) + part
            last = part
            blanks = 0
        }
        // Nothing but whole-line comments may follow a comment.
        guard let (value, after) = head.hasPrefix("[") ? flowList(text) : split(text).map({ (.text($0.value), $0.comment) }),
              last.hasSuffix(after) else { return nil }
        return (value, [comment, after])
    }

    /// A single value with an optional comment after it
    private static func plainValue(_ s: String) -> String? { split(s)?.value }

    private static func split(_ s: String) -> (value: String, comment: String)? {
        guard let first = s.first else { return ("", "") }
        if "\"'".contains(first) {
            guard let (value, rest) = quoted(s[...]) else { return nil }
            let after = rest.drop(while: \.isWhitespace)
            guard after.isEmpty || (after.first == "#" && after.startIndex != rest.startIndex) else { return nil }
            return (value, String(rest))
        }
        guard !"[]{}&*!|>%@`".contains(first) else { return nil }
        guard let mark = first == "#" ? s.startIndex..<s.startIndex : s.range(of: #"\s+#"#, options: .regularExpression) else { return (s, "") }
        return (String(s[..<mark.lowerBound]), String(s[mark.lowerBound...]))
    }

    private static func flowList(_ s: String) -> (value: PropertyValue, comment: String)? {
        var items: [String] = [], rest = s.dropFirst()
        while true {
            rest = rest.drop(while: \.isWhitespace)
            guard let c = rest.first else { return nil }
            if c == "]" {
                let after = rest.dropFirst()
                let tail = after.drop(while: \.isWhitespace)
                return tail.isEmpty || (tail.first == "#" && tail.startIndex != after.startIndex) ? (.list(items), String(after)) : nil
            }
            if "\"'".contains(c) {
                guard let (value, after) = quoted(rest) else { return nil }
                items.append(value)
                rest = after.drop(while: \.isWhitespace)
            } else {
                let item = rest.prefix { !",]".contains($0) }
                let value = item.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                guard !value.isEmpty, !"[{}&*!|>%@`#".contains(value.first!), !value.contains("["), !value.contains("{"),
                      !value.contains(" #"), !value.contains(": "), value.last != ":" else { return nil }
                items.append(value)
                rest = rest[item.endIndex...]
            }
            if rest.first == "," { rest = rest.dropFirst() } else if rest.first != "]" { return nil }
        }
    }

    /// Reads a quoted text and returns what follows it.
    private static func quoted(_ s: Substring) -> (String, Substring)? {
        let quote = s.first!
        var out = String.UnicodeScalarView(), units: [UInt16] = []
        var rest = s.dropFirst()
        while let c = rest.popFirst() {
            if c == quote {
                guard quote == "'", rest.first == "'" else { return (String(out), rest) }
                rest.removeFirst()
                out.append("'")
            } else if quote == "\"", c == "\\" {
                guard let e = rest.popFirst() else { return nil }
                if let width = ["x": 2, "u": 4, "U": 8][e] {
                    guard rest.count >= width, let code = UInt32(rest.prefix(width), radix: 16) else { return nil }
                    rest = rest.dropFirst(width)
                    // JSON writes an emoji as two escapes.
                    if (0xD800..<0xDC00).contains(code) { units = [UInt16(code)]; continue }
                    if (0xDC00..<0xE000).contains(code), !units.isEmpty {
                        out.append(contentsOf: String(decoding: units + [UInt16(code)], as: UTF16.self).unicodeScalars)
                        units = []
                        continue
                    }
                    guard let scalar = Unicode.Scalar(code) else { return nil }
                    out.append(scalar)
                } else if let plain = escapes[e] {
                    out.append(contentsOf: plain.unicodeScalars)
                } else {
                    return nil
                }
            } else {
                out.append(contentsOf: c.unicodeScalars)
            }
        }
        return nil
    }

    private static let escapes: [Character: String] = [
        "\\": "\\", "\"": "\"", "/": "/", " ": " ", "0": "\0", "a": "\u{07}", "b": "\u{08}", "t": "\t", "n": "\n", "v": "\u{0B}",
        "f": "\u{0C}", "r": "\r", "e": "\u{1B}", "N": "\u{85}", "_": "\u{A0}", "L": "\u{2028}", "P": "\u{2029}",
    ]
}

/// A place for one item in a list from the user's template
struct ListPlace: Sendable {
    /// The item on its line, nil while it has none
    var item: String?
    /// The item it gets, nil when it is empty
    var next: String?

    /// What each item of a list becomes, nil for one that goes, and the item that each place has then. The first item of a place's is its
    /// own, and any other item is the user's or OpenBean's.
    ///
    /// Several places can come to one item. One of them keeps its line. One with a comment comes first, then one that has the item already, then
    /// the first. When the item is also on a line of no place, both stay if nothing changes on the place's. Otherwise one line stays, which is
    /// the place's only if it alone has a comment.
    static func arrange(_ list: [(item: String, comment: String)], to wanted: Set<String>, _ places: [ListPlace]) -> (items: [String?], places: [String?]) {
        var items = list.map { wanted.contains($0.item) ? $0.item : nil }, lines: [Int?] = []
        for place in places {
            let line = list.indices.first { list[$0].item == place.item && !lines.contains($0) }
            lines.append(line)
            if let line { items[line] = place.next.flatMap { wanted.contains($0) ? $0 : nil } }
        }
        func hasComment(_ i: Int) -> Bool { !list[i].comment.isEmpty }
        let own = lines.compactMap { $0 }.sorted()
        for item in Set(own.compactMap { items[$0] }) {
            let rivals = own.filter { items[$0] == item }, others = list.indices.filter { !own.contains($0) && items[$0] == item }
            let commented = rivals.filter(hasComment), first = commented.isEmpty ? rivals : commented
            let best = first.first { list[$0].item == item } ?? first[0], isThere = list[best].item == item
            let stays = isThere || others.isEmpty || hasComment(best) && !others.contains(where: hasComment)
            // Words that the template says twice stay too.
            for i in rivals where !stays || i != best && !(isThere && list[i].item == item) { items[i] = nil }
            if stays, !isThere { for i in others { items[i] = nil } }
        }
        return (items, lines.map { $0.flatMap { items[$0] } })
    }

    /// Gives each new item at the end of the list to the first place without a line that wants it.
    static func taking(_ new: [String], _ places: [ListPlace], _ items: [String?]) -> [String?] {
        var items = items
        for item in new {
            if let i = places.indices.first(where: { items[$0] == nil && places[$0].next == item }) { items[i] = item }
        }
        return items
    }
}
