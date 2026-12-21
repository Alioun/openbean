// SPDX-License-Identifier: Apache-2.0

#if os(macOS)
import Foundation

public enum CloudDraftError: Error, Equatable {
    case changed, cannotSave
}

/// The audio file a request was made from. A sync can replace a file at the same path
/// while a request runs or a preview is open, and across an app restart.
public struct CloudSource: Codable, Equatable, Sendable {
    let inode: UInt64
    let bytes: UInt64
    let modified: Date

    public init(audio url: URL) throws {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              let inode = attributes[.systemFileNumber] as? NSNumber,
              let size = attributes[.size] as? NSNumber, size.uint64Value > 0,
              let date = attributes[.modificationDate] as? Date else { throw CloudDraftError.changed }
        self.inode = inode.uint64Value
        bytes = size.uint64Value
        modified = date
    }

    public func matches(_ url: URL) -> Bool { (try? Self(audio: url)) == self }
}

/// A request never writes to the library. Sync may only save a first transcript.
public struct CloudTranscriptDraft: Sendable {
    public let recordingID: UInt32
    public let original: [TranscriptSegment]
    public let segments: [TranscriptSegment]
    private let audioURL: URL
    private let transcriptURL: URL
    private let source: CloudSource
    private let previousData: Data?
    private let previewGlossary: [String]

    private static func read(_ url: URL) throws -> Data? {
        do { return try Data(contentsOf: url) }
        catch CocoaError.fileReadNoSuchFile { return nil }
        catch { throw CloudDraftError.changed }
    }

    public static func prepare(recordingID: UInt32, audioURL: URL, transcriptURL: URL, onlyIfMissing: Bool = false,
                               glossary: @Sendable () -> [String],
                               transcribe: @Sendable (URL) async throws -> [TranscriptSegment]) async throws -> Self {
        let source = try CloudSource(audio: audioURL)
        try Task.checkCancellation()
        if onlyIfMissing, try read(transcriptURL) != nil { throw CloudDraftError.changed }
        let segments = try await transcribe(audioURL)
        try Task.checkCancellation()
        guard !segments.isEmpty else { throw CloudTranscriptionError.noSpeech }
        let draft = try review(recordingID: recordingID, audioURL: audioURL, transcriptURL: transcriptURL,
                               source: source, segments: segments, glossary: glossary())
        if onlyIfMissing, draft.previousData != nil { throw CloudDraftError.changed }
        return draft
    }

    /// Compares with the transcript the user sees now. A word list edit can update it during an upload
    /// or while a finished request waits in the queue.
    public static func review(recordingID: UInt32, audioURL: URL, transcriptURL: URL, source: CloudSource,
                              segments raw: [TranscriptSegment], glossary terms: [String]) throws -> Self {
        guard !raw.isEmpty else { throw CloudTranscriptionError.noSpeech }
        let data = try read(transcriptURL)
        let original: [TranscriptSegment]
        do { original = try data.map { try JSONDecoder().decode([TranscriptSegment].self, from: $0) } ?? [] }
        catch { throw CloudDraftError.changed }
        var segments = raw
        for i in segments.indices { segments[i].cloudTranscribed = true }
        _ = TranscriptCorrection.apply(GlossaryCorrector(terms: terms), to: &segments)
        let draft = Self(recordingID: recordingID, original: original, segments: segments,
                         audioURL: audioURL, transcriptURL: transcriptURL, source: source,
                         previousData: data, previewGlossary: terms)
        try draft.checkSource()
        return draft
    }

    /// Saving loses no words: there is no transcript yet, or it found no speech.
    public var addsTranscript: Bool { original.isEmpty }

    private func checkSource() throws {
        guard source.matches(audioURL), try Self.read(transcriptURL) == previousData else {
            throw CloudDraftError.changed
        }
    }

    /// Replacing an existing transcript requires explicit approval in the preview.
    public func save(glossary: [String]) throws -> [TranscriptSegment] {
        var saved = segments
        if glossary != previewGlossary {
            _ = TranscriptCorrection.apply(GlossaryCorrector(terms: glossary), to: &saved)
        }
        try checkSource()
        do { try JSONEncoder().encode(saved).write(to: transcriptURL, options: .atomic) }
        catch { throw CloudDraftError.cannotSave }
        return saved
    }
}
#endif
