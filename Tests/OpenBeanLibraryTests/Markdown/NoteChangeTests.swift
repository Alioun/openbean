// SPDX-License-Identifier: Apache-2.0

import XCTest
@testable import OpenBeanLibrary

/// One edit in a file OpenBean wrote, and what it means
final class NoteChangeTests: XCTestCase {
    private let offer = NoteFixture.offer, sheet = NoteFixture.sheet, note = NoteFixture.text

    private func check(_ edited: String, _ want: [NoteChange], file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(NoteFixture.changes(edited), want, file: file, line: line)
        // The same edit in a file with Windows line endings
        let original = note.replacingOccurrences(of: "\n", with: "\r\n")
        let first = NoteSyncRecord(noteID: "1797586500#0", path: NoteFixture.path, writing: NoteDocument(original), todoSections: ["my_todos"],
                                   resolve: NoteFixture.resolve)
        let crlf = NoteFixture.merge(original, NoteFixture.content(), since: first)
        assertSameBytes(crlf.document.text, original, file: file, line: line)
        XCTAssertEqual(NoteFixture.changes(edited.replacingOccurrences(of: "\n", with: "\r\n"), since: crlf.record), want, "CRLF", file: file, line: line)
        // Once taken in, it is not reported again.
        var record = NoteFixture.written().record
        record.accept(NoteDocument(edited), path: NoteFixture.path, resolve: NoteFixture.resolve)
        XCTAssertEqual(NoteFixture.changes(edited, since: record), [], "second scan", file: file, line: line)
    }

    func testAnUntouchedNoteHasNoChanges() { check(note, []) }

    // MARK: To-dos

    func testTickCancelAndOwnMarks() {
        check(note.editing("- [ ] Send", "- [x] Send"), [.todoStatus(offer, .done)])
        check(note.editing("- [ ] Send", "- [X] Send"), [.todoStatus(offer, .done)])
        check(note.editing("- [ ] Send", "- [-] Send"), [.todoStatus(offer, .cancelled)])
        check(note.editing("- [ ] Send", "- [/] Send"), [])
        // The Tasks plugin dates a tick.
        check(note.editing("- [ ] Send Priya the offer 📅 2026-12-24", "- [x] Send Priya the offer 📅 2026-12-24 ✅ 2026-12-23"),
              [.todoStatus(offer, .done)])
    }

    func testATickThatWasTakenInAndThenReopenedReadsAsReopened() {
        var record = NoteFixture.written().record
        record.accept(NoteDocument(note.editing("- [ ] Send", "- [x] Send")), path: NoteFixture.path, resolve: NoteFixture.resolve)
        XCTAssertEqual(NoteFixture.changes(note, since: record), [.todoStatus(offer, .open)])
    }

    func testRewordAndChangeTheDay() {
        check(note.editing("Send Priya the offer", "Send Priya the grün offer"), [.todoText(offer, "Send Priya the grün offer")])
        check(note.editing("📅 2026-12-24", "📅 2026-12-29"), [.todoDue(offer, CalendarDay("2026-12-29"))])
        check(note.editing(" 📅 2026-12-24", ""), [.todoDue(offer, nil)])
        check(note.editing("price sheet", "price sheet 📅 2026-12-30"), [.todoDue(sheet, CalendarDay("2026-12-30"))])
    }

    func testAnAddedCheckboxLineIsANewTodo() {
        let edited = note.editing("sheet ^ob-9t1xqq\n", "sheet ^ob-9t1xqq\n- [ ] Call Bob 📅 2026-12-20\n- [ ] \n")
        XCTAssertEqual(NoteFixture.changes(edited), [.todoAdded(section: "my_todos", TodoLine(text: "Call Bob", due: CalendarDay("2026-12-20")))])

        let bob = TodoID("ob-bobbob")!
        var doc = NoteDocument(edited)
        doc.assignTodoIDs(since: NoteFixture.written().record, resolve: NoteFixture.resolve) { bob }
        assertSameBytes(doc.text, edited.editing("Bob 📅 2026-12-20", "Bob 📅 2026-12-20 ^ob-bobbob"))
        check(doc.text, [.todoAdded(section: "my_todos", TodoLine(text: "Call Bob", due: CalendarDay("2026-12-20"), id: bob))])
    }

