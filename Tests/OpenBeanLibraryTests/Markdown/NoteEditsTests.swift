// SPDX-License-Identifier: Apache-2.0

import XCTest
@testable import OpenBeanLibrary

/// Random notes, random edits and random library changes, several rounds each. The seed is fixed, so a failure repeats.
final class NoteEditsTests: XCTestCase {
    func testRandomEditsAreNeverLost() throws {
        for seed in 0..<100 as Range<UInt64> {
            var run = Run(seed: seed)
            for round in 0..<6 {
                try run.round("seed \(seed), round \(round)")
                if testRun!.failureCount > 0 { return }
            }
        }
    }
}

/// A library, the file it writes, and a user who edits that file. The file is checked as plain lines, without the code
/// under test. Everything the user or the library writes carries a word used once, which makes it easy to find again.
private struct Run {
    private var random: SplitMix64
    private var words = 0
    private var file = ""
    private var record = NoteSyncRecord(noteID: "n1", path: "Work/Note.md")

    // The library
    private var title: String
    /// Every title there was. Both sides also go back to an earlier one.
    private var titles: [String]
    private var start = "10:15"
    private var tags: Set<String> = ["recording", "work"]
    private var sections: [(key: String, heading: String?, body: String)] = []
    private var todos: [Todo] = []
    private var showsTodos = true
    /// Sections the user took over by editing, deleting or unmarking them
    private var usersSections: Set<String> = []
    /// Words of the user that must stay in the file
    private var usersWords: Set<String> = []
    private var usersTags: Set<String> = []
    /// Tags the user took out while the library had them
    private var leftOutTags: Set<String> = []
    /// By section, the to-dos the user took out of it, and those they took out of the whole note
    private var leftOutTodos: [String: Set<String>] = [:], leftOutOfNote: Set<String> = []
    /// What the reported changes say
    private var isPrivate = false
    /// Whether the user added a `private` tag in this round, and whether they took one away
    private var tagged = false, untagged = false
    /// The `start` OpenBean last put in the file
    private var writtenStart: String?
    /// Ids of the to-dos whose lines the user changed in this round, and how
    private var ticked: Set<String> = [], reworded: Set<String> = [], undated: Set<String> = [], swapped: Set<String> = [], copied: Set<String> = [], removed: Set<String> = []

    private struct Todo {
        var id: TodoID, text: String, status = TodoStatus.open, due: CalendarDay?
        /// The content doesn't have it yet, because it was built before the user's line was taken in.
        var isLate = false
        var isWritten = false
        var section = "my_todos"
    }

    private static let todoSections = ["my_todos", "other_todos"]

    init(seed: UInt64) {
        random = SplitMix64(state: seed)
        title = "Title \(seed)"
        titles = [title]
        for key in ["links", "summary", "decisions", "transcript"] {
            sections.append((key, key == "links" ? nil : key.capitalized, ""))
            sections[sections.count - 1].body = text()
        }
        for _ in 0..<pick(0...4) { todos.append(todo()) }
    }

    // MARK: One round

    mutating func round(_ name: String) throws {
        let userEdited = !file.isEmpty, old = file
        (ticked, reworded, undated, swapped, copied, removed) = ([], [], [], [], [], [])
        (tagged, untagged) = (false, false)
        let wasTagged = !usersPrivateTags(in: old).isEmpty
        if userEdited { for _ in 0..<pick(0...4) { edit() } }
        let before = file
        takeOut(from: old, to: before)

        // Take the user's changes in.
        var document = NoteDocument(file)
        assertSameBytes(document.text, file, name)
        var number = pick(0...900_000)
        document.assignTodoIDs(since: record, resolve: resolve) { number += 1; return TodoID("ob-" + String(format: "%06d", number))! }
        let changes = document.changes(since: record, path: record.path, resolve: resolve)
        try apply(changes, name)
        try check(changes, from: old, to: before, name)
        checkPrivacy(changes, wasTagged: wasTagged, "\(name): \(changes)\n--- before\n\(old)\n--- after\n\(before)")
        if !userEdited || pick(0...2) == 0 { XCTAssertEqual(document.changes(since: record, resolve: resolve), changes, name) }

        // Some scans take the changes in and write no more than the new ids.
        if userEdited, pick(0...3) == 0 {
            record.accept(document, path: record.path, resolve: resolve)
            file = document.text
            XCTAssertEqual(document.changes(since: record, path: record.path, resolve: resolve), [], name)
            return
        }

        // The library moves on, and the note is written again.
        if pick(0...3) > 0 { changeLibrary() }
        let merged = document.merged(with: content, since: record, path: record.path, resolve: resolve)
        file = merged.document.text
        record = try JSONDecoder().decode(NoteSyncRecord.self, from: JSONEncoder().encode(merged.record))

        check(before, withIDs: document.text, name)

        let again = NoteDocument(file).merged(with: content, since: record, path: record.path, resolve: resolve)
        assertSameBytes(again.document.text, file, "\(name): second render")
        XCTAssertEqual(again.record, record, name)
        XCTAssertEqual(NoteDocument(file).changes(since: record, path: record.path, resolve: resolve), [], name)
    }

