// SPDX-License-Identifier: Apache-2.0

import Foundation

/// A note file: a property block, then OpenBean's sections and the user's text between them, in order.
/// `text` of an unchanged document is the file it was read from, byte for byte.
public struct NoteDocument: Sendable {
    enum Block: Sendable {
        /// The user's text, including sections that lost a marker
        case text([String])
        case section(NoteSection)
    }

    private let byteOrderMark: String
    /// The file's line ending, for new lines
    let ending: String
    var properties: NoteProperties?
    var blocks: [Block] = []

    public init(_ text: String) {
        let hasMark = text.unicodeScalars.first == "\u{FEFF}"
        byteOrderMark = hasMark ? "\u{FEFF}" : ""
        let lines = NoteLines.split(hasMark ? String(text.unicodeScalars.dropFirst()) : text)
        ending = lines.first.map(NoteLines.ending).flatMap { $0.isEmpty ? nil : $0 } ?? "\n"
        var rest = lines[...]
        properties = NoteProperties(takingFrom: &rest)

        var plain: [String] = []
        var open: (key: String, lines: [String])?
        func finishText() {
            if !plain.isEmpty { blocks.append(.text(plain)) }
            plain = []
        }
        for line in rest {
            switch NoteMarker(NoteLines.content(line)) {
            case .opening(let key):
                // The section before never closed, so it is the user's.
                plain += open?.lines ?? []
                open = (key, [line])
            case .closing where open != nil:
                finishText()
                blocks.append(.section(NoteSection(key: open!.key, opening: open!.lines[0], lines: Array(open!.lines.dropFirst()), closing: line)))
                open = nil
            default:
                if open != nil { open!.lines.append(line) } else { plain.append(line) }
            }
        }
        plain += open?.lines ?? []
        finishText()
    }

    /// Nil when the bytes are not UTF-8. Such a file can't be written back without damage.
    public init?(utf8 data: Data) {
        let text = String(decoding: data, as: UTF8.self)
        guard text.utf8.elementsEqual(data) else { return nil }
        self.init(text)
    }

    public var text: String {
        byteOrderMark + (properties?.text ?? "") + blocks.map { block in
            switch block {
            case .text(let lines): lines.joined()
            case .section(let s): s.opening + s.lines.joined() + s.closing
            }
        }.joined()
    }

    /// Nil when the note doesn't have the property or its value can't be read
    public func property(_ name: String) -> PropertyValue? { properties?.value(name) }

    public var sections: [NoteSection] {
        blocks.compactMap { if case .section(let s) = $0 { s } else { nil } }
    }

    /// Keys of opening markers without a closing one
    var unclosedKeys: Set<String> {
        Set(userLines.compactMap { if case .opening(let key) = NoteMarker(NoteLines.content($0)) { key } else { nil } })
    }

    /// Whether the line is a marker of a section, however it is spelled
    public static func isMarker(_ line: String) -> Bool { NoteMarker(line) != nil }

    var userLines: [String] {
        blocks.flatMap { block -> [String] in
            if case .text(let lines) = block { lines } else { [] }
        }
    }
}

/// Text between two markers, as it is in the file
public struct NoteSection: Sendable {
    public let key: String
    var opening: String
    var lines: [String]
    var closing: String

    var contents: [String] { lines.map(NoteLines.content) }

    /// The lines as the user would read them
    var shown: [String] { NoteLines.trimmingBlankEnds(contents.map { PrivateTag.unescape(NoteMarker.unescape($0)) }) }

    /// The heading and the text below it, as the user would read them. Line endings are `\n`.
    public var content: (heading: String?, body: String) {
        var lines = shown
        var heading: String?
        if let first = lines.first, let text = NoteLines.heading(first) {
            heading = text
            lines = NoteLines.trimmingBlankEnds(Array(lines.dropFirst()))
        }
        return (heading, lines.joined(separator: "\n"))
    }
}

