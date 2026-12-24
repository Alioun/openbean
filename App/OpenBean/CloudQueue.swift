// SPDX-License-Identifier: Apache-2.0

import Foundation
import Observation
import OpenBeanLibrary
import OpenBeanVoice

/// The user's cloud requests. The app owns it, so closing a window or changing the selection
/// never stops it. Jobs, finished sections and previews live in `cloud-queue.json`.
/// The queue saves approval only for verified accounts. It never stores API keys.
@MainActor @Observable
final class CloudQueue {
    private(set) var state = CloudQueueState()
    private(set) var saveFailed = false
    private(set) var active: (batch: UUID, recording: UInt32)?
    /// Batches whose Codex account is being compared with the approved one after a restart.
    private(set) var checking: Set<UUID> = []
    /// Shown once per batch, for example when Keychain refused the key.
    private(set) var notices: [UUID: String] = [:]
    /// Why a finished transcript couldn't be saved yet. The words stay in the queue for review.
    private(set) var problems: [UInt32: String] = [:]
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var keys: [UUID: (key: String, remember: Bool)] = [:]
    @ObservationIgnored private weak var library: LibraryStore?
    @ObservationIgnored private let file = AppPaths.support.appendingPathComponent("cloud-queue.json")
    /// The batch this sync's new downloads join. A new sync starts a new one.
    @ObservationIgnored private var automaticBatch: UUID?
    /// False after an unreadable queue file couldn't be moved aside. Nothing overwrites it then.
    @ObservationIgnored private var writable = true

    func owns(_ id: UInt32) -> Bool { state.owns(id) }

    func start(library: LibraryStore) {
        self.library = library
        guard !Flavor.isFake else { return }
        do {
            state = try CloudQueueState.load(from: file)
        } catch {
            keepUnreadable(error)
        }
        if library.settings.astraProvider == nil { cancelAutomatic() }
        for batch in state.batches where state.canCheckApproval(batch, syncIdentity: library.settings.astraIdentity) {
            checking.insert(batch.id)
        }
        if !checking.isEmpty { Task { await resumeApprovedAccounts() } }
        for batch in state.batches {
            for job in batch.jobs where job.status == .transcribed { settle(batch.id, job.recordingID) }
        }
        persist()
    }

    /// Moves the file aside so its jobs and words survive for inspection, then starts empty.
    private func keepUnreadable(_ error: Error) {
        let name = "cloud-queue-unreadable-\(Int(Date().timeIntervalSince1970)).json"
        do {
            try FileManager.default.moveItem(at: file, to: file.deletingLastPathComponent().appendingPathComponent(name))
            Log.write("云端转写队列读不出来，已改名为 \(name)：\(error)")
        } catch {
            writable = false
            Log.write("云端转写队列读不出来，也没能改名，这次运行不写它：\(error)")
        }
    }

    private func resumeApprovedAccounts() async {
        let current = try? await CodexAudioTranscriber.configuredIdentity()
        for id in checking {
            guard let i = state.batches.firstIndex(where: { $0.id == id }) else { continue }
            if let current, state.resumesAutomatically(state.batches[i], current: current,
                                                       syncIdentity: library?.settings.astraIdentity) {
                state.batches[i].hold = nil
            }
        }
        checking = []
        persist()
        pump()
    }

    // MARK: Requests

    /// Returns the recordings it accepted. Recordings already queued or busy stay out, and so do those that hold a private
    /// conversation, unless the user allowed them.
    @discardableResult
    func enqueue(_ recordings: [Recording], identity: CloudIdentity, apiKey: String, rememberKey: Bool, allowsPrivate: Bool) -> Int {
        guard let library else { return 0 }
        var jobs: [CloudJob] = []
        for recording in recordings where library.canRequestCloudTranscript(for: recording) {
            let isPrivate = library.conversations.holdsPrivate(recording.id)
            guard !jobs.contains(where: { $0.recordingID == recording.id }), !isPrivate || allowsPrivate,
                  let source = try? CloudSource(audio: library.audioURL(recording.id)) else { continue }
            jobs.append(CloudJob(recordingID: recording.id, title: recording.displayTitle, duration: recording.duration,
                                 recordingStart: recording.start, syncedAt: recording.syncedAt, source: source,
                                 allowsPrivate: isPrivate ? true : nil))
        }
        guard !jobs.isEmpty else { return 0 }
        let batch = CloudBatch(identity: identity, jobs: jobs)
        state.batches.append(batch)
        state.approve(identity)
        if identity.provider != .codex { keys[batch.id] = (apiKey, rememberKey) }
        persist()
        pump()
        return jobs.count
    }

