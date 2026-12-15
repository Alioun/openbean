// SPDX-License-Identifier: Apache-2.0

#if os(macOS)
import XCTest
@testable import OpenBeanVoice

final class CloudTranscriptDraftTests: XCTestCase {
    private struct Files {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        var audio: URL { directory.appendingPathComponent("audio.ogg") }
        var transcript: URL { directory.appendingPathComponent("transcript.json") }
        let original = [TranscriptSegment(start: 0, end: 4, text: "Earlier words")]

        init(transcribed: Bool = true) throws {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            try Data([1, 2, 3]).write(to: audio)
            if transcribed { try JSONEncoder().encode(original).write(to: transcript) }
        }

        func remove() { try? FileManager.default.removeItem(at: directory) }

        func preview() async throws -> CloudTranscriptDraft {
            try await .prepare(recordingID: 1, audioURL: audio, transcriptURL: transcript,
                               glossary: { ["OpenBean = open bean"] }) { url in
                XCTAssertEqual(url, audio)
                return [TranscriptSegment(start: 1, end: 3, text: "Test open bean")]
            }
        }

        func read() throws -> [TranscriptSegment] {
            try JSONDecoder().decode([TranscriptSegment].self, from: Data(contentsOf: transcript))
        }
    }

    func testOnlyAcceptingReplacesTheTranscriptAndAppliesLocalGlossary() async throws {
        let files = try Files()
        defer { files.remove() }
        let draft = try await files.preview()
        XCTAssertEqual(draft.original, files.original)
        XCTAssertEqual(try files.read(), files.original)
        var expected = TranscriptSegment(start: 1, end: 3, text: "Test OpenBean", raw: "Test open bean")
        expected.cloudTranscribed = true
        XCTAssertEqual(draft.segments, [expected])
        _ = try draft.save(glossary: ["OpenBean = open bean"])
        XCTAssertEqual(try files.read(), draft.segments)
        XCTAssertEqual(try Data(contentsOf: files.audio), Data([1, 2, 3]))
    }

    func testGlossaryChangesDuringUploadAndPreviewUseTheLatestTerms() async throws {
        let files = try Files()
        defer { files.remove() }
        let glossary = files.directory.appendingPathComponent("glossary.txt")
        let updated = [TranscriptSegment(start: 0, end: 4, text: "EarlierWords", raw: "Earlier words")]
        let draft = try await CloudTranscriptDraft.prepare(
            recordingID: 1, audioURL: files.audio, transcriptURL: files.transcript,
            glossary: { [(try? String(contentsOf: glossary, encoding: .utf8)) ?? ""] }
        ) { _ in
            try "OpenBean = open bean".write(to: glossary, atomically: true, encoding: .utf8)
            try JSONEncoder().encode(updated).write(to: files.transcript, options: .atomic)
            return [TranscriptSegment(start: 0, end: 30, text: "Test open bean")]
        }
        XCTAssertEqual(draft.original, updated)
        XCTAssertEqual(draft.segments.first?.text, "Test OpenBean")
        let saved = try draft.save(glossary: ["OpenBeen = open bean"])
        XCTAssertEqual(saved.first?.text, "Test OpenBeen")
        XCTAssertEqual(saved.first?.raw, "Test open bean")
        XCTAssertEqual(try files.read(), saved)
        XCTAssertEqual(try files.read().first?.cloudTranscribed, true)
    }