    func testACheckboxLineOutsideTodoSectionsIsOnlyText() {
        check(note + "- [ ] my own\n", [])
        check(note.editing("before Christmas.", "before Christmas.\n- [ ] mine"),
              [.sectionEdited(key: "summary", heading: "Summary", body: "Priya wants the offer before Christmas.\n- [ ] mine")])
    }

    func testRemovedTodoLines() {
        check(note.editing("- [ ] Check the price sheet ^ob-9t1xqq\n", ""), [.todoRemoved(sheet)])
        check(note.editing("- [ ] Send Priya the offer 📅 2026-12-24 ^ob-7k3f9a\n- [ ] Check the price sheet ^ob-9t1xqq\n", ""),
              [.todoRemoved(offer), .todoRemoved(sheet)])
        // Moved out of the section, but still in the note until the user deletes it there too
        let line = "- [ ] Check the price sheet ^ob-9t1xqq\n"
        let moved = note.editing(line, "") + "# Today\n" + line
        check(moved, [])
        var record = NoteFixture.written().record
        record.accept(NoteDocument(moved), path: NoteFixture.path, resolve: NoteFixture.resolve)
        XCTAssertEqual(NoteFixture.changes(note.editing(line, ""), since: record), [.todoRemoved(sheet)])
    }

    func testANewTodoRemovedBeforeOpenBeanWroteItStaysOut() {
        let bob = TodoLine(text: "Call Bob", id: TodoID("ob-bobbob")!)
        let added = note.editing("sheet ^ob-9t1xqq\n", "sheet ^ob-9t1xqq\n\(bob)\n")
        let withBob = NoteFixture.content(todos: [
            TodoLine(text: "Send Priya the offer", due: CalendarDay("2026-12-24"), id: offer), TodoLine(text: "Check the price sheet", id: sheet), bob])
        var accepted = NoteFixture.written().record
        accepted.accept(NoteDocument(added), path: NoteFixture.path, resolve: NoteFixture.resolve)
        // Taken in by a scan that wrote nothing, or by a write whose content didn't have it yet
        for record in [accepted, NoteFixture.merge(added, NoteFixture.content()).record] {
            XCTAssertEqual(NoteFixture.changes(note, since: record), [.todoRemoved(bob.id!)])
            let merged = NoteFixture.merge(note, withBob, since: record)
            assertSameBytes(merged.document.text, note)
            // Also after a time in which there was nothing to do
            let none = NoteFixture.merge(note, NoteFixture.content(todos: []), since: merged.record)
            XCTAssertFalse(none.document.text.contains("My to-dos"))
            assertSameBytes(NoteFixture.merge(none.document.text, withBob, since: none.record).document.text, note)
            let onlyBob = NoteFixture.merge(none.document.text, NoteFixture.content(todos: [bob]), since: none.record)
            assertSameBytes(onlyBob.document.text, none.document.text)
        }
    }

    func testCopiesOfOneTodoAreToldApartByWhatTheySay() {
        // The copy in the section is done, the user's own below is still open.
        let open = "- [ ] Check the price sheet ^ob-9t1xqq\n", done = "- [x] Check the price sheet ^ob-9t1xqq\n"
        let below = note.editing(open, done) + "Mine\n" + open
        var record = NoteFixture.written().record
        record.accept(NoteDocument(below), path: NoteFixture.path, resolve: NoteFixture.resolve)
        func changes(_ section: String, above: String = "", below: String = "") -> [NoteChange] {
            NoteFixture.changes(note.editing(open, section).editing("<!-- openbean:links", above + "<!-- openbean:links") + "Mine\n" + below, since: record)
        }
        XCTAssertEqual(changes(done, above: open), [])
        XCTAssertEqual(changes(open, above: done), [], "each line in the other's place")
        XCTAssertEqual(changes(open.editing("the", "Jonas's"), above: done), [.todoText(sheet, "Check Jonas's price sheet")], "and one reworded")
        XCTAssertEqual(changes("", below: open), [])
        XCTAssertEqual(changes(done), [])
        XCTAssertEqual(changes(done, above: done), [.todoStatus(sheet, .done)])
        XCTAssertEqual(changes("", above: done), [.todoStatus(sheet, .done)], "ticked the own copy and deleted the other")
        XCTAssertEqual(changes(open, above: open), [.todoStatus(sheet, .open)])
        XCTAssertEqual(changes(done, above: open, below: done), [], "a third copy that says what another did")
        XCTAssertEqual(changes("", below: open + open), [], "a third copy, and the one in the section deleted")
        XCTAssertEqual(changes(done, above: open, below: open.editing("the", "Jonas's")), [.todoText(sheet, "Check Jonas's price sheet")])
        let unclosed = note.editing(open, done).editing("9t1xqq\n<!-- /openbean -->\n", "9t1xqq\n")
        XCTAssertEqual(NoteFixture.changes(unclosed, since: record), [.sectionUnclosed(key: "my_todos")])

        // Pasted the section's line above the own copy, which has other words, and ticked the own one
        let own = open.editing("the", "Jonas's")
        record.accept(NoteDocument(note + own), path: NoteFixture.path, resolve: NoteFixture.resolve)
        XCTAssertEqual(NoteFixture.changes(note + open + own.editing("[ ]", "[x]"), since: record), [.todoStatus(sheet, .done)])
    }

