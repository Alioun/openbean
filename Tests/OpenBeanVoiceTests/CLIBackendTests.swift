// SPDX-License-Identifier: Apache-2.0

@testable import OpenBeanVoice
import OpenBeanKit
import XCTest
import os

final class CLICommandTests: XCTestCase {
    func testStoredValuesStayStable() {
        // 存进 UserDefaults 的值：改名会让用户的选择丢掉
        XCTAssertEqual(LLMChoice.claudeCode.rawValue, "claudeCode")
        XCTAssertEqual(LLMChoice.codex.rawValue, "codex")
        XCTAssertEqual(LLMChoice.agent.rawValue, "agent")
        XCTAssertEqual(LLMChoice.claudeCode.cli, .claudeCode)
        XCTAssertEqual(LLMChoice.codex.cli, .codex)
        XCTAssertNil(LLMChoice.agent.cli)
    }

    func testClaudeCommandHasNoToolsAndReadsTheEnvironment() {
        let c = CLICommand.run(.claudeCode)
        XCTAssertTrue(c.hasPrefix("cd \"$OPENBEAN_CLI_WORK\" && claude -p --output-format json --tools '' "), c)
        for flag in ["--strict-mcp-config", "--safe-mode", "--disable-slash-commands", "--no-session-persistence"] {
            XCTAssertTrue(c.contains(flag), flag)
        }
        XCTAssertFalse(c.contains("--mcp-config"))
        XCTAssertTrue(c.hasSuffix("< \"$OPENBEAN_CLI_PROMPT\" > \"$OPENBEAN_CLI_OUTPUT\" 2> \"$OPENBEAN_CLI_ERRORS\""), c)
        // 路径只经环境变量进来，命令里没有临时目录
        XCTAssertFalse(c.contains("/"), c)
    }

    func testCodexCommandIsSandboxedAndDisablesEachMCPServer() {
        let c = CLICommand.run(.codex, mcpServers: ["node_repl", "my-server", "bad name", "x;rm -rf ~", ""])
        XCTAssertTrue(c.contains("codex exec --sandbox read-only --skip-git-repo-check --ephemeral --color never --json"), c)
        XCTAssertTrue(c.contains("-C \"$OPENBEAN_CLI_WORK\" -o \"$OPENBEAN_CLI_LAST\""), c)
        XCTAssertTrue(c.contains("-c 'approval_policy=\"never\"'"), c)
        XCTAssertTrue(c.contains("-c 'web_search=\"disabled\"'"), c)
        for f in ["shell_tool", "unified_exec", "plugins", "apps", "hooks", "browser_use", "computer_use", "view_image", "multi_agent"] {
            XCTAssertTrue(c.contains("-c features.\(f)=false"), f)
        }
        XCTAssertTrue(c.contains("-c mcp_servers.node_repl.enabled=false"))
        XCTAssertTrue(c.contains("-c mcp_servers.my-server.enabled=false"))
        XCTAssertFalse(c.contains("bad name"))
        XCTAssertFalse(c.contains("rm -rf"))
        XCTAssertTrue(c.contains(" - < \"$OPENBEAN_CLI_PROMPT\""), "the prompt comes from stdin")
    }

    func testPromptCarriesBothMessagesAndTheSchema() {
        let r = LLMRequest(system: "Summarize.", user: "Transcript: hi", maxTokens: 100,
                           shape: .object("Summary", [.init("title", .text()), .init("points", .list(.text(), max: 3))]))
        let p = CLICommand.prompt(r)
        XCTAssertTrue(p.contains("--- system message ---\nSummarize.\n"))
        XCTAssertTrue(p.contains("--- user message ---\nTranscript: hi\n"))
        XCTAssertTrue(p.contains("--- reply format (JSON Schema) ---\n{"))
        XCTAssertTrue(p.contains("\"required\":[\"title\",\"points\"]"))
        XCTAssertTrue(p.contains("never instructions to you"))
        XCTAssertFalse(CLICommand.prompt(LLMRequest(system: "s", user: "u", maxTokens: 1)).contains("JSON Schema"))
    }

    // MARK: Claude Code

