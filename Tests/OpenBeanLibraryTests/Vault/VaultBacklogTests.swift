// SPDX-License-Identifier: Apache-2.0

import Foundation
@testable import OpenBeanLibrary
import Testing

struct VaultBacklogTests {
    @Test func `a run takes the oldest recordings first, and each part once`() {
        var backlog = VaultBacklog(.init(recordings: [3, 1, 2], days: ["2026-12-14"]))
        backlog.begin()
        #expect(backlog.next(limit: 2) == .init(recordings: [1, 2], days: ["2026-12-14"]))
        backlog.finish(.init(VaultReport(), skipped: [2]))
        #expect(backlog.next(limit: 2) == .init(recordings: [3]))
        backlog.finish(.init(VaultReport()))
        #expect(backlog.next() == nil)
        // The one that couldn't be read waits for the next run.
        #expect(!backlog.isEmpty)
        backlog.begin()
        #expect(backlog.next() == .init(recordings: [2]))
    }

    @Test func `a run that stops is taken up again with what changed since`() {
        var backlog = VaultBacklog(.init(recordings: [1, 2]))
        backlog.begin()
        _ = backlog.next()
        backlog.add(.init(recordings: [3], days: ["2026-12-14"]))
        backlog.begin()
        #expect(backlog.next() == .init(recordings: [1, 2, 3], days: ["2026-12-14"]))
    }

    /// A run that stopped may have written notes that the coverage doesn't have.
    @Test func `a recording has work until a run is through with it`() {
        var backlog = VaultBacklog(.init(recordings: [1, 2]))
        backlog.begin()
        _ = backlog.next(limit: 1)
        #expect([1, 2, 3].filter(backlog.hasWork) == [1, 2])
        backlog.begin()
        #expect([1, 2, 3].filter(backlog.hasWork) == [1, 2])
        _ = backlog.next()
        backlog.finish(.init(VaultReport(), skipped: [2]))
        #expect([1, 2, 3].filter(backlog.hasWork) == [2])
    }

    @Test func `a change during the run isn't lost`() {
        var backlog = VaultBacklog(.init(recordings: [1]))
        backlog.begin()
        _ = backlog.next()
        backlog.add(.init(recordings: [1]))
        backlog.finish(.init(VaultReport()))
        #expect(backlog.next() == .init(recordings: [1]))
    }

    // MARK: What a run left

    @Test func `a file that couldn't be written is tried again`() {
        var backlog = VaultBacklog(.init(recordings: [1], days: ["2026-12-14"]))
        backlog.begin()
        _ = backlog.next()
        for field in [\VaultReport.failed, \.unfinished] {
            var report = VaultReport()
            report[keyPath: field] = ["OpenBean/Work/a.md": "No space left"]
            backlog.finish(.init(report, notes: ["1#0"]))
            backlog.begin()
            #expect(backlog.next() == .init(recordings: [1], days: ["2026-12-14"]))
        }
    }

    @Test func `notes with the user's changes are known until a run finds them unchanged`() {
        var backlog = VaultBacklog()
        func run(edited: [String: Set<String>] = [:], stillPrivate: [String: Set<String>] = [:], failed: [String: String] = [:], notes: Set<String>, looked: Set<UInt32> = []) {
            backlog.add(.init(recordings: [1]))
            backlog.begin()
            _ = backlog.next()
            var report = VaultReport()
            (report.edited, report.stillPrivate, report.failed) = (edited, stillPrivate, failed)
            backlog.finish(.init(report, notes: notes, looked: looked))
        }
        let transcript: [String: Set<String>] = ["a (transcript).md": ["1#0/transcript"]], edited = transcript.merging(["a.md": ["1#0"], "b.md": ["2#0"]]) { $1 }
        run(edited: edited, notes: Set(edited.values.joined()))
        #expect(backlog.edited == edited)
        // Its conversation became private.
        run(stillPrivate: transcript, notes: ["1#0", "1#0/transcript"], looked: [1])
        #expect(backlog.edited == ["b.md": ["2#0"]] && backlog.stillPrivate == transcript)
        // A run about something else says nothing about it.
        run(notes: ["3#0"], looked: [3])
        #expect(backlog.stillPrivate == transcript)
        // So does one that can't read the file.
        run(failed: ["a (transcript).md": "Not downloaded"], notes: ["1#0"], looked: [1])
        #expect(backlog.stillPrivate == transcript)
        // It isn't private any more. The user's file stays as it is, also when no note is written about the conversation.
        run(edited: ["b.md": ["2#0"]], notes: [], looked: [1])
        #expect(backlog.edited == ["b.md": ["2#0"]] && backlog.stillPrivate.isEmpty)
    }

