// SPDX-License-Identifier: Apache-2.0

import XCTest
@testable import OpenBeanLibrary

final class TodoLineTests: XCTestCase {
    private let id = TodoID("ob-7k3f9a")!

    func testReadsEveryPartOfALine() throws {
        let line = "  * [x] Send [[Priya Nair]] the offer ([[2026-12-17 0930 Weekly#^ob-7k3f9a|mentioned again]]) 📅 2026-12-24 ✅ 2026-12-23 ^ob-7k3f9a"
        let todo = try XCTUnwrap(TodoLine(parsing: line + "  \r\n"))
        XCTAssertEqual(todo.text, "Send [[Priya Nair]] the offer")
        XCTAssertEqual(todo.status, .done)
        XCTAssertEqual(todo.due, CalendarDay("2026-12-24"))
        XCTAssertEqual(todo.id, id)
        XCTAssertEqual(todo.origin?.target, "2026-12-17 0930 Weekly")
        XCTAssertEqual(todo.closedStamp, "✅ 2026-12-23")
        XCTAssertEqual(todo.description, line)
    }

    func testMarks() {
        let marks: [(Character, TodoStatus)] = [(" ", .open), ("x", .done), ("X", .done), ("-", .cancelled), ("/", .open), (">", .open), ("🔥", .open)]
        for (mark, status) in marks {
            let line = "- [\(mark)] Call ^ob-7k3f9a"
            XCTAssertEqual(TodoLine(parsing: line)?.status, status, line)
            XCTAssertEqual(TodoLine(parsing: line)?.description, line)
        }
    }

    func testOtherLinesAreNoTodos() {
        for line in ["", "- item", "- [x](link)", "-[ ] tight", "- [] empty", "- [ab] two", "[ ] bare", "text - [ ] x", "[00:12] - [ ] said"] {
            XCTAssertNil(TodoLine(parsing: line), line)
        }
    }

    func testTextTypedAfterTheIDBelongsToTheText() {
        XCTAssertEqual(TodoLine(parsing: "- [ ] Send it 📅 2026-12-24 ^ob-7k3f9a by noon")?.text, "Send it by noon")
        XCTAssertEqual(TodoLine(parsing: "- [ ] Send it 📅 2026-12-24 ^ob-7k3f9a.")?.text, "Send it.")
        XCTAssertEqual(TodoLine(parsing: "- [ ] Send it 📅 2026-12-24 ^ob-7k3f9a.")?.id, id)
    }

    func testOnlyRealIDsAndDaysCount() {
        for line in ["- [ ] a ^ob-7k3f", "- [ ] a ^ob-7k3f9atoo", "- [ ] a ^mine", "- [ ] a ^ob-7K3F9A", "- [ ] a^ob-7k3f9a"] {
            XCTAssertNil(TodoLine(parsing: line)?.id, line)
            XCTAssertEqual(TodoLine(parsing: line)?.description, line)
        }
        XCTAssertEqual(TodoLine(parsing: "- [ ] Pay 📅 2026-02-30 ^ob-7k3f9a")?.text, "Pay 📅 2026-02-30")
        XCTAssertNil(TodoLine(parsing: "- [ ] Pay 📅 2026-02-30 ^ob-7k3f9a")?.due)
    }

    func testABlockIDTheUserSetStaysAtTheEnd() {
        var todo = TodoLine(parsing: "- [ ] Call Bob ^bob")!
        todo.id = id
        XCTAssertEqual(todo.description, "- [ ] Call Bob ^ob-7k3f9a ^bob")
        XCTAssertEqual(TodoLine(parsing: todo.description)?.id, id)
        XCTAssertEqual(TodoLine(parsing: todo.description)?.text, "Call Bob ^bob")
    }

    func testMentionedAgainLinkInBothStyles() {
        for style in [NoteLink.Style.wikilink, .markdown] {
            let origin = NoteLink(style, from: "Work/b.md", to: "Personal/Tisch (für 2).md", label: "mentioned again")
            let line = TodoLine(text: "Reserve a table", due: CalendarDay("2026-12-19"), id: id, origin: origin).description
            XCTAssertTrue(line.hasSuffix(") 📅 2026-12-19 ^ob-7k3f9a"), line)
            let read = TodoLine(parsing: line)
            XCTAssertEqual(read?.text, "Reserve a table")
            XCTAssertEqual(read?.origin?.target, origin.target)
            XCTAssertEqual(read?.origin?.label, "mentioned again")
        }
        XCTAssertEqual(TodoLine(parsing: "- [ ] See [[Other#^ob-222222]] ^ob-7k3f9a")?.text, "See [[Other#^ob-222222]]")
    }
}
