// SPDX-License-Identifier: Apache-2.0

#if os(macOS)
import Foundation

public enum CloudDraftError: Error, Equatable {
    case changed, cannotSave
}

/// A request never writes to the library. Sync may only save a first transcript.
public struct CloudTranscriptDraft: Sendable {
    public let recordingID: UInt32
    public let original: [TranscriptSegment]
    public let segments: [TranscriptSegment]
    private let audioURL: URL
    private let transcriptURL: URL
    private let audioVersion: AudioVersion
    private let previousData: Data?
    private let previewGlossary: [String]

    /// A sync can replace a file at the same path while a request or preview is open.
    private struct AudioVersion: Equatable, Sendable {
        let inode: UInt64
        let bytes: UInt64
        let modified: Date

        init(_ url: URL) throws {
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
                  attributes[.type] as? FileAttributeType == .typeRegular,
                  let inode = attributes[.systemFileNumber] as? NSNumber,
                  let size = attributes[.size] as? NSNumber, size.uint64Value > 0,
                  let date = attributes[.modificationDate] as? Date else { throw CloudDraftError.changed }
            self.inode = inode.uint64Value
            bytes = size.uint64Value
            modified = date
        }
    }

    private static func read(_ url: URL) throws -> Data? {
        do { return try Data(contentsOf: url) }
        catch CocoaError.fileReadNoSuchFile { return nil }
        catch { throw CloudDraftError.changed }
    }

    public static func prepare(recordingID: UInt32, audioURL: URL, transcriptURL: URL, onlyIfMissing: Bool = false,
                               glossary: @Sendable () -> [String],
                               transcribe: @Sendable (URL) async throws -> [TranscriptSegment]) async throws -> Self {
        let version = try AudioVersion(audioURL)
        try Task.checkCancellation()
        if onlyIfMissing, try read(transcriptURL) != nil { throw CloudDraftError.changed }
        var segments = try await transcribe(audioURL)
        try Task.checkCancellation()
        guard !segments.isEmpty else { throw CloudTranscriptionError.noSpeech }
        // A word list edit can update the existing transcript during the upload.
        // Compare with the version the user sees when the preview opens.
        let data = try read(transcriptURL)
        if onlyIfMissing, data != nil { throw CloudDraftError.changed }
        let original: [TranscriptSegment]
        do { original = try data.map { try JSONDecoder().decode([TranscriptSegment].self, from: $0) } ?? [] }
        catch { throw CloudDraftError.changed }
        let terms = glossary()
        for i in segments.indices { segments[i].cloudTranscribed = true }
        _ = TranscriptCorrection.apply(GlossaryCorrector(terms: terms), to: &segments)
        let draft = Self(recordingID: recordingID, original: original, segments: segments,
                         audioURL: audioURL, transcriptURL: transcriptURL, audioVersion: version,
                         previousData: data, previewGlossary: terms)
        try draft.checkSource()
        return draft
    }

    private func checkSource() throws {
        guard try AudioVersion(audioURL) == audioVersion, try Self.read(transcriptURL) == previousData else {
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
