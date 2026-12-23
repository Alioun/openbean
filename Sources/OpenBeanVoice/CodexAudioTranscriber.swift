// SPDX-License-Identifier: Apache-2.0

#if os(macOS)
import Darwin
import Foundation

/// Codex supplies its own account and provider. Use the same CLI and tool restrictions
/// as summaries, with a separate ephemeral conversation for each audio slice.
public enum CodexAudioTranscriber {
    static let model = "gpt-6.3-astra"

    public static func configuredProvider(backend: CLIBackend = CLIBackend(.codex)) async throws -> String {
        guard let provider = try await configuredIdentity(backend: backend).codexProvider else {
            throw CloudTranscriptionError.codexUnavailable
        }
        return provider
    }

    /// The provider and any account, workspace or local gateway. No audio is sent.
    public static func configuredIdentity(backend: CLIBackend = CLIBackend(.codex)) async throws -> CloudIdentity {
        try await withCLI(backend) { command, env, directory in
            try await backend.runner.exchange(command, environment: env, timeout: 60) { stream in
                try CodexAudioSession(stream).start(directory: directory, expected: nil).identity
            }
        }
    }

    public static func transcribe(url: URL, backend: CLIBackend = CLIBackend(.codex), expectedProvider: String,
                                  dictationWindows: [Range<Double>] = [],
                                  progress: @Sendable (Double) -> Void) async throws -> [TranscriptSegment] {
        let identity = try await configuredIdentity(backend: backend)
        guard identity.codexProvider == expectedProvider else { throw CloudTranscriptionError.codexProviderChanged }
        return try await transcribe(url: url, backend: backend, expected: identity, dictationWindows: dictationWindows,
                                    resume: CloudResume(), progress: progress) { _ in }.segments
    }

    /// Every slice starts a fresh Codex process and checks the destination before it sends audio.
    public static func transcribe(url: URL, backend: CLIBackend = CLIBackend(.codex), expected: CloudIdentity,
                                  dictationWindows: [Range<Double>] = [], resume: CloudResume,
                                  progress: @Sendable (Double) -> Void,
                                  save: CloudTranscriber.Save) async throws -> CloudResume {
        try Task.checkCancellation()
        guard CloudAudio.isRecording(url) else { throw CloudTranscriptionError.invalidAudio }
        progress(0)
        return try await withCLI(backend) { command, env, directory in
            var state = resume
            if !state.finished {
                let audio = try CloudAudio(url)
                try audio.skip(to: state.nextSample)
                var references = state.references ?? AstraReferences()
                let boundaries = dictationWindows.flatMap { [$0.lowerBound, $0.upperBound] }.sorted()
                while let slice = try audio.nextSlice(targetSeconds: 90, endingBy: boundaries.first { $0 > audio.position }) {
                    let first = state.nextSample
                    let turns = try await backend.runner.exchange(command, environment: env, timeout: 180) { [references] stream in
                        let session = CodexAudioSession(stream)
                        let thread = try session.start(directory: directory, expected: expected)
                        return try session.transcribe(slice, references: references, threadID: thread.id)
                    }
                    // Dictation is transcribed in full but never replayed to label speakers in later slices.
                    let target = slice.window.lowerBound..<slice.window.upperBound
                    if !dictationWindows.contains(where: { $0.overlaps(target) }) {
                        references.learn(from: turns, in: slice)
                    }
                    state.sections.append(CloudSection(start: first, end: audio.sample, segments: turns))
                    state.references = references
                    try await save(state)
                    try Task.checkCancellation()
                    progress(min(audio.position / audio.estimatedDuration, 0.99))
                }
                guard audio.sample > 0 else { throw CloudTranscriptionError.invalidAudio }
                state.finished = true
                try await save(state)
            }
            try Task.checkCancellation()
            guard state.hasSpeech else { throw CloudTranscriptionError.noSpeech }
            progress(1)
            return state
        }
    }

    private static func withCLI<T>(_ backend: CLIBackend,
                                   run: (String, [String: String], String) async throws -> T) async throws -> T {
        try Task.checkCancellation()
        do {
            let servers = try await backend.listCodexMCPServers().get()
            let args = ["app-server", "--stdio", "-c", "project_doc_max_bytes=0", "-c", "'web_search=\"disabled\"'"]
                + CLICommand.codexToolRestrictions(mcpServers: servers)
            let command = "cd \"$\(CLICommand.workVar)\" && codex " + args.joined(separator: " ")
            let files = try CLIFiles.make()
            defer { files.remove() }
            let directory = files.work.path
            let env = backend.environment.merging(files.environment) { $1 }
            return try await run(command, env, directory)
        } catch {
            throw CloudTranscriber.mapped(error, fallback: .codexUnavailable)
        }
    }
}

/// A single Codex app-server stdio connection. Audio travels inline over the socket.
/// Only the final answer of a successfully completed turn is a transcript.
private final class CodexAudioSession {
    typealias Object = [String: Any]
    private let stream: FileHandle
    private var buffer = Data()
    private let unavailable = CloudTranscriptionError.codexUnavailable

    init(_ stream: FileHandle) { self.stream = stream }

