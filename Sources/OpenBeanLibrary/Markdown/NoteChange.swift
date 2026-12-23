// SPDX-License-Identifier: Apache-2.0

import Foundation

/// One thing the user did to a note
public enum NoteChange: Equatable, Sendable {
    /// Ticked, reopened or cancelled a to-do
    case todoStatus(TodoID, TodoStatus)
    case todoText(TodoID, String)
    case todoDue(TodoID, CalendarDay?)
    /// Added a checkbox line to a section that holds to-dos, or pasted a line whose id this note didn't have. `line.id` says
    /// which to-do it is. `assignTodoIDs` gives a new line its id, and a line the user hasn't filled in is not reported.
    case todoAdded(section: String?, TodoLine)
    /// Took a to-do's last line out of the note. The to-do itself stays.
    case todoRemoved(TodoID)
    /// `body` is the section as it reads now, without its heading and markers.
    case sectionEdited(key: String, heading: String?, body: String)
    /// Deleted the section or both its markers
    case sectionRemoved(key: String)
    /// Deleted the closing marker. The text is still there and belongs to the user.
    case sectionUnclosed(key: String)
    case titleChanged(String)
    /// Changed, or deleted when nil, a property OpenBean keeps. `private` among the tags is left out here.
    case propertyChanged(String, PropertyValue?)
    case privateTagAdded
    /// The last `private` tag is gone.
    case privateTagRemoved
    /// File names without folder and `.md`
    case renamed(from: String, to: String)
    /// Folders as in the path, empty for the top one
    case moved(from: String, to: String)
}

extension NoteDocument {
    /// What the user changed since `record`. Apply it to the library before building the content for `merged`, which
    /// replaces a to-do line with the library's version.
    public func changes(since record: NoteSyncRecord, path: String? = nil, resolve: NoteLink.Resolver) -> [NoteChange] {
        var out = todoChanges(since: record, resolve)
        let present = Set(todoLines.compactMap(\.line.id)), unclosed = unclosedKeys
        var removed = Set(record.todos.keys.compactMap(TodoID.init)).subtracting(present)
        for (key, known) in record.sections.sorted(by: { $0.key < $1.key }) {
            guard let i = index(of: key, in: record, resolve), case .section(let s) = blocks[i] else {
                if !known.isRemoved {
                    out.append(unclosed.contains(key) ? .sectionUnclosed(key: key) : .sectionRemoved(key: key))
                    removed.subtract(known.todos)
                }
                continue
            }
            let now = SectionFingerprint(s.contents, holdsTodos: known.holdsTodos, resolve: resolve)
            if !now.keepsArrangement(of: known.edit ?? known.written) {
                out.append(.sectionEdited(key: key, heading: s.content.heading, body: s.content.body))
            }
        }
        out += removed.sorted { $0.rawValue < $1.rawValue }.map { .todoRemoved($0) }
        for (name, known) in record.properties.sorted(by: { $0.key < $1.key }) {
            if properties?.isUnreadable(name) == true { continue }
            let now = property(name)
            guard Self.withoutPrivate(now, name) != Self.withoutPrivate(known.seen, name) else { continue }
            if name == "title", case .text(let title)? = now, !title.isEmpty {
                out.append(.titleChanged(title))
            } else {
                out.append(.propertyChanged(name, now))
            }
        }
        let tags = privateTags(since: record), old = record.privateTags
        if (tags.inProperties && !old.inProperties) || tags.lines > old.lines {
            out.append(.privateTagAdded)
        } else if !tags.inProperties, tags.lines == 0, old.inProperties || old.lines > 0 {
            out.append(.privateTagRemoved)
        }
        if let path {
            let from = NoteLink.stem(record.path), to = NoteLink.stem(path)
            if from != to { out.append(.renamed(from: from, to: to)) }
            let oldFolder = Self.folder(record.path), folder = Self.folder(path)
            if oldFolder != folder { out.append(.moved(from: oldFolder, to: folder)) }
        }
        return out
    }

    private func todoChanges(since record: NoteSyncRecord, _ resolve: NoteLink.Resolver) -> [NoteChange] {
        let copies = todoCopies(resolve), keys = Set(sections.map(\.key))
        var out: [NoteChange] = [], done: Set<TodoID> = []
        for (section, line) in todoLines {
            guard let id = line.id else {
                if let section, record.sections[section]?.holdsTodos == true, !line.text.isEmpty { out.append(.todoAdded(section: section, line)) }
                continue
            }
            guard done.insert(id).inserted, let now = copies[id.rawValue] else { continue }
            var known = record.copies(of: id)
            guard !known.isEmpty else {
                out.append(.todoAdded(section: section, line))
                continue
            }
            // The text of a section that lost a marker stands outside the sections now.
            for i in known.indices where !keys.contains(known[i].section ?? "") { known[i].section = nil }
            let before = Self.before(now, in: known)
            func changed(_ part: KeyPath<NoteSyncRecord.TodoCopy, some Equatable>) -> TodoOccurrence? {
                zip(now, before).first { now, before in !before.contains { $0[keyPath: part] == now.copy[keyPath: part] } }?.0
            }
            if let c = changed(\.status) { out.append(.todoStatus(id, c.copy.status)) }
            if let c = changed(\.text) { out.append(.todoText(id, c.line.text)) }
            if let c = changed(\.due) { out.append(.todoDue(id, c.copy.due)) }
        }
        return out
    }