    func testTheUserDeletedOnlyTheIDOfALine() {
        let edited = note.editing(" ^ob-9t1xqq", "")
        var doc = NoteDocument(edited)
        doc.assignTodoIDs(since: NoteFixture.written().record, resolve: NoteFixture.resolve) { XCTFail("not a new to-do"); return .random() }
        assertSameBytes(doc.text, note)
    }

    func testACopiedLineWithNewTextIsANewTodo() {
        let new = TodoID("ob-newnew")!
        let edited = note.editing("- [ ] Check the price sheet", "- [ ] Send Jonas the offer 📅 2026-12-24 ^ob-7k3f9a\n- [ ] Check the price sheet")
        var doc = NoteDocument(edited)
        doc.assignTodoIDs(since: NoteFixture.written().record, resolve: NoteFixture.resolve) { new }
        XCTAssertEqual(doc.changes(since: NoteFixture.written().record, resolve: NoteFixture.resolve),
                       [.todoAdded(section: "my_todos", TodoLine(text: "Send Jonas the offer", due: CalendarDay("2026-12-24"), id: new))])
    }

    func testANewTodoKeepsItsIDWhenTheWriteFailed() {
        let edited = note.editing("sheet ^ob-9t1xqq\n", "sheet ^ob-9t1xqq\n- [ ] Call Bob\n"), bob = TodoID("ob-bobbob")!
        var record = NoteFixture.written().record, doc = NoteDocument(edited)
        doc.assignTodoIDs(since: record, resolve: NoteFixture.resolve) { bob }
        record.accept(doc, path: NoteFixture.path, resolve: NoteFixture.resolve)

        var again = NoteDocument(edited.editing("- [ ] Call Bob", "- [x] Call Bob"))
        again.assignTodoIDs(since: record, resolve: NoteFixture.resolve) { XCTFail("it has an id"); return .random() }
        XCTAssertEqual(again.changes(since: record, resolve: NoteFixture.resolve), [.todoStatus(bob, .done)])
    }

    // MARK: Sections

    func testEditedSection() {
        // A name the user corrected comes back with the whole text.
        check(note.editing("Priya wants the offer before Christmas.", "Prya wants the offer.\n\n> She was sure 👍"),
              [.sectionEdited(key: "summary", heading: "Summary", body: "Prya wants the offer.\n\n> She was sure 👍")])
        check(note.editing("- [ ] Check", "    - attach the PDF\n- [ ] Check"), [.sectionEdited(
            key: "my_todos", heading: "My to-dos",
            body: "- [ ] Send Priya the offer 📅 2026-12-24 ^ob-7k3f9a\n    - attach the PDF\n- [ ] Check the price sheet ^ob-9t1xqq")])
    }

