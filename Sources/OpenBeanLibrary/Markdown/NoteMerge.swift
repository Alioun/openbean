// SPDX-License-Identifier: Apache-2.0

import Foundation

public struct NoteMerge: Sendable {
    public var document: NoteDocument
    /// Describes `document`. Store it once the file is written, or right away when the text didn't change.
    public var record: NoteSyncRecord
    /// Sections that stay as the user left them although there is newer text for them
    public var newerSections: [String]
}

extension NoteDocument {
    /// Puts `content` into the note and leaves everything the user wrote, edited or deleted.
    ///
    /// - A section is written when it is new, or when the user did nothing to it but tick, reword, add or remove to-dos.
    ///   A to-do they removed stays out of it, and out of every section once its last line in the note is gone. A new to-do
    ///   line must be in `content`, otherwise the section waits.
    /// - A to-do's line leaves a section only when `content` no longer has the to-do or another section takes it. What the
    ///   user typed on it goes along.
    /// - A property is written while it still holds what OpenBean last put there, and in a list this goes for each item. A
    ///   value the user gave, changed or deleted stays. `title` is the exception: the library takes the user's title in, so
    ///   the title in `content` is always the later one.
    /// - A section or property that `content` no longer has goes away if it is untouched.
    /// - Text and properties that OpenBean filled in from the user's template follow the same rules. They keep the template they were made
    ///   from, and `content.values` has what its placeholders stand for.
    /// - `replacing` names sections the user agreed to have written again.
    public func merged(with content: NoteContent, since old: NoteSyncRecord, path: String, replacing: Set<String> = [],
                       resolve: NoteLink.Resolver) -> NoteMerge {
        var doc = self, record = old, newer: [String] = []
        record.accept(self, path: path, resolve: resolve)
        let content = content.filled(record)

        // The template can show a section's text within text of its own.
        let shown = Set(record.sections.values.compactMap(\.block).flatMap(\.shows)).subtracting(record.sections.keys)
        // A part of the template keeps its place while its placeholders have no value.
        var sections = content.sections.filter {
            (!$0.isEmpty || $0.isBlock || record.bare.contains($0.key)) && !shown.contains($0.key)
        }
        for i in sections.indices where !replacing.contains(sections[i].key) {
            let leftOut = record.leftOutOfNote.union(record.leftOut[sections[i].key]?.map(\.rawValue) ?? [])
            if leftOut.isEmpty { continue }
            sections[i].body = NoteLines.contents(ofText: sections[i].body)
                .filter { line in TodoLine(parsing: line)?.id.map { !leftOut.contains($0.rawValue) } ?? true }.joined(separator: "\n")
        }
        // The sections OpenBean may write or remove
        let open = Set((sections.map(\.key) + record.sections.keys).filter { key in
            guard let wanted = sections.first(where: { $0.key == key }) else { return mayWrite(.init(key: key, body: ""), record, resolve) }
            return replacing.contains(key) || mayWrite(wanted, record, resolve)
        })
        keepTodosNoSectionTakes(in: &sections, of: content, open, record, resolve)
        for key in record.sections.keys.sorted() where open.contains(key) && !sections.contains(where: { $0.key == key }) {
            guard let i = doc.index(of: key, in: record, resolve) else { continue }
            doc.removeSection(at: i)
            record.sections[key] = nil
        }
        let ids = Dictionary(sections.map { ($0.key, Set($0.todos.map(\.id))) }) { $1 }
        // The lines that leave their section, and the ones that stay
        var leaving: [TodoID: [TodoCopy]] = [:], staying: [TodoID: [TodoCopy]] = [:]
        for s in self.sections {
            for (id, copies) in Self.todos(in: s.lines) {
                if open.contains(s.key), ids[s.key]?.contains(id) != true { leaving[id, default: []] += copies } else { staying[id, default: []] += copies }
            }
        }
        for (n, wanted) in sections.enumerated() {
            let key = wanted.key, at = doc.index(of: key, in: record, resolve)
            let there = at.flatMap { i -> NoteSection? in if case .section(let s) = doc.blocks[i] { s } else { nil } }
            if replacing.contains(key) {
                record.leftOut[key] = nil
            } else if !open.contains(key) {
                if let known = record.sections[key], let there, !wanted.isBlock {
                    let goal = SectionFingerprint(wanted.lines, holdsTodos: wanted.holdsTodos, resolve: resolve)
                    if goal != SectionFingerprint(there.contents, holdsTodos: known.holdsTodos, resolve: resolve), goal != known.written { newer.append(key) }
                }
                continue
            }
            // A line that moves here is later than an old copy.
            let copies = staying.merging(leaving.merging(Self.todos(in: there?.lines ?? [])) { $0 + $1 }) { $1 }
            let lines = Self.keepingMarks(of: copies, in: wanted.lines)
            if let i = at, var s = there {
                let old = s.contents
                if SectionFingerprint.significant(old, holdsTodos: wanted.holdsTodos) != SectionFingerprint.significant(lines, holdsTodos: wanted.holdsTodos) {
                    s.lines = lines.map { $0 + ending }
                    doc.blocks[i] = .section(s)
                }
            } else {
                if wanted.isEmpty { continue }
                doc.insert(NoteSection(key: key, opening: NoteMarker.open(key) + ending, lines: lines.map { $0 + ending },
                                       closing: NoteMarker.close + ending),
                           after: sections[..<n].filter { !$0.isBlock }.map(\.key), before: sections[(n + 1)...].filter { !$0.isBlock }.map(\.key))
            }
            record.sections[key] = .init(writing: lines, holdsTodos: wanted.holdsTodos, block: record.sections[key]?.block, above: record.sections[key]?.above ?? 0,
                                         resolve: resolve)
        }

        doc.mergeProperties(content, &record)
        record.describe(doc, path: path, resolve: resolve)
        return NoteMerge(document: doc, record: record, newerSections: newer)
    }