    func start(directory: String, expected: CloudIdentity?) throws -> (identity: CloudIdentity, id: String) {
        // Experimental fields carry the ChatGPT workspace in account/read.
        _ = try request(1, "initialize", ["clientInfo": ["name": "openbean", "title": "OpenBean", "version": "1.0"],
                                          "capabilities": ["experimentalApi": true]])
        try send(["method": "initialized", "params": Object()])
        let models = try request(2, "model/list", ["includeHidden": true, "limit": 200])
        let model = CodexAudioTranscriber.model
        guard let entries = models["data"] as? [Object], entries.contains(where: {
            $0["model"] as? String == model && ($0["inputModalities"] as? [String])?.contains("audio") == true
        }) else { throw unavailable }
        let start = try request(3, "thread/start", [
            "model": model, "ephemeral": true, "approvalPolicy": "never", "sandbox": "read-only", "cwd": directory,
            "baseInstructions": "You transcribe audio exactly as spoken. Use only the supplied audio. No tools.",
            "developerInstructions": "Return only the transcript. Do not use tools."
        ])
        // A fresh CLI can pick up a provider or account switch. Check before sending any audio.
        guard let provider = start["modelProvider"] as? String,
              !provider.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw unavailable }
        if let expected, expected.codexProvider != provider { throw CloudTranscriptionError.codexProviderChanged }
        guard start["model"] as? String == model, let thread = start["thread"] as? Object,
              let id = thread["id"] as? String, !id.isEmpty else { throw unavailable }
        // Older CLIs lack account/read, and API-key logins report no user. Both leave the IDs empty.
        let account = try request(6, "account/read", ["refreshToken": false], optional: true) ?? [:]
        let routing = account["workspaceRouting"] as? Object
            ?? (account["account"] as? Object)?["workspaceRouting"] as? Object
        var gatewayURL: String?
        if account["account"] is NSNull, account["userId"] is NSNull, isFalse(account["requiresOpenaiAuth"]) {
            gatewayURL = try localGateway(directory: directory, provider: provider, expected: expected)
        }
        let identity = CloudIdentity(provider: .codex, codexProvider: provider, userID: account["userId"] as? String,
                                     accountID: routing?["chatgptAccountId"] as? String,
                                     backendOrigin: routing?["backendOrigin"] as? String, gatewayURL: gatewayURL)
        if let expected, expected.gatewayURL != identity.gatewayURL { throw CloudTranscriptionError.codexProviderChanged }
        if let expected, expected != identity { throw CloudTranscriptionError.codexAccountChanged }
        return (identity, id)
    }

    private func localGateway(directory: String, provider: String, expected: CloudIdentity?) throws -> String? {
        let result: Object?
        do {
            result = try request(7, "config/read", ["cwd": directory, "includeLayers": false], optional: true)
        } catch where expected?.gatewayURL != nil {
            throw CloudTranscriptionError.codexProviderChanged
        }
        guard let config = result?["config"] as? Object, config["model_provider"] as? String == provider,
              let providers = config["model_providers"] as? Object, let route = providers[provider] as? Object,
              isFalse(route["requires_openai_auth"]),
              route["query_params"] == nil || route["query_params"] is NSNull else { return nil }
        return route["base_url"] as? String
    }

    private func isFalse(_ value: Any?) -> Bool {
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return false }
        return !number.boolValue
    }

    func transcribe(_ slice: CloudAudio.Slice, references: AstraReferences, threadID id: String) throws -> [TranscriptSegment] {
        let result = try request(4, "turn/start", [
            "threadId": id, "effort": "high", "input": references.input(for: slice),
            "outputSchema": AstraTranscript.schema
        ])
        guard let turn = result["turn"] as? Object, let turnID = turn["id"] as? String else { throw unavailable }
        var final: String?
        while true {
            let message = try receive()
            guard message["error"] == nil else { throw unavailable }
            guard let params = message["params"] as? Object, params["threadId"] as? String == id else { continue }
            switch message["method"] as? String {
            case "item/completed":
                guard params["turnId"] as? String == turnID, let item = params["item"] as? Object,
                      item["type"] as? String == "agentMessage", item["phase"] as? String != "commentary" else { continue }
                final = (item["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            case "turn/completed":
                guard let done = params["turn"] as? Object, done["id"] as? String == turnID,
                      done["status"] as? String == "completed", let final, !final.isEmpty else { throw unavailable }
                return try AstraTranscript.segments(from: final, in: slice.window)
            default: continue
            }
        }
    }

    private func request(_ id: Int, _ method: String, _ params: Object) throws -> Object {
        guard let result = try request(id, method, params, optional: false) else { throw unavailable }
        return result
    }

    private func request(_ id: Int, _ method: String, _ params: Object, optional: Bool) throws -> Object? {
        try send(["id": id, "method": method, "params": params])
        while true {
            let message = try receive()
            guard message["id"] as? Int == id else {
                guard message["error"] == nil else { throw unavailable }
                continue
            }
            if let result = message["result"] as? Object { return result }
            if optional, message["error"] != nil { return nil }
            throw unavailable
        }
    }

    private func send(_ message: Object) throws {
        var data = try JSONSerialization.data(withJSONObject: message, options: .withoutEscapingSlashes)
        data.append(10)
        try stream.write(contentsOf: data)
    }

    private func receive() throws -> Object {
        while true {
            if let end = buffer.firstIndex(of: 10) {
                let line = buffer.prefix(upTo: end)
                buffer.removeSubrange(...end)
                // A login shell can print a greeting before it launches Codex.
                guard let message = try? JSONSerialization.jsonObject(with: line) as? Object else { continue }
                guard message["method"] as? String != "error",
                      message["method"] == nil || message["id"] == nil else { throw unavailable }
                return message
            }
            guard buffer.count < 8 * 1024 * 1024 else { throw unavailable }
            // Read only what the server has sent. Waiting for a full buffer would
            // deadlock the handshake when the next message needs our reply.
            var chunk = [UInt8](repeating: 0, count: 65536)
            let n = Darwin.read(stream.fileDescriptor, &chunk, chunk.count)
            if n < 0 && errno == EINTR { continue }
            guard n > 0 else { throw unavailable }
            buffer.append(contentsOf: chunk.prefix(n))
        }
    }
}
#endif
