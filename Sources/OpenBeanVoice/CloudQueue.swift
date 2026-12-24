// SPDX-License-Identifier: Apache-2.0

#if os(macOS)
import Foundation

/// Why a job stopped. Stored instead of a message so the app can localize it.
public enum CloudFailure: String, Codable, Sendable {
    case changed, cannotSave, invalidKey, rateLimited, rejected, unavailable, invalidAudio, noSpeech
    case invalidResponse, codexUnavailable, codexProviderChanged, codexAccountChanged

    public init(_ error: Error) {
        switch error {
        case CloudDraftError.changed: self = .changed
        case CloudDraftError.cannotSave: self = .cannotSave
        case let error as CloudTranscriptionError:
            switch error {
            case .invalidKey: self = .invalidKey
            case .rateLimited: self = .rateLimited
            case .rejected: self = .rejected
            case .unavailable: self = .unavailable
            case .invalidAudio: self = .invalidAudio
            case .noSpeech: self = .noSpeech
            case .invalidResponse: self = .invalidResponse
            case .codexUnavailable: self = .codexUnavailable
            case .codexProviderChanged: self = .codexProviderChanged
            case .codexAccountChanged: self = .codexAccountChanged
            }
        default: self = .unavailable
        }
    }

    public var error: Error {
        switch self {
        case .changed: CloudDraftError.changed
        case .cannotSave: CloudDraftError.cannotSave
        case .invalidKey: CloudTranscriptionError.invalidKey
        case .rateLimited: CloudTranscriptionError.rateLimited
        case .rejected: CloudTranscriptionError.rejected
        case .unavailable: CloudTranscriptionError.unavailable
        case .invalidAudio: CloudTranscriptionError.invalidAudio
        case .noSpeech: CloudTranscriptionError.noSpeech
        case .invalidResponse: CloudTranscriptionError.invalidResponse
        case .codexUnavailable: CloudTranscriptionError.codexUnavailable
        case .codexProviderChanged: CloudTranscriptionError.codexProviderChanged
        case .codexAccountChanged: CloudTranscriptionError.codexAccountChanged
        }
    }

    /// The same failure would hit every recording in the batch, so the batch waits for the user.
    public var holdsBatch: Bool {
        [.invalidKey, .rateLimited, .codexProviderChanged, .codexAccountChanged].contains(self)
    }
}

public struct CloudJob: Codable, Identifiable, Equatable, Sendable {
    public enum Status: Codable, Equatable, Sendable {
        case waiting
        /// Finished upload. A new transcript is saved at once. A replacement waits for review.
        case transcribed
        case saved, discarded, cancelled
        case failed(CloudFailure)
    }

    public let recordingID: UInt32
    public let title: String
    public let duration: Double
    public let recordingStart: Date
    public let syncedAt: Date?
    public let source: CloudSource
    public internal(set) var resume = CloudResume()
    /// The section start whose single automatic retry was spent. Saved before the retry is sent.
    public internal(set) var retriedSection: Int?
    /// A section is on its way to the provider. Still set after a crash, so the replay spends the retry.
    public internal(set) var sending = false
    public var status = Status.waiting
    /// The user allowed this upload although the recording holds a private conversation.
    public internal(set) var allowsPrivate: Bool?

    public var id: UInt32 { recordingID }

    public init(recordingID: UInt32, title: String, duration: Double, recordingStart: Date, syncedAt: Date?, source: CloudSource,
                allowsPrivate: Bool? = nil) {
        self.allowsPrivate = allowsPrivate
        self.recordingID = recordingID
        self.title = title
        self.duration = duration
        self.recordingStart = recordingStart
        self.syncedAt = syncedAt
        self.source = source
    }

    /// Still owns its recording: waiting to upload or holding words to save or review.
    public var isOpen: Bool { status == .waiting || status == .transcribed }

    /// A new attempt keeps every finished section. A changed recording needs a new request instead.
    public var canRetry: Bool {
        guard case .failed(let failure) = status else { return false }
        return failure != .changed && failure != .noSpeech
    }

    /// Could upload again: waiting, or one Retry away.
    public var canRun: Bool { status == .waiting || status == .cancelled || canRetry }

