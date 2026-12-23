// SPDX-License-Identifier: Apache-2.0

import XCTest
@testable import OpenBeanLibrary

final class NoteMergeTests: XCTestCase {
    private let note = NoteFixture.text
    private let newer = NoteFixture.content(summary: "Newer summary.")
    private let summary = "Priya wants the offer before Christmas."

    /// Merges, and checks that doing it again changes nothing and finds no change.
    private func merge(_ edited: String, _ content: NoteContent, since record: NoteSyncRecord = NoteFixture.written().record,
                       file: StaticString = #filePath, line: UInt = #line) -> NoteMerge {
        let once = NoteFixture.merge(edited, content, since: record)
        let twice = NoteFixture.merge(once.document.text, content, since: once.record)
        assertSameBytes(twice.document.text, once.document.text, "second merge", file: file, line: line)
        XCTAssertEqual(twice.record, once.record, file: file, line: line)
        XCTAssertEqual(NoteFixture.changes(once.document.text, since: once.record), [], file: file, line: line)
        return once
    }

    func testAnUntouchedSectionUpdatesAndTheUsersTextStays() {
        let edited = "\u{FEFF}" + note.editing("---\n\n<", "---\nMy intro\n\n<").editing("\n<!-- openbean:summary", "Mine, close by\n\n\n<!-- openbean:summary") + "No line ending"
        assertSameBytes(merge(edited, newer).document.text, edited.editing(summary, "Newer summary."))
        let crlf = edited.replacingOccurrences(of: "\n", with: "\r\n")
        assertSameBytes(merge(crlf, newer).document.text, crlf.editing(summary, "Newer summary."))
    }

    func testNothingIsWrittenWhenNothingChanged() {
        for edited in [note, note.editing("Christmas.\n", "Christmas.  \n\n"), note.editing("- [ ] Send", "- [/] Send")] {
            assertSameBytes(merge(edited, NoteFixture.content()).document.text, edited)
        }
    }

    func testAnEditedSectionStaysAndNewerTextIsNamed() {
        let edited = note.editing(summary, summary + " Really?")
        let first = merge(edited, newer)
        assertSameBytes(first.document.text, edited)
        XCTAssertEqual(first.newerSections, ["summary"])
        // Without newer text, and with the user's own version from the library
        XCTAssertEqual(merge(edited, NoteFixture.content()).newerSections, [])
        XCTAssertEqual(merge(edited, NoteFixture.content(summary: summary + " Really?")).newerSections, [])

        let replaced = NoteFixture.merge(edited, newer, since: first.record, replacing: ["summary"])
        assertSameBytes(replaced.document.text, note.editing(summary, "Newer summary."))
        XCTAssertEqual(replaced.newerSections, [])
        assertSameBytes(merge(replaced.document.text, NoteFixture.content(), since: replaced.record).document.text, note)
    }

    func testDeletedAndUnmarkedSectionsNeverComeBackByThemselves() {
        let section = "<!-- openbean:summary -->\n## Summary\n\n\(summary)\n<!-- /openbean -->\n\n"
        for edited in [note.editing(section, ""), note.editing(section, "\(summary)\n\n"),
                       note.editing("\(summary)\n<!-- /openbean -->\n", "\(summary)\n")] {
            let first = merge(edited, newer)
            assertSameBytes(first.document.text, edited)
            assertSameBytes(merge(edited, NoteFixture.content(summary: "Even newer."), since: first.record).document.text, edited)
        }
        let deleted = merge(note.editing(section, ""), newer)
        let restored = NoteFixture.merge(deleted.document.text, newer, since: deleted.record, replacing: ["summary"])
        assertSameBytes(restored.document.text, note.editing(summary, "Newer summary."))
    }

    func testARemovedTodoStaysOutWhileOthersUpdate() {
        let edited = note.editing("- [ ] Check the price sheet ^ob-9t1xqq\n", "")
        let todos = [
            TodoLine(text: "Send Priya the offer", status: .done, due: CalendarDay("2026-12-24"), id: NoteFixture.offer),
            TodoLine(text: "Check the price sheet", id: NoteFixture.sheet), TodoLine(text: "Third", id: TodoID("ob-333333")!),
        ]
        let merged = merge(edited, NoteFixture.content(todos: todos))
        assertSameBytes(merged.document.text, edited.editing("- [ ] Send", "- [x] Send").editing("^ob-7k3f9a\n", "^ob-7k3f9a\n- [ ] Third ^ob-333333\n"))
        // The user puts the line back.
        let back = merged.document.text.editing("- [ ] Third", "- [ ] Check the price sheet ^ob-9t1xqq\n- [ ] Third")
        assertSameBytes(merge(back, NoteFixture.content(todos: todos), since: merged.record).document.text, back)
    }

