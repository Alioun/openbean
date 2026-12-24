// SPDX-License-Identifier: Apache-2.0

import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// agent 当 App 的大模型：录音库里的一个文件队列 `Library/agent-llm/`，App 和 openbean-mcp 两个进程共用这一份定义。
///
/// - `requests/<id>.json`：只有 App 写（一次请求：用途、提示词、期望的回复格式、什么时候过期）；
/// - `replies/<id>.json`：只有 openbean-mcp 写（agent 的回复正文和模型名）；
/// - `heartbeat`：只有 openbean-mcp 写，agent 每次调用队列工具时更新。App 看它判断现在有没有 agent 接着；
/// - `claims/<id>.json`：openbean-mcp 写，哪个 agent 在处理这个请求。几个 agent 同时接着时，一个请求只交给一个；
///   认领的 openbean-mcp 退出了，或过了 claimLease 还没回，别的 agent 可以接手。
///
/// 认领、写回复和 App 的 remove 都在 `claims.lock` 的文件锁里做，彼此插不到中间。
///
/// 每种文件只有一个写的人，都是原子写（先写临时文件再改名）。App 读到回复或等到超时后把这次请求的文件都删掉。
public struct AgentLLMQueue: Sendable {
    public let folder: URL

    /// - Parameter library: Library 文件夹（index.json 所在的那个）
    public init(library: URL) {
        folder = library.appendingPathComponent("agent-llm")
    }

    public var requestsFolder: URL { folder.appendingPathComponent("requests") }
    public var repliesFolder: URL { folder.appendingPathComponent("replies") }
    public var heartbeatURL: URL { folder.appendingPathComponent("heartbeat") }
    public var claimsFolder: URL { folder.appendingPathComponent("claims") }
    var lockURL: URL { folder.appendingPathComponent("claims.lock") }

    /// agent 多久没调用就算没接着（它在长轮询 next_llm_request 时一直在更新）
    public static let attachedWindow: TimeInterval = 120
    /// 认领了多久还没回，别的 agent 就可以接手（App 自己等 600 秒）
    public static let claimLease: TimeInterval = 300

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

    /// 处理请求的一方：一个 openbean-mcp 进程里的一个服务（pid 看它还在不在，token 区分同一进程里的几个）
    public struct Claimant: Codable, Sendable, Equatable {
        public var pid: Int32
        public var token: String
        public init(pid: Int32 = ProcessInfo.processInfo.processIdentifier, token: String = UUID().uuidString.lowercased()) {
            self.pid = pid
            self.token = token
        }
    }

    struct Claim: Codable {
        var by: Claimant
        var at: Date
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
    func claimURL(_ id: String) -> URL { claimsFolder.appendingPathComponent(id + ".json") }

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

    /// 用完或不等了：先删请求（agent 再回就是 unknown），再删回复和认领。
    /// 在 claims.lock 里删，和 answer 写回复错开：回复要么在删之前写好（一起删掉），要么之后来、被拒成 unknown
    public func remove(_ id: String) {
        let fm = FileManager.default
        let delete = {
            try? fm.removeItem(at: requestURL(id))
            try? fm.removeItem(at: replyURL(id))
            try? fm.removeItem(at: claimURL(id))
        }
        // 锁打不开（磁盘满、没权限）也要删
        if (try? withClaimLock(delete)) == nil { delete() }
    }

    /// 删掉过期的请求和没人要的回复、认领（上次 App 退出时留下的）
    public func prune(now: Date = Date()) {
        let fm = FileManager.default
        for r in allRequests() where r.expiresAt <= now { remove(r.id) }
        let live = Set(allRequests().map(\.id))
        for folder in [repliesFolder, claimsFolder] {
            for f in (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            where f.pathExtension == "json" && !live.contains(f.deletingPathExtension().lastPathComponent) {
                try? fm.removeItem(at: f)
            }
        }
    }

    /// 删掉所有请求。App 启动时做：等这些回复的那次运行已经不在了，里面的对话可能后来标成了私密
    public func removeAll() {
        for r in allRequests() { remove(r.id) }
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

    /// 还在等回复的请求，先来的在前。
    /// 读完请求文件到查回复之间，App 可能已经拿到回复、把两个文件都删了：没有回复时再看一眼请求文件还在不在。
    /// App 先删请求再删回复（remove），所以按「先查回复、再查请求」的顺序，删到一半的请求不会再交给 agent
    public func pending(now: Date = Date()) -> [Request] {
        let fm = FileManager.default
        return allRequests().filter {
            $0.expiresAt > now && !fm.fileExists(atPath: replyURL($0.id).path) && fm.fileExists(atPath: requestURL($0.id).path)
        }
    }

    /// 取最早的、没有别的 agent 在处理的请求，并认领它；同一个 Claimant 再取还是拿到自己认领的那个。
    /// more：除了它还有几个可以取。没有可取的请求时 nil
    public func claimNext(by me: Claimant, now: Date = Date()) throws -> (request: Request, more: Int)? {
        try withClaimLock {
            let open = available(to: me, now: now)
            guard let r = open.first else { return nil }
            try FileManager.default.createDirectory(at: claimsFolder, withIntermediateDirectories: true)
            try Self.encode(Claim(by: me, at: now)).write(to: claimURL(r.id), options: .atomic)
            return (r, open.count - 1)
        }
    }

    /// 还在等回复、me 可以取的请求（没人认领，或是 me 自己的，或认领的那方已经不在了），先来的在前
    public func available(to me: Claimant, now: Date = Date()) -> [Request] {
        pending(now: now).filter { r in
            guard let d = try? Data(contentsOf: claimURL(r.id)), let c = try? Self.decode(Claim.self, from: d) else { return true }
            return c.by == me || abs(now.timeIntervalSince(c.at)) >= Self.claimLease || !Self.processAlive(c.by.pid)
        }
    }

    static func processAlive(_ pid: Int32) -> Bool {
        pid > 0 && (kill(pid, 0) == 0 || errno == EPERM)
    }

    /// 跨进程的文件锁（flock）：认领、写回复、删请求在里面做。同一进程里再开一次会等自己，别嵌套
    func withClaimLock<T>(_ body: () throws -> T) throws -> T {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let fd = open(lockURL.path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: lockURL.path]) }
        defer { close(fd) }
        while flock(fd, LOCK_EX) != 0 {
            guard errno == EINTR else { throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: lockURL.path]) }
        }
        defer { flock(fd, LOCK_UN) }
        return try body()
    }

    /// 写回复。只认还在等的请求；两个 agent 同时回同一个请求时只有先到的算。
    /// 查请求和写回复都在 claims.lock 里做，App 的 remove 插不到中间：不会留下没人要的回复，App 用过的回复也不会被报成失败
    public func answer(_ reply: Reply, now: Date = Date()) throws {
        try withClaimLock {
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
}
