// SPDX-License-Identifier: Apache-2.0

import Foundation
import os
import Testing
@testable import OpenBeanLibrary

struct VaultSyncTests {
    let fixture: VaultFixture
    let sync: VaultSync
    let start = Date(timeIntervalSince1970: 1_797_000_000)

    init() throws {
        fixture = try VaultFixture()
        sync = VaultSync(library: fixture.home.appendingPathComponent("library"))
    }

    @Test func `picking a folder writes nothing into it`() async throws {
        let before = VaultFixture.stamps(fixture.vault)
        let destination = try await sync.connect(fixture.vault, kind: .obsidian, names: NoteNames(), since: start)
        #expect(destination.isOn && destination.path == fixture.vault.path)
        #expect(destination.since == start)
        #expect(VaultFixture.stamps(fixture.vault) == before)
        await #expect(throws: VaultProblem.missing) {
            try await sync.connect(fixture.home.appendingPathComponent("nothing"), kind: .markdown, names: NoteNames(), since: start)
        }
    }

    @Test func `a vault that moved is found again`() async throws {
        let destination = try await sync.connect(fixture.vault, kind: .obsidian, names: NoteNames(), since: start)
        _ = try await sync.sync(destination, during: sync.pass(), under: VaultFixture.privacy()) { [VaultFixture.note()] }
        let new = fixture.home.appendingPathComponent("Renamed vault")
        try FileManager.default.moveItem(at: fixture.vault, to: new)
        let result = try await sync.sync(destination, during: sync.pass(), under: VaultFixture.privacy()) { [VaultFixture.note(summary: "New")] }
        #expect(result.destination.path == new.path)
        #expect(result.report.written == [VaultFixture.path])
        #expect(!FileManager.default.fileExists(atPath: fixture.vault.path))
    }

    @Test func `a vault that is gone gives an error and isn't created`() async throws {
        let destination = try await sync.connect(fixture.vault, kind: .obsidian, names: NoteNames(), since: start)
        try FileManager.default.removeItem(at: fixture.vault)
        await #expect(throws: VaultProblem.missing) { try await sync.sync(destination, during: sync.pass(), under: VaultFixture.privacy()) { [VaultFixture.note()] } }
        #expect(!FileManager.default.fileExists(atPath: fixture.vault.path))
    }

    @Test func `what the library is about to hide is saved for every destination, and no run goes on`() async throws {
        let library = fixture.home.appendingPathComponent("library"), pass = sync.pass()
        var backlogs = ["a": VaultBacklog(.init(days: ["2026-12-18"])), "b": VaultBacklog()]
        try sync.willHide([900], in: &backlogs)
        #expect(backlogs["a"] == VaultBacklog(.init(recordings: [900], days: ["2026-12-18"])) && backlogs["b"] == VaultBacklog(.init(recordings: [900])))
        for (id, backlog) in backlogs { #expect(VaultBacklog.load(id, in: library) == backlog) }
        #expect(throws: VaultPass.Withdrawn.self) { try pass.check() }
    }

    @Test func `a backlog that can't be saved gives an error, and the rest is still done`() async throws {
        let library = fixture.home.appendingPathComponent("library"), locked = VaultSync.states(in: library).appendingPathComponent("a"), pass = sync.pass()
        var backlogs = ["a": VaultBacklog(), "b": VaultBacklog()]
        try VaultBacklog().save("a", in: library)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }
        #expect(throws: (any Error).self) { try sync.willHide([900], in: &backlogs) }
        #expect(backlogs["a"] == VaultBacklog(.init(recordings: [900])) && VaultBacklog.load("b", in: library) == backlogs["b"])
        #expect(throws: VaultPass.Withdrawn.self) { try pass.check() }
    }

    @Test func `a run ends between two files when the user turns the notes off`() async throws {
        let running = OSAllocatedUnfairLock<VaultSync?>(initialState: nil), notes = (0..<3).map { VaultFixture.note("Note \($0)", id: "\($0)#0") }
        let sync = VaultSync(library: fixture.home.appendingPathComponent("library")) { moment, _ in
            if moment == .exchanged { running.withLock { $0.take() }?.withdraw() }
        }
        let destination = try await sync.connect(fixture.vault, kind: .obsidian, names: NoteNames(), since: start)
        running.withLock { $0 = sync }
        await #expect(throws: VaultPass.Withdrawn.self) { try await sync.sync(destination, during: sync.pass(), under: VaultFixture.privacy()) { notes } }
        #expect(fixture.files.count == 1 && fixture.hidden.isEmpty)
        // The user turns them on again.
        let again = try await sync.reconnect(destination, since: start)
        #expect(try await sync.sync(again, during: sync.pass(), under: VaultFixture.privacy()) { notes }.report.written.count == 2)
        #expect(fixture.files.count == 3)
    }

    @Test func `picking the same folder again goes on with its notes`() async throws {
        let first = try await sync.connect(fixture.vault, kind: .obsidian, names: NoteNames(), since: start)
        _ = try await sync.sync(first, during: sync.pass(), under: VaultFixture.privacy()) { [VaultFixture.note()] }
        let other = try VaultFixture()
        #expect(try await sync.connect(other.vault, kind: .obsidian, names: NoteNames(), since: start).id != first.id)
        #expect(try await sync.connect(fixture.vault, kind: .obsidian, names: NoteNames(), since: start).id == first.id)

        let before = VaultFixture.stamps(fixture.vault)
        let again = try await VaultSync(library: fixture.home.appendingPathComponent("library")).reconnect(first, since: start)
        #expect(try await sync.sync(again, during: sync.pass(), under: VaultFixture.privacy()) { [VaultFixture.note()] }.report == VaultReport())
        #expect(VaultFixture.stamps(fixture.vault) == before)
    }

    @Test func `two destinations keep their own records when the user turns them on again`() async throws {
        let plain = try VaultFixture(kind: .markdown), days = ["open-todos", "day:2026-12-18"].map { VaultFixture.note($0, id: $0) }
        var both: [NoteDestination] = []
        for (vault, kind) in [(fixture.vault, NoteDestination.Kind.obsidian), (plain.vault, .markdown)] {
            both.append(try await sync.connect(vault, kind: kind, names: NoteNames(), since: start, others: both))
            _ = try await sync.sync(both.last!, during: sync.pass(), under: VaultFixture.privacy()) { days }
        }
        for d in both { #expect(try await sync.reconnect(d, since: start).id == d.id) }
        // The user picks the folder instead, and has moved it.
        let new = fixture.home.appendingPathComponent("Moved")
        try FileManager.default.moveItem(at: fixture.vault, to: new)
        #expect(try await sync.connect(new, kind: .obsidian, names: NoteNames(), since: start).id == both[0].id)
        #expect(try await sync.connect(plain.vault, kind: .markdown, names: NoteNames(), since: start).id == both[1].id)
    }

    @Test func `a copy of a vault goes on with the records that have most of its notes`() async throws {
        let first = try await sync.connect(fixture.vault, kind: .obsidian, names: NoteNames(), since: start), other = try VaultFixture()
        let second = try await sync.connect(other.vault, kind: .obsidian, names: NoteNames(), since: start)
        let notes = (0..<3).map { VaultFixture.note("Note \($0)", id: "\($0)#0") }, todos = VaultFixture.note(id: "open-todos")
        _ = try await sync.sync(first, during: sync.pass(), under: VaultFixture.privacy()) { notes + [todos] }
        _ = try await sync.sync(second, during: sync.pass(), under: VaultFixture.privacy()) { [notes[0], todos] }
        for (vault, id) in [(fixture.vault, first.id), (other.vault, second.id)] {
            let copy = fixture.home.appendingPathComponent("Copy \(id)")
            try FileManager.default.copyItem(at: vault, to: copy)
            try FileManager.default.removeItem(at: vault)
            #expect(try await sync.connect(copy, kind: .obsidian, names: NoteNames(), since: start).id == id)
        }
        // Only the note with the open to-dos is the same.
        let new = try VaultFixture()
        try new.write("---\nopenbean_id: open-todos\n---\n")
        #expect(try await ![first.id, second.id].contains(sync.connect(new.vault, kind: .obsidian, names: NoteNames(), since: start).id))
    }

    @Test func `two destinations never share a folder or its records`() async throws {
        let first = try await sync.connect(fixture.vault, kind: .obsidian, names: NoteNames(), since: start)
        _ = try await sync.sync(first, during: sync.pass(), under: VaultFixture.privacy()) { [VaultFixture.note()] }
        await #expect(throws: VaultProblem.alreadyUsed) {
            try await sync.connect(fixture.vault, kind: .markdown, names: NoteNames(), since: start, others: [first])
        }
        let copy = fixture.home.appendingPathComponent("Copy")
        try FileManager.default.copyItem(at: fixture.vault, to: copy)
        #expect(try await sync.connect(copy, kind: .markdown, names: NoteNames(), since: start, others: [first]).id != first.id)
    }

    @Test func `a folder moved into the notes during a run stays untouched`() async throws {
        let files = FileManager.default
        let beside = fixture.home.appendingPathComponent("Transcripts"), inside = fixture.vault.appendingPathComponent("OpenBean/Transcripts")
        try files.createDirectory(at: beside, withIntermediateDirectories: false)
        try Data("mine".utf8).write(to: beside.appendingPathComponent("mine.md"))
        let moving = VaultSync(library: fixture.state) { moment, path in
            if moment == .exchanged && path == VaultFixture.path { try FileManager.default.moveItem(at: beside, to: inside) }
        }
        let vault = try await moving.connect(fixture.vault, kind: .obsidian, names: NoteNames(), since: start)
        let other = try await moving.connect(beside, kind: .markdown, names: NoteNames(), since: start, others: [vault])
        await #expect(throws: VaultProblem.alreadyUsed) {
            try await moving.sync(vault, during: moving.pass(), under: VaultFixture.privacy(), activeDestinations: [vault, other]) {
                [VaultFixture.note(), VaultFixture.transcript()]
            }
        }
        #expect(VaultFixture.files(inside) == ["mine.md": "mine"])
        #expect(files.fileExists(atPath: fixture.vault.appendingPathComponent(VaultFixture.path).path))
    }

    @Test func `one destination never lies in the notes of the other`() async throws {
        let files = FileManager.default
        let inner = fixture.vault.appendingPathComponent("OpenBean/Markdown"), beside = fixture.vault.appendingPathComponent("Markdown")
        for folder in [inner, beside] { try files.createDirectory(at: folder, withIntermediateDirectories: true) }
        let vault = try await sync.connect(fixture.vault, kind: .obsidian, names: NoteNames(), since: start)
        await #expect(throws: VaultProblem.alreadyUsed) {
            try await sync.connect(inner, kind: .markdown, names: NoteNames(), since: start, others: [vault])
        }
        let nested = try await sync.connect(inner, kind: .markdown, names: NoteNames(), since: start)
        await #expect(throws: VaultProblem.alreadyUsed) {
            try await sync.connect(fixture.vault, kind: .obsidian, names: NoteNames(), since: start, others: [nested])
        }
        await #expect(throws: VaultProblem.alreadyUsed) { try await sync.reconnect(nested, since: start, others: [vault]) }

        let separate = try await sync.connect(beside, kind: .markdown, names: NoteNames(), since: start, others: [vault])
        func write(_ destination: NoteDestination, beside active: [NoteDestination]) async throws -> [String] {
            try await sync.sync(destination, during: sync.pass(), under: VaultFixture.privacy(), activeDestinations: active) {
                [VaultFixture.transcript()]
            }.report.written
        }
        #expect(try await write(separate, beside: [vault, separate]).count == 1)
        try files.removeItem(at: inner)
        try files.moveItem(at: beside, to: inner)
        let before = VaultFixture.files(fixture.vault)
        await #expect(throws: VaultProblem.alreadyUsed) { try await write(separate, beside: [vault, separate]) }
        await #expect(throws: VaultProblem.alreadyUsed) { try await write(vault, beside: [vault, separate]) }
        #expect(VaultFixture.files(fixture.vault) == before)
        var off = vault
        off.isOn = false
        _ = try await write(separate, beside: [off, separate])
    }

    @Test func `a copy gets records of its own while the first folder is still there`() async throws {
        let notes = [VaultFixture.note(), VaultFixture.transcript()]
        let first = try await sync.connect(fixture.vault, kind: .obsidian, names: NoteNames(), since: start)
        _ = try await sync.sync(first, during: sync.pass(), under: VaultFixture.privacy()) { notes }
        let copy = fixture.home.appendingPathComponent("Copy")
        try FileManager.default.copyItem(at: fixture.vault, to: copy)
        try FileManager.default.removeItem(at: copy.appendingPathComponent(VaultFixture.transcriptPath))

        let second = try await sync.connect(copy, kind: .obsidian, names: NoteNames(), since: start)
        #expect(second.id != first.id)
        #expect(try await sync.paths(of: second.id) == [VaultFixture.id: VaultFixture.path])
        #expect(try await sync.sync(second, during: sync.pass(), under: VaultFixture.privacy()) { [notes[0]] }.report.edited.isEmpty)

        // The user goes back to the first one, and OpenBean still knows its transcript.
        #expect(try await sync.connect(fixture.vault, kind: .obsidian, names: NoteNames(), since: start).id == first.id)
        #expect(try await sync.paths(of: first.id).keys.sorted() == [VaultFixture.id, VaultFixture.id + "/transcript"])
    }

    @Test func `a hidden file that a stopped run left doesn't stay in a copy of the folder`() async throws {
        let library = fixture.home.appendingPathComponent("library")
        let stopped = VaultSync(library: library) { moment, _ in if moment == .exchanged { throw VaultFixture.Stop() } }
        let first = try await sync.connect(fixture.vault, kind: .obsidian, names: NoteNames(), since: start)
        _ = try await sync.sync(first, during: sync.pass(), under: VaultFixture.privacy()) { [VaultFixture.note(), VaultFixture.transcript()] }
        // The app quits right after the private transcript went into a hidden file.
        _ = try await stopped.sync(first, during: stopped.pass(), under: VaultFixture.privacy(isPrivate: true)) { [] }
        let copy = fixture.home.appendingPathComponent("Copy")
        try FileManager.default.copyItem(at: fixture.vault, to: copy)
        #expect(VaultFixture.files(copy).keys.contains { $0.contains("/.openbean-") })

        let second = try await sync.connect(copy, kind: .obsidian, names: NoteNames(), since: start)
        _ = try await sync.sync(second, during: sync.pass(), under: VaultFixture.privacy(isPrivate: true)) { [] }
        #expect(second.id != first.id && VaultFixture.files(copy).keys.sorted() == [VaultFixture.path])
    }

    // MARK: Copies and notes from elsewhere

    private static let transcriptID = VaultFixture.id + "/transcript"
    private static let all = [VaultFixture.note(), VaultFixture.transcript(), VaultFixture.diary()]

    @discardableResult
    private func run(_ destination: NoteDestination, _ notes: [VaultNote] = all, isPrivate: Bool = false) async throws -> VaultReport {
        try await sync.sync(destination, during: sync.pass(), under: VaultFixture.privacy(isPrivate: isPrivate)) { notes }.report
    }

    private func copy(_ name: String = "Copy") throws -> URL {
        let copy = fixture.home.appendingPathComponent(name)
        try FileManager.default.copyItem(at: fixture.vault, to: copy)
        return copy
    }

    private func pick(_ folder: URL, _ kind: NoteDestination.Kind = .obsidian, others: [NoteDestination] = []) async throws -> NoteDestination {
        try await sync.connect(folder, kind: kind, names: NoteNames(), since: start, others: others)
    }

    @Test func `private speech leaves a copy that the other destination uses while the first folder is on`() async throws {
        let first = try await pick(fixture.vault)
        try await run(first)
        let copy = try copy(), second = try await pick(copy, .markdown, others: [first])
        #expect(second.id != first.id)
        #expect(try await run(second, [], isPrivate: true).removed == [VaultFixture.transcriptPath])
        #expect(!VaultFixture.files(copy).values.contains { $0.contains("Hello") })
    }

    @Test func `private speech leaves a copy that is older than its removal from the first folder`() async throws {
        let first = try await pick(fixture.vault)
        try await run(first)
        let copy = try copy()
        try await run(first, [], isPrivate: true)
        let second = try await pick(copy), report = try await run(second, [], isPrivate: true)
        // OpenBean changed the first folder's diary note since, so this one could be the user's. That one has no marked moments any more,
        // so those here can also be from another day.
        #expect(report.removed == [VaultFixture.transcriptPath] && Array(report.edited.keys) == [VaultFixture.dayPath])
        #expect(report.edited[VaultFixture.dayPath] == [VaultFixture.day, VaultID.someDiary(with: VaultFixture.recording)])
        #expect(VaultFixture.files(copy).filter { $0.value.contains("Hello") }.keys.sorted() == [VaultFixture.dayPath])
    }

    @Test func `a copy with a file that only iCloud has can't be picked yet`() async throws {
        let first = try await pick(fixture.vault), library = fixture.home.appendingPathComponent("library")
        try await run(first)
        let copy = try copy(), transcript = copy.appendingPathComponent(VaultFixture.transcriptPath)
        try VaultFixture.evict(transcript)
        let before = VaultFixture.stamps(library)
        await #expect(throws: VaultProblem.notDownloaded(VaultFixture.transcriptPath)) { try await pick(copy) }
        #expect(VaultFixture.stamps(library) == before)
        try VaultFixture.evict(transcript, back: true)
        #expect(try await run(pick(copy), [], isPrivate: true).removed == [VaultFixture.transcriptPath])
    }

    /// Why nobody knows what a note in the folder repeats
    enum Stranger: CaseIterable { case newerRecord, damagedRecord, otherLibrary }

    @Test(arguments: Stranger.allCases)
    func `a note with speech that nobody knows is reported once it may be private`(_ why: Stranger) async throws {
        let first = try await pick(fixture.vault)
        try await run(first)
        let copy = try copy(), library = fixture.home.appendingPathComponent("library")
        switch why {
        case .newerRecord: try await run(first, [VaultFixture.transcript(text: "Newer"), VaultFixture.diary(marked: "Newer")])
        case .damagedRecord:
            let notes = VaultSync.states(in: library).appendingPathComponent(first.id).appendingPathComponent("notes")
            for name in ["1797586500%230%2Ftranscript.json", "day%3A2026-12-18.json"] { try Data("broken".utf8).write(to: notes.appendingPathComponent(name)) }
        case .otherLibrary: try FileManager.default.removeItem(at: library)
        }
        let second = try await VaultSync(library: library).connect(copy, kind: .obsidian, names: NoteNames(), since: start), before = VaultFixture.stamps(copy)
        #expect(second.id != first.id)
        #expect(try await run(second, []) == VaultReport())
        let report = try await run(second, [], isPrivate: true)
        #expect(report.stillPrivate == [VaultFixture.transcriptPath: [Self.transcriptID]] && report.edited == [VaultFixture.dayPath: [VaultFixture.day]])
        #expect(VaultFixture.stamps(copy) == before)
    }

    @Test func `a transcript that a backup brings back goes again`() async throws {
        let first = try await pick(fixture.vault)
        try await run(first)
        let backup = try copy("Backup")
        try await run(first, [], isPrivate: true)
        try FileManager.default.removeItem(at: fixture.vault)
        let again = try await pick(backup)
        #expect(again.id == first.id)
        #expect(try await run(again, [], isPrivate: true).removed == [VaultFixture.transcriptPath])
    }

    @Test func `an older transcript that a backup brings back may repeat anything in the recording`() async throws {
        let first = try await pick(fixture.vault)
        try await run(first)
        let backup = try copy("Backup")
        try await run(first, [VaultFixture.transcript(text: "Newer")])
        try FileManager.default.removeItem(at: fixture.vault)
        let again = try await pick(backup)
        #expect(again.id == first.id)
        #expect(try await runWithPrivateHour(again).stillPrivate == [VaultFixture.transcriptPath: [Self.transcriptID]])
    }

    /// Only the second hour of the recording is private.
    private func runWithPrivateHour(_ destination: NoteDestination, _ notes: [VaultNote] = []) async throws -> VaultReport {
        var privacy = VaultPrivacy(.init())
        _ = privacy.look(at: VaultFixture.recording, VaultFixture.file(.personal, .private), lines: [], dictated: [])
        return try await sync.sync(destination, during: sync.pass(), under: privacy) { notes }.report
    }

    @Test func `an older transcript is noticed when the user picks the same folder again`() async throws {
        let first = try await pick(fixture.vault)
        try await run(first)
        let old = try #require(fixture.read(VaultFixture.transcriptPath))
        try await run(first, [VaultFixture.transcript(text: "Newer")])
        try fixture.write(old, to: VaultFixture.transcriptPath)
        let again = try await pick(fixture.vault)
        #expect(again.id == first.id)
        #expect(try await run(again, []) == VaultReport())
        #expect(try await runWithPrivateHour(again).stillPrivate == [VaultFixture.transcriptPath: [Self.transcriptID]])
    }

    @Test func `a folder with a file that only iCloud has can't be picked again yet`() async throws {
        let first = try await pick(fixture.vault), library = fixture.home.appendingPathComponent("library")
        try await run(first)
        try fixture.evict(VaultFixture.transcriptPath)
        let before = VaultFixture.stamps(library)
        await #expect(throws: VaultProblem.notDownloaded(VaultFixture.transcriptPath)) { try await pick(fixture.vault) }
        await #expect(throws: VaultProblem.notDownloaded(VaultFixture.transcriptPath)) { try await sync.reconnect(first, since: start) }
        #expect(VaultFixture.stamps(library) == before)
    }

    @Test(arguments: [false, true])
    func `a folder can have a note twice, and no copy of a private transcript goes unnoticed`(isFirstPick: Bool) async throws {
        let first = try await pick(fixture.vault), double = "OpenBean/Transcripts/A conflicted copy.md"
        try await run(first)
        try fixture.write(try #require(fixture.read(VaultFixture.transcriptPath)) + "Mine", to: double)
        let folder = try isFirstPick ? copy() : fixture.vault, again = try await pick(folder)
        #expect((again.id == first.id) != isFirstPick)
        #expect(try await run(again, []) == VaultReport())
        let report = try await run(again, [], isPrivate: true)
        #expect(report.removed == [VaultFixture.transcriptPath] && report.stillPrivate == [double: [Self.transcriptID]])
        #expect(VaultFixture.files(folder).filter { $0.value.contains("Hello") }.keys.sorted() == [double])
    }

    @Test func `edited notes give no warning about private speech when the user turns the notes off and on`() async throws {
        let first = try await pick(fixture.vault)
        try await run(first)
        for path in [VaultFixture.path, VaultFixture.transcriptPath, VaultFixture.dayPath] { try fixture.write(try #require(fixture.read(path)) + "\n## Mine\n\nMore\n", to: path) }
        let again = try await sync.reconnect(first, since: start), report = try await runWithPrivateHour(again, Self.all)
        #expect(report.stillPrivate.isEmpty && report.edited.count == 3)
    }

    @Test func `picking a folder says in the backlog that everything has to be looked at`() async throws {
        let first = try await pick(fixture.vault), library = fixture.home.appendingPathComponent("library")
        try await run(first)
        let coverage = VaultCoverage(first, known: try await sync.quotes(of: first.id)), privacy = VaultFixture.privacy()
        /// What the next launch looks at, when nothing of the last one is left but the library
        func work() throws -> Set<UInt32>? {
            var backlog = try #require(VaultBacklog.load(first.id, in: library))
            backlog.open(coverage, present: [:], under: privacy)
            let work = backlog.next()?.recordings
            backlog.finish(.init(VaultReport()))
            try backlog.save(first.id, in: library)
            return work
        }
        #expect(try work() == [VaultFixture.recording])
        #expect(try work() == nil)
        _ = try await sync.reconnect(first, since: start)
        #expect(try work() == [VaultFixture.recording])

        // Without it the next launch would take the old one, so the folder can't be picked.
        let file = VaultSync.states(in: library).appendingPathComponent(first.id).appendingPathComponent("backlog.json")
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: file.path)
        defer { try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: file.path) }
        await #expect(throws: (any Error).self) { try await sync.reconnect(first, since: start) }
    }

    @Test func `nothing is picked while nobody can tell what other destinations wrote`() async throws {
        let first = try await pick(fixture.vault)
        try await run(first)
        let copy = try copy(), notes = VaultSync.states(in: fixture.home.appendingPathComponent("library")).appendingPathComponent(first.id).appendingPathComponent("notes")
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: notes.path)
        await #expect(throws: (any Error).self) { try await pick(copy) }
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: notes.path)
        #expect(try await run(pick(copy), [], isPrivate: true).removed == [VaultFixture.transcriptPath])
    }

    /// Another program can put the other destination in either place right before the note moves.
    @Test(arguments: ["Conversations", "Personal"])
    func `a renamed note never moves out of or into another destination`(_ replaced: String) async throws {
        let files = FileManager.default, start = Date.distantPast
        let beside = fixture.home.appendingPathComponent("Other"), aside = fixture.home.appendingPathComponent("Aside")
        try files.createDirectory(at: beside, withIntermediateDirectories: false)
        try Data("mine".utf8).write(to: beside.appendingPathComponent("mine.md"))
        let sync = VaultSync(library: fixture.state)
        let vault = try await sync.connect(fixture.vault, kind: .obsidian, names: NoteNames(), since: start)
        let other = try await sync.connect(beside, kind: .markdown, names: NoteNames(), since: start, others: [vault])
        _ = try await sync.sync(vault, during: sync.pass(), under: VaultFixture.privacy(), activeDestinations: [vault, other]) { [VaultFixture.note()] }
        let folder = fixture.vault.appendingPathComponent(VaultFixture.path).deletingLastPathComponent()
        let target = replaced == "Personal" ? fixture.vault.appendingPathComponent("OpenBean/Personal") : folder
        let moving = VaultSync(library: fixture.state) { moment, path in
            guard moment == .checked, path == VaultFixture.path else { return }
            if files.fileExists(atPath: target.path) { try files.moveItem(at: target, to: aside) }
            try files.moveItem(at: beside, to: target)
        }
        await #expect(throws: VaultProblem.alreadyUsed) {
            try await moving.sync(vault, during: moving.pass(), under: VaultFixture.privacy(), activeDestinations: [vault, other]) {
                [VaultFixture.note(folder: "Personal")]
            }
        }
        #expect(VaultFixture.files(target) == ["mine.md": "mine"])
        #expect(VaultFixture.files(replaced == "Personal" ? folder : aside).count == 1)
    }

    /// The user can exchange the two folders while a run is writing, or put any other folder in one's place.
    @Test(arguments: [VaultWriter.Moment.read, .prepared, .recorded, .checked], [true, false])
    func `a run writes nothing into a folder that took its folder's place`(_ moment: VaultWriter.Moment, isDestination: Bool) async throws {
        let other = try VaultFixture(), sync = VaultSync(library: fixture.state)
        let first = try await sync.connect(fixture.vault, kind: .obsidian, names: NoteNames(), since: .distantPast)
        let second = try await sync.connect(other.vault, kind: .markdown, names: NoteNames(), since: .distantPast, others: [first])
        let (one, two) = (fixture.vault.path, other.vault.path)
        let moving = VaultSync(library: fixture.state) { at, path in
            guard at == moment, path == VaultFixture.path else { return }
            try #require(renamex_np(one, two, UInt32(RENAME_SWAP)) == 0)
        }
        let active = isDestination ? [first, second] : [first]
        await #expect(throws: isDestination ? VaultProblem.alreadyUsed : .missing) {
            try await moving.sync(first, during: moving.pass(), under: VaultFixture.privacy(), activeDestinations: active) { [VaultFixture.note()] }
        }
        #expect(fixture.files.keys.filter { $0.hasSuffix(".md") }.isEmpty)
        #expect(renamex_np(one, two, UInt32(RENAME_SWAP)) == 0)
        _ = try await sync.sync(first, during: sync.pass(), under: VaultFixture.privacy(), activeDestinations: active) { [VaultFixture.note()] }
        #expect(Array(fixture.files.keys) == [VaultFixture.path])
        #expect(other.files.keys.filter { $0.hasSuffix(".md") }.isEmpty)
    }
}