    func testATodoGoneFromTheWholeNoteStaysOutOfEverySection() {
        let line = "- [ ] Check the price sheet ^ob-9t1xqq\n", offer = TodoLine(text: "Send Priya the offer", due: CalendarDay("2026-12-24"), id: NoteFixture.offer)
        let removed = note.editing(line, "")
        // The library moves it to other people's to-dos.
        var moved = NoteFixture.content(todos: [offer])
        moved.sections.append(.init(key: "other_todos", heading: "Others", body: line + "- [ ] Call back ^ob-333333", holdsTodos: true))
        let others = "\n<!-- openbean:other_todos -->\n## Others\n\n- [ ] Call back ^ob-333333\n<!-- /openbean -->\n"

        var accepted = NoteFixture.written().record
        accepted.accept(NoteDocument(removed), path: NoteFixture.path, resolve: NoteFixture.resolve)
        for record in [NoteFixture.written().record, accepted, merge(removed, NoteFixture.content()).record] {
            let merged = merge(removed, moved, since: record)
            assertSameBytes(merged.document.text, removed + others)
            // Agreeing to write the section again brings it back.
            assertSameBytes(NoteFixture.merge(merged.document.text, moved, since: merged.record, replacing: ["other_todos"]).document.text,
                            removed + others.editing("- [ ] Call", line + "- [ ] Call"))
        }
        // With another copy left, only the place it was taken from goes without it, also once OpenBean drops the other copy.
        let withOwn = merge(removed + "Mine\n" + line, moved)
        XCTAssertEqual(withOwn.document.text.components(separatedBy: line).count, 3)
        let twice = merge(note, both(line, moved))
        let one = merge(twice.document.text.editing("- [ ] Send Priya the offer 📅 2026-12-24 ^ob-7k3f9a\n" + line, "\(offer)\n"), both(line, moved), since: twice.record)
        XCTAssertEqual(one.document.text.components(separatedBy: line).count, 2)
        let none = merge(one.document.text, NoteFixture.content(todos: [offer]), since: one.record)
        XCTAssertFalse(none.document.text.contains(line))
        assertSameBytes(merge(none.document.text, both(line, moved), since: none.record).document.text, one.document.text)
        // Then the user takes the last one out too.
        let last = merge(one.document.text.editing(line, ""), moved, since: one.record)
        XCTAssertFalse(last.document.text.contains(line))
        // The whole section with it
        let section = String(note[note.range(of: "<!-- openbean:my_todos")!.lowerBound..<note.range(of: "<!-- openbean:transcript")!.lowerBound])
        assertSameBytes(merge(note.editing(section, ""), moved).document.text, note.editing(section, "") + others)
    }

    /// `content` with `line` among my to-dos too
    private func both(_ line: String, _ content: NoteContent) -> NoteContent {
        var content = content
        content.sections[2].body += "\n" + line
        return content
    }

    func testMarksAndStampsStayWhileTheStatusIsTheSame() {
        let edited = note.editing("- [ ] Send Priya the offer 📅 2026-12-24", "- [X] Send Priya the offer 📅 2026-12-24 ✅ 2026-12-23").editing("- [ ] Check", "- [/] Check")
        func todos(_ status: TodoStatus) -> [TodoLine] {
            [TodoLine(text: "Send the offer", status: status, due: CalendarDay("2026-12-24"), id: NoteFixture.offer),
             TodoLine(text: "Check the price sheet", id: NoteFixture.sheet)]
        }
        assertSameBytes(merge(edited, NoteFixture.content(todos: todos(.done))).document.text, edited.editing("Send Priya the", "Send the"))
        assertSameBytes(merge(edited, NoteFixture.content(todos: todos(.open))).document.text,
                        note.editing("Send Priya the", "Send the").editing("- [ ] Check", "- [/] Check"))
    }

