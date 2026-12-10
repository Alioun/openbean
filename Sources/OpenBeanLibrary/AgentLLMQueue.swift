// SPDX-License-Identifier: Apache-2.0

import Foundation

/// agent 当 App 的大模型：录音库里的一个文件队列 `Library/agent-llm/`，App 和 openbean-mcp 两个进程共用这一份定义。
///
/// - `requests/<id>.json`：只有 App 写（一次请求：用途、提示词、期望的回复格式、什么时候过期）；
/// - `replies/<id>.json`：只有 openbean-mcp 写（agent 的回复正文和模型名）；
/// - `heartbeat`：只有 openbean-mcp 写，agent 每次调用队列工具时更新。App 看它判断现在有没有 agent 接着。
///
/// 每种文件只有一个写的人，都是原子写（先写临时文件再改名）。App 读到回复或等到超时后把这次请求的两个文件都删掉。
public struct AgentLLMQueue: Sendable {
    public let folder: URL

    /// - Parameter library: Library 文件夹（index.json 所在的那个）
    public init(library: URL) {
        folder = library.appendingPathComponent("agent-llm")
    }

    public var requestsFolder: URL { folder.appendingPathComponent("requests") }
    public var repliesFolder: URL { folder.appendingPathComponent("replies") }
    public var heartbeatURL: URL { folder.appendingPathComponent("heartbeat") }

    /// agent 多久没调用就算没接着（它在长轮询 next_llm_request 时一直在更新）
    public static let attachedWindow: TimeInterval = 120

    // MARK: 文件格式

    public struct Message: Codable, Sendable, Equatable {
        /// system / user
        public var role: String
        public var content: String
        public init(role: String, content: String) {
            self.role = role
            self.content = content
        }
    }

    public struct Request: Codable, Sendable, Equatable {
        public var id: String
        public var createdAt: Date
        /// 过了这个时刻 App 已经不等了（agent 看不到过期的请求）
        public var expiresAt: Date
        /// 给 agent 看的用途：「conversation summary 1234#0」「diary 2026-12-09」「recording summary 1234」
        public var purpose: String
        public var messages: [Message]
        /// 期望的回复结构（JSON Schema 文本）；没有时按提示词里写的格式回
        public var responseSchema: String?
        public var maxTokens: Int
        public var temperature: Double

        public init(id: String = UUID().uuidString.lowercased(), createdAt: Date, expiresAt: Date, purpose: String,
                    messages: [Message], responseSchema: String? = nil, maxTokens: Int, temperature: Double) {
            self.id = id
            self.createdAt = createdAt
            self.expiresAt = expiresAt
            self.purpose = purpose
            self.messages = messages
            self.responseSchema = responseSchema
            self.maxTokens = maxTokens
            self.temperature = temperature
        }
    }

    public struct Reply: Codable, Sendable, Equatable {
        public var id: String
        public var text: String
        public var model: String
        public var answeredAt: Date
        public init(id: String, text: String, model: String, answeredAt: Date) {
            self.id = id
            self.text = text
            self.model = model
            self.answeredAt = answeredAt
        }
    }

    public enum AnswerError: Error, Equatable, CustomStringConvertible {
        /// 没有这个请求：id 不对、已经超时被 App 删了
        case unknown(String)
        case alreadyAnswered(String)
        case expired(String)

        public var description: String {
            switch self {
            case let .unknown(id):
                return "No request with id \(id). It may have timed out, or OpenBean has already used an answer. Call next_llm_request for the current one."
            case let .alreadyAnswered(id): return "Request \(id) has already been answered."
            case let .expired(id): return "Request \(id) has expired; OpenBean stopped waiting for it. Call next_llm_request for the current one."
            }
        }
    }

