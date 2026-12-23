// SPDX-License-Identifier: Apache-2.0

import XCTest
@testable import OpenBeanLibrary

/// A made-up conversation note with every kind of section
enum NoteFixture {
    static let path = "Work/2026-12-18 1015 Stadtwerke offer.md"
    static let offer = TodoID("ob-7k3f9a")!
    static let sheet = TodoID("ob-9t1xqq")!

    static let text = """
    ---
    title: Stadtwerke offer
    date: 2026-12-18
    start: "10:15"
    recording_id: 1797586500
    openbean_id: "1797586500#0"
    tags:
      - recording
      - work
    ---

    <!-- openbean:links -->
    [Open in OpenBean](openbean://open/1797586500) · [[2026-12-18|Diary 2026-12-18]] · [[Priya Nair]]
    <!-- /openbean -->

    <!-- openbean:summary -->
    ## Summary

    Priya wants the offer before Christmas.
    <!-- /openbean -->

    <!-- openbean:my_todos -->
    ## My to-dos

    - [ ] Send Priya the offer 📅 2026-12-24 ^ob-7k3f9a
    - [ ] Check the price sheet ^ob-9t1xqq
    <!-- /openbean -->

    <!-- openbean:transcript -->
    ## Transcript

    [[2026-12-18 1015 Stadtwerke offer (transcript)|Full transcript]]
    <!-- /openbean -->

    """

    static func content(
        title: String = "Stadtwerke offer",
        start: String = "10:15",
        tags: [String] = ["recording", "work"],
        links: String = "[Open in OpenBean](openbean://open/1797586500) · [[2026-12-18|Diary 2026-12-18]] · [[Priya Nair]]",
        summary: String = "Priya wants the offer before Christmas.",
        todos: [TodoLine] = [
            TodoLine(text: "Send Priya the offer", due: CalendarDay("2026-12-24"), id: offer),
            TodoLine(text: "Check the price sheet", id: sheet),
        ]
    ) -> NoteContent {
        NoteContent(
            properties: [
                NoteProperty("title", .text(title)), NoteProperty("date", .text("2026-12-18")), NoteProperty("start", .text(start)),
                NoteProperty("recording_id", .text("1797586500")), NoteProperty("openbean_id", .text("1797586500#0")),
                NoteProperty("tags", .list(tags)),
            ],
            sections: [
                .init(key: "links", body: links),
                .init(key: "summary", heading: "Summary", body: summary),
                .init(key: "my_todos", heading: "My to-dos", body: todos.map(\.description).joined(separator: "\n"), holdsTodos: true),
                .init(key: "transcript", heading: "Transcript",
                      body: "[[2026-12-18 1015 Stadtwerke offer (transcript)|Full transcript]]"),
            ])
    }

    static let ids = [
        "2026-12-18": "day:2026-12-18", "Priya Nair": "person:1", "Priya N.": "person:1",
        "2026-12-18 1015 Stadtwerke offer": "1797586500#0", "2026-12-18 1015 Stadtwerke offer (transcript)": "1797586500#0/transcript",
    ]

    static func resolve(_ link: NoteLink) -> String? { ids[NoteLink.stem(link.target)] }

    static func written(_ content: NoteContent = content()) -> NoteMerge {
        NoteDocument("").merged(with: content, since: NoteSyncRecord(noteID: "1797586500#0", path: path), path: path, resolve: resolve)
    }

    /// What the user changed when the file now reads `edited`
    static func changes(_ edited: String, since record: NoteSyncRecord = written().record, path: String? = nil) -> [NoteChange] {
        NoteDocument(edited).changes(since: record, path: path, resolve: resolve)
    }

    static func merge(_ edited: String, _ content: NoteContent, since record: NoteSyncRecord = written().record,
                      replacing: Set<String> = []) -> NoteMerge {
        NoteDocument(edited).merged(with: content, since: record, path: path, replacing: replacing, resolve: resolve)
    }
}

extension String {
    /// Replaces text that must be there, so a test can't pass because its edit did nothing.
    func editing(_ old: String, _ new: String, file: StaticString = #filePath, line: UInt = #line) -> String {
        XCTAssertTrue(contains(old), "nothing to edit: \(old)", file: file, line: line)
        return replacingOccurrences(of: old, with: new)
    }
}

/// `==` on String treats both Unicode forms of an umlaut as equal. A file must keep its bytes.
func assertSameBytes(_ a: String, _ b: String, _ message: String = "", file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertTrue(a.utf8.elementsEqual(b.utf8), "\(message)\n--- got\n\(a)\n--- want\n\(b)", file: file, line: line)
}