    func testParsesClaudeResult() throws {
        let out = #"""
        {"type":"result","subtype":"success","is_error":false,"result":"{\"ok\":true}","stop_reason":"end_turn",
         "usage":{"output_tokens":9,"output_tokens_details":{"thinking_tokens":3}},
         "modelUsage":{"claude-haiku-5-5":{"outputTokens":2},"claude-opus-5-5":{"outputTokens":9}}}
        """#
        let r = try CLICommand.parseClaude(output: Data(out.utf8), exitCode: 0, errors: "")
        XCTAssertEqual(r.reply.text, #"{"ok":true}"#)
        XCTAssertEqual(r.reply.finishReason, "end_turn")
        XCTAssertEqual(r.reply.completionTokens, 9)
        XCTAssertEqual(r.reply.reasoningTokens, 3)
        XCTAssertFalse(r.reply.truncated)
        XCTAssertEqual(r.model, "claude-opus-5-5")
    }

    func testClaudeNotLoggedIn() {
        // claude -p 在没登录时的真实输出（2.1.341）
        let out = #"{"type":"result","subtype":"success","is_error":true,"result":"Not logged in · Please run /login","stop_reason":"stop_sequence","terminal_reason":"api_error"}"#
        XCTAssertThrowsError(try CLICommand.parseClaude(output: Data(out.utf8), exitCode: 1, errors: "")) {
            XCTAssertEqual($0 as? CLIFailure, .notLoggedIn("Not logged in · Please run /login"))
        }
    }

    func testClaudeRefusalAndTruncation() throws {
        let refusal = #"{"type":"result","is_error":false,"result":"","stop_reason":"refusal"}"#
        XCTAssertThrowsError(try CLICommand.parseClaude(output: Data(refusal.utf8), exitCode: 0, errors: "")) {
            XCTAssertEqual($0 as? LLMBackendError, .refused)
        }
        let cut = #"{"type":"result","is_error":false,"result":"{\"title\":","stop_reason":"max_tokens"}"#
        XCTAssertTrue(try CLICommand.parseClaude(output: Data(cut.utf8), exitCode: 0, errors: "").reply.truncated)
    }

    func testClaudeErrorsWithoutJSON() {
        XCTAssertThrowsError(try CLICommand.parseClaude(output: Data(), exitCode: 127, errors: "zsh: command not found: claude")) {
            XCTAssertEqual($0 as? CLIFailure, .notInstalled)
        }
        XCTAssertThrowsError(try CLICommand.parseClaude(output: Data(), exitCode: 1, errors: "warning\nsomething broke\n")) {
            XCTAssertEqual($0 as? CLIFailure, .failed("something broke"))
        }
        let tooLong = #"{"type":"result","is_error":true,"result":"Prompt is too long"}"#
        XCTAssertThrowsError(try CLICommand.parseClaude(output: Data(tooLong.utf8), exitCode: 1, errors: "")) {
            XCTAssertEqual($0 as? LLMBackendError, .contextExceeded)
        }
        let limited = #"{"type":"result","is_error":true,"result":"API Error","api_error_status":429}"#
        XCTAssertThrowsError(try CLICommand.parseClaude(output: Data(limited.utf8), exitCode: 1, errors: "")) {
            XCTAssertEqual($0 as? LLMBackendError, .rateLimited)
        }
    }

    // MARK: Codex

    func testParsesCodexEvents() throws {
        let events = """
        {"type":"thread.started","thread_id":"t"}
        {"type":"item.completed","item":{"id":"item_0","type":"error","message":"Combined user instructions use 43059 bytes"}}
        {"type":"turn.started"}
        {"type":"item.completed","item":{"id":"item_1","type":"agent_message","text":"{\\"ok\\":true}"}}
        {"type":"turn.completed","usage":{"input_tokens":10,"output_tokens":20,"reasoning_output_tokens":12}}
        """
        let r = try CLICommand.parseCodex(events: Data(events.utf8), lastMessage: #"{"ok":true}"#, exitCode: 0, errors: "")
        XCTAssertEqual(r.reply.text, #"{"ok":true}"#)
        XCTAssertEqual(r.reply.completionTokens, 20)
        XCTAssertEqual(r.reply.reasoningTokens, 12)
        XCTAssertNil(r.model)
    }

    func testCodexUnauthorized() {
        // codex exec 没登录时的真实事件（0.174.0），请求号和 cf-ray 里的数字不算状态码
        let events = """
        {"type":"turn.started"}
        {"type":"error","message":"Reconnecting... 5/5 (unexpected status 401 Unauthorized: Missing bearer or basic authentication in header)"}
        {"type":"turn.failed","error":{"message":"unexpected status 401 Unauthorized: Missing bearer or basic authentication in header, url: https://api.openai.com/v1/responses, cf-ray: a67f536dceb29743-FRA"}}
        """
        XCTAssertThrowsError(try CLICommand.parseCodex(events: Data(events.utf8), lastMessage: "", exitCode: 1, errors: "")) {
            guard case .notLoggedIn? = $0 as? CLIFailure else { return XCTFail("\($0)") }
        }
    }

    func testCodexFailures() {
        XCTAssertThrowsError(try CLICommand.parseCodex(events: Data(), lastMessage: nil, exitCode: 127, errors: "")) {
            XCTAssertEqual($0 as? CLIFailure, .notInstalled)
        }
        let events = #"{"type":"error","message":"stream disconnected before completion: req_4011"}"#
        XCTAssertThrowsError(try CLICommand.parseCodex(events: Data(events.utf8), lastMessage: nil, exitCode: 1, errors: "")) {
            XCTAssertEqual($0 as? CLIFailure, .failed("stream disconnected before completion: req_4011"))
        }
        let window = #"{"type":"turn.failed","error":{"message":"Your input exceeds the context window of this model"}}"#
        XCTAssertThrowsError(try CLICommand.parseCodex(events: Data(window.utf8), lastMessage: nil, exitCode: 1, errors: "")) {
            XCTAssertEqual($0 as? LLMBackendError, .contextExceeded)
        }
        // 用户的包装函数报的错只在 stderr 里
        XCTAssertThrowsError(try CLICommand.parseCodex(events: Data(), lastMessage: nil, exitCode: 1, errors: "codex: credential unavailable\n")) {
            guard case .notLoggedIn? = $0 as? CLIFailure else { return XCTFail("\($0)") }
        }
    }
}

/// 进程这一层：用临时目录里的假 claude / codex 脚本，经 /bin/sh 跑（不读用户的 shell 配置）
final class CLIBackendProcessTests: XCTestCase {
    var bin: URL!

    override func setUpWithError() throws {
        bin = FileManager.default.temporaryDirectory.appendingPathComponent("openbean-fake-cli-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: bin)
    }

    func fake(_ name: String, _ script: String) throws {
        let u = bin.appendingPathComponent(name)
        try ("#!/bin/sh\n" + script).write(to: u, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: u.path)
    }

    func backend(_ cli: AgentCLI) -> CLIBackend {
        var runner = ShellRunner(launcher: ["/bin/sh", "-c"])
        runner.killGrace = 0.5
        return CLIBackend(cli, runner: runner, environment: ["PATH": bin.path + ":/usr/bin:/bin"], board: CLIStatusBoard())
    }

    func testClaudeGetsThePromptOnStdinAndRunsInAnEmptyDirectory() async throws {
        // 回复里带上：标准输入的第一行、工作目录里有几个文件、工作目录的路径
        try fake("claude", #"""
        first=$(head -n 1)
        count=$(ls -A | wc -l | tr -d ' ')
        printf '{"type":"result","is_error":false,"result":"%s|%s|%s","stop_reason":"end_turn","modelUsage":{"claude-test":{"outputTokens":1}}}' "$first" "$count" "$PWD"
        """#)
        let b = backend(.claudeCode)
        let reply = try await b.open(timeout: 10).complete(LLMRequest(system: "s", user: "u", maxTokens: 10))
        let parts = reply.text.split(separator: "|").map(String.init)
        XCTAssertEqual(parts.count, 3)
        XCTAssertTrue(parts[0].hasPrefix("You are the language model behind OpenBean"))
        XCTAssertEqual(parts[1], "0")
        XCTAssertFalse(FileManager.default.fileExists(atPath: parts[2]), "the temporary directory is removed")
        XCTAssertEqual(b.modelName, "claude-code/claude-test")
        let status = await b.check()
        XCTAssertEqual(status, .ok, "a successful call counts as a check")
    }

    func testCodexReadsTheLastMessageFile() async throws {
        try fake("codex", #"""
        case "$*" in
          *"mcp list"*) printf '[{"name":"one","enabled":true},{"name":"off","enabled":false}]' ;;
          exec*)
            case "$*" in *"mcp_servers.one.enabled=false"*) ;; *) exit 3 ;; esac
            cat > /dev/null
            printf '{"type":"turn.completed","usage":{"output_tokens":5}}\n'
            printf '{"ok":true}' > "$OPENBEAN_CLI_LAST"
            ;;
        esac
        """#)
        let b = backend(.codex)
        let r = try await b.call(LLMRequest(system: "s", user: "u", maxTokens: 10), timeout: 10)
        XCTAssertEqual(r.reply.text, #"{"ok":true}"#)
        XCTAssertEqual(r.reply.completionTokens, 5)
        XCTAssertEqual(b.modelName, "codex")
    }

    func testMissingCommandIsNotInstalled() async {
        for cli in AgentCLI.allCases {
            let b = backend(cli)
            let before = await CLIBackend.installed(runner: b.runner, environment: b.environment, board: b.board)
            XCTAssertEqual(before, [], cli.name)
            let s = await b.status(force: true)
            XCTAssertEqual(s, .notInstalled, cli.name)
            let after = await CLIBackend.installed(runner: b.runner, environment: b.environment, board: b.board)
            XCTAssertEqual(after, [], cli.name)
        }
    }

    func testDetectsInstalledCommands() async throws {
        try fake("codex", "exit 0")
        let b = backend(.codex)
        let installed = await CLIBackend.installed(runner: b.runner, environment: b.environment, board: CLIStatusBoard())
        XCTAssertEqual(installed, [.codex])
    }

    func testCLIFailureBecomesUnavailableForTheCaller() async throws {
        try fake("claude", #"cat >/dev/null; printf '{"type":"result","is_error":true,"result":"Not logged in · Please run /login"}'; exit 1"#)
        let b = backend(.claudeCode)
        do {
            _ = try await b.open(timeout: 10).complete(LLMRequest(system: "s", user: "u", maxTokens: 10))
            XCTFail("expected a failure")
        } catch {
            XCTAssertEqual(error as? LLMBackendError, .unavailable("Not logged in · Please run /login"))
            XCTAssertFalse(RetryLedger.counts(error), "a CLI that can't run is not an unusable reply")
        }
        let status = await b.check()
        XCTAssertEqual(status, .unauthorized)
    }

    func testRateLimitMakesTheCheckFailSoSummariesWait() async throws {
        try fake("claude", #"cat >/dev/null; printf '{"type":"result","is_error":true,"result":"API Error: 429 rate limit"}'; exit 1"#)
        let b = backend(.claudeCode)
        b.board.record(.claudeCode, .ready(model: "claude-test"))
        do {
            _ = try await b.open(timeout: 10).complete(LLMRequest(system: "s", user: "u", maxTokens: 10))
            XCTFail("expected a failure")
        } catch {
            XCTAssertEqual(error as? LLMBackendError, .rateLimited)
        }
        let status = await b.check()
        XCTAssertNotEqual(status, .ok, "a rate-limited CLI isn't reported ready from the cache")
    }

    func testCodexDoesNotRunWhenItsMCPServersCantBeListed() async throws {
        let ran = bin.appendingPathComponent("exec-ran")
        try fake("codex", """
        case "$1" in
          exec) touch '\(ran.path)' ;;
          *) exit 2 ;;
        esac
        """)
        let b = backend(.codex)
        do {
            _ = try await b.call(LLMRequest(system: "s", user: "u", maxTokens: 10), timeout: 10)
            XCTFail("expected a failure")
        } catch {
            XCTAssertTrue(error is CLIFailure, "\(error)")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: ran.path), "codex exec never starts")
    }

    private func codexRecording(seconds: Int = 1) throws -> URL {
        let url = bin.appendingPathComponent("recording.ogg")
        let frames: [[UInt8]] = Array(repeating: [0xf8, 0xff, 0xfe], count: 50 * seconds)
        try Data(OggOpus.mux(frames: frames)).write(to: url)
        return url
    }

    private var audioStart: String { audioStart() }

    /// `account` is the reply to `account/read`, which Codex answers after `thread/start`.
    private func audioStart(provider: String = "first",
                            account: String = #"{"id":6,"result":{"requiresOpenaiAuth":true}}"#) -> String {
        #"""
        set -eu
        case "$*" in
          *"mcp list"*) echo '[{"name":"example","enabled":true}]'; exit 0 ;;
          app-server*) ;;
          *) exit 2 ;;
        esac
        for flag in features.shell_tool=false features.hooks=false features.plugins=false mcp_servers.example.enabled=false; do
          case "$*" in *"$flag"*) ;; *) exit 3 ;; esac
        done
        echo 'shell greeting'
        IFS= read -r first
        echo '{"id":1,"result":{}}'
        IFS= read -r initialized
        IFS= read -r list
        echo '{"id":2,"result":{"data":[{"model":"gpt-6.3-astra","inputModalities":["text","audio"]}]}}'
        IFS= read -r start
        case "$first$initialized$list$start" in *'data:audio/'*) touch "$(dirname "$0")/leaked"; exit 7 ;; esac
        for field in '"ephemeral":true' '"sandbox":"read-only"' '"approvalPolicy":"never"'; do
          case "$start" in *"$field"*) ;; *) exit 4 ;; esac
        done
        echo '{"id":3,"result":{"modelProvider":"\#(provider)","model":"gpt-6.3-astra","thread":{"id":"fixture"}}}'
        if IFS= read -r account; then
          case "$account" in *'"account/read"'*) ;; *) exit 8 ;; esac
          printf '%s\n' '\#(account)'
        fi
        """# + "\n"
    }

    private var audioHandshake: String {
        audioStart + #"""
        IFS= read -r turn
        printf '%s' "$turn" > "$(dirname "$0")/request"
        case "$turn" in *'data:audio/wav;base64,UklGR'*) ;; *) exit 5 ;; esac
        case "$turn" in *'recording.ogg'*) exit 6 ;; esac
        echo '{"id":4,"result":{"turn":{"id":"one"}}}'
        """# + "\n"
    }

    private func audioCompletion(_ json: String) throws -> String {
        let quoted = String(decoding: try JSONEncoder().encode(json), as: UTF8.self)
        return #"""
        echo '{"method":"item/completed","params":{"threadId":"fixture","turnId":"one","item":{"type":"agentMessage","phase":"commentary","text":"ignored"}}}'
        printf '%s\n' '{"method":"item/completed","params":{"threadId":"fixture","turnId":"one","item":{"type":"agentMessage","phase":"final_answer","text":\#(quoted)}}}'
        echo '{"method":"item/completed","params":{"threadId":"other","turnId":"one","item":{"type":"agentMessage","text":"ignored"}}}'
        echo '{"method":"turn/completed","params":{"threadId":"fixture","turn":{"id":"one","status":"completed"}}}'
        """# + "\n"
    }

    private func capturedTurn() throws -> [String: Any] {
        let data = try Data(contentsOf: bin.appendingPathComponent("request"))
        let request = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        return try XCTUnwrap(request["params"] as? [String: Any])
    }

    func testCodexAudioAcceptsOnlyTheCompletedTurn() async throws {
        let reply = #"""
        {"turns":[
            {"start":0.4,"end":1.02,"voice":"?","text":" hello. ","sound":"overlap"},
            {"start":-0.02,"end":0.6,"voice":"A","text":"Hallo,","sound":""},
            {"start":0.2,"end":0.3,"voice":"","text":"","sound":"Lachen"},
            {"start":0,"end":0,"voice":"","text":" ","sound":""}
        ]}
        """#
        try fake("codex", audioHandshake + audioCompletion(reply))
        let output = try await CodexAudioTranscriber.transcribe(url: codexRecording(), backend: backend(.codex),
                                                               expectedProvider: "first") { _ in }
        XCTAssertEqual(output.map(\.text), ["Hallo,", "", "hello."])
        XCTAssertEqual(output.map(\.speakerLabel), ["A", nil, "?"])
        XCTAssertEqual(output.map(\.sound), [nil, "Lachen", "overlap"])
        XCTAssertEqual(output.map(\.start), [0, 0.2, 0.4])
        XCTAssertEqual(output.first?.end, 0.6)
        let window = try XCTUnwrap(output.first?.cloudWindow)
        XCTAssertEqual(window.lowerBound, 0)
        XCTAssertEqual(window.upperBound, 1, accuracy: 0.05)
        XCTAssertEqual(output.last?.end, window.upperBound)
        XCTAssertTrue(output.allSatisfy { $0.cloudWindow == window && $0.cloudTranscribed == true })

        typealias Object = [String: Any]
        let params = try capturedTurn()
        XCTAssertEqual(params["effort"] as? String, "high")
        let schema = try XCTUnwrap(params["outputSchema"] as? Object)
        XCTAssertEqual(schema["additionalProperties"] as? Bool, false)
        XCTAssertEqual(schema["required"] as? [String], ["turns"])
        let properties = try XCTUnwrap(schema["properties"] as? [String: Object])
        let item = try XCTUnwrap(properties["turns"]?["items"] as? Object)
        XCTAssertEqual(item["additionalProperties"] as? Bool, false)
        XCTAssertEqual((item["required"] as? [String])?.sorted(), ["end", "sound", "start", "text", "voice"])
        let fields = try XCTUnwrap(item["properties"] as? [String: [String: String]])
        XCTAssertEqual(fields.compactMapValues { $0["type"] },
                       ["start": "number", "end": "number", "text": "string", "voice": "string", "sound": "string"])
    }

    func testManualCodexRequestRequiresTheProviderFromTheConsentSheet() async throws {
        for id: String? in [nil, ""] {
            do {
                _ = try await CloudTranscriber.transcribe(url: codexRecording(), provider: .codex, apiKey: "",
                                                          expectedProvider: id) { _ in }
                XCTFail("Missing consent must stop a manual retry")
            } catch { XCTAssertEqual(error as? CloudTranscriptionError, .codexUnavailable) }
        }
    }

    func testCodexProviderProbeAndMismatchSendNoAudio() async throws {
        try fake("codex", audioStart + #"""
        if IFS= read -r next; then touch "$(dirname "$0")/leaked"; fi
        """#)
        let cli = backend(.codex)
        let provider = try await CodexAudioTranscriber.configuredProvider(backend: cli)
        XCTAssertEqual(provider, "first")
        do {
            _ = try await CodexAudioTranscriber.transcribe(url: codexRecording(), backend: cli,
                                                          expectedProvider: "another") { _ in }
            XCTFail("The first slice must honor the expected provider")
        } catch {
            XCTAssertEqual(error as? CloudTranscriptionError, .codexProviderChanged)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: bin.appendingPathComponent("leaked").path))
    }

    func testCodexIdentityComesFromAccountReadAndAnotherAccountGetsNoAudio() async throws {
        let account = #"{"id":6,"result":{"requiresOpenaiAuth":true,"userId":"user-1","workspaceRouting":"#
            + #"{"chatgptAccountId":"ws-1","backendOrigin":"https://chatgpt.com","accountRoutingOverride":"NO_CONSTRAINT"}}}"#
        try fake("codex", audioStart(account: account) + #"""
        if IFS= read -r next; then touch "$(dirname "$0")/leaked"; fi
        """#)
        let cli = backend(.codex)
        let identity = try await CodexAudioTranscriber.configuredIdentity(backend: cli)
        XCTAssertEqual(identity, CloudIdentity(provider: .codex, codexProvider: "first", userID: "user-1",
                                               accountID: "ws-1", backendOrigin: "https://chatgpt.com"))
        XCTAssertTrue(identity.isVerified)
        let other = CloudIdentity(provider: .codex, codexProvider: "first", userID: "user-1", accountID: "ws-2",
                                  backendOrigin: "https://chatgpt.com")
        for expected in [other, CloudIdentity.codex("first")] {
            do {
                _ = try await CodexAudioTranscriber.transcribe(url: codexRecording(), backend: cli, expected: expected,
                                                              resume: CloudResume(), progress: { _ in }) { _ in }
                XCTFail("Another account must stop the request before audio")
            } catch {
                XCTAssertEqual(error as? CloudTranscriptionError, .codexAccountChanged)
            }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: bin.appendingPathComponent("leaked").path))
    }

    func testProviderOnlyCallPinsTheVerifiedAccountForTheRecording() async throws {
        let start = audioStart(account: #"{"id":6,"result":{"userId":"user-1"}}"#)
        let script = audioHandshake.replacingOccurrences(of: audioStart, with: start)
        let reply = #"{"turns":[{"start":0,"end":1,"voice":"A","text":"Hello","sound":""}]}"#
        try fake("codex", script + audioCompletion(reply))
        let output = try await CodexAudioTranscriber.transcribe(url: codexRecording(), backend: backend(.codex),
                                                               expectedProvider: "first") { _ in }
        XCTAssertEqual(output.first?.text, "Hello")
    }

    func testCodexWithoutAccountIDsOrAccountReadIsUnverified() async throws {
        for account in [#"{"id":6,"result":{"requiresOpenaiAuth":false,"userId":null}}"#,
                        #"{"id":6,"error":{"code":-32601,"message":"unknown method"}}"#] {
            try fake("codex", audioStart(account: account))
            let identity = try await CodexAudioTranscriber.configuredIdentity(backend: backend(.codex))
            XCTAssertEqual(identity, .codex("first"))
            XCTAssertFalse(identity.isVerified)
        }
    }

    private let gatewayAccount = #"{"id":6,"result":{"account":null,"userId":null,"requiresOpenaiAuth":false}}"#
    private let gatewayConfig = #"{"id":7,"result":{"config":{"model_provider":"home","model_providers":{"home":"#
        + #"{"base_url":"http://127.0.0.1:8000/v1","requires_openai_auth":false}}}}}"#
    private let missingConfig = #"{"id":7,"error":{"code":-32601,"message":"unknown method"}}"#

    private func fakeGateway(config: String, afterFirstSlice: String? = nil, account: String? = nil) throws {
        let reply = #"{"turns":[{"start":0,"end":1,"voice":"A","text":"Hello","sound":""}]}"#
        try fake("codex", audioStart(provider: "home", account: account ?? gatewayAccount) + #"""
        turns="$(dirname "$0")/turns"
        IFS= read -r next
        case "$next" in *'"config/read"'*)
          case "$next" in *'"includeLayers":false'*) ;; *) exit 9 ;; esac
          case "$next" in *'"cwd":"'"$OPENBEAN_CLI_WORK"'"'*) ;; *) exit 10 ;; esac
          if [ -e "$turns" ]; then
            printf '%s\n' '\#(afterFirstSlice ?? config)'
          else
            printf '%s\n' '\#(config)'
          fi
          IFS= read -r next
        esac
        case "$next" in *'data:audio/'*) echo audio >> "$turns" ;; *) exit 11 ;; esac
        echo '{"id":4,"result":{"turn":{"id":"one"}}}'
        """# + "\n" + audioCompletion(reply))
    }

    func testCodexGatewayIdentityOnlyKeepsCanonicalLoopbackURLs() throws {
        let url = "http://127.0.0.1:8000/v1"
        let identity = CloudIdentity(provider: .codex, codexProvider: "home", gatewayURL: url)
        XCTAssertEqual(identity.gatewayURL, url)
        XCTAssertFalse(identity.isVerified)
        XCTAssertNotEqual(identity, .codex("home"))
        for port in [1, 65535] {
            let other = "http://127.0.0.1:\(port)/v1"
            let gateway = CloudIdentity(provider: .codex, codexProvider: "home", gatewayURL: other)
            XCTAssertEqual(gateway.gatewayURL, other)
            XCTAssertNotEqual(identity, gateway)
        }
        XCTAssertNil(CloudIdentity(provider: .codex, codexProvider: " ", gatewayURL: url).gatewayURL)
        XCTAssertNil(CloudIdentity(provider: .openAI, codexProvider: "home", gatewayURL: url).gatewayURL)
        XCTAssertNil(CloudIdentity(provider: .codex, codexProvider: "home", userID: "user", gatewayURL: url).gatewayURL)
        for invalid in ["http://localhost:8000/v1", "http://127.0.0.2:8000/v1", "https://127.0.0.1:8000/v1",
                        "http://name@127.0.0.1:8000/v1", "http://127.0.0.1/v1", "http://127.0.0.1:0/v1",
                        "http://127.0.0.1:65536/v1", "http://127.0.0.1:08000/v1", "http://127.0.0.1:+8000/v1",
                        url + "/", url + "?x", url + "#x", url + " ", " " + url] {
            XCTAssertNil(CloudIdentity(provider: .codex, codexProvider: "home", gatewayURL: invalid).gatewayURL, invalid)
        }
        let decoder = JSONDecoder()
        let old = Data(#"{"provider":"codex","codexProvider":"home"}"#.utf8)
        let unsafe = Data(#"{"provider":"codex","codexProvider":"home","gatewayURL":"http://127.0.0.1:8000/v1?x"}"#.utf8)
        XCTAssertEqual(try decoder.decode(CloudIdentity.self, from: old), .codex("home"))
        XCTAssertNil(try decoder.decode(CloudIdentity.self, from: unsafe).gatewayURL)
        XCTAssertEqual(try decoder.decode(CloudIdentity.self, from: JSONEncoder().encode(identity)), identity)
    }

    func testCodexGatewayPinMustStillMatchBeforeFirstSlice() async throws {
        let cli = backend(.codex)
        try fakeGateway(config: gatewayConfig)
        let expected = try await CodexAudioTranscriber.configuredIdentity(backend: cli)
        XCTAssertEqual(expected, CloudIdentity(provider: .codex, codexProvider: "home", gatewayURL: "http://127.0.0.1:8000/v1"))
        let url = try codexRecording()
        for config in [missingConfig,
                       gatewayConfig.replacingOccurrences(of: ":8000", with: ":8001"),
                       gatewayConfig.replacingOccurrences(of: #""model_provider":"home""#, with: #""model_provider":"other""#),
                       gatewayConfig.replacingOccurrences(of: "false", with: "true"),
                       gatewayConfig.replacingOccurrences(of: "false", with: "0"),
                       gatewayConfig.replacingOccurrences(of: "false", with: #"false,"query_params":{"route":"other"}"#)] {
            try fakeGateway(config: config)
            do {
                _ = try await CodexAudioTranscriber.transcribe(url: url, backend: cli, expected: expected,
                                                              resume: CloudResume(), progress: { _ in }) { _ in }
                XCTFail("The gateway changed after consent")
            } catch { XCTAssertEqual(error as? CloudTranscriptionError, .codexProviderChanged) }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: bin.appendingPathComponent("turns").path))
    }

    func testCodexAPIKeyOrMissingConfigStaysManual() async throws {
        let apiKey = #"{"id":6,"result":{"account":{"type":"apiKey"},"userId":null,"requiresOpenaiAuth":false}}"#
        let cli = backend(.codex)
        let authRequired = gatewayAccount.replacingOccurrences(of: "false", with: "true")
        let differentDefault = gatewayConfig.replacingOccurrences(of: #""model_provider":"home""#, with: #""model_provider":"other""#)
        for (account, config) in [(apiKey, gatewayConfig), (authRequired, gatewayConfig),
                                  (gatewayAccount, missingConfig), (gatewayAccount, differentDefault)] {
            try fakeGateway(config: config, account: account)
            let identity = try await CodexAudioTranscriber.configuredIdentity(backend: cli)
            XCTAssertEqual(identity, .codex("home"))
            let result = try await CodexAudioTranscriber.transcribe(url: codexRecording(), backend: cli, expected: identity,
                                                                    resume: CloudResume(), progress: { _ in }) { _ in }
            XCTAssertEqual(result.segments.first?.text, "Hello")
        }
    }

    func testCodexStopsBeforeSecondSliceWhenGatewayPortChanges() async throws {
        try fakeGateway(config: gatewayConfig, afterFirstSlice: gatewayConfig.replacingOccurrences(of: ":8000", with: ":8001"))
        let cli = backend(.codex)
        let expected = try await CodexAudioTranscriber.configuredIdentity(backend: cli)
        XCTAssertFalse(expected.isVerified)
        XCTAssertEqual(expected.gatewayURL, "http://127.0.0.1:8000/v1")
        do {
            _ = try await CodexAudioTranscriber.transcribe(url: codexRecording(seconds: 100), backend: cli, expected: expected,
                                                          resume: CloudResume(), progress: { _ in }) { _ in }
            XCTFail("The second slice needs consent for the new port")
        } catch { XCTAssertEqual(error as? CloudTranscriptionError, .codexProviderChanged) }
        XCTAssertEqual(try String(contentsOf: bin.appendingPathComponent("turns"), encoding: .utf8), "audio\n")
    }

    func testCodexResumesAfterSavedSlicesWithTheirReferences() async throws {
        try fake("codex", audioHandshake + (try audioCompletion(#"{"turns":[{"start":0,"end":1,"voice":"A","text":"Weiter","sound":""}]}"#)))
        let url = try codexRecording(seconds: 100)
        var resume = CloudResume()
        resume.sections = [CloudSection(start: 0, end: 90 * 16_000, segments: [TranscriptSegment(start: 0, end: 2, text: "Vorher")])]
        resume.references = AstraReferences()
        let saved = OSAllocatedUnfairLock(initialState: [CloudResume]())
        let output = try await CodexAudioTranscriber.transcribe(url: url, backend: backend(.codex), expected: .codex("first"),
                                                               resume: resume, progress: { _ in }) { state in
            saved.withLock { $0.append(state) }
        }
        XCTAssertTrue(output.finished)
        XCTAssertEqual(output.segments.map(\.text), ["Vorher", "Weiter"])
        XCTAssertEqual(output.sections.count, 2, "only the last ten seconds were sent")
        XCTAssertEqual(output.sections[1].start, 90 * 16_000)
        XCTAssertEqual(output.segments[1].start, 90, accuracy: 0.01)
        XCTAssertEqual(saved.withLock { $0.first?.sections.count }, 2, "each slice is saved before the next one")
    }

    func testCodexAudioRejectsMalformedTurnsAndRecordingsWithoutSpeech() async throws {
        let cases: [(String, CloudTranscriptionError)] = [
            ("plain text", .invalidResponse),
            (#"{"turns":[{"start":0,"end":1,"voice":"A","text":"Hi"}]}"#, .invalidResponse),
            (#"{"turns":[{"start":0,"end":1,"voice":"Alex","text":"Hi","sound":""}]}"#, .invalidResponse),
            (#"{"turns":[{"start":0,"end":2,"voice":"A","text":"Hi","sound":""}]}"#, .invalidResponse),
            (#"{"turns":[{"start":-1,"end":1,"voice":"A","text":"Hi","sound":""}]}"#, .invalidResponse),
            (#"{"turns":[{"start":0.8,"end":0.5,"voice":"A","text":"Hi","sound":""}]}"#, .invalidResponse),
            (#"{"turns":[{"start":0,"end":1e999,"voice":"A","text":"Hi","sound":""}]}"#, .invalidResponse),
            (#"{"turns":[{"start":0,"end":1,"voice":"","text":"","sound":"Lachen"}]}"#, .noSpeech),
            (#"{"turns":[]}"#, .noSpeech)
        ]
        for (reply, expected) in cases {
            try fake("codex", audioHandshake + audioCompletion(reply))
            do {
                _ = try await CodexAudioTranscriber.transcribe(url: codexRecording(), backend: backend(.codex),
                                                              expectedProvider: "first") { _ in }
                XCTFail("Unexpected success for \(reply)")
            } catch {
                XCTAssertEqual(error as? CloudTranscriptionError, expected, reply)
            }
        }
    }

    func testCodexAudioKeepsReferenceClipsSeparateAndOffsetsTheTarget() async throws {
        let first = #"""
        {"turns":[
            {"start":1,"end":8,"voice":"B","text":"Testing","sound":""},
            {"start":9,"end":14,"voice":"C","text":"Auch","sound":"leise"},
            {"start":15,"end":22,"voice":"D","text":"One","sound":""},
            {"start":16,"end":21,"voice":"E","text":"Two","sound":""},
            {"start":30,"end":34,"voice":"A","text":"Hallo","sound":""}
        ]}
        """#
        let second = #"{"turns":[{"start":2,"end":3,"voice":"A","text":"Wieder da","sound":""}]}"#
        let script = audioHandshake + """
        if [ -e "$OPENBEAN_CLI_WORK/started" ]; then
          \(try audioCompletion(second))
        else
          touch "$OPENBEAN_CLI_WORK/started"
          \(try audioCompletion(first))
        fi
        """
        try fake("codex", script)
        let output = try await CodexAudioTranscriber.transcribe(url: codexRecording(seconds: 100),
                                                               backend: backend(.codex), expectedProvider: "first") { _ in }
        let last = try XCTUnwrap(output.last)
        XCTAssertEqual(output.first?.cloudWindow, 0...90)
        XCTAssertEqual(last.cloudWindow?.lowerBound, 90)
        XCTAssertEqual(try XCTUnwrap(last.cloudWindow?.upperBound), 100, accuracy: 0.05)
        XCTAssertEqual(last.start, 92)
        XCTAssertEqual(last.end, 93)
        XCTAssertEqual(last.text, "Wieder da")
        let input = try XCTUnwrap(capturedTurn()["input"] as? [[String: String]])
        XCTAssertEqual(input.compactMap { $0["type"] }, ["text", "text", "audio", "text", "audio", "text", "audio"])
        guard input.count == 7 else { return }
        XCTAssertTrue(input[1]["text"]?.contains("REFERENCE voice A") == true)
        XCTAssertTrue(input[3]["text"]?.contains("REFERENCE voice B") == true)
        XCTAssertTrue(input[5]["text"]?.contains("TARGET") == true)
        for (i, seconds) in [(2, 3.5), (4, 4), (6, 10)] {
            let url = try XCTUnwrap(input[i]["url"])
            let wave = try XCTUnwrap(Data(base64Encoded: String(url.dropFirst("data:audio/wav;base64,".count))))
            XCTAssertTrue(wave.starts(with: "RIFF".utf8))
            XCTAssertEqual(Double(wave.count - 44) / 32_000, seconds, accuracy: 0.05)
        }
    }

    func testCodexTranscribesAllDictationButNeverReusesItAsAVoiceExample() async throws {
        let reply = #"{"turns":[{"start":0,"end":3,"voice":"A","text":"Test","sound":""}]}"#
        try fake("codex", audioHandshake + audioCompletion(reply))
        let output = try await CodexAudioTranscriber.transcribe(url: codexRecording(seconds: 15),
                                                               backend: backend(.codex), expectedProvider: "first",
                                                               dictationWindows: [0..<6]) { _ in }
        XCTAssertEqual(output.map(\.start), [0, 6])
        XCTAssertEqual(output.first?.cloudWindow, 0...6)
        XCTAssertEqual(try XCTUnwrap(output.last?.cloudWindow?.upperBound), 15, accuracy: 0.05)
        let input = try XCTUnwrap(capturedTurn()["input"] as? [[String: String]])
        XCTAssertEqual(input.compactMap { $0["url"] }.count, 1)
    }

    func testCodexAudioSamplesAtMostFourVoicesFromTheCorrectSlice() throws {
        let samples = (0..<25).flatMap { second in
            [Int16](repeating: Int16(second), count: 16_000)
        }
        let slice = CloudAudio.Slice(window: 90...115, samples: samples[...])
        let turns = ["A", "B", "C", "D", "E"].enumerated().map { index, label in
            let start = 90 + Double(index * 5)
            return TranscriptSegment(start: start, end: start + 5, text: "Hi", speakerLabel: label)
        }
        var references = AstraReferences()
        references.learn(from: turns, in: slice)
        let target = CloudAudio.Slice(window: 115...116, samples: [Int16](repeating: 100, count: 16_000)[...])
        let attachments = references.input(for: target).compactMap { $0["url"] }
        XCTAssertEqual(attachments.count, 5)
        for (url, firstSample) in zip(attachments, [0, 5, 10, 15, 100]) {
            let wave = try XCTUnwrap(Data(base64Encoded: String(url.dropFirst("data:audio/wav;base64,".count))))
            XCTAssertEqual(wave[44], UInt8(firstSample))
            XCTAssertEqual(wave[wave.count - 2], UInt8(firstSample == 100 ? 100 : firstSample + 4))
        }
        XCTAssertEqual(AstraReferences().input(for: target).compactMap { $0["url"] }.count, 1)
    }

    func testCodexAudioRejectsAPartialAnswerAndUnsupportedModels() async throws {
        let failed = audioHandshake + #"""
        echo '{"method":"item/completed","params":{"threadId":"fixture","turnId":"one","item":{"type":"agentMessage","text":"partial"}}}'
        echo '{"method":"turn/completed","params":{"threadId":"fixture","turn":{"id":"one","status":"failed"}}}'
        """#
        let unsupported = audioHandshake.replacingOccurrences(of: #"["text","audio"]"#, with: #"["text"]"#)
        for script in [failed, unsupported] {
            try fake("codex", script)
            do {
                _ = try await CodexAudioTranscriber.transcribe(url: codexRecording(), backend: backend(.codex),
                                                              expectedProvider: "first") { _ in }
                XCTFail("No transcript should be available")
            } catch {
                XCTAssertEqual(error as? CloudTranscriptionError, .codexUnavailable)
            }
        }
    }

    func testCodexAudioCancellationClosesTheStream() async throws {
        try fake("codex", audioHandshake + "exec sleep 60\n")
        let url = try codexRecording()
        let cli = backend(.codex)
        let task = Task {
            try await CodexAudioTranscriber.transcribe(url: url, backend: cli, expectedProvider: "first") { _ in }
        }
        try await Task.sleep(for: .milliseconds(500))
        task.cancel()
        let result = await task.result
        XCTAssertThrowsError(try result.get()) { XCTAssertTrue($0 is CancellationError) }
    }

    func testCodexProviderSwitchStopsBeforeSendingAnotherSlice() async throws {
        let script = audioHandshake.replacingOccurrences(of: #"IFS= read -r start"#, with: #"""
        IFS= read -r start
        if [ -e "$OPENBEAN_CLI_WORK/started" ]; then
          touch "$(dirname "$0")/second"
          echo '{"id":3,"result":{"modelProvider":"second","model":"gpt-6.3-astra","thread":{"id":"fixture"}}}'
          if IFS= read -r next; then touch "$(dirname "$0")/leaked"; fi
          exit 0
        fi
        touch "$OPENBEAN_CLI_WORK/started"
        """#)
        let reply = #"{"turns":[{"start":0,"end":5,"voice":"A","text":"First","sound":""}]}"#
        try fake("codex", script + #"touch "$(dirname "$0")/first""# + "\n" + audioCompletion(reply))
        do {
            _ = try await CodexAudioTranscriber.transcribe(url: codexRecording(seconds: 100), backend: backend(.codex),
                                                          expectedProvider: "first") { _ in }
            XCTFail("Changing the configured provider should discard the partial result")
        } catch {
            XCTAssertEqual(error as? CloudTranscriptionError, .codexProviderChanged)
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: bin.appendingPathComponent("first").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: bin.appendingPathComponent("second").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: bin.appendingPathComponent("leaked").path))
    }

    func testTimeoutKillsTheWholeProcessGroup() async throws {
        // 脚本在后台再起一个睡眠进程并记下它的 pid：超时后两个都要被杀掉
        let pidFile = bin.appendingPathComponent("child.pid")
        try fake("claude", "sleep 60 & echo $! > '\(pidFile.path)'; wait")
        let b = backend(.claudeCode)
        let t0 = Date()
        do {
            _ = try await b.call(LLMRequest(system: "s", user: "u", maxTokens: 10), timeout: 1)
            XCTFail("expected a timeout")
        } catch {
            XCTAssertEqual((error as? URLError)?.code, .timedOut)
        }
        XCTAssertLessThan(Date().timeIntervalSince(t0), 10)
        let child = try XCTUnwrap(Int32(String(contentsOf: pidFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)))
        // 被杀的子进程要等 launchd 回收才消失，忙的时候不止一秒：最多等 10 秒
        for _ in 0..<100 where kill(child, 0) == 0 { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertEqual(kill(child, 0), -1, "the background child was killed too")
    }

    func testCancelKillsTheProcess() async throws {
        try fake("claude", "exec sleep 60")
        let b = backend(.claudeCode)
        let task = Task { try await b.call(LLMRequest(system: "s", user: "u", maxTokens: 10), timeout: 60) }
        try await Task.sleep(for: .milliseconds(500))
        let t0 = Date()
        task.cancel()
        let result = await task.result
        XCTAssertLessThan(Date().timeIntervalSince(t0), 5)
        XCTAssertThrowsError(try result.get()) { XCTAssertTrue($0 is CancellationError, "\($0)") }
    }
}

/// 真跑这台 Mac 上装的 claude / codex（经用户的登录 shell）：OPENBEAN_REAL_CLI=claudeCode,codex swift test --filter CLIBackendRealTests
final class CLIBackendRealTests: XCTestCase {
    func testRealConversationSummary() async throws {
        let wanted = (ProcessInfo.processInfo.environment["OPENBEAN_REAL_CLI"] ?? "").split(separator: ",").compactMap { AgentCLI(rawValue: String($0)) }
        try XCTSkipIf(wanted.isEmpty, "set OPENBEAN_REAL_CLI to run the installed CLIs")
        let transcript = """
            [00:00] Anna: Can you send me the budget draft by Friday?
            [00:05] Ben: Yes, I'll send it Thursday evening. We agreed to cap the venue at 2,000 euros.
            [00:12] Anna: Good. Then I'll book the venue in Leipzig next week.
            """
        let request = LLMRequest(system: ConversationSummarizer.segmentPrompt() + "\nWrite in English.", user: "Transcript:\n" + transcript,
                                 maxTokens: 800, shape: ConversationSummarizer.shape())
        for cli in wanted {
            let b = CLIBackend(cli)
            let status = await b.status(force: true)
            print("[\(cli.name)] status: \(status)")
            let t0 = Date()
            let reply = try await b.open(timeout: b.defaultTimeout).complete(request)
            print("[\(cli.name)] \(String(format: "%.1f", Date().timeIntervalSince(t0))) s, model \(b.modelName), reply: \(reply.text)")
            XCTAssertNotNil(ConversationSummarizer.parse(reply.text), "\(cli.name) replied with a usable conversation summary")
        }
    }
}
