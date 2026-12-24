// SPDX-License-Identifier: Apache-2.0

import Foundation

/// How the user's own template arranges a new note. OpenBean keeps what it filled in up to date, although the template can change:
/// text with placeholders stands in sections of its own, and a property with placeholders belongs to OpenBean by its name.
public struct NoteArrangement: Sendable {
    /// The whole text of the new file. The template's headings stand above the sections it places, so those get none of their own.
    public private(set) var text: String
    private(set) var blocks: [String: NoteBlock] = [:]
    /// The properties with placeholders, by name
    private(set) var properties: [String: PropertyValue] = [:]
    /// The item that each place in those that are lists has
    private(set) var items: [String: [String?]] = [:]
    /// The sections with a place in the template, also those that are empty now
    private(set) var placed: Set<String> = []
    /// Those of them that the template's own text introduces
    private(set) var bare: Set<String> = []
    /// The sections that the template doesn't mention. The note never gets them, also when the template changes.
    public var unlisted: Set<String> = []
    /// The sections that stand only within `{{#name}}…{{/name}}` for other placeholders. The note gets one as soon as all placeholders of one
    /// of its sets have a value.
    public var conditions: [String: [Set<String>]] = [:]
    /// For each section that OpenBean filled in, how many with its key are above it. The template can have the markers of one too, and those
    /// are the user's text.
    private(set) var above: [String: Int] = [:]
    private var isEmpty = true

    /// A character that YAML text names by its number
    private static let escape = NotePattern(#"\\u([0-9A-Fa-f]{4})|\\U([0-9A-Fa-f]{8})"#)
    private static let blockKey = "text-"
    static func isBlock(_ key: String) -> Bool { key.hasPrefix(blockKey) }

    public init(_ text: String = "") { self.text = text }

    /// Takes the properties off the front of the template and fills them in. A placeholder in a comment, in a name or in a value that this
    /// reader doesn't handle can't be kept up to date, so that part is left out.
    public init(takingPropertiesFrom template: inout String, _ values: [String: String]) {
        self.init()
        // YAML reads a placeholder's own braces as a map, so two characters stand for them that neither the template nor a value has, also
        // not by their number.
        var used: Set<UInt32> = []
        for text in [template] + values.values { used.formUnion(text.unicodeScalars.map(\.value).filter { $0 >= 0xE000 }) }
        for found in Self.escape.groups(in: template) {
            if let digits = found.dropFirst().compactMap({ $0 }).first, let number = UInt32(template[digits], radix: 16) { used.insert(number) }
        }
        let free = (UInt32(0xE000)...0xF8FF).lazy.filter { !used.contains($0) }.compactMap(UnicodeScalar.init).prefix(2).map(String.init)
        guard let start = free.first, let end = free.dropFirst().first else { return }
        let hidden = NotePlaceholder.fill(template) { values[$0] == nil ? nil : start + $0 + end }
        var lines = NoteLines.split(hidden)[...]
        guard var found = NoteProperties(takingFrom: &lines) else { return }
        func isHidden(_ s: String) -> Bool { s.contains(start) }
        func shown(_ s: String) -> String { s.replacingOccurrences(of: start, with: "{{").replacingOccurrences(of: end, with: "}}") }
        /// Whether the part can stay
        func fill(_ i: Int) -> Bool {
            guard let name = found.entries[i].name else { return !found.entries[i].lines.contains(where: isHidden) }
            // The library has the title and the id. It takes the user's title in.
            let isTitle = name == "title"
            guard isTitle || found.entries[i].lines.contains(where: isHidden) || name == "openbean_id" else { return true }
            guard !isHidden(name), name != "openbean_id", let value = found.entries[i].value,
                  found.entries.firstIndex(where: { $0.name == name }) == i else { return false }
            found.dropComments(at: i, where: isHidden)
            if isTitle || value.items.contains(where: isHidden) {
                let template = isTitle ? .text("{{title}}") : value.map(shown)
                let places = template.filledItems(values, of: name).map { zip(value.listItems(of: name), $0).map(ListPlace.init) }
                let items = found.set(name, template.filled(values, of: name), places: places ?? [], ending: "\n")
                if !isTitle { (properties[name], self.items[name]) = (template, places.map { _ in items }) }
            }
            return !found.entries[i].lines.contains(where: isHidden)
        }
        for i in found.entries.indices.reversed() where !fill(i) {
            if let name = found.entries[i].name { (properties[name], items[name]) = (nil, nil) }
            found.entries.remove(at: i)
        }
        text = found.text
        template = shown(lines.joined())
    }

    /// Adds the next lines of the template as they are.
    public mutating func add(_ lines: String) {
        text += (isEmpty ? "" : "\n") + lines
        isEmpty = false
    }

    /// The same for a part that has a marker of the user's, where OpenBean can't put its own around it. Its placeholders are filled in once.
    public mutating func add(_ template: String, filledWith values: [String: String]) {
        add(NotePlaceholder.fillText(template, values.mapValues { NoteLines.contents(ofText: $0).map(NoteMarker.escape).joined(separator: "\n") }))
    }

    private mutating func add(_ sections: [NoteContent.Section]) {
        let before = NoteDocument(text + "\n")
        for section in sections { above[section.key] = before.indices(of: section.key).count }
        add(sections.map(\.description).joined(separator: "\n\n"))
    }

    /// Fills in a placeholder on a line of its own. The first section marks the place even while it is empty, and the template's own text
    /// stands above it, so it has no heading.
    public mutating func place(_ sections: [NoteContent.Section]) {
        guard var first = sections.first else { return add("") }
        placed.formUnion(sections.map(\.key))
        bare.insert(first.key)
        first.heading = nil
        add([first] + sections.dropFirst().filter { !$0.isEmpty })
    }

    /// Adds a section for a part of the template that has placeholders. `showing` names the sections whose text is in it.
    public mutating func fill(_ template: String, showing: Set<String>, _ values: [String: String]) {
        let key = "\(Self.blockKey)\(blocks.count + 1)", block = NoteBlock(template: template, shows: showing)
        blocks[key] = block
        add([block.section(key, values)])
    }
}

/// A part of the user's template that OpenBean filled in
struct NoteBlock: Codable, Equatable, Sendable {
    /// With its placeholders
    let template: String
    /// The sections whose text it shows. The note doesn't get them a second time.
    let shows: Set<String>