    func testABlankLineCountsWhereItChangesThePage() {
        func check(_ body: String, _ edited: String, isEdit: Bool, line: UInt = #line) {
            for (content, key) in [(NoteFixture.content(summary: body), "summary"), (NoteFixture.content(), "my_todos")] {
                var content = content
                if key == "my_todos" { content.sections[2].body = body }
                let written = NoteFixture.written(content)
                let changes = NoteFixture.changes(written.document.text.editing(body, edited), since: written.record)
                XCTAssertEqual(changes, isEdit ? [.sectionEdited(key: key, heading: key == "summary" ? "Summary" : "My to-dos", body: edited)] : [], line: line)
            }
        }
        // Text right below a checkbox line is a part of it.
        check("- [ ] Ask ^ob-askask\nThen do this", "- [ ] Ask ^ob-askask\n\nThen do this", isEdit: true)
        check("- [ ] Ask ^ob-askask\n\nThen do this", "- [ ] Ask ^ob-askask\nThen do this", isEdit: true)
        check("One\n\nTwo", "One\nTwo", isEdit: true)
        check("```\n# one\n\ntwo\n```", "```\n# one\ntwo\n```", isEdit: true)
        check("One\n\n    code\n\n    more", "One\n\n    code\n\n\n    more", isEdit: true)

        check("- [ ] Ask ^ob-askask\n\nThen do this", "- [ ] Ask ^ob-askask\n\n\nThen do this", isEdit: false)
        check("One\n### Part\nTwo", "One\n\n### Part\n\nTwo", isEdit: false)
        check("One\n- [ ] Ask ^ob-askask\n- [ ] Tell ^ob-telltl", "One\n\n- [ ] Ask ^ob-askask\n\n- [ ] Tell ^ob-telltl", isEdit: false)

        // The same line without an id is only text in a summary.
        let written = NoteFixture.written(NoteFixture.content(summary: "- [ ] Ask\nThen do this"))
        let edited = written.document.text.editing("Ask\n", "Ask\n\n")
        XCTAssertEqual(NoteFixture.changes(edited, since: written.record), [.sectionEdited(key: "summary", heading: "Summary", body: "- [ ] Ask\n\nThen do this")])
        assertSameBytes(NoteFixture.merge(edited, NoteFixture.content(summary: "New."), since: written.record).document.text, edited)
    }

    func testAWholeTodoLineIsNoEditWhateverStandsAroundIt() {
        let ask = "- [ ] Ask ^ob-askask\n"
        for body in ["One\n\nTwo", "One\nTwo", "Two", "### Part\nTwo", "One\n\n- [ ] Tell ^ob-telltl\n\nTwo"] {
            for how in [ask, "\n" + ask, ask + "\n", "\n" + ask + "\n"] where !body.hasPrefix("One\nTwo") || how == ask {
                let with = body.editing("Two", how + "Two")
                for (from, to, change) in [(body, with, NoteChange.todoAdded(section: "my_todos", TodoLine(parsing: ask)!)),
                                           (with, body, .todoRemoved(TodoID("ob-askask")!))] {
                    var content = NoteFixture.content()
                    content.sections[2].body = from
                    let written = NoteFixture.written(content)
                    XCTAssertEqual(NoteFixture.changes(written.document.text.editing(from, to), since: written.record), [change], "\(from) -> \(to)")
                }
            }
        }
    }

    func testAnEditedSectionIsReportedAgainOnlyWhenItChangesAgain() {
        let first = note.editing("before Christmas", "in January")
        var record = NoteFixture.written().record
        record.accept(NoteDocument(first), path: NoteFixture.path, resolve: NoteFixture.resolve)
        XCTAssertTrue(record.sections["summary"]!.isEdited)
        XCTAssertEqual(NoteFixture.changes(first.editing("January", "March"), since: record),
                       [.sectionEdited(key: "summary", heading: "Summary", body: "Priya wants the offer in March.")])
        // Taking the edit back is a change too, because the library has the edited text.
        XCTAssertEqual(NoteFixture.changes(note, since: record),
                       [.sectionEdited(key: "summary", heading: "Summary", body: "Priya wants the offer before Christmas.")])
    }

    func testWhatIsNoEdit() {
        check(note.editing("Christmas.\n", "Christmas.  \n\n"), [])
        check(note.editing("## Summary\n\n", "## Summary\n"), [])
        check(note.editing("[[Priya Nair]]", "[[Priya N.]]").editing("|Full", ".md|Full"), [])
        check(note.editing("---\n\n<", "---\nMine above\n\n<").editing("<!-- openbean:summary", "Between\n\n<!-- openbean:summary") + "Below", [])
    }

