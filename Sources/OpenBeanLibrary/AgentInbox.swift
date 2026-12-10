// SPDX-License-Identifier: Apache-2.0

import Foundation

/// `<Library>/agent-inbox/`：agent 经 MCP 写好、等 App 接手的东西（现在只有摘要：`summary-<录音 id>`，空文件）。
///
/// - MCP 只建文件，App 处理完才删：App 没在运行时写的摘要，下次启动照样填标题、写笔记。
/// - MCP 把链接交给 App 用分布式通知（`notificationName`）：只有正在运行、在听的 App 收得到，
///   发通知不会启动任何 App（从 agent 启动的 App 会继承它的环境变量，里面可能有 API Key）。
public struct AgentInbox: Sendable {
    public let folder: URL

    public init(library: URL) {
        folder = library.appendingPathComponent("agent-inbox", isDirectory: true)
    }

    /// 通知名：App 的 bundle id 加后缀，正式版和开发版互不干扰。通知的 object 是 App 自己的链接（字符串）
    public static func notificationName(bundleID: String) -> String { bundleID + ".agent-link" }

    private func summaryFile(_ id: UInt32) -> URL { folder.appendingPathComponent("summary-\(id)") }

    /// 记下「这条录音的摘要是 agent 刚写的」
    public func markSummary(_ id: UInt32) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data().write(to: summaryFile(id), options: .atomic)
    }

    /// 还没被 App 接手的摘要（录音 id，升序）
    public func pendingSummaries() -> [UInt32] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.compactMap { $0.hasPrefix("summary-") ? UInt32($0.dropFirst(8)) : nil }.sorted()
    }

    public func clearSummary(_ id: UInt32) {
        try? FileManager.default.removeItem(at: summaryFile(id))
    }
}