    /// Saved or discarded. The words and speaker examples leave the queue file.
    public mutating func close(_ status: Status) {
        guard status == .saved || status == .discarded else { return }
        self.status = status
        resume = CloudResume()
        retriedSection = nil
    }
}

public struct CloudBatch: Codable, Identifiable, Equatable, Sendable {
    public enum Hold: Codable, Equatable, Sendable {
        /// Requires confirmation or a fresh match against the original approval.
        case approval
        case unsavedChanges
        case failed(CloudFailure)
    }

    public let id: UUID
    public let identity: CloudIdentity
    public let created: Date
    /// New downloads that sync sent under the standing Astra opt-in. One batch per sync.
    public let automatic: Bool
    public var jobs: [CloudJob]
    public var hold: Hold?

    public init(id: UUID = UUID(), identity: CloudIdentity, created: Date = Date(), automatic: Bool = false,
                jobs: [CloudJob]) {
        self.id = id
        self.identity = identity
        self.created = created
        self.automatic = automatic
        self.jobs = jobs
    }

    public var provider: CloudTranscriptionProvider { identity.provider }
    public var hasWaitingJobs: Bool { jobs.contains { $0.status == .waiting } }
}

/// The queue on disk. It holds recording IDs, words and account IDs, never an API key or token.
public struct CloudQueueState: Codable, Equatable, Sendable {
    public var batches: [CloudBatch] = []
    /// Verified Codex accounts whose audio support and retention the user accepted.
    public private(set) var approved: [CloudIdentity] = []

    public init() {}

    /// A missing file is an empty queue. An unreadable one throws, so nobody overwrites it.
    public static func load(from url: URL) throws -> Self {
        guard FileManager.default.fileExists(atPath: url.path) else { return Self() }
        var state = try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
        state.restore()
        if !FileManager.default.fileExists(atPath: url.appendingPathExtension("resume").path) {
            for i in state.batches.indices where state.batches[i].hold == .approval {
                state.batches[i].hold = .unsavedChanges
            }
        }
        return state
    }

    public func save(to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Removing a file needs no new data blocks. Even on a full disk the previous snapshot
        // must not authorize an upload after a cancellation failed to reach disk.
        let permit = url.appendingPathExtension("resume")
        if FileManager.default.fileExists(atPath: permit.path) { try FileManager.default.removeItem(at: permit) }
        let data = try JSONEncoder().encode(self)
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        try Data().write(to: permit, options: .atomic)
    }

    /// Recheck consent before any upload, including a manual retry. If the app quit during
    /// the automatic retry, only an explicit Retry can send that section again.
    mutating func restore() {
        for i in batches.indices {
            for j in batches[i].jobs.indices {
                var job = batches[i].jobs[j]
                // A gateway can change accounts while OpenBean is closed.
                if batches[i].identity.gatewayURL != nil { job.resume.references = nil }
                // The provider finished before the app quit. Saving or reviewing these words
                // needs neither an upload nor another account check.
                if job.status == .waiting, job.resume.finished {
                    job.status = job.resume.hasSpeech ? .transcribed : .failed(.noSpeech)
                } else if job.status == .waiting, job.sending {
                    if job.retriedSection == job.resume.nextSample {
                        job.status = .failed(.unavailable)
                    } else {
                        job.retriedSection = job.resume.nextSample
                    }
                }
                job.sending = false
                batches[i].jobs[j] = job
            }
            if batches[i].hold == nil, batches[i].jobs.contains(where: \.canRun) {
                batches[i].hold = .approval
            }
        }
    }

    public mutating func approve(_ identity: CloudIdentity) {
        guard identity.isVerified, !approved.contains(identity) else { return }
        approved.append(identity)
    }

    public func isApproved(_ identity: CloudIdentity) -> Bool { identity.isVerified && approved.contains(identity) }

    public func canCheckApproval(_ batch: CloudBatch, syncIdentity: CloudIdentity?) -> Bool {
        guard batch.hold == .approval else { return false }
        return isApproved(batch.identity)
            || (batch.automatic && batch.identity.gatewayURL != nil && batch.identity == syncIdentity)
    }