    func testBothUnicodeFormsOfAnUmlautAreTheSame() {
        let composed = NoteFixture.content(summary: "Größe für Jörg 👩‍👩‍👧", todos: [TodoLine(text: "Tür prüfen", id: offer)])
        let written = NoteFixture.written(composed)
        let decomposed = written.document.text.decomposedStringWithCanonicalMapping
        XCTAssertFalse(decomposed.utf8.elementsEqual(written.document.text.utf8))
        XCTAssertEqual(NoteFixture.changes(decomposed, since: written.record, path: NoteFixture.path.decomposedStringWithCanonicalMapping), [])
    }

    func testBothLinkStylesHaveOneFingerprint() {
        func fingerprint(_ s: String) -> SectionFingerprint { SectionFingerprint([s], holdsTodos: false, resolve: NoteFixture.resolve) }
        XCTAssertEqual(fingerprint("See [[Priya Nair|her]]"), fingerprint("See [her](../People/Priya%20Nair.md)"))
        XCTAssertEqual(fingerprint("See [[Priya Nair]]"), fingerprint("See [Priya Nair](../People/Priya%20Nair.md)"))
        XCTAssertNotEqual(fingerprint("See [[Priya Nair|her]]"), fingerprint("See [[2026-12-18|her]]"))
        XCTAssertNotEqual(fingerprint("See [[Priya Nair|her]]"), fingerprint("See [[Priya Nair|them]]"))
        XCTAssertNotEqual(fingerprint("See [her](https://a.example)"), fingerprint("See [her](https://b.example)"))
    }

    func testDeletedSectionAndDeletedMarkers() {
        let summary = "<!-- openbean:summary -->\n## Summary\n\nPriya wants the offer before Christmas.\n<!-- /openbean -->\n"
        check(note.editing(summary, ""), [.sectionRemoved(key: "summary")])
        check(note.editing(summary, "Priya wants the offer before Christmas.\n"), [.sectionRemoved(key: "summary")])
        check(note.editing(summary, String(summary.dropLast(19))), [.sectionUnclosed(key: "summary")])
        let todos = String(note[note.range(of: "<!-- openbean:my_todos")!.lowerBound..<note.range(of: "\n<!-- openbean:transcript")!.lowerBound])
        check(note.editing(todos, ""), [.sectionRemoved(key: "my_todos")])
    }

    // MARK: Properties, tags and paths

    func testTitleAndOtherProperties() {
        check(note.editing("title: Stadtwerke offer", "title: 'Offer: Jörg''s'"), [.titleChanged("Offer: Jörg's")])
        check(note.editing("start: \"10:15\"\n", ""), [.propertyChanged("start", nil)])
        check(note.editing("---\n\n<", "mood: good\n---\n\n<"), [])
    }

    func testTextAboveThePropertiesTurnsThemIntoText() {
        let names = ["date", "openbean_id", "recording_id", "start", "tags", "title"]
        check("Mine\n" + note, names.map { .propertyChanged($0, nil) })
        // Nothing puts a second block on top.
        assertSameBytes(NoteFixture.merge("Mine\n" + note, NoteFixture.content()).document.text, "Mine\n" + note)
    }

    func testThePropertiesObsidianWritesBackAreTheSame() {
        check(note.editing("start: \"10:15\"", "start: 10:15").editing("openbean_id: \"1797586500#0\"", "openbean_id: 1797586500#0"), [])
        check(note.editing("tags:\n  - recording\n  - work", "tags: [recording, \"work\"]"), [])
        check(note.editing("tags:\n  - recording\n  - work", "tags:\n  [recording, work]"), [])
    }

    func testPrivateTag() {
        check(note.editing("  - work\n", "  - work\n  - private\n"), [.privateTagAdded])
        check(note.editing("tags:\n  - recording\n  - work", "tags: recording, work, private"),
              [.propertyChanged("tags", .text("recording, work, private")), .privateTagAdded])
        check(note + "\n#Private\n", [.privateTagAdded])
        check(note.editing("the price sheet ^", "the price sheet #private ^"), [.todoText(sheet, "Check the price sheet #private"), .privateTagAdded])
        check(note + "\n#privateer a#private [x](#private) ##private\n", [])
    }

