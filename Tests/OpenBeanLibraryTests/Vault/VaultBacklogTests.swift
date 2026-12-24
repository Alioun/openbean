// SPDX-License-Identifier: Apache-2.0

import Foundation
@testable import OpenBeanLibrary
import Testing

struct VaultBacklogTests {
    @Test func `a run takes the oldest recordings first, and each part once`() {
        var backlog = VaultBacklog(.init(recordings: [3, 1, 2], days: ["2026-12-14"], deleted: [9]))
        backlog.begin()
        #expect(backlog.next(limit: 2) == .init(recordings: [1, 2], days: ["2026-12-14"], deleted: [9]))
        backlog.finish(VaultReport(), notes: [], checked: [1, 2], skipped: [2])
        #expect(backlog.next(limit: 2) == .init(recordings: [3]))
        backlog.finish(VaultReport(), notes: [], checked: [3], skipped: [])
        #expect(backlog.next() == nil)
        // The one that couldn't be read waits for the next run.
        #expect(!backlog.isEmpty)
        backlog.begin()
        #expect(backlog.next() == .init(recordings: [2]))
    }

    @Test func `a run that stops is taken up again with what changed since`() {
        var backlog = VaultBacklog(.init(recordings: [1, 2], deleted: [3]))
        backlog.begin()
        _ = backlog.next()
        backlog.add(.init(recordings: [3], deleted: [1]))
        backlog.begin()
        #expect(backlog.next() == .init(recordings: [2, 3], deleted: [1]))
    }

    @Test func `a change during the run isn't lost`() {
        var backlog = VaultBacklog(.init(recordings: [1]))
        backlog.begin()
        _ = backlog.next()
        backlog.add(.init(recordings: [1]))
        backlog.finish(VaultReport(), notes: [], checked: [1], skipped: [])
        #expect(backlog.next() == .init(recordings: [1]))
    }

    @Test func `a file that couldn't be written is tried again`() {
        var backlog = VaultBacklog(.init(recordings: [1], days: ["2026-12-14"]))
        backlog.begin()
        _ = backlog.next()
        var report = VaultReport()
        report.failed = ["OpenBean/Work/a.md": "No space left"]
        backlog.finish(report, notes: ["1#0"], checked: [1], skipped: [])
        backlog.begin()
        #expect(backlog.next() == .init(recordings: [1], days: ["2026-12-14"]))
    }

    @Test func `notes with the user's changes are known until a run finds them unchanged`() {
        var backlog = VaultBacklog()
        func run(_ report: VaultReport, notes: Set<String>, checked: Set<UInt32>, deleted: Set<UInt32> = []) {
            backlog.add(.init(recordings: checked, deleted: deleted))
            backlog.begin()
            _ = backlog.next()
            backlog.finish(report, notes: notes, checked: checked, skipped: [])
        }
        var report = VaultReport()
        report.edited = ["1#0": "a.md", "1#0/transcript": "a (transcript).md", "2#0": "b.md"]
        run(report, notes: ["1#0", "1#0/transcript", "2#0"], checked: [1, 2])
        #expect(backlog.edited == report.edited)
        // Its conversation became private.
        report = VaultReport()
        report.stillPrivate = ["1#0/transcript": "a (transcript).md"]
        run(report, notes: ["1#0"], checked: [1])
        #expect(backlog.edited == ["2#0": "b.md"] && backlog.stillPrivate == report.stillPrivate)
        report = VaultReport()
        report.edited = ["2#0": "b.md"]
        run(report, notes: [], checked: [1], deleted: [2])
        #expect(backlog.edited.isEmpty && backlog.stillPrivate.isEmpty)
    }
}
