// SPDX-License-Identifier: Apache-2.0

import Foundation
import OpenBeanLibrary

/// agent 当 App 的大模型（App 设置里选了「经 MCP 的 agent」时）：App 把请求写进录音库的队列（AgentLLMQueue），
/// agent 用 next_llm_request 取、answer_llm_request 回；write_diary 请 App 重写某天的日记。
/// 和 save_summary 一样要用户打开「允许 Agent 写摘要、开始同步」
extension LibraryTools {
    static let bridgeOff = "Answering OpenBean's LLM requests is turned off. The user can turn it on in OpenBean → Settings → "
        + "AI & agents: choose \"Agent over MCP (advanced)\" under Summaries and diary, and turn on "
        + "\"Let agents save summaries and start a sync\". To have Claude Code or Codex write summaries and the diary "
        + "without an agent serving requests, choose \"Claude Code\" or \"Codex\" there instead: OpenBean then runs it by itself."

    /// next_llm_request 最多等多久（秒）
    static let maxWait = 120
    static let defaultWait = 60

    var queue: AgentLLMQueue { AgentLLMQueue(library: location.folder) }

    func bridgeDefinitions(_ tool: (String, String, String, [String: JSON], [String], JSON) -> JSON) -> [JSON] {
        // next_llm_request 只读队列，但会写心跳：不算只读
        let poll: JSON = ["readOnlyHint": false, "destructiveHint": false, "idempotentHint": false, "openWorldHint": false]
        let write: JSON = ["readOnlyHint": false, "destructiveHint": false, "idempotentHint": false, "openWorldHint": false]
        return [
            tool("next_llm_request", "Get OpenBean's next LLM request",
                 "Act as OpenBean's LLM: wait up to wait_seconds for the oldest request OpenBean is waiting on (a recording summary, "
                 + "a conversation summary or a Heart mode diary) and return it: its id, purpose, system and user messages, "
                 + "and the JSON Schema of the reply. The request is yours until you answer it; other agents get the next one. Do what the messages say and send the result with answer_llm_request. "
                 + "Keep calling next_llm_request until it says no requests are pending after a full wait; one diary takes several requests. "
                 + "Works when the user chose \"Agent over MCP (advanced)\" for summaries and the diary in OpenBean's settings "
                 + "and allows agent actions; OpenBean sends requests only while an agent has called this in the last 2 minutes.",
                 ["wait_seconds": ["type": "integer", "minimum": 0, "maximum": .int(Self.maxWait), "default": .int(Self.defaultWait),
                                   "description": .string("How long to wait for a request when none is pending (0 to \(Self.maxWait), default \(Self.defaultWait)).")]],
                 [], poll),
            tool("answer_llm_request", "Answer an LLM request",
                 "Send your answer to a request from next_llm_request. The text must be exactly what the request's messages demand, "
                 + "which is usually one JSON object matching the reply schema, with no code fences and no commentary; "
                 + "OpenBean parses it as it would parse its own LLM's reply. Write in the language the request asks for. "
                 + "Refuses an id that is unknown, expired or already answered. Then call next_llm_request again.",
                 ["id": ["type": "string", "minLength": 1, "description": "The request id from next_llm_request."],
                  "text": ["type": "string", "minLength": 1, "description": "The reply, exactly as the request's instructions demand."],
                  "model": ["type": "string", "description": "Your model's name, stored with the summary or diary. Default: \"agent: <your client's name>\"."]],
                 ["id", "text"], write),
            tool("write_diary", "Write a day's diary",
                 "Ask the running OpenBean app to (re)write the Heart mode diary for a day, as its \"Write the diary\" button does. "
                 + "With \"Agent over MCP (advanced)\" chosen, OpenBean then sends its requests to you: call next_llm_request and answer each one "
                 + "until none are pending, then read the result with day_overview. Does nothing if OpenBean isn't running. "
                 + "Only works when the user allows it in OpenBean's settings.",
                 ["date": ["type": "string", "description": .string("The day. Local date (YYYY-MM-DD), or \"today\" / \"yesterday\". \(dayRule) Default: today.")]],
                 [], write),
        ]
    }