    /// A new section, or one the user did nothing to that counts as an edit
    private func mayWrite(_ wanted: NoteContent.Section, _ record: NoteSyncRecord, _ resolve: NoteLink.Resolver) -> Bool {
        let at = index(of: wanted.key, in: record, resolve)
        // Without a record it is a section OpenBean didn't write, such as one pasted from another note.
        guard let known = record.sections[wanted.key] else { return at == nil && !unclosedKeys.contains(wanted.key) }
        guard !known.isRemoved, let at, case .section(let s) = blocks[at] else { return false }
        return SectionFingerprint(s.contents, holdsTodos: known.holdsTodos, resolve: resolve)
            .mayBeReplaced(known, by: SectionFingerprint(wanted.lines, holdsTodos: wanted.holdsTodos, resolve: resolve).ids)
    }

    /// Puts a to-do that no section takes back into the sections it would leave.
    private func keepTodosNoSectionTakes(in sections: inout [NoteContent.Section], of content: NoteContent, _ open: Set<String>, _ record: NoteSyncRecord,
                                         _ resolve: NoteLink.Resolver) {
        var placed = Set(sections.filter { open.contains($0.key) }.flatMap(\.todos).map(\.id))
        for (id, line) in content.sections.flatMap(\.todos) where placed.insert(id).inserted {
            for (key, known) in record.sections.sorted(by: { $0.key < $1.key }) where open.contains(key) && known.todos.contains(id) {
                guard let at = index(of: key, in: record, resolve), case .section(let s) = blocks[at] else { continue }
                let old = s.content
                if !sections.contains(where: { $0.key == key }) {
                    sections.append(.init(key: key, heading: old.heading, body: "", holdsTodos: known.holdsTodos))
                }
                sections[sections.firstIndex { $0.key == key }!].putBack(line, id, asIn: NoteLines.contents(ofText: old.body), resolve)
            }
        }
    }

    private mutating func mergeProperties(_ content: NoteContent, _ record: inout NoteSyncRecord) {
        let wanted = content.properties, values = content.values
        for (name, known) in record.properties where !wanted.contains(where: { $0.name == name }) {
            // One the user deleted is remembered, so that it stays away.
            guard let now = property(name) else { continue }
            record.properties[name] = nil
            guard let written = known.written, name != "title" else { continue }
            let have = now.items(of: name), left = have.filter { !written.items.contains(PropertyValue.plain($0, of: name)) }
            if now == written || (left.isEmpty && !have.isEmpty) {
                properties?.remove(name)
            } else if case .list = written, left != have {
                properties?.set(name, .list(left), ending: ending)
            }
        }
        for var p in wanted {
            if case .list(let items) = p.value { p.value = .list(items.map { PropertyValue.plain($0, of: p.name) }) }
            var known = record.properties[p.name] ?? .init()
            var places = content.places[p.name] ?? []
            if !values.isEmpty {
                let next = known.template?.filledItems(values, of: p.name)
                places = next.map { zip(known.filled ?? $0.map { _ in nil }, $0).map(ListPlace.init) } ?? []
                if next == nil { known.filled = nil }
            }
            func set(_ value: PropertyValue) {
                let filled = setProperty(p.name, value, places: places)
                if !values.isEmpty, !places.isEmpty { known.filled = filled }
                // The template's items lose their links while the recording is gone, and keep their places.
                if values.isEmpty { known.filled = known.filled?.map { item in item.flatMap { i in places.firstIndex { $0.item == i } }.map { filled[$0] } ?? item } }
            }
            if properties?.entry(p.name) == nil {
                // The user deleted it.
                if record.properties[p.name] != nil { continue }
                set(p.value)
                known.written = p.value
            } else if let now = property(p.name) {
                switch p.value {
                case .list(let items):
                    let have = now.plainItems(of: p.name), ours = known.written?.items ?? []
                    let new = items.filter { !have.contains($0) && !known.leftOut.contains($0) }
                    // An item the user wrote a second time is theirs.
                    for i in places.indices where have.count(where: { $0 == places[i].item }) > 1 { places[i].item = nil }
                    func stays(_ item: String) -> Bool { !ours.contains(item) || items.contains(item) }
                    // Two items can also have changed places.
                    if !new.isEmpty || !have.allSatisfy(stays) || places.contains(where: { $0.item != $0.next }) {
                        set(.list(now.items(of: p.name).filter { stays(PropertyValue.plain($0, of: p.name)) } + new))
                    }
                    known.written = .list(ours.filter(items.contains) + new)
                    known.leftOut.removeAll { !items.contains($0) }
                case .text:
                    if now == known.written || (p.name == "title" && now == p.value) {
                        setProperty(p.name, p.value)
                        known.written = p.value
                    }
                }
            }
            if let now = property(p.name) { known.seen = now }
            record.properties[p.name] = known
        }
    }

