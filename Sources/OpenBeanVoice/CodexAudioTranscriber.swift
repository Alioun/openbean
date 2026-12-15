// SPDX-License-Identifier: Apache-2.0

#if os(macOS)
import Darwin
import Foundation

/// Codex supplies its own account and provider. Use the same CLI and tool restrictions
/// as summaries, with a separate ephemeral conversation for each audio slice.
public enum CodexAudioTranscriber {
    static let model = "gpt-6.3-astra"

    public static func configuredProvider(backend: CLIBackend = CLIBackend(.codex)) async throws -> String {
        try await withCLI(backend) { command, env, directory in
            try await backend.runner.exchange(command, environment: env, timeout: 60) { stream in
                try CodexAudioSession(stream).start(directory: directory, expectedProvider: nil).provider
            }
        }
    }

    public static func transcribe(url: URL, backend: CLIBackend = CLIBackend(.codex), expectedProvider: String? = nil,
                                  dictationWindows: [Range<Double>] = [],
                                  progress: @Sendable (Double) -> Void) async throws -> [TranscriptSegment] {
        try Task.checkCancellation()
        guard CloudAudio.isRecording(url) else { throw CloudTranscriptionError.invalidAudio }
        progress(0)
        let audio = try CloudAudio(url)
        return try await withCLI(backend) { command, env, directory in
            var provider = expectedProvider
            var references = AstraReferences()
            var segments: [TranscriptSegment] = []
            let boundaries = dictationWindows.flatMap { [$0.lowerBound, $0.upperBound] }.sorted()
            while let slice = try audio.nextSlice(targetSeconds: 90, endingBy: boundaries.first { $0 > audio.position }) {
                let reply = try await backend.runner.exchange(command, environment: env, timeout: 180) {
                    [provider, references] stream in
                    let session = CodexAudioSession(stream)
                    let thread = try session.start(directory: directory, expectedProvider: provider)
                    let turns = try session.transcribe(slice, references: references, threadID: thread.id)
                    return (provider: thread.provider, turns: turns)
                }
                try Task.checkCancellation()
                provider = reply.provider
                // Dictation is transcribed in full but never replayed to label speakers in later slices.
                let target = slice.window.lowerBound..<slice.window.upperBound
                if !dictationWindows.contains(where: { $0.overlaps(target) }) {
                    references.learn(from: reply.turns, in: slice)
                }
                segments += reply.turns
                progress(min(audio.position / audio.estimatedDuration, 0.99))
            }
            try Task.checkCancellation()
            guard audio.position > 0 else { throw CloudTranscriptionError.invalidAudio }
            guard segments.contains(where: { !$0.text.isEmpty }) else { throw CloudTranscriptionError.noSpeech }
            progress(1)
            return segments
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
            if Task.isCancelled || error is CancellationError { throw CancellationError() }
            throw error as? CloudTranscriptionError ?? .codexUnavailable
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

    func start(directory: String, expectedProvider: String?) throws -> (provider: String, id: String) {
        _ = try request(1, "initialize", ["clientInfo": ["name": "openbean", "title": "OpenBean", "version": "1.0"]])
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
        // A fresh CLI can pick up a provider switch. Check before sending any audio.
        guard let provider = start["modelProvider"] as? String, !provider.isEmpty else { throw unavailable }
        if let expectedProvider, expectedProvider != provider { throw CloudTranscriptionError.codexProviderChanged }
        guard start["model"] as? String == model, let thread = start["thread"] as? Object,
              let id = thread["id"] as? String, !id.isEmpty else { throw unavailable }
        return (provider, id)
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
        try send(["id": id, "method": method, "params": params])
        while true {
            let message = try receive()
            guard message["id"] as? Int == id else { continue }
            guard let result = message["result"] as? Object else { throw unavailable }
            return result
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
                guard message["error"] == nil, message["method"] as? String != "error",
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