    /// What the user took out of the file, or put back, since the last round
    private mutating func takeOut(from old: String, to new: String) {
        let was = tags(in: old), now = tags(in: new)
        usersTags = usersTags.union(now.subtracting(was)).intersection(now)
        leftOutTags = leftOutTags.union(was.subtracting(now)).subtracting(now)
        // The comment on one of OpenBean's tags goes with the tag.
        let ours = lines(new).filter { $0.hasPrefix("  - ") && usersTags.isDisjoint(with: tags(in: $0)) }
        usersWords = usersWords.filter { word in !ours.contains { $0.contains(word) } }
        for key in Self.todoSections {
            guard let was = scan(old).sections[key], let now = scan(new).sections[key] else { continue }
            leftOutTodos[key] = leftOutTodos[key, default: []].union(ids(was)).subtracting(ids(now))
        }
        leftOutOfNote = leftOutOfNote.union(ids(lines(old))).subtracting(ids(lines(new)))
    }

    /// The note is private while a tag of the user is in it, and nothing but their own edits changes that.
    private mutating func checkPrivacy(_ changes: [NoteChange], wasTagged: Bool, _ context: String) {
        if changes.contains(.privateTagAdded) {
            XCTAssertTrue(tagged, "nobody tagged the note: \(context)")
            isPrivate = true
        }
        if changes.contains(.privateTagRemoved) {
            XCTAssertTrue(untagged, "nobody took a tag away: \(context)")
            isPrivate = false
        }
        let theirs = usersPrivateTags(in: file)
        if !theirs.isEmpty { XCTAssertTrue(isPrivate, "missed the tag in \(theirs): \(context)") }
        if wasTagged, !tags(in: file).contains("private"), !isTagged(file) { XCTAssertFalse(isPrivate, "still private: \(context)") }
    }

    /// The reported changes are the user's edits, no more and no less.
    private func check(_ changes: [NoteChange], from old: String, to new: String, _ name: String) throws {
        let context = "\(name): \(changes)\n--- before\n\(old)\n--- after\n\(new)"
        for change in changes {
            // Two of these at once look the same as an edit, such as one copy deleted and another one pasted.
            func mayChange(_ id: TodoID, _ edited: Set<String>) -> Bool {
                edited.contains(id.rawValue) || [swapped, copied, removed].count { $0.contains(id.rawValue) } > 1
            }
            switch change {
            case .todoStatus(let id, _): XCTAssertTrue(mayChange(id, ticked), "nobody ticked \(id) in \(context)")
            case .todoText(let id, _): XCTAssertTrue(mayChange(id, reworded), "nobody reworded \(id) in \(context)")
            case .todoDue(let id, _): XCTAssertTrue(mayChange(id, undated), "nobody changed the day of \(id) in \(context)")
            default: break
            }
        }
        for id in ticked.subtracting(copied).subtracting(removed) {
            func statuses(_ text: String) -> Set<TodoStatus> { Set(lines(text).filter { $0.contains("^\(id)") }.map(status)) }
            let now = statuses(new)
            if now.count == 1, now.isDisjoint(with: statuses(old)) {
                XCTAssertEqual(todos.first { $0.id.rawValue == id }?.status, now.first, "tick of \(id) lost in \(context)")
            }
        }
        let was = scan(old).sections, now = scan(new).sections
        let withTheirSection = was.filter { now[$0.key] == nil }.flatMap { ids($0.value) }
        let reported = changes.compactMap { if case .todoRemoved(let id) = $0 { id.rawValue } else { nil } }
        XCTAssertEqual(reported, ids(lines(old)).subtracting(ids(lines(new))).subtracting(withTheirSection).sorted(), context)
    }

