// SPDX-License-Identifier: Apache-2.0

import Foundation
import OpenBeanLibrary
@testable import OpenBeanVoice
import Testing

@MainActor
struct OutgoingRequestTests {
    private let source = TodoPlace.conversation(ConversationRef(recording: 1, uid: 0))

    /// Withdraws `recording` while the request runs. The request answers in spite of its cancellation.
    private func answer(to sources: Set<TodoPlace>, withdrawing recording: UInt32) async throws -> String {
        let request = OutgoingRequest(sources)
        return try await request.run {
            await request.withdraw(recording)
            return "answer"
        }
    }

    /// The conversation may have another number by then, so any private one of its recording counts.
    @Test func anAnswerAfterTheRecordingGotSomethingPrivateDoesNotCount() async throws {
        for sources in [[source], [.recording(1)], [source, .recording(2)]] as [Set<TodoPlace>] {
            await #expect(throws: OutgoingRequest.Withdrawn.self) { try await answer(to: sources, withdrawing: 1) }
            #expect(try await answer(to: sources, withdrawing: 3) == "answer")
        }
    }

    @Test func aWaitingRequestIsCancelled() async {
        let request = OutgoingRequest([source])
        await #expect(throws: OutgoingRequest.Withdrawn.self) {
            try await request.run {
                await request.withdraw(1)
                try await Task.sleep(for: .seconds(60))
            }
        }
    }

    @Test func aRequestWithdrawnBeforeItStartsIsNeverSent() async {
        let request = OutgoingRequest([source])
        request.withdraw(1)
        await #expect(throws: OutgoingRequest.Withdrawn.self) {
            try await request.run { Issue.record("sent") }
        }
    }

    // MARK: Noting that words leave the device

    private struct NoSpace: Error {}

    /// Keeps what happened, in order
    private final class Log: LLMBackend, LLMChannel, @unchecked Sendable {
        private let lock = NSLock()
        private var kept: [String] = []
        var events: [String] { lock.withLock { kept } }
        func add(_ s: String) { lock.withLock { kept.append(s) } }

        let modelName = "log", sendsTextOffDevice = true, defaultTimeout: TimeInterval = 5, promptOverhead = 0, tokenEstimateSlack = 1.0
        var preferredMaxOutput: Int? { nil }
        func check() async -> LLMService.Status { .ok }
        func contextLength() async -> Int? { nil }
        func open(timeout: TimeInterval) -> any LLMChannel { self }
        func complete(_ r: LLMRequest) async throws -> LLMReply {
            add("sent")
            return LLMReply(text: #"{"title":"Shop","summary":"They planned the shop.","key_points":["The shop opens"],"action_items":[]}"#)
        }
    }

    private func summarize(words: Int, budget: Int = 6000, _ log: Log, note: @escaping () throws -> Void) async throws {
        let lines = (0..<words / 10).map { TimedLine(start: Double($0), text: "One two three four five six seven eight nine ten.") }
        let summarizer = Summarizer(backend: log, budget: budget)
        _ = try await OutgoingRequest([source], note: note).run { try await summarizer.summarize(lines) }
    }

    @Test func theNoteComesOnceAndBeforeTheFirstWordsLeave() async throws {
        let log = Log()
        try await summarize(words: 2000, budget: 1000, log) { log.add("noted") }
        #expect(log.events.first == "noted")
        #expect(log.events.count { $0 == "noted" } == 1)
        #expect(log.events.count { $0 == "sent" } > 2)
    }

    @Test func aTranscriptThatIsTooShortIsNeverNoted() async {
        let log = Log()
        await #expect(throws: Summarizer.Failure.self) { try await summarize(words: 10, log) { log.add("noted") } }
        #expect(log.events.isEmpty)
    }

    /// One part and many parts, because a request in parts goes on after the error of one.
    @Test(arguments: [100, 2000]) func nothingLeavesWithoutTheNote(words: Int) async {
        let log = Log()
        await #expect(throws: NoSpace.self) { try await summarize(words: words, budget: 1000, log) { throw NoSpace() } }
        #expect(log.events.isEmpty)
    }
}