    /// agent 调用了队列工具：更新心跳，App 由此知道有 agent 接着
    func heartbeat() {
        do { try queue.touchHeartbeat(now: now()) } catch { /* 写不了心跳：App 当没有 agent，不影响这次调用 */ }
    }

    // MARK: - next_llm_request

    func nextLLMRequest(_ a: [String: JSON]) throws -> ToolResult {
        guard agentActionsAllowed() else { throw ToolError(Self.bridgeOff) }
        let wait = try int(a, "wait_seconds", default: Self.defaultWait, in: 0...Self.maxWait)
        let q = queue
        let deadline = Date().addingTimeInterval(TimeInterval(wait))
        var beat = Date.distantPast
        while true {
            // 长轮询时也一直更新心跳（App 只在心跳新鲜时发请求）
            if Date().timeIntervalSince(beat) >= 10 { heartbeat(); beat = Date() }
            // 认领后才交出去：两个 agent 同时接着时一个请求只给一个
            let next: (request: AgentLLMQueue.Request, more: Int)?
            do { next = try q.claimNext(by: claimant, now: now()) } catch {
                throw ToolError("Couldn't claim OpenBean's request: \(error.localizedDescription)")
            }
            if let n = next {
                servesRequests = true
                return describe(n.request, more: n.more)
            }
            guard Date() < deadline else { break }
            Thread.sleep(forTimeInterval: min(pollInterval, max(deadline.timeIntervalSinceNow, 0)))
        }
        let text = "No requests pending after waiting \(wait) seconds. OpenBean has nothing for you to write right now. "
            + "If you are waiting for a sync or a diary, call next_llm_request again; otherwise you are done."
        return ToolResult(text: text, structured: ["pending": false, "waited_seconds": .int(wait)], isError: false)
    }

    func describe(_ r: AgentLLMQueue.Request, more: Int) -> ToolResult {
        let schema = r.responseSchema.flatMap(JSON.parse)
        var lines = ["Request \(r.id) from OpenBean: \(r.purpose). OpenBean waits for the answer until \(localDateTime(r.expiresAt))"
                     + (more > 0 ? "; \(more) more request\(more == 1 ? "" : "s") waiting after this one." : "."),
                     "Do what the messages below say and send exactly the reply they demand (usually one JSON object, no code fences, "
                     + "no commentary) with answer_llm_request, id \"\(r.id)\"."]
        for m in r.messages {
            lines.append("")
            lines.append("--- \(m.role) message ---")
            lines.append(m.content)
        }
        if let s = r.responseSchema {
            lines.append("")
            lines.append("--- reply format (JSON Schema) ---")
            lines.append(s)
        }
        let structured: JSON = [
            "pending": true, "id": .string(r.id), "purpose": .string(r.purpose), "created_at": .string(iso(r.createdAt)),
            "expires_at": .string(iso(r.expiresAt)),
            "messages": .array(r.messages.map { ["role": .string($0.role), "content": .string($0.content)] }),
            "response_schema": schema ?? .null, "max_tokens": .int(r.maxTokens), "more_pending": .int(more),
        ]
        return ToolResult(text: lines.joined(separator: "\n"), structured: structured, isError: false)
    }

    // MARK: - answer_llm_request