    func testPrivateIsAnOrdinaryWordOutsideTheTags() {
        var content = NoteFixture.content()
        content.properties.append(NoteProperty("aliases", .list(["Offer"])))
        let written = NoteFixture.written(content)
        XCTAssertEqual(NoteFixture.changes(written.document.text.editing("  - Offer\n", "  - Offer\n  - Private\n"), since: written.record),
                       [.propertyChanged("aliases", .list(["Offer", "Private"]))])
    }

    func testRemovedPrivateTag() {
        let written = NoteFixture.written(NoteFixture.content(tags: ["recording", "private"]))
        let removed = written.document.text.editing("  - private\n", "")
        XCTAssertEqual(NoteFixture.changes(removed, since: written.record), [.privateTagRemoved])
        XCTAssertEqual(NoteFixture.changes(removed + "\n#private\n", since: written.record), [.privateTagAdded])
        XCTAssertEqual(NoteFixture.changes(written.document.text.editing("tags:\n  - recording\n  - private", "tags:\n  [recording, private]"), since: written.record), [])
    }

    func testPropertiesThatCannotBeReadSayNothingAboutTheUser() {
        let written = NoteFixture.written(NoteFixture.content(tags: ["recording", "private"])), text = written.document.text
        for tags in ["tags: &t [recording]", "tags:\n  a: recording"] {
            let broken = text.editing("tags:\n  - recording\n  - private", tags)
            XCTAssertEqual(NoteFixture.changes(broken, since: written.record), [], tags)
            let merged = NoteFixture.merge(broken, NoteFixture.content(tags: ["recording", "private"]), since: written.record)
            assertSameBytes(merged.document.text, broken)
            // The user repairs it.
            XCTAssertEqual(NoteFixture.changes(text, since: merged.record), [], tags)
            XCTAssertEqual(NoteFixture.changes(text.editing("  - private\n", ""), since: merged.record), [.privateTagRemoved], tags)
        }
        // A tag that is there counts, also in a list that can't be read or below text that made the properties text.
        XCTAssertEqual(NoteFixture.changes(note.editing("tags:\n  - recording\n  - work", "tags: &t [recording, private]")), [.privateTagAdded])
        XCTAssertFalse(NoteFixture.changes("Mine\n" + text, since: written.record).contains(.privateTagRemoved))
        XCTAssertTrue(NoteFixture.changes("Mine\n" + text.editing("  - private\n", ""), since: written.record).contains(.privateTagRemoved))
    }

    func testOpenBeanWritesNoTagInText() {
        let id = TodoID("ob-abc123")!, todo = TodoLine(text: "Explain #private", id: id)
        let summary = "#Private notes use #private.\n- [ ] #private\n[[Plan #private|the #private plan]] a#private"
        var content = NoteFixture.content(summary: summary, todos: [todo])
        content.sections[1].heading = "On #private"
        let written = NoteFixture.written(content), text = written.document.text
        XCTAssertTrue(text.contains("\n## On \\#private\n\n\\#Private notes use \\#private.\n- [ ] \\#private\n[[Plan #private|the #private plan]] a#private\n"), text)
        XCTAssertTrue(text.contains("\n- [ ] Explain \\#private ^ob-abc123\n"), text)
        XCTAssertTrue(content.sections[1].description.contains("\n\\#Private notes use \\#private.\n"))

        // The library gets its own words back, and only what the user types is a tag.
        func edited(_ body: String) -> NoteChange { .sectionEdited(key: "summary", heading: "On #private", body: body) }
        XCTAssertEqual(NoteFixture.changes(text.editing("a#private\n", "a#private!\n"), since: written.record), [edited(summary + "!")])
        XCTAssertEqual(NoteFixture.changes(text.editing("[ ] Explain", "[x] Explain"), since: written.record), [.todoStatus(id, .done)])
        XCTAssertEqual(NoteFixture.changes(text.editing("Explain", "Explain it"), since: written.record), [.todoText(id, "Explain it #private")])
        XCTAssertEqual(NoteFixture.changes(text.editing("Explain \\#", "Explain #"), since: written.record), [.privateTagAdded])
        XCTAssertEqual(NoteFixture.changes(text + "\n#private\n", since: written.record), [.privateTagAdded])
        XCTAssertEqual(NoteFixture.changes(text + "\n\\#private \\\\\\#private\n", since: written.record), [])
        XCTAssertEqual(NoteFixture.changes(text + "\n\\\\#private\n", since: written.record), [.privateTagAdded])
    }

