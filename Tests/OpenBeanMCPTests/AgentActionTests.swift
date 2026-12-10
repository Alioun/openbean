// SPDX-License-Identifier: Apache-2.0

import OpenBeanLibrary
@testable import OpenBeanMCP
import XCTest

/// agent 当大模型：needs_summary 找活、save_summary 写回、sync_recorder 请 App 同步。
/// 设置关着时写的工具回工具错误；App 没在运行时摘要照样写下，只是说下次启动才显示
final class AgentActionTests: XCTestCase {
    private var fx: Fixture!
    private var allowed = true
    private var running = true
    private var delivered: [URL] = []
    private var server: MCPServer!

    override func setUpWithError() throws {
        fx = try Fixture()
        let tools = LibraryTools(location: LibraryLocation(folder: fx.folder, flavor: .dev), timeZone: Fixture.tz, now: { Fixture.now },
                                 agentActionsAllowed: { [unowned self] in self.allowed },
                                 deliver: { [unowned self] url in
                                     guard self.running else { return .notRunning }
                                     self.delivered.append(url)
                                     return .delivered
                                 })
        server = MCPServer(tools: tools, version: "0.0-test")
        _ = server.handle(message: ["jsonrpc": "2.0", "id": 0, "method": "initialize",
                                    "params": ["protocolVersion": "2025-11-25", "capabilities": [:],
                                               "clientInfo": ["name": "claude-code", "version": "2"]]])
    }

    override func tearDown() { fx.remove() }

    private func call(_ name: String, _ args: [String: JSON] = [:]) throws -> (text: String, structured: JSON, isError: Bool) {
        let r = try XCTUnwrap(server.handle(message: ["jsonrpc": "2.0", "id": 1, "method": "tools/call",
                                                      "params": ["name": .string(name), "arguments": .object(args)]]))
        let result = try XCTUnwrap(r["result"], r.serialized)
        return (result["content"]?.array?.first?["text"]?.string ?? "", result["structuredContent"] ?? .null, result["isError"]?.bool ?? false)
    }

    private let milk: [String: JSON] = ["id": 1002, "title": "买牛奶", "summary": "提醒自己买牛奶。", "key_points": ["买牛奶"],
                                        "action_items": ["买牛奶"]]

    func testNeedsSummaryListsTranscribedWithoutSummary() throws {
        let r = try call("list_recordings", ["needs_summary": true])
        // 1001 有摘要，1003 还在录音豆上，1004 是语音输入
        XCTAssertEqual(r.structured["recordings"]?.array?.compactMap { $0["id"] }, [1002])
        XCTAssertTrue(r.text.contains("without a summary"), r.text)
        XCTAssertTrue(try call("list_recordings", ["needs_summary": "yes"]).isError)

        _ = try call("save_summary", milk)
        XCTAssertEqual(try call("list_recordings", ["needs_summary": true]).structured["total"], 0)
    }

    func testNeedsSummarySkipsEmptyOrBrokenTranscripts() throws {
        // 列出来的都要能写：空转写、坏掉的转写 save_summary 会拒，这里也不列
        try fx.writeJSON("transcript.json", [Any](), id: 1002)
        XCTAssertEqual(try call("list_recordings", ["needs_summary": true]).structured["total"], 0)
        try fx.write("transcript.json", "{not json", id: 1002)
        XCTAssertEqual(try call("list_recordings", ["needs_summary": true]).structured["total"], 0)
    }

    func testSaveSummaryWritesAndNotifiesTheApp() throws {
        let r = try call("save_summary", milk)
        XCTAssertFalse(r.isError, r.text)
        XCTAssertTrue(r.text.contains("OpenBean picked it up"), r.text)
        XCTAssertEqual(r.structured["app_notified"], true)
        XCTAssertEqual(delivered, [URL(string: "openbean-dev://agent/inbox")!])
        XCTAssertEqual(AgentInbox(library: fx.folder).pendingSummaries(), [1002])

        let s = try XCTUnwrap(RecordingLibrary(folder: fx.folder).summary(1002).value)
        XCTAssertEqual(s.title, "买牛奶")
        XCTAssertEqual(s.actionItems, ["买牛奶"])
        XCTAssertEqual(s.model, "agent: claude-code")
        // 读的工具马上看得到
        XCTAssertEqual(try call("get_recording", ["id": 1002]).structured["summary"]?["model"], "agent: claude-code")
    }

    func testSaveSummaryRefusesOverwriteUnlessReplace() throws {
        var args = milk
        args["id"] = 1001
        let refused = try call("save_summary", args)
        XCTAssertTrue(refused.isError)
        XCTAssertTrue(refused.text.contains("replace: true"), refused.text)
        XCTAssertEqual(RecordingLibrary(folder: fx.folder).summary(1001).value?.title, "周会")

        args["replace"] = true
        args["model"] = "my-model"
        XCTAssertFalse(try call("save_summary", args).isError)
        XCTAssertEqual(RecordingLibrary(folder: fx.folder).summary(1001).value?.model, "my-model")
    }

    func testBadArgumentsAndUnknownRecording() throws {
        XCTAssertTrue(try call("save_summary", ["id": 1002, "title": "x"]).text.contains("summary is required"))
        var bad = milk
        bad["key_points"] = ["ok", 3]
        XCTAssertTrue(try call("save_summary", bad).text.contains("array of strings"))
        bad = milk
        bad["id"] = 1003
        XCTAssertTrue(try call("save_summary", bad).text.contains("no transcript"))
        bad["id"] = 1004  // 语音输入片段
        XCTAssertTrue(try call("save_summary", bad).text.contains("No recording with id 1004"))
        XCTAssertTrue(delivered.isEmpty)
        XCTAssertTrue(AgentInbox(library: fx.folder).pendingSummaries().isEmpty)
    }

    func testAppNotRunning() throws {
        running = false
        let r = try call("save_summary", milk)
        XCTAssertFalse(r.isError)
        XCTAssertTrue(r.text.contains("next time it starts"), r.text)
        XCTAssertNotNil(RecordingLibrary(folder: fx.folder).summary(1002).value)
        // App 下次启动从收件箱接手（填标题、写笔记）
        XCTAssertEqual(AgentInbox(library: fx.folder).pendingSummaries(), [1002])

        let sync = try call("sync_recorder")
        XCTAssertTrue(sync.isError)
        XCTAssertTrue(sync.text.contains("isn't running"), sync.text)
    }

    func testSync() throws {
        let r = try call("sync_recorder")
        XCTAssertFalse(r.isError, r.text)
        XCTAssertEqual(delivered, [URL(string: "openbean-dev://sync")!])
    }

    func testTurnedOff() throws {
        allowed = false
        for (name, args) in [("save_summary", milk), ("sync_recorder", [:])] {
            let r = try call(name, args)
            XCTAssertTrue(r.isError, name)
            XCTAssertTrue(r.text.contains("Let agents save summaries and start a sync"), r.text)
        }
        XCTAssertNil(RecordingLibrary(folder: fx.folder).summary(1002).value)
        XCTAssertTrue(delivered.isEmpty)
        // 读照常
        XCTAssertFalse(try call("list_recordings", ["needs_summary": true]).isError)
    }
}
