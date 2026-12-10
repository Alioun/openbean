// SPDX-License-Identifier: Apache-2.0

import OpenBeanLibrary
@testable import OpenBeanMCP
import XCTest

/// agent 当 App 的大模型：next_llm_request 取请求、answer_llm_request 回、write_diary 请 App 写日记；
/// 设置关着时都回工具错误；write_heart_diary 提示词
final class AgentLLMTests: XCTestCase {
    private var fx: Fixture!
    private var allowed = true
    private var delivered: [URL] = []
    private var server: MCPServer!
    private var queue: AgentLLMQueue { AgentLLMQueue(library: fx.folder) }

    override func setUpWithError() throws {
        fx = try Fixture()
        let tools = LibraryTools(location: LibraryLocation(folder: fx.folder, flavor: .dev), timeZone: Fixture.tz, now: { Fixture.now },
                                 agentActionsAllowed: { [unowned self] in self.allowed },
                                 deliver: { [unowned self] url in self.delivered.append(url); return .delivered },
                                 pollInterval: 0.02)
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

    @discardableResult
    private func submit(_ purpose: String, at offset: TimeInterval = 0, schema: String? = #"{"type":"object"}"#) throws -> AgentLLMQueue.Request {
        let r = AgentLLMQueue.Request(createdAt: Fixture.now.addingTimeInterval(offset), expiresAt: Fixture.now.addingTimeInterval(offset + 600),
                                      purpose: purpose, messages: [.init(role: "system", content: "Reply with ONE JSON object."),
                                                                   .init(role: "user", content: "转写：周会")],
                                      responseSchema: schema, maxTokens: 1000, temperature: 0.2)
        try queue.submit(r)
        return r
    }

    func testNextReturnsOldestAndAnswerWritesTheReply() throws {
        let second = try submit("diary 2026-11-12", at: 5)
        let first = try submit("conversation summary 1001#0")
        let next = try call("next_llm_request", ["wait_seconds": 0])
        XCTAssertFalse(next.isError, next.text)
        XCTAssertEqual(next.structured["id"], .string(first.id))
        XCTAssertEqual(next.structured["purpose"], "conversation summary 1001#0")
        XCTAssertEqual(next.structured["more_pending"], 1)
        XCTAssertEqual(next.structured["messages"]?.array?.map { $0["role"] }, ["system", "user"])
        XCTAssertEqual(next.structured["response_schema"]?["type"], "object")
        XCTAssertTrue(next.text.contains("--- user message ---\n转写：周会"), next.text)
        XCTAssertTrue(next.text.contains("answer_llm_request"), next.text)
        XCTAssertTrue(queue.agentAttached(now: Fixture.now), "取请求时更新心跳")

        let ans = try call("answer_llm_request", ["id": .string(first.id), "text": #"{"title":"周会"}"#])
        XCTAssertFalse(ans.isError, ans.text)
        XCTAssertEqual(queue.reply(first.id)?.text, #"{"title":"周会"}"#)
        XCTAssertEqual(queue.reply(first.id)?.model, "agent: claude-code")
        XCTAssertEqual(ans.structured["more_pending"], 1)

        // 回过的不再给，也不能再回
        XCTAssertEqual(try call("next_llm_request", ["wait_seconds": 0]).structured["id"], .string(second.id))
        let again = try call("answer_llm_request", ["id": .string(first.id), "text": "{}"])
        XCTAssertTrue(again.isError)
        XCTAssertTrue(again.text.contains("already been answered"), again.text)

        _ = try call("answer_llm_request", ["id": .string(second.id), "text": "```json\n{\"overview\":\"x\"}\n```", "model": "opus"])
        XCTAssertEqual(queue.reply(second.id)?.model, "opus")
        let none = try call("next_llm_request", ["wait_seconds": 0])
        XCTAssertFalse(none.isError)
        XCTAssertEqual(none.structured["pending"], false)
        XCTAssertTrue(none.text.contains("No requests pending"), none.text)
    }

    func testTwoAgentsGetDifferentRequests() throws {
        let first = try submit("conversation summary 1001#0")
        let second = try submit("diary 2026-11-12", at: 5)
        let tools = LibraryTools(location: LibraryLocation(folder: fx.folder, flavor: .dev), timeZone: Fixture.tz, now: { Fixture.now },
                                 agentActionsAllowed: { true }, pollInterval: 0.02)
        let otherServer = MCPServer(tools: tools, version: "0.0-test")
        func otherNext() throws -> JSON {
            let r = try XCTUnwrap(otherServer.handle(message: ["jsonrpc": "2.0", "id": 1, "method": "tools/call",
                                                               "params": ["name": "next_llm_request", "arguments": ["wait_seconds": 0]]]))
            return r["result"]?["structuredContent"] ?? .null
        }

        XCTAssertEqual(try call("next_llm_request", ["wait_seconds": 0]).structured["id"], .string(first.id))
        XCTAssertEqual(try call("next_llm_request", ["wait_seconds": 0]).structured["id"], .string(first.id), "同一个 agent 再取还是它")
        let other = try otherNext()
        XCTAssertEqual(other["id"], .string(second.id))
        XCTAssertEqual(other["more_pending"], 0)
        XCTAssertEqual(try otherNext()["id"], .string(second.id))

        let ans = try call("answer_llm_request", ["id": .string(first.id), "text": "{}"])
        XCTAssertEqual(ans.structured["more_pending"], 0, "别人在处理的不算")
        XCTAssertEqual(try call("next_llm_request", ["wait_seconds": 0]).structured["pending"], false)
    }

    func testAnswerRefusesUnknownIdsAndNonJSON() throws {
        let r = try submit("diary 2026-11-12")
        let unknown = try call("answer_llm_request", ["id": "0000-nope", "text": "{}"])
        XCTAssertTrue(unknown.isError)
        XCTAssertTrue(unknown.text.contains("No request with id 0000-nope"), unknown.text)
        XCTAssertTrue(try call("answer_llm_request", ["id": "../../index", "text": "{}"]).isError)
        let prose = try call("answer_llm_request", ["id": .string(r.id), "text": "Here is the diary: it was a good day."])
        XCTAssertTrue(prose.isError)
        XCTAssertTrue(prose.text.contains("JSON object"), prose.text)
        XCTAssertNil(queue.reply(r.id), "不能解析的回复不写")
        XCTAssertTrue(try call("answer_llm_request", ["id": .string(r.id)]).isError)

        // 没要求 JSON 的请求，文字照收
        let plain = try submit("plain", at: 1, schema: nil)
        XCTAssertFalse(try call("answer_llm_request", ["id": .string(plain.id), "text": "just text"]).isError)
    }

    func testExpiredRequestsAreHidden() throws {
        try submit("old", at: -700)
        XCTAssertEqual(try call("next_llm_request", ["wait_seconds": 0]).structured["pending"], false)
    }

    func testNextWaitsForARequest() throws {
        let q = queue
        let late = AgentLLMQueue.Request(createdAt: Fixture.now, expiresAt: Fixture.now.addingTimeInterval(600), purpose: "late",
                                         messages: [.init(role: "user", content: "hi")], maxTokens: 10, temperature: 0.2)
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { try? q.submit(late) }
        let t0 = Date()
        let r = try call("next_llm_request", ["wait_seconds": 5])
        XCTAssertEqual(r.structured["purpose"], "late")
        XCTAssertLessThan(Date().timeIntervalSince(t0), 4)
    }

    func testWriteDiaryAsksTheApp() throws {
        let r = try call("write_diary", ["date": "yesterday"])
        XCTAssertFalse(r.isError, r.text)
        XCTAssertEqual(delivered, [URL(string: "openbean-dev://diary/2026-11-12")!])
        XCTAssertEqual(r.structured["date"], "2026-11-12")
        XCTAssertTrue(r.text.contains("next_llm_request"), r.text)
        XCTAssertTrue(try call("write_diary", ["date": "12/11"]).isError)
    }

    func testEverythingIsOffWithoutTheSetting() throws {
        allowed = false
        let r = try submit("diary")
        for (name, args) in [("next_llm_request", ["wait_seconds": JSON.int(0)]), ("answer_llm_request", ["id": .string(r.id), "text": "{}"]),
                             ("write_diary", [:])] {
            let out = try call(name, args)
            XCTAssertTrue(out.isError, name)
            XCTAssertTrue(out.text.contains("Agent over MCP (advanced)"), out.text)
        }
        XCTAssertNil(queue.reply(r.id))
        XCTAssertTrue(delivered.isEmpty)
        XCTAssertFalse(queue.agentAttached(now: Fixture.now), "关着时不更新心跳，App 不会把请求发给 agent")
    }

    func testDiaryPrompt() throws {
        let list = try XCTUnwrap(server.handle(message: ["jsonrpc": "2.0", "id": 2, "method": "prompts/list"])?["result"])
        XCTAssertEqual(list["prompts"]?.array?.compactMap { $0["name"]?.string }, ["write_heart_diary"])
        XCTAssertEqual(list["prompts"]?.array?.first?["arguments"]?.array?.first?["required"], false)

        let get = try XCTUnwrap(server.handle(message: ["jsonrpc": "2.0", "id": 3, "method": "prompts/get",
                                                        "params": ["name": "write_heart_diary", "arguments": ["date": "2026-11-12"]]])?["result"])
        let text = try XCTUnwrap(get["messages"]?.array?.first?["content"]?["text"]?.string)
        XCTAssertEqual(get["messages"]?.array?.first?["role"], "user")
        for step in ["sync_recorder", "write_diary with date 2026-11-12", "next_llm_request", "answer_llm_request", "day_overview with date 2026-11-12"] {
            XCTAssertTrue(text.contains(step), step)
        }
        // 没给日期：今天（按一天的起点算）
        let today = try XCTUnwrap(server.handle(message: ["jsonrpc": "2.0", "id": 4, "method": "prompts/get",
                                                          "params": ["name": "write_heart_diary"]])?["result"])
        XCTAssertTrue(today["messages"]?.array?.first?["content"]?["text"]?.string?.contains("2026-11-13") ?? false)

        let bad = server.handle(message: ["jsonrpc": "2.0", "id": 5, "method": "prompts/get", "params": ["name": "nope"]])
        XCTAssertEqual(bad?["error"]?["code"], -32602)
        let badDate = server.handle(message: ["jsonrpc": "2.0", "id": 6, "method": "prompts/get",
                                              "params": ["name": "write_heart_diary", "arguments": ["date": "soon"]]])
        XCTAssertEqual(badDate?["error"]?["code"], -32602)
        let caps = try XCTUnwrap(server.handle(message: ["jsonrpc": "2.0", "id": 7, "method": "initialize",
                                                         "params": ["protocolVersion": "2025-11-25", "capabilities": [:]]])?["result"])
        XCTAssertNotNil(caps["capabilities"]?["prompts"])
    }
}