    func testCanPreviewBeforeFirstLocalTranscript() async throws {
        let files = try Files(transcribed: false)
        defer { files.remove() }
        let draft = try await files.preview()
        XCTAssertTrue(draft.original.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: files.transcript.path))
        _ = try draft.save(glossary: ["OpenBean = open bean"])
        XCTAssertEqual(try files.read(), draft.segments)
    }

    func testSyncNeverUploadsOverAnExistingTranscriptOrReplacesAConcurrentWriter() async throws {
        for existing in [false, true] {
            let files = try Files(transcribed: existing)
            defer { files.remove() }
            do {
                _ = try await CloudTranscriptDraft.prepare(recordingID: 1, audioURL: files.audio,
                                                          transcriptURL: files.transcript, onlyIfMissing: true,
                                                          glossary: { [] }) { _ in
                    XCTAssertFalse(existing)
                    try Data("[]".utf8).write(to: files.transcript)
                    return files.original
                }
                XCTFail("Sync must not replace a transcript, even an empty one")
            } catch { XCTAssertEqual(error as? CloudDraftError, .changed) }
            XCTAssertEqual(try files.read(), existing ? files.original : [])
        }
    }

    func testForgettingSpeakerLabelsCannotOverwriteAnAcceptedPreview() async throws {
        let files = try Files()
        defer { files.remove() }
        var old = files.original
        old[0].isWearer = true
        try JSONEncoder().encode(old).write(to: files.transcript)
        let draft = try await files.preview()
        let count = await TranscriptCorrection.rewrite(files.transcript, priority: .utility) { segments in
            guard segments[0].isWearer == true else { return 0 }
            // The preview wins the race after the background job read the old text.
            do { _ = try draft.save(glossary: ["OpenBean = open bean"]) }
            catch { XCTFail("Could not save preview"); return 0 }
            segments[0].clearWearer()
            return 1
        }
        XCTAssertEqual(count, 0)
        XCTAssertEqual(try files.read(), draft.segments)
    }

    func testGlossaryBackfillRetriesWithTheLatestSpeakerLabels() async throws {
        let files = try Files()
        defer { files.remove() }
        let count = await TranscriptCorrection.rewrite(files.transcript, priority: .utility) { segments in
            if segments[0].isWearer == nil {
                var labeled = segments
                labeled[0].isWearer = true
                do { try JSONEncoder().encode(labeled).write(to: files.transcript, options: .atomic) }
                catch { XCTFail("Could not save speaker labels"); return 0 }
            }
            return TranscriptCorrection.apply(GlossaryCorrector(terms: ["EarlierWords = earlier words"]), to: &segments)
        }
        XCTAssertEqual(count, 1)
        XCTAssertEqual(try files.read().first?.isWearer, true)
        XCTAssertEqual(try files.read().first?.text, "EarlierWords")
    }

    func testRejectsReplacementAudioAndNewerTranscript() async throws {
        let files = try Files()
        defer { files.remove() }
        let draft = try await files.preview()
        try Data([3, 2, 1]).write(to: files.audio, options: .atomic)
        XCTAssertThrowsError(try draft.save(glossary: [])) { XCTAssertEqual($0 as? CloudDraftError, .changed) }
        XCTAssertEqual(try files.read(), files.original)

        let next = try await files.preview()
        try Data("[]".utf8).write(to: files.transcript)
        XCTAssertThrowsError(try next.save(glossary: [])) { XCTAssertEqual($0 as? CloudDraftError, .changed) }
        XCTAssertEqual(try files.read(), [])
    }

    func testCancellationFailureAndEmptySpeechKeepThePreviousTranscript() async throws {
        let files = try Files()
        defer { files.remove() }
        for result in [Result<[TranscriptSegment], Error>.failure(CancellationError()),
                       .failure(CloudTranscriptionError.unavailable), .success([])] {
            do {
                _ = try await CloudTranscriptDraft.prepare(recordingID: 1, audioURL: files.audio,
                                                           transcriptURL: files.transcript, glossary: { [] }) { _ in
                    try result.get()
                }
                XCTFail("No transcript should be available for approval")
            } catch {
                switch result {
                case .failure(is CancellationError): XCTAssertTrue(error is CancellationError)
                case .failure: XCTAssertEqual(error as? CloudTranscriptionError, .unavailable)
                case .success: XCTAssertEqual(error as? CloudTranscriptionError, .noSpeech)
                }
            }
            XCTAssertEqual(try files.read(), files.original)
        }
    }

    func testMissingAudioPreventsAnyUpload() async throws {
        let files = try Files()
        defer { files.remove() }
        try FileManager.default.removeItem(at: files.audio)
        do {
            _ = try await CloudTranscriptDraft.prepare(recordingID: 1, audioURL: files.audio,
                                                       transcriptURL: files.transcript, glossary: { [] }) { _ in
                XCTFail("The request must not run without the original audio")
                return []
            }
            XCTFail("Missing audio must invalidate the request")
        } catch { XCTAssertEqual(error as? CloudDraftError, .changed) }
    }
}
#endif
