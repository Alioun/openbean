// SPDX-License-Identifier: Apache-2.0

import XCTest
@testable import OpenBeanLibrary

final class NotePropertiesTests: XCTestCase {
    private func read(_ yaml: String) -> PropertyValue? { NoteDocument("---\n\(yaml)\n---\n").property("p") }

    func testValuesReadAsText() {
        let texts: [(String, String)] = [
            ("p: 10:15", "10:15"), ("p: 0123", "0123"), ("p: yes", "yes"), ("p: 1797586500#0", "1797586500#0"), ("p:", ""),
            ("p: plain text  # a note", "plain text"), ("p: Offer: part two", "Offer: part two"), ("p:   spaced   ", "spaced"),
            (#"p: "a \"b\" \\ \u00fc \U0001F600 \ud83d\ude00" # c"#, "a \"b\" \\ ü 😀 😀"), ("p: 'it''s # fine'", "it's # fine"),
            ("\"p\": quoted key", "quoted key"), ("p: long\n  title\n\n  goes on", "long title\ngoes on"), ("p:\n  below", "below"),
        ]
        for (yaml, want) in texts { XCTAssertEqual(read(yaml), .text(want), yaml) }
        let lists: [(String, [String])] = [
            ("p: []", []), ("p: [a, 'b, c', \"d]\", 10:15,]", ["a", "b, c", "d]", "10:15"]), ("p: [a,\n  b c\n  ]", ["a", "b c"]), ("p:\n  [a, b]", ["a", "b"]), ("p:\n  [a,\n\n  \"b\n  c\"]", ["a", "b c"]),
            ("p:\n  - a\n  # why\n  - 10:15\n\n  - \"x: y\"", ["a", "10:15", "x: y"]), ("p:\n- a\n- b", ["a", "b"]),
        ]
        for (yaml, want) in lists { XCTAssertEqual(read(yaml), .list(want), yaml) }
    }

    func testValuesItCannotReadStayAsTheyAre() {
        for yaml in ["p:\n  a: 1\n  b:\n    - c", "p: {a: 1}", "p: |\n  text\n  more", "p: [a, [b]]", "p: &x y", "p: \"open", "p:\n  - a: 1"] {
            XCTAssertNil(read(yaml), yaml)
            let file = "---\n\(yaml)\nq: old\n---\n"
            let content = NoteContent(properties: [NoteProperty("p", .text("new")), NoteProperty("r", .text("1"))], sections: [])
            assertSameBytes(NoteFixture.written(content, over: file).document.text, "---\n\(yaml)\nq: old\nr: 1\n---\n")
        }
    }

    func testWrittenTextReadsBackAsTheSameText() {
        for s in ["", " a", "a ", "- a", "a: b", "a #b", "a#b", "true", "No", "10:15", "1e3", "0x1F", "0123", "1_000", "-", "~", "#x", "\"q\"", "'",
                  "back\\slash", "line\nbreak", "tab\tx", "[a]", "{a}", "3 things", "2026-12-18 10:15", "Grün 👩‍👩‍👧", "a:", "\u{85}x", "%", "@me", "`x`"] {
            let content = NoteContent(properties: [NoteProperty("p", .text(s)), NoteProperty("l", .list([s, "x"]))], sections: [])
            let doc = NoteDocument(NoteFixture.written(content).document.text)
            XCTAssertEqual(doc.property("p"), .text(s), s)
            XCTAssertEqual(doc.property("l"), .list([s, "x"]), s)
        }
    }

    func testQuotesOnlyWhatOtherReadersWouldChange() {
        let content = NoteContent(properties: ["10:15", "true", "1.0", "1797586500", "2026-12-18", "Plain title"].enumerated()
            .map { NoteProperty("p\($0)", .text($1)) }, sections: [])
        XCTAssertEqual(NoteFixture.written(content).document.text, """
        ---
        p0: "10:15"
        p1: "true"
        p2: "1.0"
        p3: 1797586500
        p4: 2026-12-18
        p5: Plain title
        ---

        """)
    }

    func testSettingAPropertyLeavesEveryOtherLine() {
        // The way Obsidian rewrites properties, plus the user's own
        let file = NoteFixture.text
            .editing("start: \"10:15\"", "start: 10:15").editing("openbean_id: \"1797586500#0\"", "openbean_id: 1797586500#0")
            .editing("title: Stadtwerke offer", "# mine\ntitle: Stadtwerke offer  # keep\nmood:   'good'\nnested:\n  a: [1,  2]\n")
            .editing("  - work\n", "  - work # really\n  - 'mine'\n")
        XCTAssertEqual(NoteFixture.changes(file), [.propertyChanged("tags", .list(["recording", "work", "mine"]))])
        let merged = NoteFixture.merge(file, NoteFixture.content(title: "New: title", tags: ["recording", "personal"]))
        assertSameBytes(merged.document.text, file.editing("title: Stadtwerke offer  # keep", "title: \"New: title\"  # keep")
            .editing("  - work # really\n  - 'mine'\n", "  - 'mine'\n  - personal\n"))
    }

    func testANewValueKeepsTheCommentsOfTheOldOne() {
        let cases = [
            ("p: [a, b]  # keep", "p:  # keep\n  - b\n  - c"), ("p: # keep\n  [a,\n  # why\n  b]", "p: # keep\n  # why\n  - b\n  - c"),
            ("p: [a,\n  b] # keep", "p: # keep\n  - b\n  - c"), ("p: # keep\n  - a # gone\n  # why\n  - b", "p: # keep\n  # why\n  - b\n  - c"),
        ]
        for (yaml, want) in cases {
            // OpenBean's own list, which the user then wrote in another way
            let written = NoteFixture.written(NoteContent(properties: [NoteProperty("p", .list(["a", "b"]))], sections: []))
            let next = NoteContent(properties: [NoteProperty("p", .list(["b", "c"]))], sections: [])
            let merged = NoteFixture.merge("---\n\(yaml)\n---\n", next, since: written.record)
            assertSameBytes(merged.document.text, "---\n\(want)\n---\n", yaml)
            assertSameBytes(NoteFixture.merge("---\n\(yaml)\n---\n", NoteContent(properties: [NoteProperty("p", .list([]))], sections: []),
                                              since: written.record).document.text.components(separatedBy: "\n")[1], yaml.contains("  # keep") ? "p: []  # keep" : "p: [] # keep")
        }
        let empty = NoteFixture.written(NoteContent(properties: [NoteProperty("title", .text(""))], sections: []))
        let titled = NoteFixture.merge("---\ntitle: # keep\n---\n", NoteContent(properties: [NoteProperty("title", .text("New"))], sections: []), since: empty.record)
        assertSameBytes(titled.document.text, "---\ntitle: New # keep\n---\n")
    }

    func testAPropertyTheUserChangedOrDeletedStaysThatWay() {
        let file = NoteFixture.text.editing("start: \"10:15\"\n", "start: 10:20\n").editing("date: 2026-12-18\n", "").editing("  - work\n", "")
        let merged = NoteFixture.merge(file, NoteFixture.content(summary: "New."))
        XCTAssertEqual(merged.document.property("start"), .text("10:20"))
        XCTAssertNil(merged.document.property("date"))
        XCTAssertEqual(merged.document.property("tags"), .list(["recording"]))
        let again = NoteFixture.merge(merged.document.text, NoteFixture.content(summary: "Newer."), since: merged.record)
        XCTAssertEqual(again.document.property("start"), .text("10:20"))
        XCTAssertNil(again.document.property("date"))
        XCTAssertEqual(again.document.property("tags"), .list(["recording"]))
        // A later run has another value, or first the user's and then another.
        for starts in [["10:17"], ["10:20", "10:17"]] {
            var last = merged
            for start in starts { last = NoteFixture.merge(last.document.text, NoteFixture.content(start: start), since: last.record) }
            XCTAssertEqual(last.document.property("start"), .text("10:20"), "\(starts)")
        }
        // A run without the property doesn't make OpenBean forget that the user deleted it.
        var without = NoteFixture.content()
        without.properties.removeAll { $0.name == "date" }
        let gone = NoteFixture.merge(merged.document.text, without, since: merged.record)
        XCTAssertNil(NoteFixture.merge(gone.document.text, NoteFixture.content(), since: gone.record).document.property("date"))
    }

    func testALaterTitleFromTheLibraryReplacesTheUsersTitle() {
        let file = NoteFixture.text.editing("title: Stadtwerke offer", "title: Mine")
        var record = NoteFixture.written().record
        record.accept(NoteDocument(file), path: NoteFixture.path, resolve: NoteFixture.resolve)
        // Renamed in the app, also back to the first title
        for title in ["Newer", "Stadtwerke offer"] {
            let merged = NoteFixture.merge(file, NoteFixture.content(title: title), since: record)
            XCTAssertEqual(merged.document.property("title"), .text(title))
            XCTAssertEqual(NoteFixture.merge(merged.document.text, NoteFixture.content(title: "Last"), since: merged.record).document.property("title"), .text("Last"))
        }
        // A title the library can't take in stays.
        let cleared = NoteFixture.text.editing("title: Stadtwerke offer", "title:")
        assertSameBytes(NoteFixture.merge(cleared, NoteFixture.content(title: "Newer")).document.text, cleared)
        // OpenBean's own title doesn't take the user's with it.
        var untitled = NoteFixture.content()
        untitled.properties.removeFirst()
        XCTAssertEqual(NoteFixture.merge(file, untitled, since: record).document.property("title"), .text("Mine"))
    }

    func testOpenBeanOwnsOnlyTheListItemsItAdded() {
        let file = NoteFixture.text.editing("  - work\n", "  - work\n  - hobby\n")
        let offered = NoteFixture.merge(file, NoteFixture.content(tags: ["recording", "work", "hobby"]))
        assertSameBytes(offered.document.text, file)
        let dropped = NoteFixture.merge(file, NoteFixture.content(tags: ["recording"]), since: offered.record)
        XCTAssertEqual(dropped.document.property("tags"), .list(["recording", "hobby"]))
        // The user takes it out while the content still has it.
        let out = NoteFixture.merge(NoteFixture.text, NoteFixture.content(tags: ["recording", "work", "hobby"]), since: offered.record)
        assertSameBytes(out.document.text, NoteFixture.text)
        assertSameBytes(NoteFixture.merge(NoteFixture.text, NoteFixture.content(tags: ["recording", "work", "hobby"]), since: out.record).document.text, NoteFixture.text)
        // The same for a property with one value
        let mine = NoteFixture.text.editing("---\n\n<", "place: Berlin\n---\n\n<")
        var content = NoteFixture.content()
        content.properties.append(NoteProperty("place", .text("Berlin")))
        let same = NoteFixture.merge(mine, content)
        content.properties[content.properties.count - 1].value = .text("Hamburg")
        assertSameBytes(NoteFixture.merge(mine, content, since: same.record).document.text, mine)
        assertSameBytes(NoteFixture.merge(mine, NoteFixture.content(), since: same.record).document.text, mine)
    }

    func testATagKeepsTheUsersLineAndSpelling() {
        let tags = NoteFixture.text.editing("  - work\n", "  - \"#travel\" # client visit\n  - work\n")
        for wanted in [["recording", "work", "call"], ["recording", "travel", "work", "#call"]] {
            let merged = NoteFixture.merge(tags, NoteFixture.content(tags: wanted))
            assertSameBytes(merged.document.text, tags.editing("  - work\n", "  - work\n  - call\n"))
            assertSameBytes(NoteFixture.merge(merged.document.text, NoteFixture.content(tags: wanted), since: merged.record).document.text, merged.document.text)
            assertSameBytes(NoteFixture.merge(merged.document.text, NoteFixture.content(tags: ["call"]), since: merged.record).document.text,
                            tags.editing("  - recording\n", "").editing("  - work\n", "  - call\n"))
            var without = NoteFixture.content()
            without.properties.removeAll { $0.name == "tags" }
            assertSameBytes(NoteFixture.merge(merged.document.text, without, since: merged.record).document.text,
                            tags.editing("  - recording\n", "").editing("  - work\n", ""))
        }
        // Another spelling of OpenBean's own tag is no change, and a tag the user repeats is theirs.
        XCTAssertEqual(NoteFixture.changes(NoteFixture.text.editing("  - work\n", "  - \"#work\"\n")), [])
        XCTAssertEqual(NoteFixture.changes(NoteFixture.text.editing("  - work\n", "  - work\n  - \"#private\"\n")), [.privateTagAdded])
        let twice = NoteFixture.text.editing("  - work\n", "  - work\n  - \"#work\" # client\n")
        assertSameBytes(NoteFixture.merge(twice, NoteFixture.content(tags: ["recording"])).document.text, twice)
    }

    func testAPropertyThatIsNoLongerWantedGoesUnlessTheUserChangedIt() {
        var content = NoteFixture.content()
        content.properties.removeAll { ["start", "tags"].contains($0.name) }
        let clean = NoteFixture.merge(NoteFixture.text, content).document
        XCTAssertNil(clean.property("start"))
        XCTAssertNil(clean.property("tags"))
        let edited = NoteFixture.merge(NoteFixture.text.editing("10:15\"\n", "10:20\"\n").editing("  - work\n", "  - work\n  - mine\n"), content).document
        XCTAssertEqual(edited.property("start"), .text("10:20"))
        XCTAssertEqual(edited.property("tags"), .list(["mine"]))
    }

    func testAFileWithoutPropertiesGetsThemAboveItsText() {
        let content = NoteContent(properties: [NoteProperty("openbean_id", .text("x"))], sections: [])
        assertSameBytes(NoteFixture.written(content, over: "\u{FEFF}Mine\r\n").document.text, "\u{FEFF}---\r\nopenbean_id: x\r\n---\r\n\r\nMine\r\n")
    }
}

extension NoteFixture {
    /// Writes into a file OpenBean has no record of
    static func written(_ content: NoteContent, over file: String) -> NoteMerge {
        merge(file, content, since: NoteSyncRecord(noteID: "n", path: path))
    }
}
