// SPDX-License-Identifier: Apache-2.0

#if os(macOS)
import Foundation
import OpenBeanKit
import Testing
import os
@testable import OpenBeanVoice

struct CloudQueueTests {
    private let directory: URL

    init() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("cloud-queue-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    private func recording(seconds: Int) throws -> URL {
        let url = directory.appendingPathComponent("audio.ogg")
        try Data(OggOpus.mux(frames: Array(repeating: [0xf8, 0xff, 0xfe], count: seconds * 50))).write(to: url)
        return url
    }

    private func job(_ url: URL, id: UInt32 = 7) throws -> CloudJob {
        CloudJob(recordingID: id, title: "Standup", duration: 60, recordingStart: Date(timeIntervalSince1970: 100),
                 syncedAt: nil, source: try CloudSource(audio: url))
    }

    private func response(_ request: URLRequest, _ json: String, status: Int = 200) -> (Data, URLResponse) {
        (Data(json.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }

    private let verified = CloudIdentity(provider: .codex, codexProvider: "openai", userID: "user-1",
                                         accountID: "workspace-1", backendOrigin: "https://chatgpt.com")

    // MARK: Persistence

    @Test func queueSurvivesARestartWithoutCredentialsAndWaitsForConsent() throws {
        let url = try recording(seconds: 2)
        var first = try job(url)
        first.resume.sections = [CloudSection(start: 0, end: 16_000, segments: [TranscriptSegment(start: 0, end: 1, text: "Hallo")])]
        first.retriedSection = 16_000
        var done = try job(url, id: 8)
        done.status = .transcribed
        var state = CloudQueueState()
        state.batches = [CloudBatch(identity: CloudIdentity(provider: .openAI), jobs: [first, done]),
                         CloudBatch(identity: verified, automatic: true, jobs: [try job(url, id: 9)])]
        let file = directory.appendingPathComponent("cloud-queue.json")
        try state.save(to: file)

        let permissions = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
        #expect(permissions == 0o600)
        let text = try String(contentsOf: file, encoding: .utf8)
        #expect(!text.localizedCaseInsensitiveContains("key"))
        #expect(!text.contains("Bearer") && !text.contains("Token"))

        let loaded = try CloudQueueState.load(from: file)
        #expect(loaded.batches.map(\.automatic) == [false, true])
        let batch = try #require(loaded.batches.first)
        #expect(batch.hold == .approval, "a restart never resumes an API-key batch on its own")
        #expect(batch.jobs[0].resume == first.resume)
        #expect(batch.jobs[0].retriedSection == 16_000, "the spent retry stays spent")
        #expect(batch.jobs[1].status == .transcribed, "a finished preview survives")
        #expect(loaded.next == nil)
        #expect(loaded.owns(7) && loaded.owns(8))
    }

    @Test func aFailedCancellationWriteCannotRestartTheOldUpload() throws {
        let url = try recording(seconds: 1)
        let file = directory.appendingPathComponent("queue.json")
        var state = CloudQueueState()
        state.approve(verified)
        let batch = CloudBatch(identity: verified, jobs: [try job(url)])
        state.batches = [batch]
        try state.save(to: file)
        let good = try CloudQueueState.load(from: file)
        #expect(good.resumesAutomatically(good.batches[0], current: verified))
        state.update(batch.id, 7) { $0.status = .cancelled }
        // Force a write failure without filling the disk.
        let invalid = CloudJob(recordingID: 8, title: "", duration: .nan, recordingStart: Date(),
                               syncedAt: nil, source: try CloudSource(audio: url))
        state.batches[0].jobs.append(invalid)
        #expect(throws: (any Error).self) { try state.save(to: file) }
        let stale = try CloudQueueState.load(from: file)
        #expect(!stale.resumesAutomatically(stale.batches[0], current: verified))
        #expect(stale.next == nil)
        state.batches[0].jobs.removeLast()
        try state.save(to: file)
        #expect(try CloudQueueState.load(from: file).batches[0].jobs[0].status == .cancelled)
    }

    @Test func anUnverifiedManualRetryAsksAgainWithoutPausingOtherJobs() throws {
        let url = try recording(seconds: 1)
        for status in [CloudJob.Status.cancelled, .failed(.unavailable)] {
            var first = try job(url)
            first.status = status
            first.resume.references = AstraReferences()
            first.resume.sections = [CloudSection(start: 0, end: 16_000, segments: [])]
            var state = CloudQueueState()
            let batch = CloudBatch(identity: .codex("openai"), jobs: [first, try job(url, id: 8)])
            state.batches = [batch]
            let retry = state.retry(batch.id, 7)
            let held = try #require(retry)
            #expect(held.hold == .approval)
            #expect(held.jobs.first?.resume.references == nil)
            #expect(held.jobs.first?.resume.nextSample == 16_000)
            #expect(state.next?.recording == 8)
            #expect(state.batches[0].jobs.count == 1)
        }
    }

    @Test func deletingARecordingForgetsAllItsQueueDataAndIgnoresLateResults() throws {
        let url = try recording(seconds: 1)
        var preview = try job(url)
        preview.status = .transcribed
        preview.resume.references = AstraReferences()
        let batch = CloudBatch(identity: verified, jobs: [preview, try job(url, id: 8)])
        var state = CloudQueueState()
        state.batches = [batch, CloudBatch(identity: .codex("openai"), jobs: [try job(url)])]
        state.forget(7)
        state.update(batch.id, 7) { $0 = preview }
        #expect(state.batches.count == 1)
        #expect(state.batches[0].jobs.map(\.id) == [8])
        #expect(!state.owns(7))
    }

    @Test func aDamagedFileThrowsAndStaysAsItWas() throws {
        let file = directory.appendingPathComponent("cloud-queue.json")
        #expect(try CloudQueueState.load(from: file) == CloudQueueState(), "no file is an empty queue")
        try Data("{".utf8).write(to: file)
        #expect(throws: (any Error).self) { try CloudQueueState.load(from: file) }
        #expect(try Data(contentsOf: file) == Data("{".utf8))
    }

    @Test func aRestartHoldsCancelledAndFailedBatchesSoRetryNeedsConsent() throws {
        let url = try recording(seconds: 1)
        var cancelled = try job(url, id: 1)
        cancelled.status = .cancelled
        var failed = try job(url, id: 2)
        failed.status = .failed(.unavailable)
        var preview = try job(url, id: 3)
        preview.status = .transcribed
        var state = CloudQueueState()
        state.batches = [CloudBatch(identity: .codex("openai"), jobs: [cancelled]),
                         CloudBatch(identity: .codex("openai"), jobs: [failed]),
                         CloudBatch(identity: .codex("openai"), jobs: [preview])]
        let file = directory.appendingPathComponent("cloud-queue.json")
        try state.save(to: file)

        var loaded = try CloudQueueState.load(from: file)
        #expect(loaded.batches.map(\.hold) == [.approval, .approval, nil], "only a batch that could upload again waits")
        for batch in loaded.batches {
            _ = loaded.retry(batch.id, batch.jobs[0].recordingID)
        }
        #expect(loaded.job(for: 1)?.status == .waiting)
        #expect(loaded.job(for: 2)?.status == .waiting)
        #expect(loaded.next == nil, "Retry after a restart waits for Continue")
    }

    @Test func relaunchSettlesTheFinalCheckpointWithoutAnAccountOrAnotherUpload() throws {
        let url = try recording(seconds: 1)
        let file = directory.appendingPathComponent("queue.json")
        for provider in CloudTranscriptionProvider.allCases {
            var finished = try job(url)
            finished.sending = true
            finished.resume.finished = true
            let words = [TranscriptSegment(start: 0, end: 1, text: "Hello")]
            finished.resume.sections = [CloudSection(start: 0, end: 16_000, segments: words)]
            var cancelled = try job(url, id: 8)
            cancelled.resume = finished.resume
            cancelled.status = .cancelled
            var silent = try job(url, id: 9)
            silent.sending = true
            silent.resume.finished = true
            silent.resume.sections = [CloudSection(start: 0, end: 16_000, segments: [])]
            let identity = provider == .codex ? CloudIdentity.codex("openai") : CloudIdentity(provider: provider)
            var state = CloudQueueState()
            state.batches = [CloudBatch(identity: identity, jobs: [finished, silent]),
                             CloudBatch(identity: identity, jobs: [cancelled, try job(url, id: 10)])]
            try state.save(to: file)
            let restored = try CloudQueueState.load(from: file)
            #expect(restored.batches[0].hold == nil)
            #expect(restored.job(for: 7)?.status == .transcribed)
            #expect(restored.job(for: 7)?.resume.segments == words)
            #expect(restored.job(for: 7)?.sending == false)
            #expect(restored.batches[0].jobs[1].status == .failed(.noSpeech))
            #expect(restored.batches[1].jobs[0].status == .cancelled)
            #expect(restored.batches[1].hold == .approval && restored.next == nil)
        }
    }

    @Test func aCrashDuringASectionSpendsItsRetry() async throws {
        let url = try recording(seconds: 1)
        var crashed = try job(url)
        crashed.resume.sections = [CloudSection(start: 0, end: 16_000, segments: [])]
        crashed.sending = true
        var state = CloudQueueState()
        state.batches = [CloudBatch(identity: CloudIdentity(provider: .deepgram), jobs: [crashed])]
        let file = directory.appendingPathComponent("cloud-queue.json")
        try state.save(to: file)

        let job = try #require(try CloudQueueState.load(from: file).batches.first?.jobs.first)
        #expect(!job.sending)
        #expect(job.retriedSection == 16_000, "the lost attempt counts as the one automatic replay")
        let calls = OSAllocatedUnfairLock(initialState: 0)
        let result = await CloudJobRunner.run(job, audioURL: url, checkpoint: { _ in }) { _, _ in
            calls.withLock { $0 += 1 }
            throw CloudTranscriptionError.unavailable
        }
        #expect(calls.withLock { $0 } == 1)
        #expect(result.status == .failed(.unavailable))
    }

    @Test func aCrashDuringTheRetryDoesNotAuthorizeAnotherUpload() throws {
        let url = try recording(seconds: 1)
        var first = try job(url)
        first.sending = true
        first.retriedSection = first.resume.nextSample
        var state = CloudQueueState()
        state.approve(verified)
        state.batches = [CloudBatch(identity: verified, jobs: [first, try job(url, id: 8)])]
        state.restore()
        #expect(state.batches[0].jobs[0].status == .failed(.unavailable))
        state.batches[0].hold = nil
        #expect(state.next?.recording == 8)
    }

    @Test func savedAndDiscardedJobsDropTheirWords() throws {
        let url = try recording(seconds: 1)
        var job = try job(url)
        job.resume.sections = [CloudSection(start: 0, end: 16_000, segments: [TranscriptSegment(start: 0, end: 1, text: "Hallo")])]
        job.resume.references = AstraReferences()
        job.status = .transcribed
        var cancelled = job
        cancelled.close(.cancelled)
        #expect(cancelled.status == .transcribed && !cancelled.resume.sections.isEmpty, "only save and discard close a job")
        for status in [CloudJob.Status.saved, .discarded] {
            var closed = job
            closed.close(status)
            #expect(closed.status == status)
            #expect(closed.resume == CloudResume())
        }
    }

    @Test func clearingKeepsWaitingJobsAndUnreviewedTranscripts() throws {
        let url = try recording(seconds: 1)
        var jobs = try (1...5).map { try job(url, id: $0) }
        jobs[1].status = .saved
        jobs[2].status = .discarded
        jobs[3].status = .failed(.noSpeech)
        jobs[4].status = .transcribed
        var state = CloudQueueState()
        state.batches = [CloudBatch(identity: CloudIdentity(provider: .deepgram), jobs: jobs),
                         CloudBatch(identity: CloudIdentity(provider: .deepgram), jobs: [jobs[1]])]
        state.removeFinished()
        #expect(state.batches.count == 1)
        #expect(state.batches[0].jobs.map(\.recordingID) == [1, 5])
    }

    @Test func clearingProgressRequiresExplicitConfirmation() throws {
        let url = try recording(seconds: 1)
        var cancelled = try job(url)
        cancelled.resume.sections = [CloudSection(start: 0, end: 16_000, segments: [])]
        cancelled.status = .cancelled
        var failed = try job(url, id: 8)
        failed.resume = cancelled.resume
        failed.status = .failed(.unavailable)
        var state = CloudQueueState()
        state.batches = [CloudBatch(identity: verified, jobs: [cancelled, failed])]
        #expect(state.hasSavedProgressToClear)
        state.removeFinished()
        #expect(state.batches.first?.jobs == [cancelled, failed])
        state.removeFinished(discardProgress: true)
        #expect(state.batches.isEmpty)
    }

    // MARK: Identity

    @Test func onlyTheSameVerifiedAccountKeepsSpeakerAudioWhenResuming() throws {
        let url = try recording(seconds: 1)
        var first = try job(url)
        let slice = CloudAudio.Slice(window: 0...5, samples: [Int16](repeating: 1, count: 80000)[...])
        let turns = [TranscriptSegment(start: 0, end: 5, text: "Hello", speakerLabel: "A")]
        var references = AstraReferences()
        references.learn(from: turns, in: slice)
        first.resume.references = references
        first.resume.sections = [CloudSection(start: 0, end: 80000, segments: turns)]
        let unknown = CloudIdentity.codex("openai")
        let other = CloudIdentity(provider: .codex, codexProvider: "openai", userID: "user-2")
        for (old, current, expected) in [(verified, verified, 2), (verified, other, 1),
                                         (verified, unknown, 1), (unknown, unknown, 1)] {
            var batch = CloudBatch(identity: old, jobs: [first])
            batch.hold = .approval
            var state = CloudQueueState()
            state.batches = [batch]
            let confirmed = state.confirm(batch.id, identity: current)
            #expect(confirmed == batch.id)
            let resumed = state.batches[0].jobs[0].resume
            #expect(state.batches[0].hold == nil && state.batches[0].identity == current)
            #expect(resumed.sections == first.resume.sections)
            let input = (resumed.references ?? AstraReferences()).input(for: slice)
            #expect(input.filter { $0["url"] != nil }.count == expected)
        }
    }


    @Test func confirmationCoversOnlyTheWaitingRecordingsShownOnTheSheet() throws {
        let url = try recording(seconds: 1)
        let changed = CloudIdentity(provider: .codex, codexProvider: "openai", userID: "different")
        for status in [CloudJob.Status.cancelled, .failed(.unavailable)] {
            var excluded = try job(url)
            excluded.status = status
            excluded.resume.sections = [CloudSection(start: 0, end: 16_000, segments: [])]
            var batch = CloudBatch(identity: verified, jobs: [excluded, try job(url, id: 8)])
            batch.hold = .approval
            var state = CloudQueueState()
            state.batches = [batch]
            let approvedID = state.confirm(batch.id, identity: changed)
            #expect(state.next?.batch == approvedID && state.next?.recording == 8)
            #expect(state.batches[0].identity == verified && state.batches[0].jobs == [excluded])
            _ = state.retry(batch.id, 7)
            #expect(state.next?.recording == 8)
            #expect(state.batches[0].hold == .approval)
            #expect(state.job(for: 7)?.resume.nextSample == 16_000)
            #expect(state.batches[1].identity == changed && state.batches[1].jobs.map(\.id) == [8])
        }
    }

    @Test func onlyTheExactVerifiedApprovedAccountResumesAutomatically() {
        var state = CloudQueueState()
        let unverified = CloudIdentity.codex("openai")
        state.approve(unverified)
        #expect(!state.isApproved(unverified), "a provider name alone is never remembered")
        state.approve(verified)
        var batch = CloudBatch(identity: verified, jobs: [])
        batch.hold = .approval
        #expect(state.resumesAutomatically(batch, current: verified))

        for other in [
            CloudIdentity(provider: .codex, codexProvider: "openai", userID: "user-2", accountID: "workspace-1",
                          backendOrigin: "https://chatgpt.com"),
            CloudIdentity(provider: .codex, codexProvider: "openai", userID: "user-1", accountID: "workspace-2",
                          backendOrigin: "https://chatgpt.com"),
            CloudIdentity(provider: .codex, codexProvider: "azure", userID: "user-1", accountID: "workspace-1",
                          backendOrigin: "https://chatgpt.com"),
            CloudIdentity(provider: .codex, codexProvider: "openai", userID: "user-1", accountID: "workspace-1"),
            unverified
        ] {
            #expect(!state.resumesAutomatically(batch, current: other))
        }
        var unverifiedBatch = CloudBatch(identity: unverified, jobs: [])
        unverifiedBatch.hold = .approval
        #expect(!state.resumesAutomatically(unverifiedBatch, current: unverified))
        batch.hold = .failed(.codexAccountChanged)
        #expect(!state.resumesAutomatically(batch, current: verified), "a failure waits for the user")
    }

    @Test func syncJoinsOneBatchThatStartsOnlyForTheApprovedVerifiedAccount() throws {
        let url = try recording(seconds: 1)
        var state = CloudQueueState()
        state.approve(verified)
        let first = try #require(state.enqueueAutomatic(try job(url, id: 1), holdsPrivate: false, identity: verified, joining: nil))
        #expect(state.enqueueAutomatic(try job(url, id: 2), holdsPrivate: false, identity: verified, joining: first) == first)
        #expect(state.enqueueAutomatic(try job(url, id: 2), holdsPrivate: false, identity: verified, joining: first) == nil, "never twice")
        #expect(state.batches.count == 1 && state.batches[0].automatic && state.batches[0].hold == nil)
        #expect(state.next?.recording == 1)

        let unverified = try #require(state.enqueueAutomatic(try job(url, id: 3), holdsPrivate: false, identity: .codex("openai"), joining: first))
        #expect(unverified != first, "another account never joins")
        let workspace = CloudIdentity(provider: .codex, codexProvider: "openai", accountID: "workspace-1")
        let shared = try #require(state.enqueueAutomatic(try job(url, id: 4), holdsPrivate: false, identity: workspace, joining: nil))
        let otherUser = CloudIdentity(provider: .codex, codexProvider: "openai", userID: "user-2", accountID: "workspace-1")
        let other = try #require(state.enqueueAutomatic(try job(url, id: 5), holdsPrivate: false, identity: otherUser, joining: nil))
        for id in [unverified, shared, other] {
            #expect(state.batches.first { $0.id == id }?.hold == .approval, "waits for Continue once")
        }
        let nextSync = try #require(state.enqueueAutomatic(try job(url, id: 6), holdsPrivate: false, identity: verified, joining: nil))
        #expect(nextSync != first, "each sync gets its own batch")
    }

    @Test func trustedGatewayStartsOnlyNewSyncJobs() throws {
        let url = try recording(seconds: 1)
        let saved = #"{"provider":"codex","codexProvider":"home","gatewayURL":"http://127.0.0.1:8000/v1"}"#
        let gateway = try JSONDecoder().decode(CloudIdentity.self, from: Data(saved.utf8))
        var state = CloudQueueState()
        state.approve(gateway)
        #expect(!gateway.isVerified)
        #expect(!state.isApproved(gateway), "A gateway never approves a manual batch")
        _ = state.enqueueAutomatic(try job(url, id: 1), holdsPrivate: false, identity: .codex("home"), joining: nil)
        var partial = try job(url, id: 2)
        partial.resume.references = AstraReferences()
        _ = state.enqueueAutomatic(partial, holdsPrivate: false, identity: gateway, joining: nil)
        #expect(state.next?.recording == 2)

        let file = directory.appendingPathComponent("queue.json")
        try state.save(to: file)
        let restored = try CloudQueueState.load(from: file)
        var batch = try #require(restored.batches.last)
        #expect(batch.jobs.first?.resume.references == nil)
        let other = CloudIdentity(provider: .codex, codexProvider: "home", gatewayURL: "http://127.0.0.1:8001/v1")
        #expect(restored.resumesAutomatically(batch, current: gateway, syncIdentity: gateway))
        #expect(!restored.resumesAutomatically(batch, current: gateway))
        #expect(!restored.resumesAutomatically(batch, current: other, syncIdentity: gateway))
        #expect(!restored.resumesAutomatically(batch, current: gateway, syncIdentity: other))
        batch = CloudBatch(identity: gateway, jobs: batch.jobs)
        batch.hold = .approval
        #expect(!restored.resumesAutomatically(batch, current: gateway, syncIdentity: gateway))
    }

    @Test func identityNeedsAUserAndIgnoresBlankFields() {
        #expect(!CloudIdentity(provider: .codex, codexProvider: "openai", userID: " ", accountID: "").isVerified)
        let workspace = CloudIdentity(provider: .codex, codexProvider: "openai", accountID: "workspace-1")
        #expect(!workspace.isVerified, "a workspace is shared by its members")
        var state = CloudQueueState()
        state.approve(workspace)
        #expect(!state.isApproved(workspace))
        #expect(CloudIdentity(provider: .codex, codexProvider: "openai", userID: "u").isVerified)
        #expect(!CloudIdentity(provider: .openAI, userID: "u").isVerified)
        #expect(!CloudIdentity(provider: .codex, userID: "u").isVerified)
    }

    // MARK: Runner

    @Test func uncertainSectionIsRetriedOnceAfterTheBudgetIsSaved() async throws {
        let url = try recording(seconds: 1)
        let saved = OSAllocatedUnfairLock(initialState: [CloudJob]())
        let calls = OSAllocatedUnfairLock(initialState: [CloudResume]())
        let section = CloudSection(start: 0, end: 480_000, segments: [TranscriptSegment(start: 0, end: 30, text: "Eins")])
        let result = await CloudJobRunner.run(try job(url), audioURL: url,
                                              checkpoint: { job in saved.withLock { $0.append(job) } }) { resume, save in
            #expect(saved.withLock { $0.last?.sending } == true, "the send is on disk before audio leaves")
            let attempt = calls.withLock { $0.append(resume); return $0.count }
            var next = resume
            if attempt == 1 {
                next.sections = [section]
                try await save(next)
                throw CloudTranscriptionError.unavailable
            }
            #expect(saved.withLock { $0.last?.retriedSection } == 480_000, "the budget is on disk before the retry")
            next.sections.append(CloudSection(start: 480_000, end: 500_000, segments: []))
            next.finished = true
            return next
        }
        #expect(result.status == .transcribed)
        #expect(!result.sending)
        #expect(result.retriedSection == 480_000)
        #expect(calls.withLock { $0.map(\.nextSample) } == [0, 480_000], "the retry starts after the saved section")
        #expect(result.resume.segments.map(\.text) == ["Eins"])
    }

    @Test func aSecondUncertainFailureOnTheSameSectionStops() async throws {
        let url = try recording(seconds: 1)
        let calls = OSAllocatedUnfairLock(initialState: 0)
        let result = await CloudJobRunner.run(try job(url), audioURL: url, checkpoint: { _ in }) { _, _ in
            calls.withLock { $0 += 1 }
            throw CloudTranscriptionError.invalidResponse
        }
        #expect(result.status == .failed(.invalidResponse))
        #expect(calls.withLock { $0 } == 2)

        var spent = try job(url)
        spent.retriedSection = 0
        let again = await CloudJobRunner.run(spent, audioURL: url, checkpoint: { _ in }) { _, _ in
            calls.withLock { $0 += 1 }
            throw CloudTranscriptionError.unavailable
        }
        #expect(again.status == .failed(.unavailable), "a retry spent before a restart stays spent")
        #expect(calls.withLock { $0 } == 3)
    }

    @Test func certainFailuresAreNotRetriedAndAccountProblemsHoldTheBatch() async throws {
        let url = try recording(seconds: 1)
        for error in [CloudTranscriptionError.invalidKey, .rateLimited, .rejected, .codexAccountChanged, .noSpeech] {
            let calls = OSAllocatedUnfairLock(initialState: 0)
            let result = await CloudJobRunner.run(try job(url), audioURL: url, checkpoint: { _ in }) { _, _ in
                calls.withLock { $0 += 1 }
                throw error
            }
            #expect(calls.withLock { $0 } == 1)
            #expect(result.status == .failed(CloudFailure(error)))
            #expect(CloudFailure(error).holdsBatch == ![.noSpeech, .rejected].contains(error))
        }
    }

    @Test func aReplacedRecordingSendsNothing() async throws {
        let url = try recording(seconds: 1)
        let queued = try job(url)
        try FileManager.default.removeItem(at: url)
        _ = try recording(seconds: 2)
        let result = await CloudJobRunner.run(queued, audioURL: url, checkpoint: { _ in }) { _, _ in
            Issue.record("A changed recording must not upload")
            return CloudResume()
        }
        #expect(result.status == .failed(.changed))
    }

    @Test func cancellationKeepsFinishedSectionsAndLeavesTheJobWaiting() async throws {
        let url = try recording(seconds: 1)
        let result = await CloudJobRunner.run(try job(url), audioURL: url, checkpoint: { _ in }) { resume, save in
            var next = resume
            next.sections = [CloudSection(start: 0, end: 10, segments: [])]
            try await save(next)
            throw CancellationError()
        }
        #expect(result.status == .waiting)
        #expect(result.resume.nextSample == 10)
    }

    // MARK: Sections

    @Test func openAIResumesAfterTheLastSavedSliceAndNeverResendsIt() async throws {
        let url = try recording(seconds: 81)
        let uploads = OSAllocatedUnfairLock(initialState: 0)
        let saved = OSAllocatedUnfairLock(initialState: CloudResume())
        await #expect(throws: CloudTranscriptionError.unavailable) {
            try await CloudTranscriber.transcribe(url: url, provider: .openAI, apiKey: "test", resume: CloudResume(),
                progress: { _ in }, save: { resume in saved.withLock { $0 = resume } }) { request, _ in
                let n = uploads.withLock { $0 += 1; return $0 }
                return n == 1 ? response(request, #"{"text":"first"}"#) : response(request, "", status: 503)
            }
        }
        let checkpoint = saved.withLock { $0 }
        #expect(checkpoint.sections.count == 1)
        #expect(!checkpoint.finished)

        let resumed = OSAllocatedUnfairLock(initialState: [Int]())
        let result = try await CloudTranscriber.transcribe(url: url, provider: .openAI, apiKey: "test", resume: checkpoint,
            progress: { _ in }, save: { _ in }) { request, body in
            guard case .data(let data) = body else { throw CloudTranscriptionError.invalidAudio }
            resumed.withLock { $0.append(data.count) }
            return response(request, #"{"text":"later"}"#)
        }
        #expect(result.finished)
        #expect(result.sections.first == checkpoint.sections.first)
        #expect(result.segments.first?.text == "first")
        #expect(result.segments.dropFirst().allSatisfy { $0.text == "later" })
        // Each slice is about 30 seconds. 81 seconds is three slices, one already done.
        #expect(resumed.withLock { $0.count } == 2)
        #expect(abs((result.sections.last?.end ?? 0) - 81 * 16_000) < 800)
        for (a, b) in zip(result.sections, result.sections.dropFirst()) { #expect(a.end == b.start) }
        let firstEnd = Double(checkpoint.sections[0].end) / 16_000
        #expect(abs((result.segments.dropFirst().first?.start ?? 0) - firstEnd) < 0.001, "times continue after the saved slice")
    }

    @Test func deepgramIsOneSectionAndAFinishedResumeSendsNothing() async throws {
        let url = try recording(seconds: 2)
        let reply = #"{"results":{"channels":[{"alternatives":[{"transcript":"Hi.","words":[{"word":"hi","punctuated_word":"Hi.","start":0.1,"end":0.4}]}]}]}}"#
        let first = try await CloudTranscriber.transcribe(url: url, provider: .deepgram, apiKey: "test", resume: CloudResume(),
            progress: { _ in }, save: { _ in }) { request, _ in response(request, reply) }
        #expect(first.finished && first.sections.count == 1)
        let again = try await CloudTranscriber.transcribe(url: url, provider: .deepgram, apiKey: "test", resume: first,
            progress: { _ in }, save: { _ in }) { _, _ in
            Issue.record("A finished section is never sent again")
            throw CloudTranscriptionError.unavailable
        }
        #expect(again == first)
    }

    @Test func aShorterRecordingCannotResumeFromAnOldOffset() async throws {
        let url = try recording(seconds: 1)
        var resume = CloudResume()
        resume.sections = [CloudSection(start: 0, end: 10 * 16_000, segments: [])]
        await #expect(throws: CloudDraftError.changed) {
            try await CloudTranscriber.transcribe(url: url, provider: .openAI, apiKey: "test", resume: resume,
                progress: { _ in }, save: { _ in }) { request, _ in response(request, #"{"text":"x"}"#) }
        }
    }

    // MARK: Saving

    @Test func aNewTranscriptSavesUnlessOneAppearedMeanwhile() throws {
        let url = try recording(seconds: 1)
        let transcript = directory.appendingPathComponent("transcript.json")
        let words = [TranscriptSegment(start: 0, end: 1, text: "open bean")]
        let draft = try CloudTranscriptDraft.review(recordingID: 7, audioURL: url, transcriptURL: transcript,
                                                    source: try CloudSource(audio: url), segments: words,
                                                    glossary: ["OpenBean = open bean"])
        #expect(draft.addsTranscript)
        #expect(draft.segments.first?.text == "OpenBean")
        try JSONEncoder().encode([TranscriptSegment(start: 0, end: 1, text: "local")]).write(to: transcript)
        #expect(throws: CloudDraftError.changed) { try draft.save(glossary: ["OpenBean = open bean"]) }
        let local = try JSONDecoder().decode([TranscriptSegment].self, from: Data(contentsOf: transcript))
        #expect(local.first?.text == "local", "a transcript that arrived during the upload is kept")
    }

    @Test func aReplacementShowsTheCurrentTranscriptAndRefusesStaleSaves() throws {
        let url = try recording(seconds: 1)
        let transcript = directory.appendingPathComponent("transcript.json")
        let existing = [TranscriptSegment(start: 0, end: 1, text: "before")]
        try JSONEncoder().encode(existing).write(to: transcript)
        let source = try CloudSource(audio: url)
        let draft = try CloudTranscriptDraft.review(recordingID: 7, audioURL: url, transcriptURL: transcript, source: source,
                                                    segments: [TranscriptSegment(start: 0, end: 1, text: "after")], glossary: [])
        #expect(!draft.addsTranscript)
        #expect(draft.original == existing)
        try JSONEncoder().encode([TranscriptSegment(start: 0, end: 1, text: "edited")]).write(to: transcript)
        #expect(throws: CloudDraftError.changed) { try draft.save(glossary: []) }

        let fresh = try CloudTranscriptDraft.review(recordingID: 7, audioURL: url, transcriptURL: transcript, source: source,
                                                    segments: [TranscriptSegment(start: 0, end: 1, text: "after")], glossary: [])
        #expect(fresh.original.first?.text == "edited")
        _ = try fresh.save(glossary: [])
        let saved = try JSONDecoder().decode([TranscriptSegment].self, from: Data(contentsOf: transcript))
        #expect(saved.first?.text == "after")
        #expect(saved.first?.cloudTranscribed == true)

        try FileManager.default.removeItem(at: url)
        _ = try recording(seconds: 2)
        #expect(throws: CloudDraftError.changed) {
            try CloudTranscriptDraft.review(recordingID: 7, audioURL: url, transcriptURL: transcript, source: source,
                                            segments: [TranscriptSegment(start: 0, end: 1, text: "after")], glossary: [])
        }
    }

    // MARK: Private conversations

    @Test func syncNeverUploadsARecordingWithAPrivateConversation() throws {
        let url = try recording(seconds: 1)
        var state = CloudQueueState()
        state.approve(verified)
        #expect(state.enqueueAutomatic(try job(url), holdsPrivate: true, identity: verified, joining: nil) == nil)
        #expect(state.batches.isEmpty)
        #expect(state.enqueueAutomatic(try job(url), holdsPrivate: false, identity: verified, joining: nil) != nil)
    }

    @Test func aWaitingUploadStopsWhenALabelArrives() throws {
        let url = try recording(seconds: 1)
        var allowed = try job(url, id: 2)
        allowed.allowsPrivate = true
        var done = try job(url, id: 3)
        done.status = .transcribed
        var state = CloudQueueState()
        state.batches = [CloudBatch(identity: verified, jobs: [try job(url, id: 1), allowed, done, try job(url, id: 4)])]
        let batch = state.batches[0].id
        #expect(state.privateUploads { $0 != 4 }.map(\.recording) == [1], "2 is allowed and 3 is uploaded")
        #expect(state.privateUploads { _ in false }.isEmpty)

        state.revokePrivate(2)
        #expect(state.privateUploads { $0 != 4 }.map(\.recording) == [1, 2], "a new private conversation asks again")

        // The running upload still carries the old permission
        state.update(batch, 2) { $0.status = .cancelled }
        state.progress(batch, allowed)
        #expect(state.batches[0].jobs[1].status == .cancelled)
        #expect(state.batches[0].jobs[1].allowsPrivate == nil)
    }

    @Test func permissionCoversOnlyTheChosenBatch() throws {
        let url = try recording(seconds: 1)
        var state = CloudQueueState()
        state.batches = [CloudBatch(identity: verified, jobs: [try job(url, id: 1), try job(url, id: 2)]),
                         CloudBatch(identity: verified, jobs: [try job(url, id: 1)])]
        state.allowPrivate(1, in: state.batches[1].id)
        #expect(state.batches.map { $0.jobs.map(\.allowsPrivate) } == [[nil, nil], [true]])

        state.allowPrivate(1, in: state.batches[0].id)
        state.revokePrivate(1)
        #expect(state.batches.flatMap(\.jobs).allSatisfy { $0.allowsPrivate == nil }, "a new private conversation asks again everywhere")
    }

    @Test func permissionSurvivesARestartAndOldQueuesHaveNone() throws {
        let url = try recording(seconds: 1)
        var state = CloudQueueState()
        state.batches = [CloudBatch(identity: verified, jobs: [try job(url, id: 1), try job(url, id: 2)])]
        let before = try JSONEncoder().encode(state)
        #expect(!String(decoding: before, as: UTF8.self).contains("allowsPrivate"), "an old queue file looks like this")
        state.allowPrivate(2, in: state.batches[0].id)
        let file = directory.appendingPathComponent("queue.json")
        try state.save(to: file)
        #expect(try CloudQueueState.load(from: file).privateUploads { _ in true }.map(\.recording) == [1])
        state.revokePrivate(2)
        try state.save(to: file)
        #expect(try CloudQueueState.load(from: file).privateUploads { _ in true }.map(\.recording) == [1, 2], "the user is asked again")
        try before.write(to: file)
        #expect(try CloudQueueState.load(from: file).privateUploads { _ in true }.map(\.recording) == [1, 2])
    }
}
#endif