extension NoteLines {
    /// The text of a heading line such as `## Summary`
    static func heading(_ line: String) -> String? {
        let hashes = line.prefix { $0 == "#" }.count, rest = line.dropFirst(hashes)
        guard (1...6).contains(hashes), rest.first?.isWhitespace ?? true else { return nil }
        return rest.trimmingCharacters(in: .whitespaces)
    }
}

/// The comment lines around a section
enum NoteMarker: Equatable {
    case opening(String)
    case closing

    init?(_ line: String) {
        guard line.contains("openbean") else { return nil }
        let s = line.trimmingCharacters(in: .whitespaces)
        guard s.hasPrefix("<!--"), s.hasSuffix("-->"), s.count >= 7 else { return nil }
        let name = s.dropFirst(4).dropLast(3).trimmingCharacters(in: .whitespaces)
        if name == "/openbean" {
            self = .closing
        } else if name.hasPrefix("openbean:"), name.count > 9, !name.contains(where: \.isWhitespace) {
            self = .opening(String(name.dropFirst(9)))
        } else {
            return nil
        }
    }

    static func open(_ key: String) -> String { "<!-- openbean:\(key) -->" }
    static let close = "<!-- /openbean -->"

    /// A line of section text that looks like a marker gets a backslash. Markdown then shows it as written.
    static func escape(_ line: String) -> String {
        guard let at = afterBackslashes(line) else { return line }
        let start = line.firstIndex { !$0.isWhitespace } ?? at
        return line[..<start] + "\\" + line[start...]
    }

    static func unescape(_ line: String) -> String {
        guard let at = afterBackslashes(line), let start = line.firstIndex(where: { !$0.isWhitespace }), start < at else { return line }
        return String(line[..<start] + line[line.index(after: start)...])
    }

    /// Where the marker begins on a line that holds only a marker, with or without backslashes before it
    private static func afterBackslashes(_ line: String) -> String.Index? {
        let rest = line.drop(while: \.isWhitespace).drop { $0 == "\\" }
        return NoteMarker(String(rest)) == nil ? nil : rest.startIndex
    }
}

/// What a note should hold. The heading and all text come from the caller.
public struct NoteContent: Sendable {
    public struct Section: Sendable, CustomStringConvertible {
        public var key: String
        /// Without the `##`
        public var heading: String?
        public var body: String
        /// A checkbox line the user adds to this section is a new to-do.
        public var holdsTodos: Bool
        /// Whether it is text from the user's template, whose own tags count
        private(set) var isBlock = false

        init(blockWithKey key: String, body: String) {
            self.init(key: key, body: body)
            isBlock = true
        }

        public init(key: String, heading: String? = nil, body: String, holdsTodos: Bool = false) {
            self.key = key
            self.heading = heading
            self.body = body
            self.holdsTodos = holdsTodos
        }

        /// The section with its markers, for a note built from a template
        public var description: String {
            ([NoteMarker.open(key)] + lines + [NoteMarker.close]).joined(separator: "\n")
        }

        var isEmpty: Bool { NoteLines.isBlank(body) }

        var lines: [String] {
            let title = heading.map { ["## " + $0.split(whereSeparator: \.isNewline).joined(separator: " "), ""] } ?? []
            let text = title + NoteLines.trimmingBlankEnds(NoteLines.contents(ofText: body)).map(NoteMarker.escape)
            return isBlock ? text : text.map { PrivateTag.escape($0) }
        }
    }

    public var properties: [NoteProperty]
    /// In the order they appear in a new note. A section with an empty body is left out.
    public var sections: [Section]
    /// What each placeholder of the user's template stands for, to fill in again what the note has from a template
    public var values: [String: String]
    /// By property, what the items that OpenBean filled in become once there are no values any more
    var places: [String: [ListPlace]] = [:]

    public init(properties: [NoteProperty] = [], sections: [Section], values: [String: String] = [:]) {
        self.properties = properties
        self.sections = sections
        self.values = values
    }
}
