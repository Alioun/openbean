// SPDX-License-Identifier: Apache-2.0

import Foundation
import OpenBeanLibrary
@testable import OpenBeanVoice
import XCTest

/// 不开 App 的真实链路：App 这边是 AgentBridge 驱动的段摘要和日记（和 DiaryService 用的同一套 ConversationSummarizer、DiaryWriter），
/// 另一边是编好的 openbean-mcp 进程，一个假 agent 经 stdio 调 next_llm_request / answer_llm_request，按请求的格式回固定的 JSON
final class AgentBridgeEndToEndTests: XCTestCase {
    private var binary: URL {
        Bundle(for: Self.self).bundleURL.deletingLastPathComponent().appendingPathComponent("openbean-mcp")
    }

    func testDiaryWrittenByAnAgentOverMCP() async throws {
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: binary.path), "没有编出 openbean-mcp：\(binary.path)")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("agent-e2e-\(UUID().uuidString)")
        let library = root.appendingPathComponent("Library")
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let agent = try FakeAgent(binary: binary, library: root)
        defer { agent.stop() }
        let served = Task.detached { agent.serve() }

        let bridge = AgentBridge(library: library, pollInterval: 0.05)
        // agent 第一次调用 next_llm_request 时写心跳
        var attached = await bridge.check()
        for _ in 0..<100 where attached != .ok {
            try await Task.sleep(for: .milliseconds(50))
            attached = await bridge.check()
        }
        XCTAssertEqual(attached, .ok)

        let summarizer = await Summarizer.sized(backend: bridge)
        let morning = (0..<6).map { TimedLine(start: Double($0) * 5, text: "第\($0)句，张伟说下周三之前把远山咖啡的报价发给刘经理。") }
        let lunch = (0..<6).map { TimedLine(start: Double($0) * 5, text: "第\($0)句，李娜说新门店的选址定在人民路，月底签合同。") }
        let t0 = Date(timeIntervalSince1970: 1_796_788_800) // 2026-12-09 09:00 +08:00
        var inputs: [DiaryWriter.Input] = []
        for (i, lines) in [morning, lunch].enumerated() {
            let r = try await LLMPurpose.$current.withValue("conversation summary 1001#\(i)") {
                try await ConversationSummarizer(summarizer).summarize(lines)
            }
            let s = try XCTUnwrap(r.summary)
            inputs.append(DiaryWriter.Input(ref: ConversationRef(recording: 1001, index: i), wallStart: t0.addingTimeInterval(Double(i) * 10_800),
                                            wallEnd: t0.addingTimeInterval(Double(i) * 10_800 + 1800), kind: r.kind, summary: s, chars: 800))
        }
        let out = try await LLMPurpose.$current.withValue("diary 2026-12-09") {
            try await DiaryWriter(summarizer, timeZone: TimeZone(identifier: "Asia/Shanghai")!).write(inputs, languageSample: "张伟说下周三之前把报价发给刘经理")
        }
        agent.finish()
        let log = await served.value

        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        print("—— agent 那边（经 openbean-mcp）——\n" + log.joined(separator: "\n"))
        print("—— App 这边 ——\n段摘要：" + inputs.map { "\($0.ref.recording)#\($0.ref.index) \($0.summary?.title ?? "-")" }.joined(separator: "，"))
        print("日记（\(out.status.rawValue)，\(out.calls) 次调用，模型 \(bridge.modelName)）：")
        print(String(decoding: try e.encode(out.diary), as: UTF8.self))

        let d = try XCTUnwrap(out.diary)
        XCTAssertEqual(inputs.map { $0.summary?.title }, ["远山咖啡报价", "新门店选址"])
        XCTAssertEqual(d.overview, "上午定了报价的期限，下午定了新门店的选址。")
        XCTAssertEqual(d.todos.map(\.text), ["周三前把报价发给刘经理"])
        XCTAssertEqual(d.todos.first?.refs, [ConversationRef(recording: 1001, index: 0)])
        XCTAssertEqual(d.decisions.first?.refs, [ConversationRef(recording: 1001, index: 1)])
        XCTAssertEqual(bridge.modelName, "agent: fake-agent")
        XCTAssertEqual(log.filter { $0.hasPrefix("answered") }.count, 3)
        XCTAssertTrue(AgentLLMQueue(library: library).pending().isEmpty)
    }
}