    func testATodoTheLibraryMovesKeepsWhatTheUserTyped() {
        let edited = note.editing("- [ ] Check the price sheet", "- [/] Check the #private price sheet")
        var moved = NoteFixture.content(todos: [TodoLine(text: "Send Priya the offer", due: CalendarDay("2026-12-24"), id: NoteFixture.offer)])
        moved.sections.append(.init(key: "other_todos", heading: "Others", body: "- [ ] Check the #private price sheet ^ob-9t1xqq", holdsTodos: true))
        let line = "- [/] Check the #private price sheet ^ob-9t1xqq\n"
        let done = merge(edited, moved)
        XCTAssertTrue(done.document.text.hasSuffix("\n## Others\n\n\(line)<!-- /openbean -->\n"), done.document.text)
        XCTAssertEqual(done.document.text.components(separatedBy: line).count, 2)
        // Also when a section the user edited has another copy
        let copied = merge(edited.editing("Christmas.\n", "Christmas.\n- [ ] Check the price sheet ^ob-9t1xqq\n"), moved)
        XCTAssertTrue(copied.document.text.contains(line), copied.document.text)
    }

    func testATodoStaysWhereItIsUntilItsNewSectionCanBeWritten() {
        let bob = "- [ ] Call Bob ^ob-bobbob", line = "- [/] Check the #private price sheet ^ob-9t1xqq\n"
        func content(mine: [TodoLine], others: String) -> NoteContent {
            var content = NoteFixture.content(todos: mine)
            content.sections.append(.init(key: "other_todos", heading: "Others", body: others, holdsTodos: true))
            return content
        }
        let offer = TodoLine(text: "Send Priya the offer", due: CalendarDay("2026-12-24"), id: NoteFixture.offer)
        let first = NoteFixture.written(content(mine: [offer, TodoLine(text: "Check the price sheet", id: NoteFixture.sheet)], others: bob))
        let tagged = first.document.text.editing("- [ ] Check the price sheet", "- [/] Check the #private price sheet")
        let others = bob + "\n- [ ] Check the #private price sheet ^ob-9t1xqq"

        let start = tagged.range(of: "<!-- openbean:other_todos -->")!.lowerBound
        for edited in [tagged.editing("## Others", "## Team"), String(tagged[..<start])] {
            // Also when nothing else is left for the old section
            for mine in [[offer], []] {
                let waiting = merge(edited, content(mine: mine, others: others), since: first.record)
                assertSameBytes(waiting.document.text, mine.isEmpty ? edited.editing("\(offer)\n", "") : edited)

                let replaced = NoteDocument(waiting.document.text)
                    .merged(with: content(mine: mine, others: others), since: waiting.record, path: NoteFixture.path, replacing: ["other_todos"], resolve: NoteFixture.resolve)
                XCTAssertTrue(replaced.document.text.contains("\n## Others\n\n\(bob)\n\(line)<!-- /openbean -->\n"), replaced.document.text)
                XCTAssertEqual(replaced.document.text.components(separatedBy: line).count, 2)
            }
        }
    }

    func testATodoThatMovesBackKeepsWhatTheUserTyped() {
        func content(mine: [TodoLine], others: [TodoLine]) -> NoteContent {
            var content = NoteFixture.content(todos: mine)
            content.sections.append(.init(key: "other_todos", heading: "Others", body: (["Waiting for"] + others.map(\.description)).joined(separator: "\n"), holdsTodos: true))
            return content
        }
        let offer = TodoLine(text: "Send Priya the offer", id: NoteFixture.offer), sheet = TodoLine(text: "Check the price sheet", id: NoteFixture.sheet)
        let tagged = TodoLine(text: "Check the #private price sheet", id: NoteFixture.sheet), line = "- [/] Check the #private price sheet ^ob-9t1xqq\n"
        let first = NoteFixture.written(content(mine: [offer, sheet], others: []))
        // The heading is the user's, so the old copy stays there when the to-do moves away.
        let moved = merge(first.document.text.editing("## My to-dos", "## Mine"), content(mine: [offer], others: [sheet]), since: first.record)
        let edited = moved.document.text.editing("Waiting for\n- [ ] Check the price sheet ^ob-9t1xqq\n", "Waiting for\n" + line)
        assertSameBytes(merge(edited, content(mine: [offer, tagged], others: []), since: moved.record).document.text, edited)

        let restored = merge(edited.editing("## Mine", "## My to-dos"), content(mine: [offer, tagged], others: []), since: moved.record).document.text
        XCTAssertTrue(restored.contains("Send Priya the offer ^ob-7k3f9a\n" + line), restored)
        XCTAssertEqual(restored.components(separatedBy: "^ob-9t1xqq").count, 2, restored)

        // The old copy has marks of its own. The line that moves is the later one, and what only one of them has stays.
        for (status, old, moving, both) in [(TodoStatus.open, "[>] Check the price sheet", "[/] Check the price sheet", "[/] Check the price sheet"),
                                            (.done, "[X] Check the price sheet", "[x] Check the price sheet ✅ 2026-12-23", "[X] Check the price sheet ✅ 2026-12-23")] {
            let sheet = TodoLine(text: sheet.text, status: status, id: sheet.id), mine = first.document.text.editing("## My to-dos", "## Mine").editing("[ ] Check the price sheet", old)
            let moved = merge(mine, content(mine: [offer], others: [sheet]), since: first.record)
            let edited = moved.document.text.editing("Waiting for\n- \(old)", "Waiting for\n- \(moving)").editing("## Mine", "## My to-dos")
            let back = merge(edited, content(mine: [offer, sheet], others: []), since: moved.record).document.text
            XCTAssertTrue(back.contains("^ob-7k3f9a\n- \(both) ^ob-9t1xqq\n"), back)
        }
    }