    /// Each sync gets one batch under the saved Astra account or gateway choice.
    /// Returns false when the recording can't join, for example because a request already owns it.
    func enqueueAutomatic(_ recording: Recording, identity: CloudIdentity) -> Bool {
        guard let library, library.canRequestCloudTranscript(for: recording), !recording.transcribed,
              let source = try? CloudSource(audio: library.audioURL(recording.id)) else { return false }
        let job = CloudJob(recordingID: recording.id, title: recording.displayTitle, duration: recording.duration,
                           recordingStart: recording.start, syncedAt: recording.syncedAt, source: source)
        guard let batchID = state.enqueueAutomatic(job, holdsPrivate: library.conversations.holdsPrivate(recording.id),
                                                           identity: identity, joining: automaticBatch) else { return false }
        automaticBatch = batchID
        // Sync's summary counts a recording that waits for Continue as not transcribed yet.
        if state.batches.first(where: { $0.id == batchID })?.hold != nil {
            library.automaticTranscriptEnded(recording.id, ok: false)
        }
        persist()
        return true
    }

    /// The opt-in now covers this verified account. Unverified ones are never remembered.
    func approve(_ identity: CloudIdentity) {
        state.approve(identity)
        persist()
    }

    /// The user turned Astra off or picked another provider. Sync's waiting uploads stop.
    func cancelAutomatic() {
        for batch in state.batches where batch.automatic { cancelRemaining(batch.id) }
    }

    /// The recording became dictation. Nothing more of it uploads.
    func cancel(recording id: UInt32) {
        for batch in state.batches where batch.jobs.contains(where: { $0.recordingID == id && $0.status == .waiting }) {
            cancel(batch.id, id)
        }
    }

    /// A conversation of this recording became private. An earlier permission covered the conversations of that time.
    func conversationBecamePrivate(_ id: UInt32) {
        state.revokePrivate(id)
        persist()
        cancel(recording: id)
    }

    /// Sending this recording again takes the user's permission
    func needsPermission(_ job: CloudJob) -> Bool {
        job.allowsPrivate != true && library?.conversations.holdsPrivate(job.recordingID) == true
    }

    /// The user confirmed the account again. A changed Codex account continues only the remaining audio.
    func resume(_ batchID: UUID, identity: CloudIdentity, apiKey: String, rememberKey: Bool, allowsPrivate: Bool) {
        guard let confirmed = state.confirm(batchID, identity: identity) else { return }
        if allowsPrivate { allowPrivate(confirmed) }
        if identity.provider != .codex { keys[confirmed] = (apiKey, rememberKey) }
        notices[batchID] = nil
        persist()
        pump()
    }

    private func allowPrivate(_ batchID: UUID) {
        for job in state.batches.first(where: { $0.id == batchID })?.jobs ?? [] where needsPermission(job) {
            state.allowPrivate(job.recordingID, in: batchID)
        }
    }

    func cancel(_ batchID: UUID, _ id: UInt32) {
        guard job(batchID, id)?.status == .waiting else { return }
        state.update(batchID, id) { $0.status = .cancelled }
        if active?.batch == batchID, active?.recording == id { task?.cancel() }
        // Deleting the recording or clearing the queue can remove the job before finish runs.
        reportAutomatic(batchID, id)
        persist()
    }

    func cancelRemaining(_ batchID: UUID) {
        guard let batch = state.batches.first(where: { $0.id == batchID }) else { return }
        for job in batch.jobs where job.status == .waiting { cancel(batchID, job.recordingID) }
    }

    func retry(_ batchID: UUID, _ id: UInt32, allowsPrivate: Bool = false) -> CloudBatch? {
        guard active?.recording != id else { return nil }
        if allowsPrivate { state.allowPrivate(id, in: batchID) }
        let confirmation = state.retry(batchID, id)
        persist()
        pump()
        return confirmation
    }

    /// Remove queue data before deleting the audio. If the write fails, keep the local copy
    /// and the cancelled jobs so the user can try deleting again.
    func forget(_ id: UInt32) -> Bool {
        guard state.batches.contains(where: { $0.jobs.contains { $0.id == id } }) else { return true }
        cancel(recording: id)
        let previous = state
        state.forget(id)
        guard persist() else { state = previous; return false }
        pruneBatchData()
        return true
    }