    public func resumesAutomatically(_ batch: CloudBatch, current: CloudIdentity, syncIdentity: CloudIdentity? = nil) -> Bool {
        batch.identity == current && canCheckApproval(batch, syncIdentity: syncIdentity)
    }

    /// Adds a new download under sync's standing opt-in. It joins `batchID` when that batch is this
    /// sync's and has the same destination. The identity comes from the user's saved sync choice,
    /// never a fresh probe. Older provider-only choices wait for confirmation.
    /// A recording that holds a private conversation never joins.
    public mutating func enqueueAutomatic(_ job: CloudJob, holdsPrivate: Bool, identity: CloudIdentity, joining batchID: UUID?) -> UUID? {
        guard !holdsPrivate, !owns(job.recordingID) else { return nil }
        if let batchID, let i = batches.firstIndex(where: { $0.id == batchID && $0.automatic && $0.identity == identity }) {
            batches[i].jobs.append(job)
            return batchID
        }
        var batch = CloudBatch(identity: identity, automatic: true, jobs: [job])
        if !isApproved(identity) && identity.gatewayURL == nil { batch.hold = .approval }
        batches.append(batch)
        return batch.id
    }

    /// The waiting uploads that must stop, because their recording holds a private conversation and the user hasn't
    /// allowed it. Asked before every upload, since a label can arrive while a job waits.
    public func privateUploads(holdsPrivate: (UInt32) -> Bool) -> [(batch: UUID, recording: UInt32)] {
        batches.flatMap { batch in
            batch.jobs.filter { $0.status == .waiting && $0.allowsPrivate != true && holdsPrivate($0.recordingID) }
                .map { (batch.id, $0.recordingID) }
        }
    }

    /// The user lets this batch send a recording that holds a private conversation
    public mutating func allowPrivate(_ recordingID: UInt32, in batchID: UUID) {
        update(batchID, recordingID) { $0.allowsPrivate = true }
    }

    /// Earlier permissions covered the private conversations of that time, in every batch
    public mutating func revokePrivate(_ recordingID: UInt32) {
        for b in batches.indices {
            for j in batches[b].jobs.indices where batches[b].jobs[j].recordingID == recordingID {
                batches[b].jobs[j].allowsPrivate = nil
            }
        }
    }

    /// Takes over a running job's progress. A cancellation and the answer about private audio may have changed meanwhile.
    public mutating func progress(_ batchID: UUID, _ job: CloudJob) {
        update(batchID, job.recordingID) { current in
            let old = current
            current = job
            current.allowsPrivate = old.allowsPrivate
            if old.status == .cancelled { current.status = .cancelled }
        }
    }

    public func job(for recordingID: UInt32) -> CloudJob? {
        batches.lazy.flatMap(\.jobs).first { $0.recordingID == recordingID && $0.isOpen }
    }

    public func owns(_ recordingID: UInt32) -> Bool { job(for: recordingID) != nil }

    /// The next upload: oldest batch first, skipping batches that wait for the user.
    public var next: (batch: UUID, recording: UInt32)? {
        for batch in batches where batch.hold == nil {
            if let job = batch.jobs.first(where: { $0.status == .waiting }) { return (batch.id, job.recordingID) }
        }
        return nil
    }

    public mutating func update(_ batchID: UUID, _ recordingID: UInt32, _ change: (inout CloudJob) -> Void) {
        guard let b = batches.firstIndex(where: { $0.id == batchID }),
              let j = batches[b].jobs.firstIndex(where: { $0.recordingID == recordingID }) else { return }
        change(&batches[b].jobs[j])
    }

    /// The confirmation sheet lists waiting jobs only. Leave everything else under its
    /// previous account so a later Retry cannot inherit consent for another recording.
    public mutating func confirm(_ id: UUID, identity: CloudIdentity) -> UUID? {
        guard let i = batches.firstIndex(where: { $0.id == id }), batches[i].hold != nil,
              batches[i].hasWaitingJobs, batches[i].provider == identity.provider else { return nil }
        let old = batches[i]
        var waiting = old.jobs.filter { $0.status == .waiting }
        if !identity.isVerified || identity != old.identity {
            for j in waiting.indices { waiting[j].resume.references = nil }
        }
        let split = waiting.count != old.jobs.count
        let confirmed = CloudBatch(id: split ? UUID() : id, identity: identity, created: old.created,
                                   automatic: old.automatic, jobs: waiting)
        if split {
            batches[i].jobs.removeAll { $0.status == .waiting }
            batches.insert(confirmed, at: i + 1)
        } else {
            batches[i] = confirmed
        }
        approve(identity)
        return confirmed.id
    }