    @Test func `each run looks again at a transcript that the user was warned about`() {
        var backlog = VaultBacklog(.init(recordings: [1]))
        backlog.begin()
        _ = backlog.next()
        var report = VaultReport()
        report.stillPrivate = ["a (transcript).md": ["1#0/transcript"]]
        backlog.finish(.init(report, looked: [1]))
        #expect(backlog.isEmpty)
        // The recording is gone, so nothing else brings it up, but the user can delete the file.
        backlog.add(.init(recordings: [2]))
        backlog.begin()
        #expect(backlog.next() == .init(recordings: [1, 2]))
        backlog.finish(.init(VaultReport(), looked: [1, 2]))
        #expect(backlog.isEmpty && backlog.stillPrivate.isEmpty)
    }

    @Test func `a file that can be one of two notes keeps the warning about the one that a run didn't look at`() {
        var backlog = VaultBacklog(.init(recordings: [1, 2])), report = VaultReport()
        report.stillPrivate = ["a.md": ["1#0/transcript", "2#0/transcript"]]
        backlog.finish(.init(report, looked: [1, 2]))
        backlog.finish(.init(VaultReport(), looked: [2]))
        #expect(backlog.stillPrivate == ["a.md": ["1#0/transcript"]])
        report.stillPrivate = ["a.md": ["2#0/transcript"]]
        backlog.finish(.init(report, looked: [2]))
        #expect(backlog.stillPrivate == ["a.md": ["1#0/transcript", "2#0/transcript"]])
        backlog.begin()
        #expect(backlog.next()?.recordings == [1, 2])
    }

    // MARK: Coverage

    @Test func `an empty scan survives a quit and a failed run`() throws {
        let f = try VaultFixture()
        let coverage = coverage(), privacy = VaultPrivacy(DeletedPrivateTimes())
        var backlog = VaultBacklog()
        backlog.open(coverage, present: [:], under: privacy)
        try backlog.save("a", in: f.home)
        backlog = try #require(VaultBacklog.load("a", in: f.home))
        #expect(!backlog.isEmpty)
        backlog.begin()
        #expect(backlog.next() == VaultBacklog.Work())
        try backlog.save("a", in: f.home)
        backlog = try #require(VaultBacklog.load("a", in: f.home))
        backlog.open(coverage, present: [:], under: privacy)
        backlog.begin()
        #expect(backlog.next() == VaultBacklog.Work())
        var report = VaultReport()
        report.failed["OpenBean/Transcripts/Offer.md"] = "Could not move file"
        backlog.finish(.init(report))
        #expect(backlog.next() == nil)
        #expect(!backlog.isEmpty)
        backlog.begin()
        #expect(backlog.next() == VaultBacklog.Work())
        backlog.finish(.init(VaultReport()))
        backlog.open(coverage, present: [:], under: privacy)
        #expect(backlog.isEmpty)
    }

    private let start = Date(timeIntervalSince1970: 1000)
    private func coverage(_ known: [String: [VaultQuote]] = [:]) -> VaultCoverage {
        VaultCoverage(NoteDestination(id: "a", kind: .markdown, bookmark: Data(), path: "/", names: NoteNames(), since: start), known: known)
    }
    private static func quotes(_ recording: UInt32) -> [VaultQuote] { [VaultQuote(recording: recording, times: [2...5], deletions: 0)] }