    func testATodoThatHasToStayKeepsItsPlaceAndGroup() {
        let line = "- [ ] Check the price sheet ^ob-9t1xqq", ask = "- [ ] Ask Kim ^ob-askkim", bob = "### [[Bob]]\n\n- [ ] Call back ^ob-bobbob"
        func content(mine: [TodoLine], waitingFor: String) -> NoteContent {
            var content = NoteFixture.content(todos: mine)
            content.sections.append(.init(key: "waiting", heading: "Waiting for", body: waitingFor, holdsTodos: true))
            return content
        }
        let offer = TodoLine(text: "Send Priya the offer", id: NoteFixture.offer), sheet = TodoLine(text: "Check the price sheet", id: NoteFixture.sheet)
        for (before, after) in [("### [[Alice]]\n\n\(line)\n\n\(bob)", bob), ("\(bob)\n\n### [[Alice]]\n\n\(line)", bob),
                                ("### [[Alice]]\n\n\(line)\n\(ask)\n\n\(bob)", "### [[Alice]]\n\n\(ask)\n\n\(bob)"), (line, "Nobody")] {
            let first = NoteFixture.written(content(mine: [offer], waitingFor: before)), edited = first.document.text.editing("## My to-dos", "## Mine")
            let merged = merge(edited, content(mine: [offer, sheet], waitingFor: after), since: first.record).document.text
            assertSameBytes(merged, after == "Nobody" ? edited.editing(line, "Nobody\n" + line) : edited)
        }
        // The user took it out of the section it moves to.
        let first = NoteFixture.written(content(mine: [offer, sheet], waitingFor: "\(line)\n\(ask)"))
        let edited = first.document.text.editing("7k3f9a\n\(line)\n", "7k3f9a\n")
        assertSameBytes(merge(edited, content(mine: [offer, sheet], waitingFor: ask), since: first.record).document.text, edited)
    }

    func testANewTodoLineWaitsUntilTheContentHasIt() {
        let edited = note.editing("sheet ^ob-9t1xqq\n", "sheet ^ob-9t1xqq\n- [ ] Call Bob\n"), bob = TodoID("ob-bobbob")!
        let done = NoteFixture.content().sections[2].body.replacingOccurrences(of: "[ ]", with: "[x]")
        var content = NoteFixture.content()
        content.sections[2].body = done
        // Nobody took the line in, so the section is left alone.
        assertSameBytes(NoteFixture.merge(edited, content).document.text, edited)

        var doc = NoteDocument(edited)
        doc.assignTodoIDs(since: NoteFixture.written().record, resolve: NoteFixture.resolve) { bob }
        content.sections[2].body = done + "\n- [ ] Call Bob ^ob-bobbob"
        assertSameBytes(merge(doc.text, content).document.text, edited.editing("[ ] Send", "[x] Send").editing("[ ] Check", "[x] Check").editing("Call Bob", "Call Bob ^ob-bobbob"))
    }

    func testACopyInAnEditedSectionIsOldAndNotReopened() {
        // The section has the user's own line, so a tick from elsewhere doesn't reach it.
        let edited = note.editing("- [ ] Check", "    - attach the PDF\n- [ ] Check")
        let done = NoteFixture.content(todos: [TodoLine(text: "Send Priya the offer", status: .done, due: CalendarDay("2026-12-24"), id: NoteFixture.offer)])
        let merged = merge(edited, done)
        assertSameBytes(merged.document.text, edited)
        XCTAssertEqual(NoteFixture.changes(edited.editing("[ ] Send", "[x] Send"), since: merged.record), [.todoStatus(NoteFixture.offer, .done)])
    }

