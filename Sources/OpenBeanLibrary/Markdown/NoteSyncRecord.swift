// SPDX-License-Identifier: Apache-2.0

import Foundation

/// What OpenBean remembers about one note in one place, to tell the user's changes from its own.
///
/// It holds two states. `written` is what OpenBean put in the file, and tells its own text from the user's. The rest is what
/// the file held when its changes were last taken in, so that a change is reported once and an old copy never reads as a
/// new change.
public struct NoteSyncRecord: Codable, Equatable, Sendable {
    public struct Property: Codable, Equatable, Sendable {
        /// What of the value is OpenBean's: the text it wrote, or the items it added to a list. A title the library took in
        /// from the user counts too.
        var written: PropertyValue?
        public internal(set) var seen: PropertyValue?
        /// List items the user took out
        var leftOut: [String] = []
        /// The value with its placeholders, when the user's template has the property
        var template: PropertyValue?
        /// The item that each place in such a list has a line for
        var filled: [String?]?

        /// Takes in the value the file has now.
        mutating func see(_ now: PropertyValue?, of name: String) {
            guard now != seen else { return }
            let have = now?.plainItems(of: name) ?? []
            leftOut = Array(Set(leftOut).union(seen?.plainItems(of: name) ?? []).subtracting(have)).sorted()
            // One the user wrote a second time is theirs.
            if case .list(let items)? = written { written = .list(items.filter { item in have.count { $0 == item } == 1 }) }
            if name == "title", case .text(let title)? = now, !title.isEmpty { written = now }
            seen = now
        }
    }

    public struct Section: Codable, Equatable, Sendable {
        var written: SectionFingerprint
        /// The user's edit that was last taken in, nil while the section is OpenBean's
        var edit: SectionFingerprint?
        var holdsTodos: Bool
        /// The to-dos in the section when it was last taken in, whoever added them
        var todos: Set<TodoID>
        /// The user deleted the section or one of its markers.
        public internal(set) var isRemoved = false
        /// The part of the user's template that is filled in here
        var block: NoteBlock?
        /// How many other sections with its key are above it. The user's text and template can have some.
        var above = 0
        /// What the others say, above it and below
        var others: [String] = []

        public var isEdited: Bool { edit != nil }

        init(writing lines: [String], holdsTodos: Bool, block: NoteBlock? = nil, above: Int = 0, resolve: NoteLink.Resolver) {
            written = SectionFingerprint(lines, holdsTodos: holdsTodos, resolve: resolve)
            self.holdsTodos = holdsTodos
            todos = written.ids
            self.block = block
            self.above = above
        }
    }

    /// One line of a to-do. Links in the text are reduced to their target's id.
    struct TodoCopy: Codable, Equatable, Sendable {
        /// Nil outside the sections
        var section: String?
        var text: String
        var status: TodoStatus
        var due: CalendarDay?
    }

    /// Where the note carries the user's `private` tag
    struct PrivateTags: Codable, Equatable, Sendable {
        var inProperties = false
        /// How many lines have one. Adding one shows although another was there.
        var lines = 0
    }

    /// The note's `openbean_id`
    public var noteID: String
    public internal(set) var path: String
    public internal(set) var properties: [String: Property] = [:]
    public internal(set) var sections: [String: Section] = [:]
    /// By section key, the to-dos the user took out of it, sorted. They stay out also when OpenBean removed the section since.
    public internal(set) var leftOut: [String: [TodoID]] = [:]
    /// Ids of the to-dos whose last line the user took out of the note. They stay out of every section.
    var leftOutOfNote: Set<String> = []
    /// By to-do id, one entry per line in the file
    var todos: [String: [TodoCopy]] = [:]
    /// The last state of lines that are gone from the file but may come back
    var gone: [String: [TodoCopy]] = [:]
    var privateTags = PrivateTags()
    /// The sections that the user's template gave a place, and those of them that have no heading of their own
    var placed: Set<String> = [], bare: Set<String> = []
    /// The sections that the template left out when the note was new
    var unlisted: Set<String> = []
    /// By section key, the placeholders that a condition of the template waited for when the note was new. See `NoteArrangement`.
    var conditions: [String: [Set<String>]] = [:]
    /// The kinds of notes that the file has a part of besides its own text, from the user's template or pasted
    private(set) var copiedSpeech: Set<SpeechNote> = []

    /// The sections in the text. Nil when it has a part of another note, because one of them can have come with that.
    var ownSections: Set<String>? { copiedSpeech.isEmpty ? Set(sections.filter { !$0.value.isRemoved }.keys) : nil }

    /// For a note that doesn't exist yet
    public init(noteID: String, path: String) {
        self.noteID = noteID
        self.path = path
    }