    @discardableResult
    private mutating func setProperty(_ name: String, _ value: PropertyValue, places: [ListPlace] = []) -> [String?] {
        if properties == nil {
            properties = NoteProperties(ending: ending)
            if let first = firstLine, !NoteLines.isBlank(first) { blocks.insert(.text([ending]), at: 0) }
        }
        return properties!.set(name, value, places: places, ending: ending)
    }

    private var firstLine: String? {
        switch blocks.first {
        case .text(let lines): lines.first
        case .section(let s): s.opening
        case nil: nil
        }
    }

    private typealias TodoCopy = (todo: TodoLine, tags: [Bool])

    /// Carries over what the user typed in the brackets while it means the same status, a date another app added there, and
    /// each `private` tag of the user's while the library's text still has the word.
    private static func keepingMarks(of old: [TodoID: [TodoCopy]], in lines: [String]) -> [String] {
        lines.map { line in
            guard var todo = TodoLine(parsing: line), let id = todo.id, let copies = old[id] else { return line }
            var line = line
            let same = copies.map(\.todo).filter { [todo] in $0.status == todo.status }
            let marked = same.first { [todo] in $0.mark != todo.mark }, stamped = same.first { [todo] in $0.closedStamp != todo.closedStamp }
            if let marked { todo.mark = marked.mark }
            if let stamped { todo.closedStamp = stamped.closedStamp }
            if marked != nil || stamped != nil { line = PrivateTag.escape(todo.description) }
            guard let tags = copies.map(\.tags).first(where: { $0.contains(true) }) else { return line }
            // When the library reworded the to-do, nobody can tell which one is the user's.
            let count = PrivateTag.tags(in: line).count
            return PrivateTag.escape(PrivateTag.unescape(line), keeping: tags.count == count ? tags : Array(repeating: true, count: count))
        }
    }

    /// The lines of each to-do
    private static func todos(in lines: [String]) -> [TodoID: [TodoCopy]] {
        Dictionary(lines.compactMap { l in TodoLine(parsing: l).flatMap { t in t.id.map { ($0, [(t, PrivateTag.tags(in: l))]) } } }) { $0 + $1 }
    }

    // MARK: Placing sections

    /// Next to the closest neighbour from `content` the note has, or at the end
    private mutating func insert(_ section: NoteSection, after: [String], before: [String]) {
        func at(_ key: String) -> Int? { blocks.firstIndex { if case .section(let s) = $0 { s.key == key } else { false } } }
        if let i = after.reversed().compactMap(at).first {
            endLine(at: i)
            var new: [Block] = [.text([ending]), .section(section)]
            if i + 1 < blocks.count, !startsBlank(i + 1) { new.append(.text([ending])) }
            blocks.insert(contentsOf: new, at: i + 1)
        } else if let i = before.compactMap(at).first {
            blocks.insert(contentsOf: [.section(section), .text([ending])], at: i)
        } else {
            if let last = blocks.indices.last {
                endLine(at: last)
                if !endsBlank(last) { blocks.append(.text([ending])) }
            } else if properties != nil {
                blocks.append(.text([ending]))
            }
            blocks.append(.section(section))
        }
    }

    /// Takes one of the blank lines around the section with it.
    private mutating func removeSection(at i: Int) {
        blocks.remove(at: i)
        if i < blocks.count {
            if i == 0 || endsBlank(i - 1), startsBlank(i), case .text(let lines) = blocks[i] { blocks[i] = .text(Array(lines.dropFirst())) }
        } else if i > 0, endsBlank(i - 1), case .text(let lines) = blocks[i - 1] {
            blocks[i - 1] = .text(Array(lines.dropLast()))
        }
        blocks.removeAll { if case .text(let lines) = $0 { lines.isEmpty } else { false } }
    }