    func section(_ key: String, _ values: [String: String]) -> NoteContent.Section {
        .init(blockWithKey: key, body: NotePlaceholder.fillText(template, values))
    }
}

/// `{{name}}` in the user's template
public enum NotePlaceholder {
    private static let pattern = NotePattern(#"\{\{\s*([a-z_]+)\s*\}\}"#)

    public static func all(in text: String) -> [(range: Range<String.Index>, name: String)] {
        pattern.groups(in: text).map { ($0[0]!, String(text[$0[1]!])) }
    }

    /// One without a value stays as it is.
    public static func fill(_ text: String, _ value: (String) -> String?) -> String {
        var out = "", last = text.startIndex
        for (range, name) in all(in: text) {
            out += text[last..<range.lowerBound] + (value(name) ?? String(text[range]))
            last = range.upperBound
        }
        return out + text[last...]
    }

    /// Fills in Markdown. Only a tag that the template itself has stays one.
    static func fillText(_ template: String, _ values: [String: String]) -> String {
        var out = "", last = template.startIndex, own: [Range<Int>] = []
        func take(_ text: Substring) {
            own.append(out.utf8.count..<(out.utf8.count + text.utf8.count))
            out += text
        }
        for (range, name) in all(in: template) {
            guard let value = values[name] else { continue }
            take(template[last..<range.lowerBound])
            out += value
            last = range.upperBound
        }
        take(template[last...])
        var start = 0
        return NoteLines.split(out).map { line in
            defer { start += line.utf8.count }
            return PrivateTag.escape(line) { tag in own.contains { $0.lowerBound <= start + tag.lowerBound && start + tag.upperBound <= $0.upperBound } }
        }.joined()
    }
}

extension NoteDocument {
    /// Text from the template without the links to a recording. Nil when nothing else but punctuation was there. A symbol such as ✅ can
    /// say something. A label can have brackets of its own. `isGone` tells about a link to another note.
    static func withoutLinks(_ s: String, to recording: UInt32, where isGone: (NoteLink) -> Bool = { _ in false }) -> String? {
        let link = "openbean://open/\(recording)", label = #"\[(?:[^\[\]\n]|\[[^\[\]\n]*\])*\]"#
        var new = s
        for (range, link) in NoteLink.all(in: s).reversed() where isGone(link) { new.removeSubrange(range) }
        new = new.replacingOccurrences(of: #"\#(label)\(\#(link)\)|<\#(link)>|\#(link)(?![\p{L}\p{N}])"#, with: "", options: .regularExpression)
        guard new != s else { return s }
        return new.contains { $0.isLetter || $0.isNumber || $0.isSymbol && !$0.isASCII && !$0.isMathSymbol } ? NoteLines.trimmedEnd(new) : nil
    }
}

extension PropertyValue {
    func map(_ change: (String) -> String) -> Self {
        switch self {
        case .text(let s): .text(change(s))
        case .list(let items): .list(items.map(change))
        }
    }

    /// The value of a property from the template. Tags become a list, where a value can't add a second one or the tag `private`.
    func filled(_ values: [String: String], of name: String) -> Self {
        if let items = filledItems(values, of: name) {
            var seen: Set<String> = []
            return .list(items.compactMap { $0 }.filter { seen.insert($0).inserted })
        }
        return map { Self.fill($0, values) }
    }

    private static func hasTags(_ name: String) -> Bool { ["tags", "tag"].contains(name.lowercased()) }

    /// The items in the template's spelling
    func listItems(of name: String) -> [String] { items(of: Self.hasTags(name) ? "tags" : name) }

    /// What each item of such a list becomes, nil for one that is empty. Several can become the same.
    func filledItems(_ values: [String: String], of name: String) -> [String?]? {
        let hasTags = Self.hasTags(name)
        if case .text = self, !hasTags { return nil }
        return listItems(of: name).map { item in
            var filled = Self.fill(item, values)
            if hasTags { filled = NoteLines.trimmedEnd(String(filled.drop { $0 == "#" || $0.isWhitespace })) }
            let isRefused = hasTags && filled.lowercased() == "private" && !NotePlaceholder.all(in: item).isEmpty
            return NoteLines.isBlank(filled) || isRefused ? nil : filled
        }
    }

    /// The writer of the properties adds the quotes that `title_yaml` has elsewhere.
    private static func fill(_ s: String, _ values: [String: String]) -> String {
        NotePlaceholder.fill(s) { name in values[name.hasSuffix("_yaml") ? String(name.dropLast(5)) : name] }
    }
}