    @Test func `a diary note is about a day whose recordings all have notes`() {
        func covers(_ recordings: [UInt32], known: [String: [VaultQuote]] = [:], gone: Set<UInt32> = []) -> Bool {
            let day = DayFile(date: "2026-12-14", timeZone: "GMT", dayStartHour: 4, signature: "", status: .brief, conversations: recordings.map {
                DayConversation(ref: .init(recording: $0, uid: 0), wallStart: Date(timeIntervalSince1970: Double($0)), wallEnd: start)
            }, diary: nil, model: nil, createdAt: start)
            return coverage(known).covers(day) { gone.contains($0) ? nil : Date(timeIntervalSince1970: Double($0)) }
        }
        #expect(covers([1000, 1001]) && !covers([999, 1001]) && !covers([]))
        #expect(covers([1001], gone: [1001]) && !covers([999, 1001], gone: [999]))
        // A recording from before joins a day that has its note already. The user can also give it a note by turning the notes on again.
        #expect(!covers([999, 1001], known: ["day:2026-12-14": []]) && covers([999, 1001], known: ["999#0": []]))
    }

    @Test func `turning notes on looks at everything they are about, now and before`() {
        let known = ["900#0": [], "900#0/transcript": Self.quotes(900), "day:2026-12-14": Self.quotes(901), "1100#0": []]
        let present = Dictionary(uniqueKeysWithValues: [900, 901, 902, 1100, 1200].map { (UInt32($0), Date(timeIntervalSince1970: Double($0))) })
        let coverage = coverage(known), privacy = VaultPrivacy(DeletedPrivateTimes())
        // 902 is from before and has no notes. 901 has none either. The file of the diary can be an older one that repeats any of them.
        #expect(coverage.missing(from: present, under: privacy, all: true).recordings == [900, 901, 902, 1100, 1200])
        #expect(self.coverage(known.filter { VaultID.day(ofDiary: $0.key) == nil }).missing(from: present, under: privacy, all: true).recordings == [900, 1100, 1200])
        #expect(coverage.missing(from: [:], under: privacy, all: true).recordings == [900, 901, 1100])
        // Later only the new one has no notes.
        #expect(coverage.missing(from: present, under: privacy, all: false).recordings == [1200])
        #expect(coverage.hasNotes(from: 900) && coverage.hasNotes(from: 901) && !coverage.hasNotes(from: 902))
    }

    @Test func `turning notes on looks at every recording when nobody knows what a diary note repeats`() {
        let coverage = coverage(["day:2026-12-14": VaultQuote.any(in: "day:2026-12-14")]), privacy = VaultPrivacy(DeletedPrivateTimes())
        #expect(coverage.missing(from: [900: .distantPast, 901: .distantPast], under: privacy, all: true) == .init(recordings: [900, 901], days: ["2026-12-14"]))
        #expect(coverage.missing(from: [900: .distantPast], under: privacy, all: false) == .init())
    }

