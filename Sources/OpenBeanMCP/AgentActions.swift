// SPDX-License-Identifier: Apache-2.0

import Foundation
import OpenBeanLibrary

/// 把链接交给 App 的结果
public enum AppDelivery: Sendable, Equatable {
    case delivered
    /// App 没在运行（或认不出是哪个 App）：什么都没做，也不会去启动它
    case notRunning
    case failed(String)
}

/// 让 agent 当 OpenBean 的大模型：写摘要、让 App 同步。用户在 App 里打开「允许 Agent 写摘要、开始同步」才能用；
/// 关着时工具照样列出（tools/list 不随设置变，客户端可以缓存），调用时回工具错误，告诉用户去哪里打开
extension LibraryTools {
    static let actionsOff = "Saving summaries and starting a sync is turned off. The user can turn it on in OpenBean → Settings → "
        + "AI & agents → \"Let agents save summaries and start a sync\". Reading recordings works either way."

    func actionDefinitions(_ tool: (String, String, String, [String: JSON], [String], JSON) -> JSON) -> [JSON] {
        let strings: JSON = ["type": "array", "items": ["type": "string"]]
        func write(destructive: Bool) -> JSON {
            ["readOnlyHint": false, "destructiveHint": .bool(destructive), "idempotentHint": true, "openWorldHint": false]
        }
        return [
            tool("save_summary", "Save a summary",
                 "Save your summary of a recording into OpenBean, as if OpenBean's own LLM had written it: OpenBean shows it, "
                 + "uses the title for an untitled recording, and writes the Markdown note when the user has notes turned on. "
                 + "Read the recording with get_transcript first, and write in the language of the transcript. "
                 + "Find recordings to summarize with list_recordings and needs_summary: true. "
                 + "Refuses a recording that already has a summary unless replace is true, and one with words "
                 + "that were kept from you when you read it and can be read now: then read it again from the start. "
                 + "Only works when the user allows it in OpenBean's settings.",
                 ["id": ["type": "integer", "description": "Recording id, from list_recordings."],
                  "title": ["type": "string", "minLength": 1, "description": "A short title for the recording (a few words)."],
                  "summary": ["type": "string", "minLength": 1, "description": "The summary: a short paragraph or two."],
                  "key_points": .object(strings.object!.merging(["description": "The main points, one per item."]) { a, _ in a }),
                  "action_items": .object(strings.object!.merging(["description": "To-dos that came up, one per item. Empty if none."]) { a, _ in a }),
                  "model": ["type": "string", "description": "Who wrote the summary, shown in OpenBean. Default: \"agent: <your client's name>\"."],
                  "replace": ["type": "boolean", "default": false, "description": "Overwrite an existing summary."]],
                 ["id", "title", "summary"], write(destructive: true)),
            tool("sync_recorder", "Sync the recorder",
                 "Ask the running OpenBean app to sync new recordings from the soundcore Work recorder and transcribe them, "
                 + "as its Sync button does. Returns once the request is sent; syncing and transcribing take minutes. "
                 + "Call list_recordings later to see the new recordings. Does nothing if OpenBean isn't running. "
                 + "Only works when the user allows it in OpenBean's settings.",
                 [:], [], write(destructive: false)),
        ]
    }

    /// list_recordings 的 needs_summary：转写读得出来且不是空的、还没有摘要（语音输入片段本来就不在列表里）。
    /// 和 save_summary 的条件一致：列出来的都能写
    func needsSummaryFilter(_ r: AgentLibrary.Recording) -> Bool {
        transcriptVisible(r) && !library.hasSummary(r.id) && !(library.transcript(r.id).value ?? []).isEmpty
    }

    // MARK: - save_summary