    static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        e.dateEncodingStrategy = .iso8601
        return e
    }()

    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    public static func encode<T: Encodable>(_ value: T) throws -> Data { try encoder.encode(value) }
    public static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T { try decoder.decode(type, from: data) }

    /// id 只能是 UUID 那样的字符（agent 传进来的 id 要拼进文件路径）
    public static func validID(_ id: String) -> Bool {
        !id.isEmpty && id.count <= 64 && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
    }

    func requestURL(_ id: String) -> URL { requestsFolder.appendingPathComponent(id + ".json") }
    func replyURL(_ id: String) -> URL { repliesFolder.appendingPathComponent(id + ".json") }

    // MARK: App 这边

    /// 放进一个请求（原子写）
    public func submit(_ r: Request) throws {
        try FileManager.default.createDirectory(at: requestsFolder, withIntermediateDirectories: true)
        try Self.encode(r).write(to: requestURL(r.id), options: .atomic)
    }

    /// 读回复；还没有（或写坏了）时 nil
    public func reply(_ id: String) -> Reply? {
        guard let d = try? Data(contentsOf: replyURL(id)) else { return nil }
        return try? Self.decode(Reply.self, from: d)
    }

    /// 用完或不等了：先删请求（agent 再回就是 unknown），再删回复
    public func remove(_ id: String) {
        try? FileManager.default.removeItem(at: requestURL(id))
        try? FileManager.default.removeItem(at: replyURL(id))
    }

    /// 删掉过期的请求和没人要的回复（上次 App 退出时留下的）
    public func prune(now: Date = Date()) {
        let fm = FileManager.default
        for r in allRequests() where r.expiresAt <= now { remove(r.id) }
        let live = Set(allRequests().map(\.id))
        for f in (try? fm.contentsOfDirectory(at: repliesFolder, includingPropertiesForKeys: nil)) ?? []
        where f.pathExtension == "json" && !live.contains(f.deletingPathExtension().lastPathComponent) {
            try? fm.removeItem(at: f)
        }
    }

    /// 最近一次 agent 调用队列工具的时刻
    public func lastHeartbeat() -> Date? {
        guard let s = try? String(contentsOf: heartbeatURL, encoding: .utf8),
              let t = TimeInterval(s.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        return Date(timeIntervalSince1970: t)
    }

    /// 现在有没有 agent 接着（心跳在 attachedWindow 之内）
    public func agentAttached(now: Date = Date()) -> Bool {
        guard let t = lastHeartbeat() else { return false }
        return now.timeIntervalSince(t) < Self.attachedWindow && t.timeIntervalSince(now) < Self.attachedWindow
    }

    // MARK: openbean-mcp 这边

    public func touchHeartbeat(now: Date = Date()) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(String(format: "%.3f", now.timeIntervalSince1970).utf8).write(to: heartbeatURL, options: .atomic)
    }

    public func request(_ id: String) -> Request? {
        guard Self.validID(id), let d = try? Data(contentsOf: requestURL(id)) else { return nil }
        return try? Self.decode(Request.self, from: d)
    }

    /// 所有请求（读不了的跳过），先来的在前
    func allRequests() -> [Request] {
        let files = (try? FileManager.default.contentsOfDirectory(at: requestsFolder, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }
            .compactMap { (try? Data(contentsOf: $0)).flatMap { try? Self.decode(Request.self, from: $0) } }
            .sorted { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }
    }

    /// 还在等回复的请求，先来的在前
    public func pending(now: Date = Date()) -> [Request] {
        allRequests().filter { $0.expiresAt > now && !FileManager.default.fileExists(atPath: replyURL($0.id).path) }
    }

    /// 写回复。只认还在等的请求；两个 agent 同时回同一个请求时只有先到的算（硬链接到目标名，目标已有就失败）
    public func answer(_ reply: Reply, now: Date = Date()) throws {
        guard let r = request(reply.id) else { throw AnswerError.unknown(reply.id) }
        guard r.expiresAt > now else { throw AnswerError.expired(reply.id) }
        let fm = FileManager.default
        let target = replyURL(reply.id)
        guard !fm.fileExists(atPath: target.path) else { throw AnswerError.alreadyAnswered(reply.id) }
        try fm.createDirectory(at: repliesFolder, withIntermediateDirectories: true)
        let tmp = repliesFolder.appendingPathComponent(".\(reply.id).\(ProcessInfo.processInfo.processIdentifier).tmp")
        try Self.encode(reply).write(to: tmp)
        defer { try? fm.removeItem(at: tmp) }
        do {
            try fm.linkItem(at: tmp, to: target)
        } catch CocoaError.fileWriteFileExists {
            throw AnswerError.alreadyAnswered(reply.id)
        }
    }
}
