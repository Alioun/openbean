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

    /// The app that waited is gone, and a conversation in a request may be private by now
    func testANewLaunchHandsOutNoOldRequest() throws {
        for n in ["a", "b"] { try queue.submit(request(n)) }
        queue.removeAll()
        XCTAssertTrue(queue.pending(now: t0).isEmpty)
        XCTAssertNil(try queue.claimNext(by: .init(), now: t0))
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

    func testClaimHandsEachRequestToOneAgent() throws {
        let a = request("a"), b = request("b", at: 1)
        for r in [a, b] { try queue.submit(r) }
        let me = AgentLLMQueue.Claimant(), other = AgentLLMQueue.Claimant()
        let first = try XCTUnwrap(try queue.claimNext(by: me, now: t0))
        XCTAssertEqual(first.request.id, a.id)
        XCTAssertEqual(first.more, 1)
        XCTAssertEqual(try queue.claimNext(by: me, now: t0)?.request.id, a.id, "自己认领的再取还给自己")
        let second = try XCTUnwrap(try queue.claimNext(by: other, now: t0))
        XCTAssertEqual(second.request.id, b.id, "别人认领的不再交出去")
        XCTAssertEqual(second.more, 0)
        XCTAssertNil(try queue.claimNext(by: AgentLLMQueue.Claimant(), now: t0))

        // 认领的进程不在了、认领超时：别人可以接手
        let c = request("c", at: 2)
        try queue.submit(c)
        XCTAssertEqual(try queue.claimNext(by: AgentLLMQueue.Claimant(pid: Int32.max), now: t0)?.request.id, c.id)
        XCTAssertEqual(try queue.claimNext(by: AgentLLMQueue.Claimant(), now: t0)?.request.id, c.id)
        XCTAssertEqual(try queue.claimNext(by: AgentLLMQueue.Claimant(), now: t0.addingTimeInterval(AgentLLMQueue.claimLease))?.request.id,
                       a.id)

        // 用完删认领；prune 删没请求的认领
        queue.remove(b.id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: queue.claimURL(b.id).path))
        try FileManager.default.removeItem(at: queue.requestURL(a.id))
        queue.prune(now: t0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: queue.claimURL(a.id).path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: queue.claimURL(c.id).path))
    }

    func testClaimsFromManyThreadsNeverOverlap() throws {
        let rs = (0..<20).map { request("r\($0)", at: TimeInterval($0)) }
        for r in rs { try queue.submit(r) }
        let lock = NSLock()
        var got: [String] = []
        DispatchQueue.concurrentPerform(iterations: 20) { _ in
            let me = AgentLLMQueue.Claimant()
            if let n = try? queue.claimNext(by: me, now: t0) {
                lock.lock(); got.append(n.request.id); lock.unlock()
            }
        }
        XCTAssertEqual(got.count, 20)
        XCTAssertEqual(Set(got).count, 20, "每个请求只交给一个")
    }

    func testAnswerWaitsForTheLockAndSeesTheRemoval() throws {
        let r = request("a")
        try queue.submit(r)
        let reply = AgentLLMQueue.Reply(id: r.id, text: "{}", model: "m", answeredAt: t0)
        let q = queue!, done = expectation(description: "answer")
        var result: Result<Void, Error>?
        try queue.withClaimLock {
            DispatchQueue.global().async {
                result = Result { try q.answer(reply, now: self.t0) }
                done.fulfill()
            }
            Thread.sleep(forTimeInterval: 0.2)
            XCTAssertNil(result, "answer 等着锁")
            // App 在锁里删请求（remove 自己拿锁，这里直接删文件）
            try FileManager.default.removeItem(at: q.requestURL(r.id))
        }
        wait(for: [done], timeout: 5)
        XCTAssertThrowsError(try result?.get()) { XCTAssertEqual($0 as? AgentLLMQueue.AnswerError, .unknown(r.id)) }
        XCTAssertNil(queue.reply(r.id))
        XCTAssertEqual((try? FileManager.default.contentsOfDirectory(atPath: queue.repliesFolder.path)) ?? [], [], "回复和临时文件都不留")
    }

    func testHeartbeat() throws {
        XCTAssertFalse(queue.agentAttached(now: t0))
        try queue.touchHeartbeat(now: t0)
        XCTAssertTrue(queue.agentAttached(now: t0.addingTimeInterval(119)))
        XCTAssertFalse(queue.agentAttached(now: t0.addingTimeInterval(121)))
    }
}