    func saveSummary(_ a: [String: JSON]) throws -> ToolResult {
        guard agentActionsAllowed() else { throw ToolError(Self.actionsOff) }
        let id = try recordingID(a)
        guard let title = try optionalString(a, "title") else { throw ToolError("title is required.") }
        guard let summary = try optionalString(a, "summary") else { throw ToolError("summary is required.") }
        let model = try optionalString(a, "model") ?? clientName.map { "agent: \($0)" } ?? "agent"
        if let r = try library.recording(id), library.holdsPrivate(id), (library.transcript(id).value ?? []).isEmpty {
            throw ToolError("Recording \(r.id) holds only private conversations, so OpenBean takes no summary from an agent.")
        }
        // Its to-dos from words that the agent couldn't read would be lost
        let hidden = unheard(id)
        if let hidden, !(unread[id] ?? []).isSubset(of: hidden) {
            throw ToolError("Recording \(id) changed since you read it: some words that OpenBean kept from you can be read now. Read it again from the start with get_transcript, then save the summary.")
        }
        // Nil when no call of this session read the recording: then nobody knows which conversations the agent saw
        let leftOut = library.holdsPrivate(id) ? leftOut[id]?.sorted { $0.lowerBound < $1.lowerBound }
            .filter { !servesRequests || !library.wasSent(id, $0) } : nil
        // What was kept back at the reading is still among it, and a first call before the transcript couldn't know of any
        let mayLack = (hidden ?? unread[id])?.sorted { $0.lowerBound < $1.lowerBound }
        let s = try RecordingLibrary(folder: location.folder).saveSummary(id, title: title, summary: summary, keyPoints: try strings(a, "key_points"),
                                        actionItems: try strings(a, "action_items"), model: model, replace: try bool(a, "replace"), leftOut: leftOut,
                                        mayLack: mayLack?.isEmpty == true ? nil : mayLack,
                                        now: now())
        // Saving shows the agent nothing
        library.forget(except: [])
        // 先记进收件箱再通知：App 没在运行时，下次启动从收件箱接手（填标题、写笔记）
        try AgentInbox(library: location.folder).markSummary(id)
        let delivery = deliver(appURL("agent/inbox"))
        var lines = ["Saved the summary of recording \(id) (\"\(s.title)\")."]
        lines.append(Self.deliveryLine(delivery, done: "OpenBean picked it up.",
                                       later: "OpenBean isn't running; it shows the summary the next time it starts."))
        var o: [String: JSON] = ["id": .int(Int(id)), "title": .string(s.title), "model": .string(model),
                                 "app_notified": .bool(delivery == .delivered), "open_url": .string(openURL(id))]
        o.merge(contextJSON) { a, _ in a }
        return ToolResult(text: lines.joined(separator: " "), structured: .object(o), isError: false)
    }

    // MARK: - sync_recorder

    func syncRecorder(_ a: [String: JSON]) throws -> ToolResult {
        guard agentActionsAllowed() else { throw ToolError(Self.actionsOff) }
        let delivery = deliver(appURL("sync"))
        let text = Self.deliveryLine(delivery, done: "Asked OpenBean to sync. New recordings appear in list_recordings once they are downloaded "
                                     + "and transcribed, usually within a few minutes.",
                                     later: "OpenBean isn't running, so nothing was synced. The user can open OpenBean; "
                                     + "it syncs on its own when the recorder is connected.")
        return ToolResult(text: text, structured: ["requested": .bool(delivery == .delivered)], isError: delivery != .delivered)
    }

    // MARK: 共用

    static func deliveryLine(_ d: AppDelivery, done: String, later: String) -> String {
        switch d {
        case .delivered: return done
        case .notRunning: return later
        case let .failed(why): return later + " (Could not reach OpenBean: \(why))"
        }
    }

    func appURL(_ path: String) -> URL { URL(string: "\(location.linkScheme)://\(path)")! }

    /// 只要 id，不要求在 index.json 里（找不到由 saveSummary 报）
    func recordingID(_ a: [String: JSON]) throws -> UInt32 {
        guard let v = a["id"] else { throw ToolError("id is required: a recording id from list_recordings.") }
        guard let d = v.number ?? v.string.flatMap({ Double($0.trimmingCharacters(in: .whitespaces)) }),
              d >= 0, d <= Double(UInt32.max), d == d.rounded() else {
            throw ToolError("id must be a whole number, e.g. 1794467493.")
        }
        return UInt32(d)
    }

    func strings(_ a: [String: JSON], _ key: String) throws -> [String] {
        guard let v = a[key], v != .null else { return [] }
        let xs = v.array?.compactMap(\.string)
        guard let xs, xs.count == v.array?.count else { throw ToolError("\(key) must be an array of strings.") }
        return xs
    }
}
