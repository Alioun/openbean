// SPDX-License-Identifier: Apache-2.0

import Foundation
import OpenBeanLibrary

/// 这次请求是做什么的（给 agent 看）：App 在调用整理之前设上，AgentBridge 写进请求文件。
/// 用 TaskLocal：一次整理里的所有请求（分块、合并）都在同一个任务里，不用一层层往下传
public enum LLMPurpose {
    @TaskLocal public static var current: String?
}

/// 让用户自己的 agent 当「整理」的大模型：App 把请求写进录音库的队列（AgentLLMQueue），
/// agent 经 openbean-mcp 的 next_llm_request 取走、answer_llm_request 写回，App 读到回复后接着走原来的流程
/// （出处核对、去重、签名、写日文件都还在 App 里）。
///
/// - 有没有 agent：openbean-mcp 每次调用队列工具都更新心跳，2 分钟内更新过才算接着；
///   没接着时 check() 是 unreachable，App 的行为和没设大模型一样（同步、转写照常，日记等服务回来再写）。
/// - 上下文按托管的大模型算（128k）；Summarizer 的预算本来就封顶 2.4 万 token，所以一块能放的转写由那个上限定。
public struct AgentBridge: LLMBackend {
    public let queue: AgentLLMQueue
    /// 等回复时多久看一次文件
    public var pollInterval: TimeInterval
    let now: @Sendable () -> Date
    /// 最近一次回复报的模型名。App 每次取后端都新建一个 AgentBridge（心力模式的录音摘要就用了好几个），
    /// 所以按录音库共用一份：哪个实例收到的回复，摘要记下的都是 agent 报的模型
    private let lastModel: ModelBox

    /// 没有回复报模型名时用的名字
    public static let fallbackName = "agent"
    /// 当作 128k 上下文的托管模型
    public static let contextSize = 128_000

    public init(library: URL, pollInterval: TimeInterval = 0.5, now: @escaping @Sendable () -> Date = Date.init) {
        queue = AgentLLMQueue(library: library)
        lastModel = ModelBox.shared(for: queue.folder)
        self.pollInterval = pollInterval
        self.now = now
    }

    public var modelName: String { lastModel.value ?? Self.fallbackName }
    /// 转写交给 agent 和它背后的模型：按离开设备算
    public var sendsTextOffDevice: Bool { true }
    /// agent 要自己读、自己写，还可能排着别的活：一次请求等 10 分钟
    public var defaultTimeout: TimeInterval { 600 }
    public var promptOverhead: Int { 0 }
    public var preferredMaxOutput: Int? { nil }
    /// 估算按中文一字 1.5 token，托管大模型的分词器大约一字一个：放宽 1.5 倍
    public var tokenEstimateSlack: Double { 1.5 }

    public func check() async -> LLMService.Status {
        queue.agentAttached(now: now()) ? .ok : .unreachable("no agent attached")
    }

    public func contextLength() async -> Int? { Self.contextSize }

    public func open(timeout: TimeInterval) -> any LLMChannel {
        queue.prune(now: now())
        return Channel(bridge: self, timeout: timeout)
    }

    struct Channel: LLMChannel {
        let bridge: AgentBridge
        let timeout: TimeInterval

        func complete(_ r: LLMRequest) async throws -> LLMReply {
            let q = bridge.queue
            let start = bridge.now()
            let request = AgentLLMQueue.Request(
                createdAt: start, expiresAt: start.addingTimeInterval(timeout), purpose: LLMPurpose.current ?? "summary",
                messages: [.init(role: "system", content: r.system), .init(role: "user", content: r.user)],
                responseSchema: r.shape.map(AgentBridge.schemaText), maxTokens: r.maxTokens, temperature: r.temperature)
            try q.submit(request)
            defer { q.remove(request.id) }
            while true {
                if let reply = q.reply(request.id) {
                    bridge.lastModel.value = reply.model.isEmpty ? nil : reply.model
                    return LLMReply(text: reply.text, maxTokens: r.maxTokens)
                }
                // 超时不算「回复不能用」（RetryLedger 不记），和服务不通一样等下次
                guard bridge.now().timeIntervalSince(start) < timeout else { throw URLError(.timedOut) }
                try await Task.sleep(for: .seconds(bridge.pollInterval))
            }
        }
    }

    final class ModelBox: @unchecked Sendable {
        private static let registryLock = NSLock()
        nonisolated(unsafe) private static var registry: [String: ModelBox] = [:]
        static func shared(for folder: URL) -> ModelBox {
            registryLock.withLock {
                let key = folder.standardizedFileURL.path
                if let b = registry[key] { return b }
                let b = ModelBox()
                registry[key] = b
                return b
            }
        }

        private let lock = NSLock()
        private var stored: String?
        var value: String? {
            get { lock.withLock { stored } }
            set { lock.withLock { stored = newValue } }
        }
    }

    // MARK: 回复格式

    /// ReplyShape 翻成 JSON Schema（给 agent 看的格式说明，提示词里的说明仍以提示词为准）
    public static func schema(_ s: ReplyShape) -> [String: Any] {
        func described(_ o: [String: Any], _ d: String?) -> [String: Any] {
            guard let d else { return o }
            var o = o
            o["description"] = d
            return o
        }
        switch s {
        case let .text(d): return described(["type": "string"], d)
        case let .choice(xs, d): return described(["type": "string", "enum": xs], d)
        case let .list(item, max, d):
            var o: [String: Any] = ["type": "array", "items": schema(item)]
            if let max { o["maxItems"] = max }
            return described(o, d)
        case let .object(name, fields):
            var props: [String: Any] = [:]
            for f in fields { props[f.name] = schema(f.shape) }
            return ["type": "object", "title": name, "properties": props, "required": fields.map(\.name), "additionalProperties": false]
        }
    }

    static func schemaText(_ s: ReplyShape) -> String {
        let d = (try? JSONSerialization.data(withJSONObject: schema(s), options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()
        return String(decoding: d, as: UTF8.self)
    }
}
