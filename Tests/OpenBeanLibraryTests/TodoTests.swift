// SPDX-License-Identifier: Apache-2.0

import XCTest
@testable import OpenBeanLibrary

final class TodoTests: XCTestCase {
    func testTodoIDAcceptsOnlyWhatMarkdownCanCarry() {
        XCTAssertEqual(TodoID("ob-7k3f9a")?.rawValue, "ob-7k3f9a")
        for bad in ["", "ob-", "7k3f9a", "ob-7k3f9", "ob-7k3f9ab", "ob-7K3F9A", "ob-7k 3f9", "ob-7k3fä", "^ob-7k3f9a", "ob-7k3f9\n"] {
            XCTAssertNil(TodoID(bad), bad)
        }
    }

    func testDueDayRejectsDaysThatDoNotExist() {
        XCTAssertEqual(CalendarDay("2028-02-29")?.description, "2028-02-29")
        for bad in ["2026-02-29", "2026-13-01", "2026-1-01", "26-01-01", "2026-01-01 ", "+026-01-01", "0000-01-01"] {
            XCTAssertNil(CalendarDay(bad), bad)
        }
    }

    func testLaterChangeWinsWhicheverSideMerges() {
        let t = Date(timeIntervalSince1970: 1_797_586_500)
        let open = Stamped(TodoStatus.open, at: t, by: "mac")
        let done = Stamped(TodoStatus.done, at: t.addingTimeInterval(1), by: "iphone")
        XCTAssertEqual(open.merged(with: done), done)
        XCTAssertEqual(done.merged(with: open), done)
        let tie = Stamped(TodoStatus.cancelled, at: t, by: "vault")
        XCTAssertEqual(open.merged(with: tie), tie.merged(with: open))
    }
}