    func testANewSectionGoesToItsPlaceAndAnUnwantedOneLeaves() {
        var more = NoteFixture.content()
        more.sections.insert(.init(key: "decisions", heading: "Decisions", body: "- Fixed price"), at: 2)
        more.sections.append(.init(key: "empty", heading: "Empty", body: " \n"))
        let section = "<!-- openbean:decisions -->\n## Decisions\n\n- Fixed price\n<!-- /openbean -->\n"
        let withText = note.editing("Christmas.\n<!-- /openbean -->\n", "Christmas.\n<!-- /openbean -->\nMine\n")
        let added = merge(withText, more)
        assertSameBytes(added.document.text, withText.editing("<!-- /openbean -->\nMine\n", "<!-- /openbean -->\n\n\(section)\nMine\n"))

        let clean = merge(note, more)
        assertSameBytes(clean.document.text, note.editing("<!-- openbean:my_todos", section + "\n<!-- openbean:my_todos"))
        assertSameBytes(merge(clean.document.text, NoteFixture.content(), since: clean.record).document.text, note)
        let edited = clean.document.text.editing("- Fixed price", "- Fixed price, mine")
        assertSameBytes(merge(edited, NoteFixture.content(), since: clean.record).document.text, edited)
    }

    func testTheLastSectionComesAndGoesInAFileWithoutAFinalLineEnding() {
        var short = NoteFixture.content()
        short.sections.removeLast()
        let written = NoteFixture.written(short)
        let cut = String(written.document.text.dropLast())
        assertSameBytes(merge(cut, NoteFixture.content(), since: written.record).document.text, note)
        assertSameBytes(merge(note, short).document.text, written.document.text)
    }

    func testAPastedCopyOfASectionIsTheUsers() {
        let section = "<!-- openbean:summary -->\n## Summary\n\n\(summary)\n<!-- /openbean -->\n"
        let pasted = "<!-- openbean:summary -->\nMy version\n<!-- /openbean -->\n\n<!-- openbean:other -->\nfrom another note\n<!-- /openbean -->\n\n"
        let edited = note.editing(section, pasted + section)
        XCTAssertEqual(NoteFixture.changes(edited), [])
        var content = newer
        content.sections.append(.init(key: "other", body: "generated"))
        assertSameBytes(merge(edited, content).document.text, edited.editing(summary, "Newer summary."))
    }

    func testANoteFromATemplate() {
        // Today's default template, filled in, with markers around the sections
        let content = NoteFixture.content()
        func marked(_ key: String) -> String { content.sections.first { $0.key == key }!.description }
        let file = """
        ---
        title: "Stadtwerke offer"
        created_at: 2026-12-18T10:15:00+01:00
        duration: "27:03"
        source: openbean
        recording_id: 1797586500
        tags: [recording, mine]
        ---

        \(marked("summary"))

        \(marked("my_todos"))

        [Open in OpenBean](openbean://open/1797586500)

        ## Transcript

        [00:00] Hello

        """
        let doc = NoteDocument(file)
        assertSameBytes(doc.text, file)
        XCTAssertEqual(doc.property("created_at"), .text("2026-12-18T10:15:00+01:00"))
        XCTAssertEqual(doc.property("duration"), .text("27:03"))

        let record = NoteSyncRecord(noteID: "1797586500#0", path: NoteFixture.path, writing: doc, todoSections: ["my_todos"], resolve: NoteFixture.resolve)
        var wanted = newer
        wanted.sections = wanted.sections.filter { ["summary", "my_todos"].contains($0.key) }
        assertSameBytes(merge(file, wanted, since: record).document.text, file.editing(summary, "Newer summary.")
            .editing("tags: [recording, mine]\n", "tags:\n  - recording\n  - mine\n  - work\ndate: 2026-12-18\nstart: \"10:15\"\nopenbean_id: \"1797586500#0\"\n"))
    }

    func testTheRecordOfAWriteHoldsUntilTheNextWrite() {
        // Scans that take changes in but write nothing leave an edited section the user's.
        var record = NoteFixture.written().record
        let edited = note.editing(summary, "Mine.")
        for _ in 0..<3 { record.accept(NoteDocument(edited), path: NoteFixture.path, resolve: NoteFixture.resolve) }
        assertSameBytes(merge(edited, newer, since: record).document.text, edited)
    }
}