/// 假 agent：起 openbean-mcp 进程，按行发 JSON-RPC、读回复；看到请求就按 reply schema 的标题回固定的 JSON
private final class FakeAgent: @unchecked Sendable {
    let process = Process()
    let stdin = Pipe(), stdout = Pipe()
    private var buffer = Data()
    private var nextID = 1
    private let lock = NSLock()
    private var finishing = false

    init(binary: URL, library: URL) throws {
        process.executableURL = binary
        process.arguments = ["--library", library.path]
        var env = ProcessInfo.processInfo.environment
        env["OPENBEAN_AGENT_ACTIONS"] = "1"
        env.removeValue(forKey: "OPENBEAN_LIBRARY")
        process.environment = env
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        try process.run()
        _ = rpc("initialize", ["protocolVersion": "2025-11-25", "capabilities": [String: Any](),
                               "clientInfo": ["name": "fake-agent", "version": "1"]])
    }

    func finish() { lock.withLock { finishing = true } }

    func stop() {
        try? stdin.fileHandleForWriting.close()
        process.waitUntilExit()
    }

    /// 一直取请求、回答，直到 App 那边说完了、队列也空了
    func serve() -> [String] {
        var log: [String] = []
        while true {
            let next = call("next_llm_request", ["wait_seconds": 1])
            guard next["pending"] as? Bool == true, let id = next["id"] as? String else {
                if lock.withLock({ finishing }) { return log }
                continue
            }
            let purpose = next["purpose"] as? String ?? ""
            let kind = (next["response_schema"] as? [String: Any])?["title"] as? String ?? "?"
            log.append("request \(purpose) → \(kind)")
            let text: String
            switch kind {
            case "ConversationSummary" where purpose.hasSuffix("#0"):
                text = #"{"title":"远山咖啡报价","summary":"张伟要在周三前把远山咖啡的报价发给刘经理。","kind":"conversation","key_points":["报价周三前发出"],"decisions":[],"todos":["周三前把报价发给刘经理"],"people":["张伟","刘经理"],"things":["远山咖啡"]}"#
            case "ConversationSummary":
                text = #"{"title":"新门店选址","summary":"李娜说新门店定在人民路，月底签合同。","kind":"conversation","key_points":["选址人民路"],"decisions":["新门店定在人民路"],"todos":[],"people":["李娜"],"things":["人民路"]}"#
            case "DayDiary":
                text = #"{"overview":"上午定了报价的期限，下午定了新门店的选址。","highlights":[{"text":"报价周三前发给刘经理","refs":["S1"]},{"text":"新门店选在人民路","refs":["S2"]}],"decisions":[{"text":"新门店定在人民路","refs":["S2"]}],"todos":[{"text":"周三前把报价发给刘经理","owner":"张伟","refs":["S1"]}]}"#
            default:
                text = #"{"overview":"一天。"}"#
            }
            let ans = call("answer_llm_request", ["id": id, "text": text])
            log.append("answered \(purpose): \(ans["more_pending"].map { "\($0) more pending" } ?? "error")")
        }
    }

    func call(_ name: String, _ args: [String: Any]) -> [String: Any] {
        let r = rpc("tools/call", ["name": name, "arguments": args])
        return (r["result"] as? [String: Any])?["structuredContent"] as? [String: Any] ?? [:]
    }

    func rpc(_ method: String, _ params: [String: Any]) -> [String: Any] {
        let id = nextID
        nextID += 1
        let msg: [String: Any] = ["jsonrpc": "2.0", "id": id, "method": method, "params": params]
        stdin.fileHandleForWriting.write(try! JSONSerialization.data(withJSONObject: msg) + Data("\n".utf8))
        return (try? JSONSerialization.jsonObject(with: readLine())) as? [String: Any] ?? [:]
    }

    private func readLine() -> Data {
        while true {
            if let i = buffer.firstIndex(of: 0x0A) {
                let line = buffer[buffer.startIndex..<i]
                buffer = Data(buffer[(i + 1)...])
                return Data(line)
            }
            let chunk = stdout.fileHandleForReading.availableData
            if chunk.isEmpty { return Data() }
            buffer.append(chunk)
        }
    }
}
