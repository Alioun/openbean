// SPDX-License-Identifier: Apache-2.0

import OpenBeanLibrary
@testable import OpenBeanVoice
import XCTest

/// agent 当大模型：App 写请求、假 agent 在另一个任务里回，整理流程照常拿到结果；没有 agent 时和服务不通一样
final class AgentBridgeTests: XCTestCase {
    private var library: URL!
    private var queue: AgentLLMQueue { AgentLLMQueue(library: library) }
    private let meeting = (0..<6).map { TimedLine(start: Double($0) * 5, text: "第\($0)句，张伟说下周三之前把远山咖啡的报价发给大家。") }

    override func setUpWithError() throws {
        library = FileManager.default.temporaryDirectory.appendingPathComponent("agent-bridge-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: library) }

    /// 假 agent：像 openbean-mcp 那样更新心跳、取最早的请求、按 answer 回
    private func answerer(model: String = "test-agent", _ answer: @escaping @Sendable (AgentLLMQueue.Request) -> String) -> Task<[AgentLLMQueue.Request], Never> {
        let q = queue
        return Task.detached {
            var seen: [AgentLLMQueue.Request] = []
            while !Task.isCancelled {
                try? q.touchHeartbeat()
                if let r = q.pending().first {
                    seen.append(r)
                    try? q.answer(.init(id: r.id, text: answer(r), model: model, answeredAt: Date()))
                }
                try? await Task.sleep(for: .milliseconds(20))
            }
            return seen
        }
    }

    func testConversationSummaryGoesThroughTheAgent() async throws {
        let agent = answerer { _ in
            #"{"title":"报价","summary":"讨论了报价。","kind":"conversation","key_points":["周三前发报价"],"decisions":[],"todos":["张伟发报价"],"people":["张伟"],"things":["远山咖啡"]}"#
        }
        try queue.touchHeartbeat()
        let bridge = AgentBridge(library: library, pollInterval: 0.02)
        let status = await bridge.check()
        XCTAssertEqual(status, .ok)
        let summarizer = await Summarizer.sized(backend: bridge)
        let r = try await LLMPurpose.$current.withValue("conversation summary 1234#0") {
            try await ConversationSummarizer(summarizer).summarize(meeting)
        }
        agent.cancel()
        let seen = await agent.value
        XCTAssertEqual(r.summary?.title, "报价")
        XCTAssertEqual(r.summary?.people, ["张伟"])
        XCTAssertEqual(bridge.modelName, "test-agent")
        XCTAssertEqual(AgentBridge(library: library).modelName, "test-agent", "同一个录音库的另一个实例也记得 agent 的模型")
        XCTAssertEqual(seen.count, 1)
        XCTAssertEqual(seen.first?.purpose, "conversation summary 1234#0")
        XCTAssertEqual(seen.first?.messages.map(\.role), ["system", "user"])
        XCTAssertTrue(seen.first?.messages.last?.content.contains("远山咖啡") ?? false)
        let schema = try XCTUnwrap(seen.first?.responseSchema.flatMap { try JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] })
        XCTAssertEqual(schema["type"] as? String, "object")
        XCTAssertNotNil((schema["properties"] as? [String: Any])?["title"])
        // 用完的请求和回复都删掉
        XCTAssertTrue(queue.pending().isEmpty)
        XCTAssertEqual((try? FileManager.default.contentsOfDirectory(atPath: queue.repliesFolder.path)) ?? [], [])
        XCTAssertEqual((try? FileManager.default.contentsOfDirectory(atPath: queue.requestsFolder.path)) ?? [], [])
    }

    func testNoHeartbeatMeansUnreachable() async throws {
        let bridge = AgentBridge(library: library)
        guard case .unreachable = await bridge.check() else { return XCTFail("没有 agent 时应当 unreachable") }
        try queue.touchHeartbeat(now: Date().addingTimeInterval(-AgentLLMQueue.attachedWindow - 1))
        guard case .unreachable = await bridge.check() else { return XCTFail("心跳太旧时应当 unreachable") }
        try queue.touchHeartbeat()
        let status = await bridge.check(), context = await bridge.contextLength()
        XCTAssertEqual(status, .ok)
        XCTAssertEqual(bridge.modelName, AgentBridge.fallbackName)
        XCTAssertTrue(bridge.sendsTextOffDevice)
        XCTAssertEqual(context, 128_000)
    }

    /// agent 没回：超时抛的错误不算「回复不能用」（不记退避），请求文件也收掉
    func testTimeoutIsNotACountedFailure() async throws {
        try queue.touchHeartbeat()
        let bridge = AgentBridge(library: library, pollInterval: 0.02)
        do {
            _ = try await bridge.open(timeout: 0.2).complete(LLMRequest(system: "s", user: "u", maxTokens: 100))
            XCTFail("expected a timeout")
        } catch {
            XCTAssertEqual((error as? URLError)?.code, .timedOut)
            XCTAssertFalse(RetryLedger.counts(error))
        }
        XCTAssertTrue(queue.pending().isEmpty)
        XCTAssertEqual((try? FileManager.default.contentsOfDirectory(atPath: queue.requestsFolder.path)) ?? [], [])
    }

    func testCancellationRemovesTheRequest() async throws {
        try queue.touchHeartbeat()
        let bridge = AgentBridge(library: library, pollInterval: 0.02)
        let task = Task { try await bridge.open(timeout: 60).complete(LLMRequest(system: "s", user: "u", maxTokens: 100)) }
        for _ in 0..<100 where queue.pending().isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(queue.pending().count, 1)
        task.cancel()
        _ = await task.result
        XCTAssertTrue(queue.pending().isEmpty)
    }

    /// 回复不能用（不是 JSON）：和服务回了坏回复一样，再问一次，还不行才算失败（要记退避）
    func testUnusableAgentReplyCounts() async throws {
        let agent = answerer { _ in "sorry, I can't" }
        try queue.touchHeartbeat()
        let bridge = AgentBridge(library: library, pollInterval: 0.02)
        do {
            _ = try await ConversationSummarizer(Summarizer(backend: bridge)).summarize(meeting)
            XCTFail("expected failure")
        } catch {
            XCTAssertTrue(RetryLedger.counts(error), "\(error)")
        }
        agent.cancel()
        let seen = await agent.value
        XCTAssertEqual(seen.count, 2)
    }

    func testSchemaFromReplyShape() throws {
        let shape = ReplyShape.object("S", [.init("title", .text("short")), .init("kind", .choice(["a", "b"])),
                                            .init("todos", .list(.text(), max: 3))])
        let s = AgentBridge.schema(shape)
        XCTAssertEqual(s["required"] as? [String], ["title", "kind", "todos"])
        let props = try XCTUnwrap(s["properties"] as? [String: [String: Any]])
        XCTAssertEqual(props["title"]?["description"] as? String, "short")
        XCTAssertEqual(props["kind"]?["enum"] as? [String], ["a", "b"])
        XCTAssertEqual(props["todos"]?["maxItems"] as? Int, 3)
    }
}
