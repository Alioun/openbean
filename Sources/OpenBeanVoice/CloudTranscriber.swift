// SPDX-License-Identifier: Apache-2.0

#if os(macOS)
import Foundation

public enum CloudTranscriptionProvider: String, CaseIterable, Codable, Sendable {
    case deepgram, openAI, codex
}

public enum CloudTranscriptionError: Error, Equatable {
    case invalidKey, rateLimited, rejected, unavailable, invalidAudio, noSpeech, invalidResponse
    case codexUnavailable, codexProviderChanged, codexAccountChanged

    /// The request may have reached the provider, but no usable result came back.
    public var isUncertain: Bool { [.unavailable, .invalidResponse, .codexUnavailable].contains(self) }
}

/// One finished request. Its words are kept so a later attempt never sends this audio again.
public struct CloudSection: Codable, Equatable, Sendable {
    /// 16 kHz sample offsets in the decoded recording.
    public let start: Int
    public let end: Int
    public let segments: [TranscriptSegment]
}

/// Progress of one recording that survives cancellation and a restart.
public struct CloudResume: Codable, Equatable, Sendable {
    public internal(set) var sections: [CloudSection] = []
    public internal(set) var finished = false
    /// Astra's voice examples from earlier sections, so later sections keep the same letters.
    var references: AstraReferences?

    public init() {}

    public var nextSample: Int { sections.last?.end ?? 0 }
    public var segments: [TranscriptSegment] { sections.flatMap(\.segments) }
    var hasSpeech: Bool { sections.contains { $0.segments.contains { !$0.text.isEmpty } } }
}

public enum CloudTranscriber {
    public typealias Save = @Sendable (CloudResume) async throws -> Void

    public static func transcribe(url: URL, provider: CloudTranscriptionProvider, apiKey: String,
                                  expectedProvider: String? = nil, dictationWindows: [Range<Double>] = [],
                                  progress: @escaping @Sendable (Double) -> Void) async throws -> [TranscriptSegment] {
        if provider == .codex {
            guard let expectedProvider, !expectedProvider.isEmpty else { throw CloudTranscriptionError.codexUnavailable }
            return try await CodexAudioTranscriber.transcribe(url: url, expectedProvider: expectedProvider,
                                                              dictationWindows: dictationWindows, progress: progress)
        }
        return try await transcribe(url: url, provider: provider, apiKey: apiKey, identity: nil,
                                    dictationWindows: dictationWindows, resume: CloudResume(),
                                    progress: progress) { _ in }.segments
    }

    /// Sends only the audio after `resume`. `save` runs after every finished section, before the next upload.
    public static func transcribe(url: URL, provider: CloudTranscriptionProvider, apiKey: String,
                                  identity: CloudIdentity?, dictationWindows: [Range<Double>] = [],
                                  resume: CloudResume, progress: @escaping @Sendable (Double) -> Void,
                                  save: Save) async throws -> CloudResume {
        if provider == .codex {
            guard let identity, identity.provider == .codex, identity.codexProvider != nil else {
                throw CloudTranscriptionError.codexUnavailable
            }
            return try await CodexAudioTranscriber.transcribe(url: url, expected: identity, dictationWindows: dictationWindows,
                                                              resume: resume, progress: progress, save: save)
        }
        let session = makeSession(uploadProgress: provider == .deepgram ? progress : nil)
        defer { session.invalidateAndCancel() }
        return try await transcribe(url: url, provider: provider, apiKey: apiKey, resume: resume,
                                    progress: progress, save: save) { request, body in
            switch body {
            case .file(let url): try await session.upload(for: request, fromFile: url)
            case .data(let data): try await session.upload(for: request, from: data)
            }
        }
    }