    private mutating func check(_ before: String, withIDs taken: String, _ name: String) {
        let context = "\(name)\n--- the user's file\n\(before)\n--- written\n\(file)"
        for word in usersWords { XCTAssertTrue(file.contains(word), "\(word) is lost: \(context)") }

        // Every line outside the sections is still there, in order and with the same bytes.
        var now = lines(file).makeIterator()
        for line in scan(before).outside where !line.allSatisfy(\.isWhitespace) && !["title: ", "start: ", "tags:", "  - "].contains(where: line.hasPrefix) {
            var found = false
            while !found, let next = now.next() { found = next.utf8.elementsEqual(line.utf8) || next.utf8.elementsEqual((line + newline).utf8) }
            XCTAssertTrue(found, "line lost: \(line) in \(context)")
        }

        let marked = scan(file).sections
        for s in sections where !usersSections.contains(s.key) {
            let want = ["<!-- openbean:\(s.key) -->"] + (s.heading.map { ["## \($0)", ""] } ?? []) + Self.escaped(s.body).components(separatedBy: "\n")
            XCTAssertEqual(marked[s.key]?.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty },
                           want.filter { !$0.isEmpty }, "\(s.key) is old: \(context)")
        }
        for s in sections where usersSections.contains(s.key) {
            XCTAssertEqual(marked[s.key], scan(before).sections[s.key], "\(s.key) belongs to the user: \(context)")
        }

        // The section waits for a content that has every to-do the user added to it.
        let there = scan(taken).sections.mapValues(ids)
        let waiting = Self.todoSections.filter { key in
            todos.contains { there[key, default: []].contains($0.id.rawValue) && !$0.isWritten && ($0.isLate || !showsTodos) }
        }
        for key in Self.todoSections where !usersSections.contains(key) {
            let inside = marked[key]
            if waiting.contains(key) {
                XCTAssertEqual(inside, scan(taken).sections[key], "a to-do section that has to wait: \(context)")
            } else if !showsTodos {
                XCTAssertNil(inside, context)
            } else {
                for i in todos.indices {
                    let todo = todos[i], id = todo.id.rawValue, copies = (inside ?? []).filter { $0.contains("^\(id)") }
                    // It stays in its old section while the new one doesn't take it.
                    let stays = there[key, default: []].contains(id) && (usersSections.contains(todo.section) || waiting.contains(todo.section)
                        || leftOutTodos[todo.section, default: []].contains(id))
                    let isOut = todo.isLate || (todo.section != key && !stays) || leftOutOfNote.contains(id) || leftOutTodos[key, default: []].contains(id)
                    XCTAssertEqual(copies.count, isOut ? 0 : 1, "\(todo) in \(key) \(context)")
                    guard let copy = copies.first else { continue }
                    todos[i].isWritten = true
                    XCTAssertTrue(status(copy) == todo.status && copy.contains(isTagged(copy) ? todo.text : Self.escaped(todo.text)), "\(todo) is old: \(context)")
                    XCTAssertEqual(copy.contains("📅"), todo.due != nil, "\(todo) \(context)")
                }
            }
        }

        // What the user typed on a to-do line is still on one of its lines, unless the library has other words or another status.
        for line in lines(before) {
            guard showsTodos, let todo = todos.first(where: { line.contains("^\($0.id)") }), !todo.isLate, status(line) == todo.status else { continue }
            let copies = lines(file).filter { $0.contains("^\(todo.id)") }
            if line.contains("[/]") { XCTAssertTrue(copies.contains { $0.contains("[/]") }, "the mark on \(line) is lost: \(context)") }
            if isTagged(line), todo.text.contains(" #private") { XCTAssertTrue(copies.contains(where: isTagged), "the tag on \(line) is lost: \(context)") }
        }