    private func startsBlank(_ i: Int) -> Bool {
        if case .text(let lines) = blocks[i] { lines.first.map(NoteLines.isBlank) ?? false } else { false }
    }

    private func endsBlank(_ i: Int) -> Bool {
        if case .text(let lines) = blocks[i] { lines.last.map(NoteLines.isBlank) ?? false } else { false }
    }

    /// A file may end without a line ending.
    private mutating func endLine(at i: Int) {
        switch blocks[i] {
        case .text(var lines):
            if let last = lines.last, NoteLines.ending(last).isEmpty { lines[lines.count - 1] += ending }
            blocks[i] = .text(lines)
        case .section(var s):
            if NoteLines.ending(s.closing).isEmpty { s.closing += ending }
            blocks[i] = .section(s)
        }
    }
}

extension NoteContent {
    /// Adds what the note has from the user's template, filled in with the values of now.
    fileprivate func filled(_ record: NoteSyncRecord) -> Self {
        var out = self
        out.sections.removeAll { section in
            if record.unlisted.contains(section.key) { return true }
            guard record.sections[section.key] == nil, let conditions = record.conditions[section.key] else { return false }
            return !conditions.contains { $0.allSatisfy { !NoteLines.isBlank(values[$0] ?? "") } }
        }
        guard !values.isEmpty else { return out }
        out.sections = record.sections.sorted { $0.key < $1.key }.compactMap { key, s in s.block?.section(key, values) } + out.sections
        for (name, known) in record.properties.sorted(by: { $0.key < $1.key }) {
            guard let value = known.template?.filled(values, of: name) else { continue }
            guard let i = out.properties.firstIndex(where: { $0.name == name }) else { out.properties.append(NoteProperty(name, value)); continue }
            if case .list(let items) = value, case .list(let own) = out.properties[i].value {
                out.properties[i].value = .list(items + own.filter { !items.contains(PropertyValue.plain($0, of: name)) })
            } else {
                out.properties[i].value = value
            }
        }
        return out
    }
}

extension NoteContent.Section {
    fileprivate var todos: [(id: TodoID, line: String)] {
        NoteLines.contents(ofText: body).compactMap { line in TodoLine(parsing: line)?.id.map { ($0, line) } }
    }

    /// Adds a to-do's line where it stands in `old`: under the same heading, before the to-do that follows it there.
    fileprivate mutating func putBack(_ line: String, _ id: TodoID, asIn old: [String], _ resolve: NoteLink.Resolver) {
        func isHeading(_ line: String) -> Bool { NoteLines.heading(line) != nil }
        func todo(_ line: String) -> TodoID? { TodoLine(parsing: line)?.id }
        var lines = NoteLines.trimmingBlankEnds(NoteLines.contents(ofText: body))
        func find(_ heading: String) -> Int? {
            lines.firstIndex { isHeading($0) && NoteLink.reduce($0, resolve) == NoteLink.reduce(heading, resolve) }
        }
        guard let was = old.firstIndex(where: { todo($0) == id }) else { return }
        let heading = old[..<was].last(where: isHeading), after = old[(was + 1)...]
        if let heading, find(heading) == nil {
            let next = after.filter(isHeading).compactMap { find($0) }.first
            let group = [heading, "", line]
            lines.insert(contentsOf: next != nil ? group + [""] : lines.isEmpty ? group : [""] + group, at: next ?? lines.count)
        } else {
            let start = heading.flatMap { find($0) }.map { $0 + 1 } ?? 0
            let group = start..<(lines[start...].firstIndex(where: isHeading) ?? lines.count)
            let followers = Set(after.prefix { !isHeading($0) }.compactMap(todo))
            if let next = group.first(where: { todo(lines[$0]).map(followers.contains) ?? false }) {
                lines.insert(line, at: next)
            } else if let last = group.last(where: { !NoteLines.isBlank(lines[$0]) }) {
                lines.insert(line, at: last + 1)
            } else {
                // The group has no text. A blank line stands on each side.
                lines.replaceSubrange(group, with: (heading == nil ? [] : [""]) + [line] + (group.upperBound < lines.count ? [""] : []))
            }
        }
        body = lines.joined(separator: "\n")
    }
}

extension SectionFingerprint {
    /// Every to-do line the user added has an id and is in the new text, and nothing else changed.
    fileprivate func mayBeReplaced(_ known: NoteSyncRecord.Section, by wanted: Set<TodoID>) -> Bool {
        let expected = known.written.ids.union(wanted)
        return keepsArrangement(of: known.written) && todos.allSatisfy { $0.id.map(expected.contains) ?? false }
    }
}