    /// A manual retry with no verifiable Codex account needs its own confirmation.
    /// Keep the rest of the original batch running under its original consent.
    public mutating func retry(_ batchID: UUID, _ id: UInt32) -> CloudBatch? {
        guard !owns(id), let b = batches.firstIndex(where: { $0.id == batchID }),
              let j = batches[b].jobs.firstIndex(where: { $0.id == id }) else { return nil }
        var job = batches[b].jobs[j]
        guard job.status == .cancelled || job.canRetry else { return nil }
        job.status = .waiting
        let identity = batches[b].identity
        if identity.provider == .codex && !identity.isVerified {
            job.resume.references = nil
            var retry = CloudBatch(identity: identity, jobs: [job])
            retry.hold = .approval
            batches[b].jobs.remove(at: j)
            if batches[b].jobs.isEmpty { batches.remove(at: b) }
            batches.append(retry)
            return retry
        }
        batches[b].jobs[j] = job
        return nil
    }

    /// An explicit deletion removes previews, partial words and voice clips from every batch.
    public mutating func forget(_ id: UInt32) {
        for i in batches.indices { batches[i].jobs.removeAll { $0.recordingID == id } }
        batches.removeAll { $0.jobs.isEmpty }
    }

    public var hasSavedProgressToClear: Bool {
        batches.contains { $0.jobs.contains { !$0.isOpen && !$0.resume.sections.isEmpty } }
    }

    /// Keep paid sections until the user explicitly discards them.
    public mutating func removeFinished(discardProgress: Bool = false) {
        for i in batches.indices {
            batches[i].jobs.removeAll { !$0.isOpen && (discardProgress || $0.resume.sections.isEmpty) }
        }
        batches.removeAll { $0.jobs.isEmpty }
    }
}

/// Saves each completed section before uploading the next one.
public enum CloudJobRunner {
    public typealias Transcribe = @Sendable (CloudResume, @escaping CloudTranscriber.Save) async throws -> CloudResume
    public typealias Checkpoint = @Sendable (CloudJob) async throws -> Void

    private final class Box: @unchecked Sendable {
        var job: CloudJob
        init(_ job: CloudJob) { self.job = job }
    }

    /// Returns the job as `.transcribed`, `.failed` or, after cancellation, `.waiting` with its sections kept.
    public static func run(_ job: CloudJob, audioURL: URL, checkpoint: @escaping Checkpoint,
                           transcribe: Transcribe) async -> CloudJob {
        let box = Box(job)
        guard job.source.matches(audioURL) else {
            box.job.status = .failed(.changed)
            return box.job
        }
        // Saved before the first byte leaves, so a crash during this section counts as its retry.
        box.job.sending = true
        do { try await checkpoint(box.job) } catch {
            box.job.sending = false
            box.job.status = .failed(.cannotSave)
            return box.job
        }
        await attempt(box, checkpoint: checkpoint, transcribe: transcribe)
        box.job.sending = false
        return box.job
    }

    private static func attempt(_ box: Box, checkpoint: @escaping Checkpoint, transcribe: Transcribe) async {
        while true {
            do {
                let resume = try await transcribe(box.job.resume) { resume in
                    box.job.resume = resume
                    try await checkpoint(box.job)
                }
                box.job.resume = resume
                guard resume.finished, resume.hasSpeech else { throw CloudTranscriptionError.noSpeech }
                box.job.status = .transcribed
                return
            } catch is CancellationError {
                return
            } catch let error as CloudTranscriptionError where error.isUncertain && box.job.retriedSection != box.job.resume.nextSample {
                box.job.retriedSection = box.job.resume.nextSample
                do { try await checkpoint(box.job) } catch {
                    box.job.status = .failed(.cannotSave)
                    return
                }
                if Task.isCancelled { return }
            } catch {
                box.job.status = .failed(CloudFailure(error))
                return
            }
        }
    }
}
#endif