    static func makeSession(uploadProgress: (@Sendable (Double) -> Void)? = nil) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 600
        return URLSession(configuration: config, delegate: UploadDelegate(progress: uploadProgress), delegateQueue: nil)
    }

    final class UploadDelegate: NSObject, URLSessionTaskDelegate {
        let progress: (@Sendable (Double) -> Void)?

        init(progress: (@Sendable (Double) -> Void)?) { self.progress = progress }

        func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
                        totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
            guard totalBytesExpectedToSend > 0 else { return }
            // Deepgram still has to return a transcript after the upload finishes.
            progress?(min(Double(totalBytesSent) / Double(totalBytesExpectedToSend), 0.99))
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    enum Body {
        case file(URL)
        case data(Data)
    }

    typealias Upload = (URLRequest, Body) async throws -> (Data, URLResponse)

    static func transcribe(url: URL, provider: CloudTranscriptionProvider, apiKey: String,
                           progress: @Sendable (Double) -> Void, upload: Upload) async throws -> [TranscriptSegment] {
        try await transcribe(url: url, provider: provider, apiKey: apiKey, resume: CloudResume(),
                             progress: progress, save: { _ in }, upload: upload).segments
    }

    static func transcribe(url: URL, provider: CloudTranscriptionProvider, apiKey: String, resume: CloudResume,
                           progress: @Sendable (Double) -> Void, save: Save, upload: Upload) async throws -> CloudResume {
        try Task.checkCancellation()
        guard !apiKey.isEmpty, apiKey.utf8.allSatisfy({ (33...126).contains($0) }) else {
            throw CloudTranscriptionError.invalidKey
        }
        guard CloudAudio.isRecording(url) else { throw CloudTranscriptionError.invalidAudio }
        progress(0)
        var state = resume
        do {
            switch provider {
            case .deepgram:
                guard !state.finished else { break }
                let endpoint = "https://api.eu.deepgram.com/v1/listen?model=nova-3&language=multi"
                    + "&language_hint=de&language_hint=en&mip_opt_out=true&smart_format=true"
                var request = URLRequest(url: URL(string: endpoint)!)
                request.httpMethod = "POST"
                request.setValue("Token \(apiKey)", forHTTPHeaderField: "Authorization")
                request.setValue("audio/ogg", forHTTPHeaderField: "Content-Type")
                // Recorder durations are UInt32 milliseconds. Allow a second for rounding
                // when the container supplies a more precise duration.
                let limit = Double(UInt32.max) / 1000
                let seconds = (try? CloudAudio(url).estimatedDuration) ?? limit
                let reply: DeepgramReply = try await send(request, .file(url), upload)
                // Deepgram takes the whole file in one request, so it is one section.
                state.sections = [CloudSection(start: 0, end: Int(min(seconds, limit) * 16_000),
                                               segments: try reply.segments(maxEnd: min(limit, seconds + 1)))]
                state.finished = true
                try await save(state)
            case .openAI:
                state = try await transcribeSlices(url, resume: state, progress: progress, save: save) { wave in
                    try await openAI(wave, apiKey, upload)
                }
            case .codex:
                // Codex authenticates in the user's shell and never receives an API key from the sheet.
                throw CloudTranscriptionError.codexUnavailable
            }
        } catch {
            throw mapped(error, fallback: .unavailable)
        }
        try Task.checkCancellation()
        guard state.hasSpeech else { throw CloudTranscriptionError.noSpeech }
        progress(1)
        return state
    }

    static func mapped(_ error: Error, fallback: CloudTranscriptionError) -> Error {
        if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled {
            return CancellationError()
        }
        if error is CloudTranscriptionError || error is CloudDraftError { return error }
        return fallback
    }

    private static func send<Response: Decodable>(_ request: URLRequest, _ body: Body,
                                                   _ upload: Upload) async throws -> Response {
        try Task.checkCancellation()
        let (data, response) = try await upload(request, body)
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else { throw CloudTranscriptionError.invalidResponse }
        switch http.statusCode {
        case 200:
            guard let reply = try? JSONDecoder().decode(Response.self, from: data) else {
                throw CloudTranscriptionError.invalidResponse
            }
            return reply
        case 401, 403: throw CloudTranscriptionError.invalidKey
        case 429: throw CloudTranscriptionError.rateLimited
        case 408, 500...599: throw CloudTranscriptionError.unavailable
        default: throw CloudTranscriptionError.rejected
        }
    }

    static func transcribeSlices(_ url: URL, resume: CloudResume, progress: @Sendable (Double) -> Void, save: Save,
                                 recognize: (Data) async throws -> String) async throws -> CloudResume {
        guard !resume.finished else { return resume }
        let audio = try CloudAudio(url)
        try audio.skip(to: resume.nextSample)
        var state = resume
        while let slice = try audio.nextSlice(targetSeconds: 30) {
            try Task.checkCancellation()
            let first = state.nextSample
            let text = try await recognize(slice.wave).trimmingCharacters(in: .whitespacesAndNewlines)
            // Keep a finished answer even when the user cancels right now. It is already paid for.
            let words = text.isEmpty ? [] : [TranscriptSegment(start: slice.window.lowerBound, end: slice.window.upperBound, text: text)]
            state.sections.append(CloudSection(start: first, end: audio.sample, segments: words))
            try await save(state)
            try Task.checkCancellation()
            progress(min(audio.position / audio.estimatedDuration, 0.99))
        }
        guard audio.sample > 0 else { throw CloudTranscriptionError.invalidAudio }
        state.finished = true
        try await save(state)
        return state
    }

    private static func openAI(_ wave: Data, _ key: String, _ upload: Upload) async throws -> String {
        struct Reply: Decodable { let text: String }
        let boundary = UUID().uuidString
        var request = URLRequest(url: URL(string: "https://api.openai.com/v1/audio/transcriptions")!)
        request.httpMethod = "POST"
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        var body = Data()
        for (name, value) in [("model", "gpt-transcribe"), ("languages[]", "de"), ("languages[]", "en")] {
            body += Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8)
        }
        body += Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"audio.wav\"\r\n".utf8)
        body += Data("Content-Type: audio/wav\r\n\r\n".utf8)
        body += wave
        body += Data("\r\n--\(boundary)--\r\n".utf8)
        let reply: Reply = try await send(request, .data(body), upload)
        return reply.text
    }
}

