// SPDX-License-Identifier: Apache-2.0

#if os(macOS)
import Foundation
import OpenBeanKit
import Testing
import os
@testable import OpenBeanVoice

struct CloudTranscriberTests {
    private func recording(seconds: Int = 1) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("private-\(UUID()).ogg")
        let silence: [UInt8] = [0xf8, 0xff, 0xfe]
        try Data(OggOpus.mux(frames: Array(repeating: silence, count: seconds * 50))).write(to: url)
        return url
    }

    private func response(_ request: URLRequest, _ json: String, status: Int = 200) -> (Data, URLResponse) {
        (Data(json.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }

    @Test func openAIUploadsContiguousWAVsAndKeepsSilentTime() async throws {
        let url = try recording(seconds: 68)
        defer { try? FileManager.default.removeItem(at: url) }
        let progress = OSAllocatedUnfairLock(initialState: [Double]())
        var lengths: [Double] = []
        let result = try await CloudTranscriber.transcribe(url: url, provider: .openAI, apiKey: "test",
            progress: { value in progress.withLock { $0.append(value) } }) { request, body in
            #expect(request.url?.absoluteString == "https://api.openai.com/v1/audio/transcriptions")
            #expect(request.httpMethod == "POST")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer test")
            guard case .data(let data) = body else {
                Issue.record("Expected a multipart upload")
                throw CloudTranscriptionError.invalidAudio
            }
            #expect(data.count < 25_000_000)
            let type = try #require(request.value(forHTTPHeaderField: "Content-Type"))
            let boundary = String(type.dropFirst("multipart/form-data; boundary=".count))
            #expect(type == "multipart/form-data; boundary=\(boundary)")
            let waveStart = try #require(data.range(of: Data("RIFF".utf8))).lowerBound
            let fields = String(decoding: data[..<waveStart], as: UTF8.self)
            #expect(fields == """
            --\(boundary)\r
            Content-Disposition: form-data; name="model"\r
            \r
            gpt-transcribe\r
            --\(boundary)\r
            Content-Disposition: form-data; name="languages[]"\r
            \r
            de\r
            --\(boundary)\r
            Content-Disposition: form-data; name="languages[]"\r
            \r
            en\r
            --\(boundary)\r
            Content-Disposition: form-data; name="file"; filename="audio.wav"\r
            Content-Type: audio/wav\r
            \r

            """)
            let suffix = Data("\r\n--\(boundary)--\r\n".utf8)
            #expect(data.suffix(suffix.count) == suffix)
            let wave = Array(data[waveStart..<(data.count - suffix.count)])
            #expect(readU32(wave, 4) == wave.count - 8)
            #expect(readU16(wave, 20) == 1)
            #expect(readU16(wave, 22) == 1)
            #expect(readU32(wave, 24) == 16_000)
            #expect(readU16(wave, 34) == 16)
            #expect(readU32(wave, 40) == wave.count - 44)
            lengths.append(Double(wave.count - 44) / 32_000)
            let texts = ["Hallo", " ", "Hello"]
            return response(request, #"{"text":"\#(texts[(lengths.count - 1) % 3])"}"#)
        }
        try #require(lengths.count == 3)
        #expect(lengths[0] >= 20 && lengths[0] <= 35)
        #expect(abs(lengths.reduce(0, +) - 68) < 0.05)
        try #require(result.count == 2)
        #expect(result[0] == TranscriptSegment(start: 0, end: lengths[0], text: "Hallo"))
        #expect(result[1].text == "Hello")
        #expect(abs(result[1].start - lengths[0] - lengths[1]) < 0.0001)
        #expect(abs(result[1].end - lengths.reduce(0, +)) < 0.0001)
        let values = progress.withLock { $0 }
        #expect(values.first == 0)
        #expect(values.last == 1)
        #expect(values == values.sorted())
        #expect(values.contains { $0 > 0 && $0 < 1 })
    }

    @Test func deepgramUsesEUFileUploadAndWordTimes() async throws {
        let url = try recording(seconds: 21)
        defer { try? FileManager.default.removeItem(at: url) }
        let result = try await CloudTranscriber.transcribe(url: url, provider: .deepgram, apiKey: "test",
                                                           progress: { _ in }) { request, body in
            #expect(request.url?.absoluteString == "https://api.eu.deepgram.com/v1/listen?model=nova-3&language=multi&language_hint=de&language_hint=en&mip_opt_out=true&smart_format=true")
            #expect(request.httpMethod == "POST")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Token test")
            #expect(request.value(forHTTPHeaderField: "Content-Type") == "audio/ogg")
            #expect(request.value(forHTTPHeaderField: "Content-Disposition") == nil)
            guard case .file(let uploaded) = body else {
                Issue.record("Expected an Ogg file upload")
                throw CloudTranscriptionError.invalidAudio
            }
            #expect(uploaded == url)
            return response(request, """
            {"results":{"channels":[{"alternatives":[{"transcript":"Guten Tag! Hello and welcome back","words":[
                {"start":0.1,"end":0.5,"word":"guten","punctuated_word":"Guten"},
                {"start":0.6,"end":1.0,"word":"tag","punctuated_word":"Tag!"},
                {"start":1.1,"end":1.4,"word":"Hello"},
                {"start":2.5,"end":2.8,"word":"and"},
                {"start":3.0,"end":17.4,"word":"welcome"},
                {"start":17.5,"end":17.9,"word":"back"}
            ]}]}]}}
            """)
        }
        #expect(result == [
            TranscriptSegment(start: 0.1, end: 1, text: "Guten Tag!"),
            TranscriptSegment(start: 1.1, end: 1.4, text: "Hello"),
            TranscriptSegment(start: 2.5, end: 17.4, text: "and welcome"),
            TranscriptSegment(start: 17.5, end: 17.9, text: "back")
        ])
    }

    @Test func noSpeechAndMalformedReplies() async throws {
        let url = try recording()
        defer { try? FileManager.default.removeItem(at: url) }
        let cases: [(CloudTranscriptionProvider, String, CloudTranscriptionError)] = [
            (.openAI, #"{"text":"  \n"}"#, .noSpeech),
            (.openAI, #"{"error":"private detail"}"#, .invalidResponse),
            (.deepgram, #"{"results":{"channels":[{"alternatives":[{"transcript":"","words":[]}]}]}}"#, .noSpeech),
            (.deepgram, #"{"results":{"channels":[]}}"#, .invalidResponse),
            (.deepgram, #"{"results":{"channels":[{"alternatives":[{"transcript":"x","words":[{"word":"x","start":1e20,"end":2e20}]}]}]}}"#, .invalidResponse),
            (.deepgram, #"{"results":{"channels":[{"alternatives":[{"transcript":"x","words":[{"word":"x","start":40,"end":41}]}]}]}}"#, .invalidResponse),
            (.deepgram, #"{"results":{"channels":[{"alternatives":[{"transcript":"x","words":[]}]}]}}"#, .invalidResponse),
            (.deepgram, #"{"results":{"channels":[{"alternatives":[{"transcript":"x","words":[{"start":2,"end":1,"word":"x"}]}]}]}}"#, .invalidResponse)
        ]
        for (provider, json, expected) in cases {
            await #expect(throws: expected) {
                try await CloudTranscriber.transcribe(url: url, provider: provider, apiKey: "test",
                    progress: { _ in }) { request, _ in response(request, json) }
            }
        }
    }

    @Test func failingSecondChunkDiscardsPartialResultsAndStops() async throws {
        let url = try recording(seconds: 81)
        defer { try? FileManager.default.removeItem(at: url) }
        var uploads = 0
        await #expect(throws: CloudTranscriptionError.rateLimited) {
            try await CloudTranscriber.transcribe(url: url, provider: .openAI, apiKey: "test",
                progress: { #expect($0 < 1) }) { request, _ in
                uploads += 1
                return uploads == 1 ? response(request, #"{"text":"first"}"#) : response(request, "", status: 429)
            }
        }
        #expect(uploads == 2)
    }

    @Test func safeErrorsAndNoRetries() async throws {
        let url = try recording()
        defer { try? FileManager.default.removeItem(at: url) }
        let cases: [(Int, CloudTranscriptionError)] = [
            (307, .rejected), (401, .invalidKey), (403, .invalidKey), (413, .rejected), (503, .unavailable)
        ]
        var calls = 0
        for (status, expected) in cases {
            await #expect(throws: expected) {
                try await CloudTranscriber.transcribe(url: url, provider: .deepgram, apiKey: "test",
                    progress: { _ in }) { request, _ in
                    calls += 1
                    return response(request, "private detail", status: status)
                }
            }
        }
        #expect(calls == cases.count)
        await #expect(throws: CloudTranscriptionError.unavailable) {
            try await CloudTranscriber.transcribe(url: url, provider: .deepgram, apiKey: "test",
                progress: { _ in }) { _, _ in throw URLError(.timedOut) }
        }
        await #expect(throws: CancellationError.self) {
            try await CloudTranscriber.transcribe(url: url, provider: .deepgram, apiKey: "test",
                progress: { _ in }) { _, _ in throw URLError(.cancelled) }
        }
    }

    @Test func cancelledTaskNeverUploadsNextSlice() async throws {
        let url = try recording(seconds: 41)
        defer { try? FileManager.default.removeItem(at: url) }
        let task = Task {
            var calls = 0
            return try await CloudTranscriber.transcribe(url: url, provider: .openAI, apiKey: "test",
                progress: { _ in }) { request, _ in
                calls += 1
                #expect(calls == 1)
                withUnsafeCurrentTask { $0?.cancel() }
                return response(request, #"{"text":"partial"}"#)
            }
        }
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @Test func invalidInputsStayLocal() async throws {
        let url = try recording()
        defer { try? FileManager.default.removeItem(at: url) }
        let neverUpload: CloudTranscriber.Upload = { _, _ in
            Issue.record("Invalid inputs reached the network")
            throw CloudTranscriptionError.rejected
        }
        for key in ["", " ", "test\r\nX-Field: text"] {
            await #expect(throws: CloudTranscriptionError.invalidKey) {
                try await CloudTranscriber.transcribe(url: url, provider: .deepgram, apiKey: key,
                                                      progress: { _ in }, upload: neverUpload)
            }
        }
        try Data(repeating: 0, count: 100).write(to: url)
        for invalid in [url, URL(string: "https://example.invalid/audio.ogg")!] {
            await #expect(throws: CloudTranscriptionError.invalidAudio) {
                try await CloudTranscriber.transcribe(url: invalid, provider: .deepgram, apiKey: "test",
                                                      progress: { _ in }, upload: neverUpload)
            }
        }
    }

    @Test func cutsAtQuietPause() {
        let rate = 16_000
        var samples = [Int16](repeating: 500, count: 35 * rate)
        for i in (24 * rate - 1600)..<(24 * rate + 1600) { samples[i] = 0 }
        #expect(CloudAudio.cut(samples) == 24 * rate)
    }

    @Test func sessionDropsCookiesCredentialsCacheAndRedirects() async throws {
        let progress = OSAllocatedUnfairLock(initialState: [Double]())
        let session = CloudTranscriber.makeSession { value in progress.withLock { $0.append(value) } }
        defer { session.invalidateAndCancel() }
        let config = session.configuration
        #expect(config.urlCache == nil)
        #expect(config.httpCookieStorage == nil)
        #expect(!config.httpShouldSetCookies)
        #expect(config.urlCredentialStorage == nil)
        #expect(config.requestCachePolicy == .reloadIgnoringLocalCacheData)
        let delegate = try #require(session.delegate as? CloudTranscriber.UploadDelegate)
        let url = URL(string: "https://example.invalid")!
        let redirect = HTTPURLResponse(url: url, statusCode: 307, httpVersion: nil, headerFields: nil)!
        let task = session.dataTask(with: url)
        delegate.urlSession(session, task: task, didSendBodyData: 10, totalBytesSent: 10, totalBytesExpectedToSend: 20)
        delegate.urlSession(session, task: task, didSendBodyData: 10, totalBytesSent: 20, totalBytesExpectedToSend: 20)
        let values = progress.withLock { $0 }
        #expect(values.first == 0.5)
        #expect(values.allSatisfy { $0 < 1 })
        await confirmation("Redirect blocked") { blocked in
            delegate.urlSession(session, task: task, willPerformHTTPRedirection: redirect,
                                newRequest: URLRequest(url: url)) { next in
                #expect(next == nil)
                blocked()
            }
        }
    }
}
#endif
