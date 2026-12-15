// SPDX-License-Identifier: Apache-2.0

#if os(macOS)
import Foundation

public enum CloudTranscriptionProvider: String, CaseIterable, Sendable {
    case deepgram, openAI, codex
}

public enum CloudTranscriptionError: Error, Equatable {
    case invalidKey, rateLimited, rejected, unavailable, invalidAudio, noSpeech, invalidResponse
    case codexUnavailable, codexProviderChanged
}

public enum CloudTranscriber {
    public static func transcribe(url: URL, provider: CloudTranscriptionProvider, apiKey: String,
                                  expectedProvider: String? = nil, dictationWindows: [Range<Double>] = [],
                                  progress: @escaping @Sendable (Double) -> Void) async throws -> [TranscriptSegment] {
        if provider == .codex {
            guard let expectedProvider, !expectedProvider.isEmpty else { throw CloudTranscriptionError.codexUnavailable }
            return try await CodexAudioTranscriber.transcribe(url: url, expectedProvider: expectedProvider,
                                                               dictationWindows: dictationWindows, progress: progress)
        }
        let session = makeSession(uploadProgress: provider == .deepgram ? progress : nil)
        defer { session.invalidateAndCancel() }
        return try await transcribe(url: url, provider: provider, apiKey: apiKey, progress: progress) { request, body in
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
        try Task.checkCancellation()
        guard !apiKey.isEmpty, apiKey.utf8.allSatisfy({ (33...126).contains($0) }) else {
            throw CloudTranscriptionError.invalidKey
        }
        guard CloudAudio.isRecording(url) else { throw CloudTranscriptionError.invalidAudio }
        progress(0)
        let segments: [TranscriptSegment]
        do {
            switch provider {
            case .deepgram:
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
                segments = try reply.segments(maxEnd: min(limit, seconds + 1))
            case .openAI:
                segments = try await transcribeSlices(url, progress: progress) { wave in
                    try await openAI(wave, apiKey, upload)
                }
            case .codex:
                // Codex authenticates in the user's shell and never receives an API key from the sheet.
                throw CloudTranscriptionError.codexUnavailable
            }
        } catch {
            if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled {
                throw CancellationError()
            }
            throw error as? CloudTranscriptionError ?? .unavailable
        }
        try Task.checkCancellation()
        guard !segments.isEmpty else { throw CloudTranscriptionError.noSpeech }
        progress(1)
        return segments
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

    static func transcribeSlices(_ url: URL, progress: @Sendable (Double) -> Void,
                                 recognize: (Data) async throws -> String) async throws -> [TranscriptSegment] {
        let audio = try CloudAudio(url)
        var segments: [TranscriptSegment] = []
        var start: Double = 0
        while let wave = try audio.nextWAV() {
            try Task.checkCancellation()
            let text = try await recognize(wave).trimmingCharacters(in: .whitespacesAndNewlines)
            try Task.checkCancellation()
            if !text.isEmpty {
                segments.append(TranscriptSegment(start: start, end: audio.position, text: text))
            }
            start = audio.position
            progress(min(start / audio.estimatedDuration, 0.99))
        }
        guard start > 0 else { throw CloudTranscriptionError.invalidAudio }
        return segments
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