    func removeFinished(discardProgress: Bool = false) {
        state.removeFinished(discardProgress: discardProgress)
        pruneBatchData()
        persist()
    }

    private func pruneBatchData() {
        notices = notices.filter { id, _ in state.batches.contains { $0.id == id } }
        keys = keys.filter { id, _ in state.batches.contains { $0.id == id } }
        problems = problems.filter { id, _ in state.owns(id) }
        checking = checking.filter { id in state.batches.contains { $0.id == id } }
    }

    // MARK: Review

    func draft(_ batchID: UUID, _ id: UInt32) throws -> CloudTranscriptDraft {
        guard let library, let job = job(batchID, id), job.status == .transcribed,
              let recording = library.recordings.first(where: { $0.id == id }),
              recording.start == job.recordingStart, recording.syncedAt == job.syncedAt else {
            throw CloudDraftError.changed
        }
        return try CloudTranscriptDraft.review(recordingID: id, audioURL: library.audioURL(id),
                                               transcriptURL: library.transcriptURL(id), source: job.source,
                                               segments: job.resume.segments, glossary: AppPaths.readGlossary())
    }

    func save(_ batchID: UUID, _ draft: CloudTranscriptDraft) throws {
        guard job(batchID, draft.recordingID)?.status == .transcribed, let library else { throw CloudDraftError.changed }
        try library.applyCloudTranscript(draft)
        state.update(batchID, draft.recordingID) { $0.close(.saved) }
        problems[draft.recordingID] = nil
        persist()
    }

    func discard(_ batchID: UUID, _ id: UInt32) {
        state.update(batchID, id) { if $0.status == .transcribed { $0.close(.discarded) } }
        problems[id] = nil
        persist()
    }

    func job(_ batchID: UUID, _ id: UInt32) -> CloudJob? {
        state.batches.first { $0.id == batchID }?.jobs.first { $0.recordingID == id }
    }

    /// A new transcript is saved at once. A replacement waits for the user's review.
    /// When saving fails, the words stay in the queue as a preview. The next launch tries again.
    private func settle(_ batchID: UUID, _ id: UInt32) {
        do {
            let draft = try draft(batchID, id)
            guard draft.addsTranscript else { return }
            try library?.applyCloudTranscript(draft)
            state.update(batchID, id) { $0.close(.saved) }
            problems[id] = nil
            reportAutomatic(batchID, id)
        } catch {
            problems[id] = CloudTranscriptionError.message(for: error)
            if state.batches.contains(where: { $0.id == batchID && $0.automatic }) {
                library?.automaticTranscriptEnded(id, ok: false, failure: error)
            }
        }
    }

    /// Sync's progress and Heart mode's recorder cleanup follow the automatic jobs.
    private func reportAutomatic(_ batchID: UUID, _ id: UInt32) {
        guard let batch = state.batches.first(where: { $0.id == batchID }), batch.automatic,
              let job = batch.jobs.first(where: { $0.recordingID == id }) else { return }
        switch job.status {
        case .saved: library?.automaticTranscriptEnded(id, ok: true)
        case .failed(let failure): library?.automaticTranscriptEnded(id, ok: false, failure: failure.error)
        case .cancelled: library?.automaticTranscriptEnded(id, ok: false, failure: CancellationError())
        case .waiting where batch.hold != nil: library?.automaticTranscriptEnded(id, ok: false)
        case .waiting, .transcribed, .discarded: break
        }
    }

    // MARK: Running