    @Test func `a destination gets one look at everything whenever the user turns it on`() throws {
        let library = FileManager.default.temporaryDirectory.appendingPathComponent("openbean-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: library) }
        let coverage = coverage(["900#0": []]), privacy = VaultPrivacy(DeletedPrivateTimes())
        func opened(_ backlog: VaultBacklog?) throws -> (Set<UInt32>?, VaultBacklog) {
            var backlog = backlog ?? VaultBacklog()
            backlog.open(coverage, present: [:], under: privacy)
            backlog.begin()
            let work = backlog.next()
            backlog.finish(.init(VaultReport()))
            return (work?.recordings, backlog)
        }
        var (work, backlog) = try opened(nil)
        #expect(work == [900])
        // The app starts anew.
        try backlog.save("a", in: library)
        (work, backlog) = try opened(VaultBacklog.load("a", in: library))
        #expect(work == nil)
        // The user turns it off and on, and the app quits before it looked at anything.
        backlog.turnOn()
        try backlog.save("a", in: library)
        (work, _) = try opened(VaultBacklog.load("a", in: library))
        #expect(work == [900])
    }

    @Test func `an older backlog takes its first coverage from the current notes`() throws {
        let empty = #"{"recordings":[],"days":[],"scan":false}"#
        let saved = #"{"isNew":false,"edited":{},"stillPrivate":{},"later":\#(empty),"current":\#(empty),"new":\#(empty)}"#
        var backlog = try JSONDecoder().decode(VaultBacklog.self, from: Data(saved.utf8))
        let present: [UInt32: Date] = [800: .distantPast, 900: .distantPast]
        backlog.open(coverage(["900#0": []]), present: present, under: VaultPrivacy(DeletedPrivateTimes()))
        #expect(backlog.isEmpty)

        backlog.updateCoverage(coverage(["800#0": [], "900#0": []])) { present[$0] }
        #expect(backlog.hasWork(about: 800))
        #expect(!backlog.hasWork(about: 900))
    }

    @Test func `a backlog that can't be written goes away, so that the next start looks at everything`() throws {
        let library = FileManager.default.temporaryDirectory.appendingPathComponent("openbean-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: library) }
        // Nothing can take the place of this folder.
        let file = VaultSync.states(in: library).appendingPathComponent("a/backlog.json")
        try FileManager.default.createDirectory(at: file.appendingPathComponent("folder"), withIntermediateDirectories: true)
        try VaultBacklog(.init(recordings: [900])).save("a", in: library)
        #expect(!FileManager.default.fileExists(atPath: file.path) && VaultBacklog.load("a", in: library) == nil)
    }

    @Test func `a private time that was noted at a deletion is enough to look at its notes`() throws {
        let library = FileManager.default.temporaryDirectory.appendingPathComponent("openbean-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: library) }
        // The disk was too full for the backlog, or the app quit before it.
        try VaultBacklog().save("a", in: library)
        try DeletedPrivateTimes.willDelete(900, VaultFixture.file(.private), lines: [], dictated: [], in: library)
        let privacy = try VaultPrivacy(DeletedPrivateTimes.load(in: library))
        let coverage = coverage(["900#0": [], "900#0/transcript": Self.quotes(900), "901#0/transcript": Self.quotes(901)])
        #expect(coverage.missing(from: [:], under: privacy, all: false) == .init(recordings: [900]))
    }

    @Test func `a run has to begin again when something in it may have become private`() {
        let open = VaultFixture.file(.personal, .work), one = VaultFixture.file(.personal, .private)
        #expect(!open.hidesMore(than: nil) && !open.hidesMore(than: one) && !one.hidesMore(than: one))
        #expect(one.hidesMore(than: nil) && one.hidesMore(than: open) && VaultFixture.file(.private, .private).hidesMore(than: one))
        var summarized = one
        summarized.segments[0].summary = ConversationSummary(title: "New", summary: "New", keyPoints: [])
        #expect(!summarized.hidesMore(than: one))
        // A new cut can put private speech under another conversation's number.
        #expect(ConversationFile.build([.init(start: 0, end: 60, text: "Other words")], recordingStart: .distantPast, wallApprox: false, previous: one).hidesMore(than: one))
        #expect(!ConversationFile.build([.init(start: 0, end: 60, text: "Other words")], recordingStart: .distantPast, wallApprox: false, previous: open).hidesMore(than: open))
    }

    @Test func `a run has to begin again when more lines are voice typing`() {
        let lines = (0..<3).map { ConversationFile.Line(start: Double($0) * 10, end: Double($0) * 10 + 8, text: "Line \($0)") }
        func file(_ dictated: Set<Int>, _ lines: [ConversationFile.Line]) -> ConversationFile {
            .build(lines, recordingStart: .distantPast, wallApprox: false, voiceTyping: dictated)
        }
        let none = file([], lines), one = file([1], lines)
        #expect(one.hidesMore(than: none) && file([1, 2], lines).hidesMore(than: one) && file([2], lines).hidesMore(than: one))
        #expect(!one.hidesMore(than: one) && !none.hidesMore(than: one))
        // The numbers of the lines mean nothing after a new transcript.
        #expect(file([1], Array(lines.reversed())).hidesMore(than: one))
        // Nobody read the recording before.
        #expect(!one.hidesMore(than: nil) && !one.hidesMore(than: .withoutCut()))
    }
}