    /// What each copy of a to-do said before. Copies may differ, such as one in a section the user edited, so each is paired
    /// with the known copy it differs from least. They change places only while every place has as many as before. Otherwise
    /// the same words in another place are more likely an edit there. A copy without a partner may repeat any known one, so of
    /// two that fit equally well, the one that repeats a known copy goes without.
    private static func before(_ now: [TodoOccurrence], in known: [NoteSyncRecord.TodoCopy]) -> [[NoteSyncRecord.TodoCopy]] {
        let mayMove = now.map { $0.copy.section ?? "" }.sorted() == known.map { $0.section ?? "" }.sorted()
        var pairs: [(cost: Int, repeats: Int, new: Int, old: Int)] = []
        for (i, new) in now.map(\.copy).enumerated() {
            let repeats = known.contains { $0.text == new.text && $0.status == new.status && $0.due == new.due } ? 1 : 0
            for (j, old) in known.enumerated() where new.section == old.section || mayMove {
                let edits = [new.status != old.status, new.text != old.text, new.due != old.due].count { $0 }
                pairs.append((2 * edits + (new.section == old.section ? 0 : 1), repeats, i, j))
            }
        }
        var partner: [Int: Int] = [:], taken: Set<Int> = []
        for pair in pairs.sorted(by: <) where partner[pair.new] == nil && taken.insert(pair.old).inserted { partner[pair.new] = pair.old }
        return now.indices.map { i in partner[i].map { [known[$0]] } ?? known }
    }

    private static func withoutPrivate(_ value: PropertyValue?, _ name: String) -> PropertyValue? {
        guard ["tags", "tag"].contains(name.lowercased()), case .list? = value else { return value }
        return .list(value!.plainItems(of: name).filter { $0.lowercased() != "private" })
    }

    private static func folder(_ path: String) -> String { path.split(separator: "/").dropLast().joined(separator: "/") }

    /// Writes an id on each checkbox line the user added to a section that holds to-dos, so `changes` can name it. This adds
    /// the id and nothing else, also in a section the user edited.
    ///
    /// A line without an id that reads like a to-do missing from the file is that to-do. This happens when the user deleted
    /// the id, or when an earlier write failed after `record` was stored.
    public mutating func assignTodoIDs(since record: NoteSyncRecord, resolve: NoteLink.Resolver, newID: () -> TodoID = { .random() }) {
        var taken = Set(todoLines.compactMap(\.line.id))
        var missing = (Array(record.todos.keys) + record.gone.keys).compactMap(TodoID.init).filter { !taken.contains($0) }.sorted { $0.rawValue < $1.rawValue }
        func known(_ id: TodoID, _ content: String) -> Bool {
            guard let line = TodoLine(parsing: content) else { return false }
            return record.copies(of: id).contains { $0.text == NoteLink.reduce(line.text, resolve) }
        }
        for b in blocks.indices {
            guard case .section(var s) = blocks[b], record.sections[s.key]?.holdsTodos == true else { continue }
            let contents = s.contents, original = Self.originals(contents, record, resolve)
            for l in s.lines.indices {
                let content = NoteLines.trimmedEnd(contents[l])
                guard let line = TodoLine(parsing: content), !line.text.isEmpty else { continue }
                // A copied line that now says something else is a new to-do.
                var bare = content
                if let id = line.id {
                    guard let first = original[id], first.index != l, first.text != line.text else { continue }
                    bare = TodoLine.removingID(id, from: content)
                }
                let id: TodoID
                if line.id == nil, let i = missing.firstIndex(where: { known($0, TodoLine.adding($0, to: bare)) }) {
                    id = missing.remove(at: i)
                } else {
                    var fresh = newID()
                    while taken.contains(fresh) || !record.copies(of: fresh).isEmpty { fresh = newID() }
                    id = fresh
                }
                taken.insert(id)
                s.lines[l] = TodoLine.adding(id, to: bare) + s.lines[l].dropFirst(content.count)
            }
            blocks[b] = .section(s)
        }
    }

    /// For each id the line that keeps it: the one that still reads as recorded, otherwise the first
    private static func originals(_ lines: [String], _ record: NoteSyncRecord, _ resolve: NoteLink.Resolver) -> [TodoID: (index: Int, text: String)] {
        var out: [TodoID: (index: Int, text: String, recorded: Bool)] = [:]
        for (i, l) in lines.enumerated() {
            guard let line = TodoLine(parsing: l), let id = line.id else { continue }
            let recorded = record.copies(of: id).contains { $0.text == NoteLink.reduce(line.text, resolve) }
            if out[id] == nil || (recorded && !out[id]!.recorded) { out[id] = (i, line.text, recorded) }
        }
        return out.mapValues { ($0.index, $0.text) }
    }
}