    /// Starts the next waiting job when the lane is free. Call after anything that frees it.
    func pump() {
        // The sync that collected new downloads is over. The next one starts its own batch.
        if let library, library.cloudLaneFree { automaticBatch = nil }
        if let library {
            for job in state.privateUploads(holdsPrivate: library.conversations.holdsPrivate) { cancel(job.batch, job.recording) }
        }
        guard !saveFailed, task == nil, let library, library.cloudLaneFree, let next = state.next,
              let batch = state.batches.first(where: { $0.id == next.batch }),
              let job = job(next.batch, next.recording) else { return }
        let provider = batch.provider
        let key = keys[batch.id]?.key ?? ""
        guard provider == .codex || !key.isEmpty else {
            // The key ended with the last app session.
            hold(batch.id, .approval)
            return pump()
        }
        guard let recording = library.recordings.first(where: { $0.id == job.recordingID }),
              recording.start == job.recordingStart, recording.syncedAt == job.syncedAt, recording.downloaded,
              !batch.automatic || (!recording.transcribed && !FileManager.default.fileExists(atPath: library.transcriptURL(recording.id).path)),
              !recording.isDictation, !recording.audioRemoved, FileManager.default.fileExists(atPath: library.audioURL(recording.id).path) else {
            state.update(batch.id, job.recordingID) { $0.status = .failed(.changed) }
            reportAutomatic(batch.id, job.recordingID)
            persist()
            return pump()
        }
        // A local transcription of the same recording finishes first. Its end starts the queue again.
        guard library.transcribing[recording.id] == nil else { return }
        let id = job.recordingID
        let audioURL = library.audioURL(id)
        let identity = batch.identity
        let windows = provider == .codex ? ConversationStore.dictationWindows(for: recording) : []
        guard library.conversations.noteSent(Set(library.conversations.uids(id).map { ConversationRef(recording: id, uid: $0) })) else {
            state.update(batch.id, id) { $0.status = .failed(.cannotSave) }
            reportAutomatic(batch.id, id)
            persist()
            return pump()
        }
        active = (batch.id, id)
        let completed = Double(job.resume.nextSample) / 16_000
        library.setCloudProgress(id, min(0.99, completed / max(job.duration, 1)))
        task = Task { [weak self] in
            let result = await CloudJobRunner.run(job, audioURL: audioURL, checkpoint: { [weak self] job in
                try await self?.checkpoint(batch.id, job)
            }) { resume, save in
                try await CloudTranscriber.transcribe(url: audioURL, provider: provider, apiKey: key,
                                                      identity: provider == .codex ? identity : nil,
                                                      dictationWindows: windows, resume: resume, progress: { fraction in
                    Task { @MainActor in
                        guard self?.active?.batch == batch.id, self?.active?.recording == id else { return }
                        self?.library?.setCloudProgress(id, fraction)
                    }
                }, save: save)
            }
            self?.finish(batch.id, result)
        }
    }

    private func checkpoint(_ batchID: UUID, _ job: CloudJob) throws {
        guard self.job(batchID, job.recordingID) != nil else { throw CancellationError() }
        state.progress(batchID, job)
        guard persist() else { throw CloudDraftError.cannotSave }
    }

    private func finish(_ batchID: UUID, _ result: CloudJob) {
        let id = result.recordingID
        task = nil
        active = nil
        library?.setCloudProgress(id, nil)
        guard let existing = job(batchID, id) else { pump(); return }
        let cancelled = existing.status == .cancelled
        state.progress(batchID, result)
        if !cancelled {
            switch result.status {
            case .failed(let failure) where failure.holdsBatch:
                // Every recording in the batch would hit the same problem. Keep this one for the resume.
                state.update(batchID, id) { $0.status = .waiting }
                hold(batchID, .failed(failure))
                return pump()
            case .transcribed:
                rememberKey(batchID)
                settle(batchID, id)
            default:
                reportAutomatic(batchID, id)
            }
        }
        persist()
        pump()
    }

    private func hold(_ batchID: UUID, _ hold: CloudBatch.Hold) {
        guard let i = state.batches.firstIndex(where: { $0.id == batchID }) else { return }
        state.batches[i].hold = hold
        for job in state.batches[i].jobs where job.status == .waiting { reportAutomatic(batchID, job.recordingID) }
        persist()
    }

    /// The key is saved after it worked once, as the sheet promised.
    private func rememberKey(_ batchID: UUID) {
        guard let entry = keys[batchID], entry.remember,
              let provider = state.batches.first(where: { $0.id == batchID })?.provider else { return }
        keys[batchID]?.remember = false
        let account = provider.account
        // Another window may have saved a key while the upload was running.
        Keychain.set(entry.key, for: account, replacing: false)
        if Keychain.get(account) != entry.key {
            notices[batchID] = String(localized: "Couldn't save the key. Check Keychain access.")
        }
    }

    func retrySaving() { persist() }

    @discardableResult
    private func persist() -> Bool {
        guard !Flavor.isFake else { return true }
        guard writable else { saveFailed = true; return false }
        do {
            try state.save(to: file)
            if saveFailed {
                saveFailed = false
                // A cancellation or deletion can also free a blocked queue. Finish that change first.
                Task { @MainActor [weak self] in self?.pump() }
            }
            return true
        } catch {
            saveFailed = true
            Log.write("云端转写队列写入失败：\(error)")
            return false
        }
    }
}