private struct DeepgramReply: Decodable {
    struct Results: Decodable { let channels: [Channel] }
    struct Channel: Decodable { let alternatives: [Alternative] }
    struct Alternative: Decodable {
        let transcript: String
        let words: [Word]
    }
    struct Word: Decodable {
        let word: String
        let punctuated_word: String?
        let start: Double
        let end: Double
    }
    let results: Results

    func segments(maxEnd: Double) throws -> [TranscriptSegment] {
        guard let alternative = results.channels.first?.alternatives.first else {
            throw CloudTranscriptionError.invalidResponse
        }
        let transcript = alternative.transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard alternative.words.isEmpty == transcript.isEmpty else {
            throw CloudTranscriptionError.invalidResponse
        }
        var segments: [TranscriptSegment] = []
        var line = TranscriptSegment(start: 0, end: 0, text: "")
        var lastStart: Double = 0
        for word in alternative.words {
            try Task.checkCancellation()
            let text = (word.punctuated_word ?? word.word).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, word.start.isFinite, word.end.isFinite, word.end <= maxEnd,
                  word.start >= lastStart, word.end > word.start, word.end >= line.end else {
                throw CloudTranscriptionError.invalidResponse
            }
            lastStart = word.start
            if !line.text.isEmpty && (word.start - line.end >= 0.8 || word.end - line.start > 15
                                      || line.text.count + 1 + text.count > 160) {
                segments.append(line)
                line.text = ""
            }
            if line.text.isEmpty { line.start = word.start }
            else { line.text += " " }
            line.text += text
            line.end = word.end
            if let last = text.last, ".!?…".contains(last) {
                segments.append(line)
                line.text = ""
            }
        }
        if !line.text.isEmpty { segments.append(line) }
        return segments
    }
}
#endif