    func testTheUsersTagOutlivesOpenBeansWords() {
        let written = NoteFixture.written(NoteFixture.content(summary: "Example\n#private")), text = written.document.text
        let start = text.range(of: "<!-- openbean:summary -->")!, end = text.range(of: "<!-- /openbean -->\n", range: start.upperBound..<text.endIndex)!
        let section = String(text[start.lowerBound..<end.upperBound])
        // A tag that reads like OpenBean's line, also in a section with the same markers
        for own in ["#private\n", section.editing("Example", "Mine").editing("\\#", "#")] {
            let both = text + own
            XCTAssertEqual(NoteFixture.changes(both, since: written.record), [.privateTagAdded])
            var accepted = written.record
            accepted.accept(NoteDocument(both), path: NoteFixture.path, resolve: NoteFixture.resolve)
            let merged = NoteFixture.merge(both, NoteFixture.content(summary: "Example\n#private"), since: written.record)
            assertSameBytes(merged.document.text, both)
            for record in [accepted, merged.record] {
                XCTAssertFalse(NoteFixture.changes(both.editing(section, ""), since: record).contains(.privateTagRemoved), own)
                XCTAssertEqual(NoteFixture.changes(text, since: record), [.privateTagRemoved], own)
            }
        }
    }

    func testATodoLineKeepsTheUsersTag() {
        let id = TodoID("ob-abc123")!
        func content(_ text: String, _ status: TodoStatus = .open) -> NoteContent { NoteFixture.content(todos: [TodoLine(text: text, status: status, id: id)]) }
        let written = NoteFixture.written(content("Explain")), tagged = written.document.text.editing("[ ] Explain", "[/] Explain #private")
        XCTAssertEqual(NoteFixture.changes(tagged, since: written.record), [.todoText(id, "Explain #private"), .privateTagAdded])
        let merged = NoteFixture.merge(tagged, content("Explain #private"), since: written.record)
        assertSameBytes(merged.document.text, tagged)
        XCTAssertEqual(NoteFixture.changes(tagged.editing("Explain #private", "Explain"), since: merged.record), [.todoText(id, "Explain"), .privateTagRemoved])

        // It stays when the library rewords the to-do or ticks it. Only new words without it take it away, which is no change by the user.
        let ticked = NoteFixture.merge(tagged, content("Explain all #private", .done), since: merged.record)
        XCTAssertTrue(ticked.document.text.contains("\n- [x] Explain all #private ^ob-abc123\n"), ticked.document.text)
        let gone = NoteFixture.merge(ticked.document.text, content("Explain all", .done), since: ticked.record)
        XCTAssertFalse(gone.document.text.contains("#private"))
        XCTAssertEqual(NoteFixture.changes(gone.document.text, since: gone.record), [])
    }

    func testATodoLineKeepsOnlyTheUsersOwnTag() {
        let id = TodoID("ob-abc123")!, todo = TodoLine(text: "Explain #private and #private", id: id)
        let written = NoteFixture.written(NoteFixture.content(todos: [todo]))
        let tagged = written.document.text.editing("and \\#private", "and #private")
        XCTAssertEqual(NoteFixture.changes(tagged, since: written.record), [.privateTagAdded])
        let merged = NoteFixture.merge(tagged, NoteFixture.content(todos: [todo]), since: written.record)
        assertSameBytes(merged.document.text, tagged)

        // It goes along when the library moves the to-do to another section.
        var moved = NoteFixture.content(todos: [])
        moved.sections.append(.init(key: "other_todos", heading: "Others", body: todo.description, holdsTodos: true))
        let after = NoteFixture.merge(tagged, moved, since: merged.record)
        XCTAssertTrue(after.document.text.contains("\n## Others\n\n- [ ] Explain \\#private and #private ^ob-abc123\n"), after.document.text)
        XCTAssertEqual(NoteFixture.changes(after.document.text, since: after.record), [])
        XCTAssertEqual(NoteFixture.changes(after.document.text.editing("and #private", "and"), since: after.record), [.todoText(id, "Explain #private and"), .privateTagRemoved])
    }