    /// For a note OpenBean built. From a template, what stands for its placeholders is OpenBean's, and the rest of the file is the user's.
    public init(noteID: String, path: String, writing document: NoteDocument, arranged: NoteArrangement? = nil, todoSections: Set<String>,
                resolve: NoteLink.Resolver) {
        self.init(noteID: noteID, path: path)
        if let arranged {
            (placed, bare, unlisted, conditions) = (arranged.placed, arranged.bare, arranged.unlisted, arranged.conditions)
            for (name, template) in arranged.properties { properties[name] = Property(written: document.property(name), template: template, filled: arranged.items[name]) }
        }
        for key in Set(document.sections.map(\.key)) {
            let above = arranged == nil ? 0 : arranged!.above[key], same = document.sections.filter { $0.key == key }
            guard let above, same.indices.contains(above) else { continue }
            sections[key] = Section(writing: same[above].contents, holdsTodos: todoSections.contains(key), block: arranged?.blocks[key], above: above,
                                    resolve: resolve)
        }
        accept(document, path: path, resolve: resolve)
    }

    /// Takes in the file as it is, after the caller has dealt with `changes`. What OpenBean wrote stays as it was.
    /// `NoteDocument.merged` does this too, so only a scan that writes nothing needs it.
    public mutating func accept(_ document: NoteDocument, path: String, resolve: NoteLink.Resolver) {
        leftOutOfNote.formUnion(todos.keys)
        describe(document, path: path, resolve: resolve)
    }

    /// The same for a file that only OpenBean changed since `accept`. A to-do it dropped may come back.
    mutating func describe(_ document: NoteDocument, path: String, resolve: NoteLink.Resolver) {
        self.path = path
        let had = ownSections
        for key in sections.keys {
            let same = document.indices(of: key)
            guard let i = document.index(of: key, in: self, resolve), case .section(let s) = document.blocks[i] else {
                sections[key]!.isRemoved = true
                continue
            }
            var section = sections[key]!
            section.above = same.count { $0 < i }
            section.others = same.filter { $0 != i }.map(document.sectionText)
            let now = SectionFingerprint(s.contents, holdsTodos: section.holdsTodos, resolve: resolve)
            let out = section.todos.union(leftOut[key] ?? []).subtracting(now.ids)
            leftOut[key] = out.isEmpty ? nil : out.sorted { $0.rawValue < $1.rawValue }
            section.isRemoved = false
            section.todos = now.ids
            section.edit = now.keepsArrangement(of: section.written) ? nil : now
            sections[key] = section
        }
        let now = document.todoCopies(resolve).mapValues { $0.map(\.copy) }
        let mayReturn = leftOutOfNote.union((leftOut.values.joined() + sections.values.filter(\.isRemoved).flatMap(\.todos)).map(\.rawValue))
        gone = gone.merging(todos) { $1 }.filter { mayReturn.contains($0.key) && now[$0.key] == nil }
        todos = now
        leftOutOfNote.subtract(now.keys)
        for name in properties.keys where document.properties?.isUnreadable(name) != true {
            properties[name]!.see(document.property(name), of: name)
        }
        privateTags = document.privateTags(since: self)
        let own = SpeechNote(noteID).flatMap { sections[$0.section]?.isRemoved == false ? $0 : nil }
        let text = own.flatMap { sections[$0.section]?.written }
        copiedSpeech = document.speech(besides: own, written: had.map { [$0] } ?? [], inConversation: VaultID.isConversation(noteID)) {
            SectionFingerprint($0.contents, holdsTodos: false, resolve: resolve) == text
        }
    }

    /// For a file nobody changed since the record was made. A link in OpenBean's own text can lead elsewhere by now, or nowhere,
    /// and that is no edit.
    mutating func followLinks(in document: NoteDocument, resolve: NoteLink.Resolver) {
        for s in document.sections(of: self) {
            guard let known = sections[s.key], !known.isEdited else { continue }
            sections[s.key]!.written.digest = SectionFingerprint(s.contents, holdsTodos: known.holdsTodos, resolve: resolve).digest
        }
    }

    /// The lines of a to-do as last taken in. Empty for one the note never had.
    func copies(of id: TodoID) -> [TodoCopy] { todos[id.rawValue] ?? gone[id.rawValue] ?? [] }
}

extension NoteDocument {
    struct TodoOccurrence {
        var line: TodoLine
        var copy: NoteSyncRecord.TodoCopy
    }

    func indices(of key: String) -> [Int] {
        blocks.indices.filter { if case .section(let s) = blocks[$0] { s.key == key } else { false } }
    }

    /// OpenBean's sections in a file that nobody changed since the record was made
    func sections(of record: NoteSyncRecord) -> [NoteSection] {
        var seen: [String: Int] = [:]
        return sections.filter { s in
            defer { seen[s.key, default: 0] += 1 }
            return isOwn(s, seen[s.key, default: 0], record)
        }
    }

    /// `above`: how many sections with its key are above it
    private func isOwn(_ s: NoteSection, _ above: Int, _ record: NoteSyncRecord) -> Bool {
        record.sections[s.key].map { !$0.isRemoved && $0.above == above } ?? false
    }

    /// What the section at this block says, to find it again
    func sectionText(_ i: Int) -> String {
        guard case .section(let s) = blocks[i] else { return "" }
        return SectionFingerprint(s.contents, holdsTodos: false) { _ in nil }.digest
    }

