// SPDX-License-Identifier: Apache-2.0

import OpenBeanLibrary

/// A request to a model outside the device. It stops when a recording whose words it carries holds something private now.
/// It counts whole recordings, because a new cut, a deletion or a return gives the same words another conversation.
@MainActor
public final class OutgoingRequest {
    /// The request wasn't sent, or its answer doesn't count, because of a private conversation
    public struct Withdrawn: Error {
        public init() {}
    }

    /// The one that the current task works for. `LLMAsk` tells it when words are about to leave.
    @TaskLocal nonisolated static var current: OutgoingRequest?

    private let recordings: Set<UInt32>
    /// Notes that the words leave the device. Nil once that is done.
    private var note: (() throws -> Void)?
    private var isWithdrawn = false
    private var failure: (any Error)?
    private var cancel: (() -> Void)?

    /// `note` runs right before the first words leave the device, and never when none do, for example because a transcript is
    /// too short. When it throws, nothing is sent.
    public init(_ sources: Set<TodoPlace>, note: @escaping () throws -> Void = {}) {
        recordings = Set(sources.map(\.recording))
        self.note = note
    }

    func leave() throws {
        if isWithdrawn { throw Withdrawn() }
        if let failure { throw failure }
        do { try note?() } catch {
            failure = error
            throw error
        }
        note = nil
    }

    public func withdraw(_ recording: UInt32) {
        guard recordings.contains(recording) else { return }
        isWithdrawn = true
        cancel?()
    }

    /// Throws `Withdrawn` also when the request answers after it was told to stop
    public func run<T: Sendable>(_ request: @escaping @Sendable () async throws -> T) async throws -> T {
        guard !isWithdrawn else { throw Withdrawn() }
        let task = Task {
            try Task.checkCancellation()
            return try await Self.$current.withValue(self) { try await request() }
        }
        cancel = { task.cancel() }
        let result = await task.result
        if isWithdrawn { throw Withdrawn() }
        // A request in parts takes an error of one part for a reply it can't use.
        if let failure { throw failure }
        return try result.get()
    }
}