    func testBackslashesBeforeAPrivateTagComeBack() {
        for text in ["#private", "\\#private", "\\\\#private", "\\\\\\#private"] {
            let written = NoteFixture.written(NoteFixture.content(summary: "Say \(text)")), file = written.document.text
            XCTAssertEqual(NoteFixture.changes(file.editing("Say", "Do say"), since: written.record),
                           [.sectionEdited(key: "summary", heading: "Summary", body: "Do say \(text)")])
        }
    }

    func testATagInTheLabelOfALink() {
        let one = note + "\n[Plan #private](Plan.md)\n", other = note + "\n[Plan #private](<Plan.md>)\n"
        for text in [one, other] {
            XCTAssertEqual(NoteFixture.changes(text), [.privateTagAdded])
            let merged = NoteFixture.merge(text, NoteFixture.content())
            for text in [one, other] { XCTAssertEqual(NoteFixture.changes(text, since: merged.record), []) }
        }
        XCTAssertEqual(NoteFixture.changes(note + "\n[Plan](<Plan #private.md>)\n"), [])
    }

    func testAHardLineBreakIsAnEdit() {
        let content = NoteFixture.content(summary: "Before\nAfter\n\nLast"), written = NoteFixture.written(content), text = written.document.text
        let broken = text.editing("Before\n", "Before  \n")
        XCTAssertEqual(NoteFixture.changes(broken, since: written.record), [.sectionEdited(key: "summary", heading: "Summary", body: "Before  \nAfter\n\nLast")])
        let merged = NoteFixture.merge(broken, NoteFixture.content(summary: "Newer"), since: written.record)
        assertSameBytes(merged.document.text, broken)
        XCTAssertEqual(merged.newerSections, ["summary"])
        // Also after a to-do, whose text may go on in the next line
        let continued = text.editing("^ob-7k3f9a\n", "^ob-7k3f9a\n  Ask for Pat\n")
        let accepted = NoteFixture.merge(continued, content, since: written.record)
        let changed = continued.editing("^ob-7k3f9a\n", "^ob-7k3f9a  \n")
        XCTAssertFalse(NoteFixture.changes(changed, since: accepted.record).isEmpty)
        assertSameBytes(NoteFixture.merge(changed, content, since: accepted.record).document.text, changed)

        // A new to-do gets its id in front of the spaces.
        let bob = text.editing("^ob-7k3f9a\n", "^ob-7k3f9a\n- [ ] Call Bob  \n  about Pat\n")
        var doc = NoteDocument(bob)
        doc.assignTodoIDs(since: written.record, resolve: NoteFixture.resolve) { TodoID("ob-bobbob")! }
        assertSameBytes(doc.text, bob.editing("Call Bob  \n", "Call Bob ^ob-bobbob  \n"))

        // Spaces that break nothing
        for (from, to) in [("Before\n", "Before \n"), ("After\n", "After  \n"), ("Last\n", "Last  \n"), ("## Summary\n", "## Summary  \n")] {
            XCTAssertEqual(NoteFixture.changes(text.editing(from, to), since: written.record), [], to)
        }
    }

    func testRenamedAndMovedFile() {
        XCTAssertEqual(NoteFixture.changes(note, path: "Work/Offer.md"), [.renamed(from: "2026-12-18 1015 Stadtwerke offer", to: "Offer")])
        XCTAssertEqual(NoteFixture.changes(note, path: "Personal/2026-12-18 1015 Stadtwerke offer.md"), [.moved(from: "Work", to: "Personal")])
        XCTAssertEqual(NoteFixture.changes(note, path: "My/Own/Offer.md"),
                       [.renamed(from: "2026-12-18 1015 Stadtwerke offer", to: "Offer"), .moved(from: "Work", to: "My/Own")])
    }

    func testTheRecordSurvivesStorage() throws {
        let record = NoteFixture.written().record
        XCTAssertEqual(try JSONDecoder().decode(NoteSyncRecord.self, from: JSONEncoder().encode(record)), record)
    }
}
