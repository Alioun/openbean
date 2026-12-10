// SPDX-License-Identifier: Apache-2.0

@testable import OpenBeanLibrary
import XCTest

/// App 和 openbean-mcp 共用的请求队列：编解码来回一致、只认还在等的请求、回复只写一次
final class AgentLLMQueueTests: XCTestCase {
    private var root: URL!
    private var queue: AgentLLMQueue!
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("agent-llm-\(UUID().uuidString)")
        queue = AgentLLMQueue(library: root)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: root) }

    private func request(_ purpose: String, at offset: TimeInterval = 0) -> AgentLLMQueue.Request {
        AgentLLMQueue.Request(createdAt: t0.addingTimeInterval(offset), expiresAt: t0.addingTimeInterval(offset + 600), purpose: purpose,
                              messages: [.init(role: "system", content: "Reply with ONE JSON object."), .init(role: "user", content: "转写：你好")],
                              responseSchema: #"{"type":"object"}"#, maxTokens: 1000, temperature: 0.2)
    }

    func testRequestAndReplyRoundTrip() throws {
        let r = request("diary 2026-12-09")
        try queue.submit(r)
        XCTAssertEqual(queue.request(r.id), r)
        let data = try Data(contentsOf: queue.requestsFolder.appendingPathComponent(r.id + ".json"))
        XCTAssertEqual(try AgentLLMQueue.decode(AgentLLMQueue.Request.self, from: data), r)
        XCTAssertTrue(String(decoding: data, as: UTF8.self).contains(#""createdAt":"2027-01-15T08:00:00Z""#))

        let reply = AgentLLMQueue.Reply(id: r.id, text: #"{"title":"你好"}"#, model: "claude", answeredAt: t0.addingTimeInterval(5))
        try queue.answer(reply, now: t0)
        XCTAssertEqual(queue.reply(r.id), reply)
        XCTAssertEqual(try AgentLLMQueue.decode(AgentLLMQueue.Reply.self, from: AgentLLMQueue.encode(reply)), reply)
    }

    func testPendingIsOldestFirstWithoutAnsweredOrExpired() throws {
        let late = request("b", at: 10), early = request("a", at: 0), old = request("old", at: -700)
        for r in [late, early, old] { try queue.submit(r) }
        XCTAssertEqual(queue.pending(now: t0.addingTimeInterval(20)).map(\.purpose), ["a", "b"])
        try queue.answer(.init(id: early.id, text: "{}", model: "m", answeredAt: t0), now: t0.addingTimeInterval(20))
        XCTAssertEqual(queue.pending(now: t0.addingTimeInterval(20)).map(\.purpose), ["b"])

        queue.prune(now: t0.addingTimeInterval(20))
        XCTAssertNil(queue.request(old.id), "过期的请求删掉")
        XCTAssertNotNil(queue.request(early.id))
    }

    func testAnswerRefusesUnknownAnsweredAndExpired() throws {
        let r = request("a")
        try queue.submit(r)
        let reply = AgentLLMQueue.Reply(id: r.id, text: "{}", model: "m", answeredAt: t0)
        XCTAssertThrowsError(try queue.answer(.init(id: "nope", text: "{}", model: "m", answeredAt: t0), now: t0)) {
            XCTAssertEqual($0 as? AgentLLMQueue.AnswerError, .unknown("nope"))
        }
        XCTAssertThrowsError(try queue.answer(.init(id: "../index", text: "{}", model: "m", answeredAt: t0), now: t0))
        XCTAssertThrowsError(try queue.answer(reply, now: t0.addingTimeInterval(601))) {
            XCTAssertEqual($0 as? AgentLLMQueue.AnswerError, .expired(r.id))
        }
        try queue.answer(reply, now: t0)
        XCTAssertThrowsError(try queue.answer(reply, now: t0)) {
            XCTAssertEqual($0 as? AgentLLMQueue.AnswerError, .alreadyAnswered(r.id))
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: queue.repliesFolder.path), [r.id + ".json"], "临时文件不留")

        queue.remove(r.id)
        XCTAssertNil(queue.request(r.id))
        XCTAssertNil(queue.reply(r.id))
        XCTAssertThrowsError(try queue.answer(reply, now: t0)) { XCTAssertEqual($0 as? AgentLLMQueue.AnswerError, .unknown(r.id)) }
    }

    func testHeartbeat() throws {
        XCTAssertFalse(queue.agentAttached(now: t0))
        try queue.touchHeartbeat(now: t0)
        XCTAssertTrue(queue.agentAttached(now: t0.addingTimeInterval(119)))
        XCTAssertFalse(queue.agentAttached(now: t0.addingTimeInterval(121)))
    }
}