    func answerLLMRequest(_ a: [String: JSON]) throws -> ToolResult {
        guard agentActionsAllowed() else { throw ToolError(Self.bridgeOff) }
        heartbeat()
        guard let id = try optionalString(a, "id") else { throw ToolError("id is required: the request id from next_llm_request.") }
        guard let v = a["text"], let text = v.string, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ToolError("text is required: your reply, exactly as the request demands.")
        }
        let q = queue
        guard let r = q.request(id) else { throw ToolError(AgentLLMQueue.AnswerError.unknown(id).description) }
        // 要 JSON 的请求先看一眼能不能解析：不能的话让 agent 马上改，不占 App 的重试次数
        if r.responseSchema != nil, JSON.parse(Self.jsonBody(text))?.object == nil {
            throw ToolError("This request needs one JSON object as the reply, and the text isn't one. Send only the JSON object, "
                            + "matching the reply schema from next_llm_request, with no code fences or commentary.")
        }
        let model = try optionalString(a, "model") ?? clientName.map { "agent: \($0)" } ?? "agent"
        do {
            try q.answer(.init(id: id, text: text, model: model, answeredAt: now()), now: now())
        } catch let e as AgentLLMQueue.AnswerError {
            throw ToolError(e.description)
        }
        let more = q.available(to: claimant, now: now()).count
        let text2 = "Answered \(r.purpose). "
            + (more > 0 ? "\(more) more request\(more == 1 ? "" : "s") waiting: call next_llm_request."
                        : "Call next_llm_request again: OpenBean often sends the next request after reading this answer.")
        return ToolResult(text: text2, structured: ["answered": .string(id), "model": .string(model), "more_pending": .int(more)],
                          isError: false)
    }

    /// 去掉代码围栏和前后空白（App 解析时也会去掉）
    static func jsonBody(_ text: String) -> String {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.hasPrefix("```") {
            t = String(t.drop { $0 != "\n" })
            if t.hasSuffix("```") { t = String(t.dropLast(3)) }
        }
        return t.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - write_diary

    func writeDiary(_ a: [String: JSON]) throws -> ToolResult {
        guard agentActionsAllowed() else { throw ToolError(Self.bridgeOff) }
        heartbeat()
        let date = dayString(try parseDay(try optionalString(a, "date") ?? "today", key: "date"))
        let delivery = deliver(appURL("diary/\(date)"))
        let text = Self.deliveryLine(delivery,
                                     done: "Asked OpenBean to write the diary for \(date). Now call next_llm_request and answer each request "
                                         + "until none are pending, then read the diary with day_overview. If no request comes, OpenBean "
                                         + "writes the diary with the model chosen in its settings (LLM server, Claude Code or Codex), "
                                         + "or Heart mode's daily diary is off.",
                                     later: "OpenBean isn't running, so no diary was written. The user can open OpenBean and try again.")
        return ToolResult(text: text, structured: ["date": .string(date), "requested": .bool(delivery == .delivered)],
                          isError: delivery != .delivered)
    }

    // MARK: - 提示词

    static let diaryPromptName = "write_heart_diary"

    var promptDefinitions: [JSON] {
        [["name": .string(Self.diaryPromptName), "title": "Write the Heart mode diary",
          "description": "Sync the recorder, then write a day's Heart mode diary in OpenBean by acting as its LLM, and report it.",
          "arguments": [["name": "date", "required": false,
                         "description": "The day, as YYYY-MM-DD, \"today\" or \"yesterday\". Default: today."]]]]
    }

    /// prompts/get：不认识的名字、日期不对时抛 ToolError（协议层回 -32602）
    func prompt(_ name: String, arguments: [String: JSON]) throws -> JSON {
        guard name == Self.diaryPromptName else { throw ToolError("Unknown prompt: \(name)") }
        let date = dayString(try parseDay(try optionalString(arguments, "date") ?? "today", key: "date"))
        let text = """
            Write my OpenBean Heart mode diary for \(date), acting as OpenBean's LLM through the openbean tools.

            1. Call sync_recorder so OpenBean downloads and transcribes new recordings. If it says OpenBean isn't running, tell me and stop.
            2. While OpenBean syncs and transcribes, call next_llm_request with wait_seconds 120 and answer every request it returns \
            (as in step 4), until it reports no requests pending.
            3. Call write_diary with date \(date).
            4. Call next_llm_request with wait_seconds 60. For each request, follow its system and user messages exactly and send the \
            reply with answer_llm_request: the request id, and as text only what the messages demand, usually one JSON object that \
            matches the reply schema, with no code fences or commentary, written in the language the messages ask for. Repeat until \
            next_llm_request reports no requests pending after a full wait.
            5. Call day_overview with date \(date) and give me the diary: the overview, highlights, decisions and to-dos.

            If a tool says answering OpenBean's requests is turned off, tell me to turn on "Let agents save summaries and start a sync" \
            in OpenBean → Settings → AI & agents, and to choose "Agent over MCP (advanced)" for summaries and the diary there. \
            If no request comes at all, OpenBean writes the diary with Claude Code, Codex or its LLM server, as chosen in those settings: \
            then just report the diary from day_overview.
            """
        return ["description": .string("Write the Heart mode diary for \(date)"),
                "messages": [["role": "user", "content": ["type": "text", "text": .string(text)]]]]
    }
}