    /// The block that is OpenBean's section, when others with its key exist too. Nil when only those are left.
    func index(of key: String, in record: NoteSyncRecord, _ resolve: NoteLink.Resolver) -> Int? {
        let found = indices(of: key)
        guard let known = record.sections[key], found.count > 1 || !known.others.isEmpty else { return found.first }
        // The others can have the same text, so the place counts first.
        let usual = found.indices.contains(known.above) ? [found[known.above]] : []
        var others = known.others, left = usual + found.filter { !usual.contains($0) }
        for i in left.reversed() {
            guard let at = others.firstIndex(of: sectionText(i)) else { continue }
            others.remove(at: at)
            left.removeAll { $0 == i }
        }
        return left.first { i in
            guard case .section(let s) = blocks[i] else { return false }
            return SectionFingerprint(s.contents, holdsTodos: known.holdsTodos, resolve: resolve).keepsArrangement(of: known.edit ?? known.written)
        } ?? left.first
    }

    /// Every checkbox line in the file with the section it is in
    var todoLines: [(section: String?, line: TodoLine)] {
        blocks.flatMap { block -> [(section: String?, line: TodoLine)] in
            switch block {
            case .text(let lines): lines.compactMap { l in TodoLine(parsing: l).map { (nil, $0) } }
            case .section(let s): s.lines.compactMap { l in TodoLine(parsing: l).map { (s.key, $0) } }
            }
        }
    }

    func todoCopies(_ resolve: NoteLink.Resolver) -> [String: [TodoOccurrence]] {
        var out: [String: [TodoOccurrence]] = [:]
        for (section, line) in todoLines {
            guard let id = line.id else { continue }
            let copy = NoteSyncRecord.TodoCopy(section: section, text: NoteLink.reduce(line.text, resolve), status: line.status, due: line.due)
            out[id.rawValue, default: []].append(TodoOccurrence(line: line, copy: copy))
        }
        return out
    }

    private static let privateWord = NotePattern(#"(?<![\p{L}\p{N}_/\-])private(?![\p{L}\p{N}_\-])"#)

    private static func hasPrivateWord(_ line: String) -> Bool { !privateWord.groups(in: line.lowercased()).isEmpty }

    /// Tags that can't be read count as private when they were, or when the word is among them.
    func privateTags(since record: NoteSyncRecord) -> NoteSyncRecord.PrivateTags {
        var out = record.privateTags
        if let properties {
            out.inProperties = properties.entries.contains { entry in
                guard ["tags", "tag"].contains(entry.name?.lowercased()) else { return false }
                return entry.value?.plainItems(of: "tags").contains { $0.lowercased() == "private" }
                    ?? (out.inProperties || entry.lines.contains { Self.hasPrivateWord($0) })
            }
        } else {
            // A line above the properties turns them into text.
            out.inProperties = out.inProperties && userLines.contains { Self.hasPrivateWord($0) }
        }
        out.lines = blocks.map { block in
            switch block {
            case .text(let lines): lines.count(where: PrivateTag.isIn)
            case .section(let s): s.lines.count(where: PrivateTag.isIn)
            }
        }.reduce(0, +)
        return out
    }
}

extension NoteDocument {
    /// What a file that nobody changed since the record was made has from the user's template: everything outside OpenBean's sections, also
    /// a section that the template itself has, the properties and items that it didn't write, and the parts that it fills in, with their placeholders.
    func usersText(since record: NoteSyncRecord) -> [String] {
        var seen: [String: Int] = [:]
        let beside = blocks.flatMap { block -> [String] in
            switch block {
            case .text(let lines): return lines
            case .section(let s):
                defer { seen[s.key, default: 0] += 1 }
                return isOwn(s, seen[s.key, default: 0], record) ? [] : s.lines
            }
        }
        let properties = (properties?.entries ?? []).flatMap { entry in
            guard let name = entry.name, let known = record.properties[name], let value = entry.value else { return entry.lines }
            return value == known.written ? [] : value.items(of: name).filter { known.written?.items.contains(PropertyValue.plain($0, of: name)) != true }
        }
        let blocks = record.sections.values.compactMap(\.block?.template), values = record.properties.values.compactMap(\.template)
        return (properties + beside).map(NoteLines.content) + blocks + values.flatMap(\.items)
    }
}

extension PropertyValue {
    /// The items as the file spells them. Tags may also stand in one text, separated by commas or spaces.
    func items(of name: String) -> [String] {
        guard name == "tags", case .text(let s) = self else { return items }
        return s.split { $0 == "," || $0.isWhitespace }.map(String.init)
    }

    /// The items as they compare
    func plainItems(of name: String) -> [String] { items(of: name).map { Self.plain($0, of: name) } }

    /// A tag may carry a `#`.
    static func plain(_ item: String, of name: String) -> String { name == "tags" ? String(item.drop { $0 == "#" }) : item }
}
