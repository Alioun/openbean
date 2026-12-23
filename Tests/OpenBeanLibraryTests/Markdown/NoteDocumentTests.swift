// SPDX-License-Identifier: Apache-2.0

import XCTest
@testable import OpenBeanLibrary

final class NoteDocumentTests: XCTestCase {
    func testAnyFileReadsBackToTheSameBytes() {
        let note = NoteFixture.text
        let files = [
            note, "", "\n", "no properties\n", String(note.dropLast()), "\u{FEFF}" + note,
            note.replacingOccurrences(of: "\n", with: "\r\n"),
            "\u{FEFF}" + note.replacingOccurrences(of: "\n", with: "\r\n") + "tail\n mixed\r\n",
            note.editing("<!-- /openbean -->", ""), note.editing("---\n\n", "\n"),
            "<!-- /openbean -->\n<!-- openbean:a -->\n<!-- openbean:b -->\nx\n<!-- /openbean -->\n<!-- /openbean -->",
            "---\ntitle: {a: 1}\n  odd\n- list\n? x\n---\nGr\u{00FC}n, Gru\u{0308}n 👩‍👩‍👧\u{2028}\r\u{0301}\n\u{0301}x\n",
            "---\nprose between two rules\n---\n", "---\ntitle: never closed\n",
        ]
        for file in files { assertSameBytes(NoteDocument(file).text, file) }
    }

    func testBytesThatAreNotTextAreRefused() {
        XCTAssertNil(NoteDocument(utf8: Data([0x61, 0xFF, 0x0A])))
        let withMark = Data([0xEF, 0xBB, 0xBF]) + Data(NoteFixture.text.utf8)
        XCTAssertEqual(NoteDocument(utf8: withMark).map { Data($0.text.utf8) }, withMark)
        XCTAssertEqual(NoteDocument(utf8: withMark)?.property("title"), .text("Stadtwerke offer"))
    }

    func testMissingClosingMarkerLosesOnlyItsOwnSection() {
        let doc = NoteDocument("<!-- openbean:a -->\none\n\n<!-- openbean:b -->\ntwo\n<!-- /openbean -->\n")
        XCTAssertEqual(doc.sections.map(\.key), ["b"])
        XCTAssertEqual(doc.sections[0].content.body, "two")
    }

    func testANoteWithoutPropertiesHasNone() {
        let doc = NoteDocument("# Shopping\n\n- milk\n")
        XCTAssertNil(doc.property("title"))
        XCTAssertTrue(doc.sections.isEmpty)
        XCTAssertNil(NoteDocument("---\nAdd: nothing").property("Add"))
    }

    func testANewNoteLooksLikeThis() {
        assertSameBytes(NoteFixture.written().document.text, NoteFixture.text)
    }

    func testMarkerTextInsideASectionReadsBackAsItWasSaid() {
        let said = """
        [00:12] And then I type
        <!-- openbean:x -->
          <!-- /openbean -->
        \\<!-- openbean:summary -->
        and <!-- openbean:x --> in a line
        """
        let content = NoteContent(sections: [.init(key: "transcript", heading: "Transcript", body: said), .init(key: "after", body: "end")])
        let note = NoteFixture.written(content)
        let read = NoteDocument(note.document.text)
        XCTAssertEqual(read.sections.map(\.key), ["transcript", "after"])
        XCTAssertEqual(read.sections[0].content.body, said)
        XCTAssertEqual(NoteFixture.changes(note.document.text, since: note.record), [])
        assertSameBytes(NoteFixture.merge(note.document.text, content, since: note.record).document.text, note.document.text)
    }

    func testCarriageReturnsInSectionTextDoNotHideAMarker() {
        let note = NoteFixture.written(NoteContent(sections: [.init(key: "a", body: "one\r<!-- /openbean -->\r\ntwo\r")]))
        XCTAssertEqual(NoteDocument(note.document.text).sections.map(\.content.body), ["one\n<!-- /openbean -->\ntwo"])
    }

    // MARK: Links

    func testLinksInBothStyles() {
        let from = "Work/A.md", to = "People/Jörg [x] & Söhne (Köln).md"
        XCTAssertEqual(NoteLink(.wikilink, from: from, to: "Work/2026-12-18.md", label: "Diary | [18]").description, "[[2026-12-18|Diary - (18)]]")
        XCTAssertEqual(NoteLink(.markdown, from: from, to: to, label: "Jörg [x]").description,
                       #"[Jörg \[x\]](../People/J%C3%B6rg%20%5Bx%5D%20%26%20S%C3%B6hne%20%28K%C3%B6ln%29.md)"#)
        XCTAssertEqual(NoteLink(.markdown, from: "A.md", to: "B.md").description, "[B](B.md)")
        XCTAssertEqual(NoteLink(.markdown, from: "a/b/c.md", to: "a/d/e.md").description, "[e](../d/e.md)")
        let read = NoteLink.all(in: "see \(NoteLink(.markdown, from: from, to: to, label: "Jörg [x]")).").first?.link
        XCTAssertEqual(read, NoteLink(.markdown, from: from, to: to, label: "Jörg [x]"))
    }
}
