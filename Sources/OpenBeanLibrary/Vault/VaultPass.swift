// SPDX-License-Identifier: Apache-2.0

import os

/// Lets a run publish what it read from the library, until the library hides something it may have read.
///
/// A run takes its pass before it reads anything. Whoever hides something calls `VaultSync.willHide` first, which withdraws every
/// pass. A file takes its place in the user's folder only under the lock that a withdrawal takes too, so nothing read before the
/// change appears after it.
public struct VaultPass: Sendable {
    /// The run has to stop and begin again with what the library says now.
    public struct Withdrawn: Error {}

    fileprivate let gate: VaultGate
    fileprivate let number: Int

    func check() throws { try perform {} }

    /// `step` is one quick change on the disk, because a withdrawal waits for it, also on the main thread.
    func perform<T>(_ step: () throws -> T) throws -> T {
        try gate.current.withLockUnchecked { current in
            guard current == number else { throw Withdrawn() }
            return try step()
        }
    }
}

/// Hands out passes, and withdraws them all at once.
struct VaultGate: Sendable {
    fileprivate let current = OSAllocatedUnfairLock(initialState: 0)

    func pass() -> VaultPass { VaultPass(gate: self, number: current.withLock { $0 }) }
    func withdraw() { current.withLock { $0 += 1 } }
}

public extension ConversationFile {
    /// Whether something that `old` showed is private or voice typing here, or may be. After a new cut nobody can tell, so it is
    /// enough that there is any. Nothing in a recording shows before its first cut.
    func hidesMore(than old: ConversationFile?) -> Bool {
        func cut(_ file: ConversationFile) -> [[Int]] { file.segments.map { [$0.uid, $0.from, $0.to] } }
        guard let old, old.transcriptHash == transcriptHash, cut(old) == cut(self) else {
            return holdsPrivate || old?.hasCut == true && !voiceTyping.isEmpty
        }
        return !Set(voiceTyping).isSubset(of: old.voiceTyping) || segments.contains { $0.isPrivate && !old.isPrivate(uid: $0.uid) }
    }
}
