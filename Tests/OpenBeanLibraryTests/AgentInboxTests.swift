// SPDX-License-Identifier: Apache-2.0

import OpenBeanLibrary
import XCTest

final class AgentInboxTests: XCTestCase {
    func testMarkListAndClear() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("inbox-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let inbox = AgentInbox(library: root)
        XCTAssertEqual(inbox.pendingSummaries(), [])
        try inbox.markSummary(42)
        try inbox.markSummary(7)
        try inbox.markSummary(42)  // 再写一遍还是一条
        try Data().write(to: inbox.folder.appendingPathComponent("summary-x"))  // 认不出的文件不算
        XCTAssertEqual(inbox.pendingSummaries(), [7, 42])
        inbox.clearSummary(7)
        XCTAssertEqual(inbox.pendingSummaries(), [42])
        XCTAssertEqual(AgentInbox.notificationName(bundleID: "dev.openbean.app"), "dev.openbean.app.agent-link")
    }
}