        let tagsNow = tags(in: file)
        XCTAssertTrue(usersTags.isSubset(of: tagsNow), "a tag of the user is lost: \(context)")
        XCTAssertEqual(tagsNow.subtracting(usersTags), tags.subtracting(leftOutTags).subtracting(usersTags), context)
        leftOutTags.formIntersection(tags)
        for line in lines(before) where usersTags.contains(where: { tags(in: line).contains($0) }) {
            XCTAssertTrue(lines(file).contains { $0.utf8.elementsEqual(line.utf8) }, "the line of a tag changed: \(line) in \(context)")
        }
        // OpenBean adds no tag, and takes one from a to-do only with its words.
        for line in lines(file) where isTagged(line) {
            XCTAssertTrue(lines(before).contains { isTagged($0) && self.name(of: $0) == self.name(of: line) }, "OpenBean tagged \(line) in \(context)")
        }
        for key in Self.todoSections {
            for line in scan(taken).sections[key] ?? [] where isTagged(line) {
                let now = (marked[key] ?? []).filter { ids([$0]) == ids([line]) }
                XCTAssertTrue(now.allSatisfy { isTagged($0) || !$0.contains("#private") }, "the tag on \(line) is lost: \(context)")
            }
        }

        let wasStart = start(in: before), isOurs = wasStart == writtenStart
        XCTAssertEqual(start(in: file), isOurs ? start : wasStart, "start: \(context)")
        if isOurs { writtenStart = start }
        XCTAssertTrue(lines(file).contains { $0.trimmingCharacters(in: .newlines) == "title: \(title)" }, "title \(title): \(context)")
    }

    // MARK: The library

    private var content: NoteContent {
        var out = sections.map { NoteContent.Section(key: $0.key, heading: $0.heading, body: $0.body) }
        for (i, key) in Self.todoSections.enumerated() where showsTodos {
            let body = todos.filter { !$0.isLate && $0.section == key }
                .map { TodoLine(text: $0.text, status: $0.status, due: $0.due, id: $0.id).description }.joined(separator: "\n")
            out.insert(.init(key: key, heading: key, body: body.isEmpty ? "Nothing to do" : body, holdsTodos: true), at: 2 + i)
        }
        return NoteContent(properties: [NoteProperty("title", .text(title)), NoteProperty("start", .text(start)), NoteProperty("tags", .list(tags.sorted()))],
                           sections: out)
    }

    private func resolve(_ link: NoteLink) -> String? { link.target }

    private mutating func changeLibrary() {
        for i in sections.indices where pick(0...1) == 0 { sections[i].body = text() }
        for i in todos.indices where pick(0...2) == 0 { todos[i].text = "Task \(word())\(privateTag())"; todos[i].status = [.open, .done, .cancelled][pick(0...2)] }
        for i in todos.indices where pick(0...1) == 0 { todos[i].isLate = false }
        for i in todos.indices where todos[i].isWritten && pick(0...3) == 0 { todos[i].section = Self.todoSections.randomElement(using: &random)! }
        if pick(0...2) == 0 { todos.append(todo()) }
        showsTodos = pick(0...7) > 0
        if pick(0...2) == 0 { title = pick(0...1) == 0 ? titles.randomElement(using: &random)! : "Title \(word())" }
        titles.append(title)
        if pick(0...1) == 0 { start = Self.starts.randomElement(using: &random)! }
        if pick(0...1) == 0 { tags = Set(Self.tags.filter { _ in pick(0...1) == 0 }) }
    }

    private mutating func apply(_ changes: [NoteChange], _ name: String) throws {
        func at(_ id: TodoID) throws -> Int { try XCTUnwrap(todos.firstIndex { $0.id == id }, name) }
        for change in changes {
            switch change {
            case .todoStatus(let id, let status): todos[try at(id)].status = status
            case .todoText(let id, let text): todos[try at(id)].text = text
            case .todoDue(let id, let day): todos[try at(id)].due = day
            case .todoAdded(let section, let line):
                todos.append(Todo(id: try XCTUnwrap(line.id, name), text: line.text, status: line.status, due: line.due, isLate: pick(0...1) == 0,
                                  section: try XCTUnwrap(section, name)))
            case .todoRemoved(let id): _ = try at(id)
            case .titleChanged(let new):
                title = new
                titles.append(new)
            case .sectionEdited(let key, _, _), .sectionRemoved(let key), .sectionUnclosed(let key):
                XCTAssertTrue(usersSections.contains(key), "\(name): nobody edited \(key)")
            case .propertyChanged("tags", _), .propertyChanged("start", _), .privateTagAdded, .privateTagRemoved: break
            default: XCTFail("\(name): unexpected \(change)")
            }
        }
    }

    // MARK: The user

    private mutating func edit() {
        var all = lines(file)
        let starts = all.indices.filter { all[$0].hasPrefix("<!-- openbean:") }
        let ends = all.indices.filter { all[$0].hasPrefix("<!-- /openbean") }
        let marked = scan(file).sections
        let todoLines = all.indices.filter { all[$0].contains(" ^ob-") }
        let front = all.dropFirst().firstIndex { $0.hasPrefix("---") }!
        func section(at i: Int) -> String? {
            guard let start = starts.last(where: { $0 <= i }), let end = ends.first(where: { $0 > start }), i <= end else { return nil }
            return String(all[start].dropFirst(14).prefix { $0 != " " })
        }
        /// After an edit of the words on a line
        func touched(_ i: Int) {
            if all[i].contains(" ^ob-") { reworded.formUnion(ids([all[i]])) } else if let key = section(at: i) { usersSections.insert(key) }
        }

        switch pick(0...24) {
        case 0, 1: // Text of their own between the sections
            let places = starts + [all.count]
            if let last = all.last, !last.hasSuffix("\n") { all[all.count - 1] += newline }
            let i = places[pick(0...(places.count - 1))]
            all.insert(mine("Mine") + privateTag() + newline, at: i)
            if isTagged(all[i]) { tagged = true }
        case 2: // A line in a section
            guard let key = marked.keys.sorted().randomElement(using: &random), let start = starts.first(where: { all[$0].contains(":\(key) ") }),
                  let end = ends.first(where: { $0 > start }) else { return }
            all.insert(mine("Edit") + privateTag() + newline, at: end)
            usersSections.insert(key)
            if isTagged(all[end]) { tagged = true }
        case 3, 4: // Tick, cancel, reopen or mark
            guard let i = todoLines.randomElement(using: &random), let bracket = all[i].firstIndex(of: "[") else { return }
            let mark = all[i].index(after: bracket)
            all[i].replaceSubrange(mark...mark, with: [" ", "x", "X", "-", "/"][pick(0...4)])
            ticked.formUnion(ids([all[i]]))
        case 5: // Type into a to-do, at the end after its id or before its first word
            guard let i = todoLines.randomElement(using: &random) else { return }
            defer { touched(i) }
            if pick(0...1) == 0 {
                all[i] = all[i].trimmingCharacters(in: .newlines) + " more\(word())" + newline
            } else {
                all[i] = all[i].replacingOccurrences(of: "] ", with: "] new\(word()) ")
            }
        case 6: // Drop a due day
            guard let i = todoLines.first(where: { all[$0].contains(" 📅 2026-12-24") }) else { return }
            all[i] = all[i].replacingOccurrences(of: " 📅 2026-12-24", with: "")
            undated.formUnion(ids([all[i]]))
        case 7: // Remove a to-do, more often one the user added
            guard let i = todoLines.filter({ all[$0].contains("Own") }).randomElement(using: &random) ?? todoLines.randomElement(using: &random) else { return }
            if isTagged(all[i]) { untagged = true }
            removed.formUnion(ids([all.remove(at: i)]))
        case 8: // Add a to-do
            guard let i = todoLines.randomElement(using: &random), section(at: i).map(usersSections.contains) != true else { return }
            all.insert("- [ ] Own \(word())" + newline, at: i)
        case 9: // Delete a section, a closing marker or both markers
            guard let n = starts.indices.randomElement(using: &random), let end = ends.first(where: { $0 > starts[n] }),
                  n + 1 == starts.count || end < starts[n + 1] else { return }
            let key = String(all[starts[n]].dropFirst(14).prefix { $0 != " " }), how = pick(0...2)
            let inside = all[starts[n]...end].joined()
            removed.formUnion(ids(Array(all[starts[n]...end])))
            if how == 0, isTagged(inside) { untagged = true }
            if how == 0 { usersWords = usersWords.filter { !inside.contains($0) } }
            all.removeSubrange(how == 0 ? starts[n]...end : end...end)
            if how == 2 { all.remove(at: starts[n]) }
            usersSections.insert(key)
        case 10: // Another app changes the line endings, trims the end or adds spaces
            let how = pick(0...2)
            if how == 0 { all = all.map { $0.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\n", with: "\r\n") } }
            if how == 1, let last = all.last { all[all.count - 1] = last.trimmingCharacters(in: .newlines) }
            if how == 2, let end = ends.first, !all[end - 1].contains("^ob-") { all.insert(newline, at: end) }
        case 11: // A property of their own
            all.insert("own\(words): \(mine("value"))" + newline, at: front)
        case 12: // The title
            guard let i = all.firstIndex(where: { $0.hasPrefix("title: ") }) else { return }
            all[i] = "title: \(pick(0...1) == 0 ? titles.randomElement(using: &random)! : "Renamed \(word())")" + newline
        case 13: // The start
            guard let i = all.firstIndex(where: { $0.hasPrefix("start: ") }) else { return }
            all[i] = "start: \(Self.starts.randomElement(using: &random)!)" + newline
        case 14, 15: // Copy a to-do to a place outside the sections
            guard let i = todoLines.randomElement(using: &random) else { return }
            if let last = all.last, !last.hasSuffix("\n") { all[all.count - 1] += newline }
            copied.formUnion(ids([all[i]]))
            if isTagged(all[i]) { tagged = true }
            all.insert(all[i], at: (starts + [all.count]).randomElement(using: &random)!)
        case 16, 17: // Two copies of a to-do change places
            let pairs = todoLines.flatMap { i in todoLines.filter { i < $0 && ids([all[i]]) == ids([all[$0]]) }.map { (i, $0) } }
            guard let (i, j) = pairs.randomElement(using: &random) else { return }
            let texts = [i, j].map { all[$0].trimmingCharacters(in: .newlines) }
            all[i] = texts[1] + newline
            all[j] = texts[0] + newline
            swapped.formUnion(ids([all[i]]))
        case 18: // Add a tag, sometimes one the library knows too, in the user's own spelling
            guard let i = all.firstIndex(where: { $0.hasPrefix("  - ") }) else { return }
            let tag = pick(0...2) == 0 ? mine("tag") : Self.tags.randomElement(using: &random)!
            if tags(in: file).contains(tag) { return }
            if tag == "private" { tagged = true }
            let comment = pick(0...1) == 0 ? "" : "  # " + mine("why")
            all.insert("  - " + [tag, "'\(tag)'", "\"#\(tag)\""][pick(0...2)] + comment + newline, at: i + 1)
        case 19: // Take out a tag
            guard let i = all.indices.filter({ all[$0].hasPrefix("  - ") }).randomElement(using: &random) else { return }
            let line = all.remove(at: i)
            if tags(in: line).contains("private") { untagged = true }
            usersWords = usersWords.filter { !line.contains($0) }
        case 20, 21: // Take back what they typed into a to-do
            guard let i = todoLines.filter({ all[$0].contains(Self.typed) }).randomElement(using: &random) else { return }
            all[i].replace(Self.typed, with: "")
            touched(i)
        default: // Type into a line with `#private`, take the word out, or make it a tag
            guard let i = all.indices.filter({ all[$0].contains("#private") }).randomElement(using: &random) else { return }
            touched(i)
            let word = isTagged(all[i]) ? " #private" : " \\#private"
            switch pick(0...2) {
            case 0:
                if isTagged(all[i]) { untagged = true }
                all[i].replace(word, with: "")
            case 1: all[i].replace(word, with: " more\(self.word())" + word)
            default:
                if !isTagged(all[i]) { tagged = true }
                all[i].replace(word, with: " #private")
            }
        }
        file = all.joined()
    }

    // MARK: Helpers

    private static let starts = ["10:15", "10:17", "10:20"], tags = ["recording", "work", "hobby", "trip", "private"]
    private static var typed: Regex<Substring> { #/ more\w+|new\w+ /# }

    private func tags(in text: String) -> Set<String> {
        Set(lines(text).filter { $0.hasPrefix("  - ") }.map { line in
            line.dropFirst(4).components(separatedBy: " # ")[0].trimmingCharacters(in: CharacterSet(charactersIn: "\"'# \r\n"))
        })
    }

    /// Every tagged line is the user's, because OpenBean writes `\#private`.
    private func usersPrivateTags(in text: String) -> [String] {
        lines(text).filter(isTagged) + (usersTags.contains("private") && tags(in: text).contains("private") ? ["tags"] : [])
    }

    private func isTagged(_ text: String) -> Bool { text.contains(" #private") }

    private static func escaped(_ text: String) -> String { text.replacingOccurrences(of: " #private", with: " \\#private") }

    /// A to-do's id, or the first word used once on another line
    private func name(of line: String) -> String { ids([line]).first ?? line.firstMatch(of: #/w\d+w/#).map { String($0.output) } ?? line }

    private func start(in text: String) -> String? {
        lines(text).first { $0.hasPrefix("start: ") }.map { $0.dropFirst(7).trimmingCharacters(in: CharacterSet(charactersIn: "\"\r\n")) }
    }

    /// Ids of the to-dos on these lines
    private func ids(_ lines: [String]) -> Set<String> {
        Set(lines.filter { $0.contains(" ^ob-") }.map { "ob-" + $0.components(separatedBy: " ^ob-")[1].prefix(6) })
    }

    private func status(_ line: String) -> TodoStatus {
        switch line.drop(while: { $0 != "[" }).dropFirst().first { case "x", "X": .done; case "-": .cancelled; default: .open }
    }

    private var newline: String { file.contains("\r\n") ? "\r\n" : "\n" }

    private mutating func pick(_ range: ClosedRange<Int>) -> Int { Int.random(in: range, using: &random) }

    private mutating func privateTag() -> String { pick(0...4) == 0 ? " #private" : "" }

    private mutating func word() -> String { words += 1; return "w\(words)w" }

    /// Text the user typed, which has to survive
    private mutating func mine(_ start: String) -> String {
        let word = word()
        usersWords.insert(word)
        return "\(start)\(["-", "-ü-", "-u\u{308}-", "-👩‍👧-"][pick(0...3)])\(word)"
    }

    private mutating func text() -> String {
        (0...pick(0...3)).map { _ in
            switch pick(0...5) {
            case 0: "- Größe \(word())"
            case 1: "See [[Note \(word())|it]] and [there](../People/A%20B.md)"
            case 2: "### Part \(word())"
            case 3: "- [ ] not a to-do of ours \(word())"
            default: "Line \(word())\(privateTag()) 👍"
            }
        }.joined(separator: pick(0...1) == 0 ? "\n" : "\n\n")
    }

    private mutating func todo() -> Todo {
        let id = TodoID("ob-" + String(format: "a%05d", words))!
        return Todo(id: id, text: "Task \(word())\(privateTag())", due: pick(0...1) == 0 ? CalendarDay("2026-12-24") : nil, section: Self.todoSections[pick(0...1)])
    }

    /// With their endings. `\r\n` is one Character, so this looks at the scalars.
    private func lines(_ text: String) -> [String] {
        var out: [String] = [], line = String.UnicodeScalarView()
        for c in text.unicodeScalars {
            line.append(c)
            if c == "\n" { out.append(String(line)); line = .init() }
        }
        return line.isEmpty ? out : out + [String(line)]
    }

    /// Lines of each closed section, and the lines outside them
    private func scan(_ text: String) -> (sections: [String: [String]], outside: [String]) {
        var out: (sections: [String: [String]], outside: [String]) = ([:], []), open: (key: String, lines: [String])?
        for line in lines(text) {
            if line.hasPrefix("<!-- openbean:") {
                out.outside += open?.lines ?? []
                open = (String(line.dropFirst(14).prefix { $0 != " " }), [line])
            } else if line.hasPrefix("<!-- /openbean"), let section = open {
                out.sections[section.key] = section.lines
                open = nil
            } else if open != nil {
                open!.lines.append(line)
            } else {
                out.outside.append(line)
            }
        }
        out.outside += open?.lines ?? []
        return out
    }
}

private struct SplitMix64: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
