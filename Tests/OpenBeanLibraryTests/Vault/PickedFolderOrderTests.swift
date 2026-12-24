// SPDX-License-Identifier: Apache-2.0

import Foundation
import Testing
@testable import OpenBeanLibrary

struct PickedFolderOrderTests {
    private typealias Fixture = VaultFixture
    private static let path = Fixture.transcriptPath
    private static let numbered = path.replacing(".md", with: " 2.md")
    private static let anchor = Fixture.note("Anchor", id: "1797590000#0")
    private static let word = "secret-orchid"
    private static let transcript = Fixture.transcript(text: "[10:15:02] Priya: " + word)

    enum History: CaseIterable {
        case strippedAfterRemoval, inheritedPlace, restoredBackup, joinedRemovals, knownCopyBeforeRemoval, changedOtherInPlace, changedOtherInPick
        case changedIDAfterStop, changedCopyIDAfterStop, restoredBackupAfterUndo, pickedBackupAfterUndo
        case movedToKnownFolder, movedDuringOrdinarySync, unrelatedPlaceInKnownFolder, unreadBeforePick, copyDuringRemoval, editorInPickedFolder
    }

    private struct Random: RandomNumberGenerator {
        var state: UInt64

        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var value = state
            value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
            value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
            return value ^ (value >> 31)
        }
    }

    @Test func repeatedObservationsKeepSpeechAndBackupProtection() {
        let ids = (0..<3).map { "\(Fixture.recording)#\($0)/transcript" }
        var random = Random(state: 84)
        func observation(_ digest: String) -> FileEvidence {
            let id = ids.randomElement(using: &random)!
            let exact = Int.random(in: 0..<4, using: &random) == 0
            let noteID = exact || Bool.random(using: &random) ? id : nil
            let notes = Dictionary(uniqueKeysWithValues: ids.filter { candidate in
                candidate == noteID || !exact && Bool.random(using: &random)
            }.map { ($0, VaultQuote.any(in: $0)) })
            let kinds = Set([SpeechNote.transcript, .diary].filter { _ in Bool.random(using: &random) })
            let match: FileEvidence.Match? = exact || Bool.random(using: &random)
                ? .init(digest: digest, owners: Set(notes.keys)) : nil
            return .init(digest: digest, noteID: noteID, notes: notes, kinds: kinds, match: match, exact: exact,
                         backups: Set(ids.filter { _ in Bool.random(using: &random) }))
        }
        for sample in 0..<1_000 {
            let earlier = observation("first")
            let current = observation(Bool.random(using: &random) ? "first" : "second")
            let joined = current.remembering(earlier)
            if !current.exact {
                #expect(Set(earlier.notes.keys).isSubset(of: Set(joined.notes.keys)), "sample \(sample)")
                #expect(earlier.kinds.isSubset(of: joined.kinds), "sample \(sample)")
            }
            if !joined.exact {
                #expect(Set(current.notes.keys).isSubset(of: Set(joined.notes.keys)), "sample \(sample)")
                #expect(current.kinds.isSubset(of: joined.kinds), "sample \(sample)")
            }
            #expect(joined.backups == current.backups.union(earlier.backups), "sample \(sample)")
            #expect(current.remembering(joined) == joined, "sample \(sample)")
        }
    }

    @Test(arguments: History.allCases)
    func regressions(_ history: History) async throws {
        try await check(history, seed: 0)
    }

    @Test(arguments: 0..<8)
    func randomPicks(lane: UInt64) async throws {
        let environment = ProcessInfo.processInfo.environment
        let first = UInt64(environment["OPENBEAN_PICK_ORDER_START"] ?? "") ?? 0
        let count = UInt64(environment["OPENBEAN_PICK_ORDERS"] ?? "") ?? 24
        for seed in first..<(first + count) where seed % 8 == lane {
            var random = Random(state: seed)
            try await check(History.allCases.randomElement(using: &random)!, seed: random.next())
        }
    }

    @Test func aProtectedCopyVacatesItsPath() throws {
        let fixture = try Fixture()
        try fixture.write("Taken", to: Self.path)
        #expect(try fixture.sync([Self.transcript]).written == [Self.numbered])
        let copy = try #require(fixture.read(Self.numbered))
        try fixture.write(copy, to: Self.path)
        #expect(try fixture.sync([], isPrivate: true).removed == [Self.numbered])
        let archive = "OpenBean/Archive/Copy.md"
        try fixture.move(Self.path, to: archive)
        #expect(try fixture.sync([Self.transcript]).written == [Self.path])
        let report = try fixture.sync([], isPrivate: true)
        #expect(report.removed == [Self.path])
        #expect(report.stillPrivate == [archive: [Self.transcript.id]])
        #expect(fixture.read(archive) == copy)
    }

    enum Original: CaseIterable { case edited, moved, deleted }

    @Test(arguments: Original.allCases)
    func aKnownCopyStaysTheUsersWhenItsOriginalChanges(_ original: Original) async throws {
        let source = try Fixture(), target = try Fixture()
        let library = source.home.appendingPathComponent("library")
        var sync = VaultSync(library: library)
        let first = try await sync.connect(source.vault, kind: .markdown, names: NoteNames(), since: .distantPast)
        let second = try await sync.connect(target.vault, kind: .markdown, names: NoteNames(), since: .distantPast, others: [first])
        let note = Self.transcript
        _ = try await sync.sync(first, during: sync.pass(), under: Fixture.privacy()) { [note] }
        _ = try await sync.sync(second, during: sync.pass(), under: Fixture.privacy()) { [note] }
        let archived = "OpenBean/Archive/\(note.path.split(separator: "/").last!)"
        let text = try #require(source.read(note.path))
        try source.write(text, to: archived)
        switch original {
        case .edited: try source.edit(note.path) { $0 + "\nUser text" }
        case .moved: try source.move(note.path, to: "OpenBean/Archive/Original.md")
        case .deleted: try FileManager.default.removeItem(at: source.vault.appendingPathComponent(note.path))
        }
        let privacy = Fixture.privacy(isPrivate: true)
        _ = try await sync.sync(first, during: sync.pass(), under: privacy) { [] }
        #expect(try await sync.sync(second, during: sync.pass(), under: privacy) { [] }.report.removed == [note.path])

        let moved = archived.replacing("/Archive/", with: "/Personal/")
        let file = target.vault.appendingPathComponent(moved)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: source.vault.appendingPathComponent(archived), to: file)
        sync = VaultSync(library: library)
        let report = try await sync.sync(second, during: sync.pass(), under: privacy) { [] }.report
        #expect(report.removed.isEmpty)
        #expect(report.stillPrivate[moved] == [note.id])
        #expect(target.read(moved) == text)
    }

    @Test func twoPossibleReturnsAreReportedAsPrivateCopies() throws {
        let fixture = try Fixture(), note = Self.transcript
        _ = try fixture.sync([note])
        let text = try #require(fixture.read(note.path))
        #expect(try fixture.sync([], isPrivate: true).removed == [note.path])
        let name = note.path.split(separator: "/").last!
        let first = "OpenBean/Work/\(name)", second = "OpenBean/Personal/\(name)"
        try fixture.write(text, to: first)
        try fixture.write(text, to: second)
        let report = try fixture.sync([], isPrivate: true)
        #expect(report.removed.isEmpty)
        #expect(report.stillPrivate == [first: [note.id], second: [note.id]])
        #expect(fixture.read(first) == text)
        #expect(fixture.read(second) == text)
    }

    @Test(arguments: [false, true])
    func pickingDoesNotProtectAReturnBecauseOfAnEditedCopy(reconnect: Bool) async throws {
        let fixture = try Fixture(), note = Self.transcript
        let sync = VaultSync(library: fixture.home.appendingPathComponent("library"))
        var destination = try await sync.connect(fixture.vault, kind: .obsidian, names: NoteNames(), since: .distantPast)
        _ = try await sync.sync(destination, during: sync.pass(), under: Fixture.privacy()) { [note] }
        let text = try #require(fixture.read(note.path))
        let privacy = Fixture.privacy(isPrivate: true)
        #expect(try await sync.sync(destination, during: sync.pass(), under: privacy) { [] }.report.removed == [note.path])
        let returned = "OpenBean/Archive/\(fixture.vault.appendingPathComponent(note.path).lastPathComponent)"
        let copy = "OpenBean/Archive/Edited copy.md"
        let edited = text.replacing(Self.word, with: Self.word + " and some edits")
        try fixture.write(text, to: returned)
        try fixture.write(edited, to: copy)
        if reconnect { destination = try await sync.reconnect(destination, since: .distantPast) }
        let report = try await sync.sync(destination, during: sync.pass(), under: privacy) { [] }.report
        #expect(report.removed == [returned])
        #expect(report.stillPrivate == [copy: [note.id]])
        #expect(fixture.files == [copy: edited])
    }

    @Test func aRestoredTranscriptAtItsOwnPathLosesDictatedSpeech() throws {
        let fixture = try Fixture(), note = Self.transcript
        let moved = "OpenBean/Archive/Moved.md"
        try fixture.sync([note])
        let bytes = try #require(fixture.read(note.path))
        try fixture.move(note.path, to: moved)
        try fixture.write(bytes, to: note.path)

        var privacy = Fixture.privacy()
        let line = ConversationFile.Line(start: 2, end: 5, text: Self.word)
        _ = privacy.look(at: Fixture.recording, Fixture.file(.personal), lines: [line], dictated: [0])
        var writer = try fixture.writer()
        let report = try writer.sync([], under: privacy, during: VaultGate().pass())

        #expect(report.removed == [note.path])
        #expect(report.stillPrivate == [moved: [note.id]])
        #expect(fixture.files == [moved: bytes])
    }

    @Test func reconnectingAfterARestoreDoesNotDuplicateTheConversationNote() async throws {
        let fixture = try Fixture(), note = Fixture.note(), renamed = Fixture.note("Renamed")
        let moved = "OpenBean/Archive/Moved.md"
        let sync = VaultSync(library: fixture.home.appendingPathComponent("library"))
        let destination = try await sync.connect(fixture.vault, kind: .obsidian, names: NoteNames(), since: .distantPast)
        _ = try await sync.sync(destination, during: sync.pass(), under: Fixture.privacy()) { [note] }
        let bytes = try #require(fixture.read(note.path))
        try fixture.move(note.path, to: moved)
        try fixture.write(bytes, to: note.path)

        let reconnected = try await sync.reconnect(destination, since: .distantPast)
        _ = try await sync.sync(reconnected, during: sync.pass(), under: Fixture.privacy()) { [renamed] }

        #expect(fixture.read(note.path) == nil)
        #expect(fixture.read(moved) == bytes)
        #expect(fixture.read(renamed.path)?.contains("Renamed") == true)
    }

    enum SelectionNote: CaseIterable { case privateTranscript, publicTranscript, conversation }

    @Test(arguments: SelectionNote.allCases, [false, true])
    func selectionSurvivesPickingAndInterruptedReads(_ kind: SelectionNote, recorded: Bool) async throws {
        let note = kind == .conversation ? Fixture.note() : Self.transcript
        let seed = try Fixture()
        try seed.sync([note])
        let text = try #require(seed.read(note.path))
        let edited = text.replacing(kind == .conversation ? "before Christmas" : Self.word, with: "with the user's changes")
        let paths = [note.path, "OpenBean/Archive/\(seed.vault.appendingPathComponent(note.path).lastPathComponent)",
                     "OpenBean/Archive/Different name.md"]
        let isPrivate = kind == .privateTranscript, privacy = Fixture.privacy(isPrivate: isPrivate)

        let orders = [
            [0, 1], [0, 2], [1, 0], [1, 2], [2, 0], [2, 1],
            [0, 1, 2], [0, 2, 1], [1, 0, 2], [1, 2, 0], [2, 0, 1], [2, 1, 0],
        ]
        for order in orders {
            for edits in 0..<(1 << order.count) {
                let copies = Dictionary(uniqueKeysWithValues: order.enumerated().map { index, place in
                    (paths[place], edits & (1 << index) == 0 ? text : edited)
                })
                var baseline: [String: String]?
                for (repick, locked) in [(false, false), (true, false), (false, true), (true, true)] {
                    let fixture = try Fixture(), sync = VaultSync(library: fixture.home.appendingPathComponent("library"))
                    var destination = try await sync.connect(fixture.vault, kind: .obsidian, names: NoteNames(), since: .distantPast)
                    func run(_ notes: [VaultNote], under privacy: VaultPrivacy) async throws -> VaultReport {
                        try await sync.sync(destination, during: sync.pass(), under: privacy) { notes }.report
                    }
                    if recorded {
                        _ = try await run([note], under: Fixture.privacy())
                        if kind == .conversation {
                            try FileManager.default.removeItem(at: fixture.vault.appendingPathComponent(note.path))
                        } else {
                            #expect(try await run([], under: Fixture.privacy(isPrivate: true)).removed == [note.path])
                        }
                    }
                    for place in order { try fixture.write(copies[paths[place]]!, to: paths[place]) }
                    let notes = isPrivate ? [] : [note]
                    if locked {
                        let file = fixture.vault.appendingPathComponent(paths[order[0]]).path
                        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file)
                        _ = try await run(notes, under: privacy)
                        if FileManager.default.fileExists(atPath: file) {
                            try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file)
                        }
                    }
                    if repick { destination = try await sync.reconnect(destination, since: .distantPast) }
                    let report = try await run(notes, under: privacy)
                    // The original place wins over a same-name return. Another name is a copy.
                    let winner = recorded && kind != .conversation ? paths.prefix(2).first { copies[$0] != nil } : nil
                    if isPrivate {
                        let remaining = copies.filter { $0.key != winner || $0.value == edited }
                        #expect(fixture.files == remaining, "\(order), edited mask \(edits), picked \(repick), locked \(locked)")
                        #expect(report.stillPrivate == remaining.mapValues { _ in [note.id] })
                    } else {
                        for (path, contents) in copies {
                            let restored = path == winner && contents == text ? note.path : path
                            #expect(fixture.read(restored) == contents, "\(order), edited mask \(edits), picked \(repick), locked \(locked)")
                        }
                    }
                    if let baseline {
                        #expect(fixture.files == baseline, "\(order), edited mask \(edits), picked \(repick), locked \(locked)")
                    } else {
                        baseline = fixture.files
                    }
                }
            }
        }
    }

    @Test(arguments: [2, 3], [false, true])
    func pickingSeveralExactVersionsLeavesThemAllUntouched(count: Int, moved: Bool) async throws {
        let target = try Fixture()
        let sync = VaultSync(library: target.home.appendingPathComponent("library"))
        var sources: [Fixture] = [], destinations: [NoteDestination] = [], copies: [String: String] = [:]
        defer { withExtendedLifetime(sources) {} }
        for version in 0..<count {
            let source = try Fixture()
            sources.append(source)
            let destination = try await sync.connect(source.vault, kind: .markdown, names: NoteNames(), since: .distantPast, others: destinations)
            destinations.append(destination)
            let note = Fixture.transcript(text: "Version \(version)")
            for n in 0..<version {
                let blocker = n == 0 ? note.path : note.path.replacing(".md", with: " \(n + 1).md")
                try source.write("User note", to: blocker)
            }
            let report = try await sync.sync(destination, during: sync.pass(), under: Fixture.privacy()) { [note] }.report
            let path = try #require(report.written.first)
            let text = try #require(source.read(path))
            let copy = moved ? "OpenBean/Archive/Version \(version).md" : path
            copies[copy] = text
            try target.write(text, to: copy)
        }
        var picked = try await sync.connect(target.vault, kind: .markdown, names: NoteNames(), since: .distantPast, others: destinations)
        let note = Fixture.transcript(text: "New public words")
        let privateReport = try await sync.sync(picked, during: sync.pass(), under: Fixture.privacy(isPrivate: true)) { [] }.report
        #expect(privateReport.removed.isEmpty)
        #expect(privateReport.stillPrivate == copies.mapValues { _ in [note.id] })
        let report = try await sync.sync(picked, during: sync.pass(), under: Fixture.privacy()) { [note] }.report
        let newPath = try #require(report.written.first)
        #expect(copies[newPath] == nil)
        for (path, text) in copies.sorted(by: { $0.key < $1.key }) {
            #expect(target.read(path) == text)
            try FileManager.default.removeItem(at: target.vault.appendingPathComponent(path))
            picked = try await sync.reconnect(picked, since: .distantPast, others: destinations)
            #expect(try await sync.sync(picked, during: sync.pass(), under: Fixture.privacy()) { [note] }.report.written.isEmpty)
            #expect(target.read(newPath)?.contains("New public words") == true)
        }
    }

    @Test func aKnownConversationCopyStaysUntouched() async throws {
        let first = try Fixture(), second = try Fixture(), picked = try Fixture()
        let sync = VaultSync(library: first.home.appendingPathComponent("library"))
        func pick(_ folder: URL) async throws -> NoteDestination {
            try await sync.connect(folder, kind: .obsidian, names: NoteNames(), since: .distantPast)
        }
        func run(_ destination: NoteDestination, _ note: VaultNote) async throws -> VaultReport {
            try await sync.sync(destination, during: sync.pass(), under: Fixture.privacy()) { [note] }.report
        }
        let source = try await pick(first.vault), other = try await pick(second.vault)
        let path = Self.anchor.path, numbered = path.replacing(".md", with: " 2.md")
        try second.write("Taken", to: path)
        #expect(try await run(source, Self.anchor).written == [path])
        #expect(try await run(other, Self.anchor).written == [numbered])
        let copy = try #require(first.read(path))
        try first.write(copy, to: numbered)
        _ = try await run(source, Self.anchor)
        try picked.write(copy, to: numbered)
        let updated = Fixture.note("Anchor", id: Self.anchor.id, summary: "A new summary")
        _ = try await run(pick(picked.vault), updated)
        #expect(picked.read(numbered) == copy)
    }

    /// The name of the copy told that it is a backup. The user can change that name later.
    @Test func aBackupKeepsItsOwnerUnderAnyName() throws {
        let fixture = try Fixture()
        try fixture.sync([Self.transcript])
        let backup = try #require(fixture.read(Self.path))
        #expect(try fixture.sync([], isPrivate: true).removed == [Self.path])
        try fixture.write(backup, to: Self.numbered)
        #expect(try fixture.sync([], isPrivate: true).stillPrivate == [Self.numbered: [Self.transcript.id]])
        let archive = Self.path.replacing("Transcripts/", with: "Archive/")
        try fixture.move(Self.numbered, to: archive)
        try fixture.sync([], isPrivate: true)
        try fixture.sync([Fixture.transcript(text: "[10:15:02] Priya: A public sentence")])
        #expect(fixture.read(archive) == backup)
        #expect(try fixture.sync([], isPrivate: true).stillPrivate == [archive: [Self.transcript.id]])
        #expect(fixture.read(archive) == backup)
    }

    @Test func aNumberedBackupThatMovesToTheRemovedNotesPlaceStaysTheUsers() throws {
        let fixture = try Fixture()
        try fixture.sync([Self.transcript])
        let backup = try #require(fixture.read(Self.path))
        #expect(try fixture.sync([], isPrivate: true).removed == [Self.path])
        try fixture.write(backup, to: Self.numbered)
        #expect(try fixture.sync([], isPrivate: true).stillPrivate == [Self.numbered: [Self.transcript.id]])

        try fixture.move(Self.numbered, to: Self.path)
        let report = try fixture.sync([], isPrivate: true)
        #expect(report.removed.isEmpty)
        #expect(report.stillPrivate == [Self.path: [Self.transcript.id]])
        #expect(fixture.read(Self.path) == backup)
    }

    @Test func backupProtectionSurvivesAnAtomicSaveWithTwoFormerPaths() throws {
        let fixture = try Fixture()
        try fixture.sync([Self.transcript])
        let backup = try #require(fixture.read(Self.path))
        #expect(try fixture.sync([], isPrivate: true).removed == [Self.path])
        try fixture.write(backup, to: Self.numbered)
        try fixture.sync([], isPrivate: true)
        let archive = Self.path.replacing("Transcripts/", with: "Archive/")
        let alias = Self.path.replacing("Transcripts/", with: "A/")
        try fixture.move(Self.numbered, to: archive)
        try fixture.edit(archive) { $0 + "\nThe user's edit\n" }
        try fixture.write("An unrelated file", to: alias)
        try fixture.sync([], isPrivate: true)

        try fixture.write(backup, to: archive)
        let link = fixture.vault.appendingPathComponent(alias)
        try FileManager.default.removeItem(at: link)
        try FileManager.default.linkItem(at: fixture.vault.appendingPathComponent(archive), to: link)
        let report = try fixture.sync([], isPrivate: true)
        #expect(report.removed.isEmpty)
        #expect(report.stillPrivate == [archive: [Self.transcript.id], alias: [Self.transcript.id]])
        #expect(fixture.read(archive) == backup && fixture.read(alias) == backup)
    }

    @Test func aHardLinkLeavesTheOriginalEligibleForRemoval() throws {
        let fixture = try Fixture(), linked = "OpenBean/Transcripts/Linked.md"
        try fixture.sync([Self.transcript])
        let old = try #require(fixture.read(Self.path))
        try FileManager.default.linkItem(at: fixture.vault.appendingPathComponent(Self.path), to: fixture.vault.appendingPathComponent(linked))
        try fixture.sync([Self.transcript])

        let report = try fixture.sync([], isPrivate: true)
        #expect(report.removed == [Self.path])
        #expect(report.stillPrivate == [linked: [Self.transcript.id]])
        #expect(fixture.read(linked) == old)
    }

    @Test func aCopyAtTheNotesPlaceIsNoUnfinishedRemoval() throws {
        let fixture = try Fixture()
        try fixture.sync([Self.transcript])
        let copy = try #require(fixture.read(Self.path))
        try fixture.write(copy, to: Self.numbered)
        #expect(try fixture.sync([], isPrivate: true).removed == [Self.path])
        try fixture.move(Self.numbered, to: Self.path)
        for _ in 0..<2 {
            let report = try fixture.sync([], isPrivate: true)
            #expect(report.unfinished.isEmpty && report.removed.isEmpty)
            #expect(report.stillPrivate == [Self.path: [Self.transcript.id]])
            #expect(fixture.read(Self.path) == copy)
        }
    }

    /// Another folder has the user's copy where this one has its note.
    @Test func aKnownFolderKeepsItsEditedNote() async throws {
        let first = try Fixture(), second = try Fixture()
        let sync = VaultSync(library: first.home.appendingPathComponent("library"))
        func pick(_ folder: URL) async throws -> NoteDestination {
            try await sync.connect(folder, kind: .obsidian, names: NoteNames(), since: .distantPast)
        }
        func run(_ destination: NoteDestination, _ note: VaultNote) async throws -> VaultReport {
            try await sync.sync(destination, during: sync.pass(), under: Fixture.privacy()) { [note] }.report
        }
        let source = try await pick(first.vault), other = try await pick(second.vault)
        let path = Self.anchor.path, numbered = path.replacing(".md", with: " 2.md")
        try second.write("Taken", to: path)
        #expect(try await run(source, Self.anchor).written == [path])
        #expect(try await run(other, Self.anchor).written == [numbered])
        try second.write(try #require(second.read(numbered)), to: path)
        _ = try await run(other, Self.anchor)
        try first.edit(path) { $0 + "\nMy own line\n" }
        try second.write(try #require(first.read(path)), to: path)
        _ = try await run(other, Self.anchor)

        let again = try await pick(first.vault)
        #expect(again.id == source.id)
        let updated = Fixture.note("Anchor", id: Self.anchor.id, summary: "A new summary")
        _ = try await run(again, updated)
        #expect(first.read(numbered) == nil && first.read(path)?.contains("My own line") == true)
    }

    /// The user had a copy where the note goes now. The app quits right after the file got there, and the user picks the folder again.
    @Test(arguments: [false, true])
    func aStoppedStepKeepsItsFile(isRename: Bool) async throws {
        let fixture = try Fixture(), library = fixture.home.appendingPathComponent("library")
        func pick() async throws -> (sync: VaultSync, destination: NoteDestination) {
            let sync = VaultSync(library: library)
            return (sync, try await sync.connect(fixture.vault, kind: .obsidian, names: NoteNames(), since: .distantPast))
        }
        let id = try await pick().destination.id
        func run(_ notes: [VaultNote], isPrivate: Bool = false, during pass: VaultPass = VaultGate().pass(),
                 _ reached: @escaping (VaultWriter.Moment, String) throws -> Void = { _, _ in }) throws -> VaultReport {
            var writer = try VaultWriter(root: fixture.vault, kind: .obsidian, state: VaultSync.states(in: library).appendingPathComponent(id))
            writer.reached = reached
            return try writer.sync(notes, under: Fixture.privacy(isPrivate: isPrivate), during: pass)
        }
        let renamed = Fixture.transcript("Gas offer", text: "[10:15:02] Priya: " + Self.word)
        let goal = isRename ? Self.path.replacing("Stadtwerke", with: "Gas") : Self.path
        try fixture.write("Taken", to: Self.path)
        #expect(try run([Self.transcript]).written == [Self.numbered])
        try fixture.write(#require(fixture.read(Self.numbered)), to: goal)
        _ = try run([Self.transcript])
        if !isRename { #expect(try run([], isPrivate: true).removed == [Self.numbered]) }
        try FileManager.default.removeItem(at: fixture.vault.appendingPathComponent(goal))

        let gate = VaultGate()
        #expect(throws: (any Error).self) {
            try run([isRename ? renamed : Self.transcript], during: gate.pass()) { moment, _ in
                guard moment == .exchanged else { return }
                gate.withdraw()
                throw Fixture.Stop()
            }
        }
        #expect(fixture.read(goal)?.contains(Self.word) == true)
        #expect(try await pick().destination.id == id)
        let report = try run([], isPrivate: true)
        #expect(report.removed == [goal] && report.stillPrivate.isEmpty)
        #expect(fixture.read(goal) == nil)
    }

    private func checkChangedOther(pickCopy: Bool, seed: UInt64) async throws {
        let fixture = try Fixture(kind: .markdown), library = fixture.home.appendingPathComponent("library")
        let manager = FileManager.default
        let other: UInt32 = 1_797_590_000, secret = "secret-iris"
        var second = Fixture.transcript("Other", id: "\(other)#0", text: "[10:15:02] Priya: " + secret)
        var corrected = Fixture.transcript("Other", id: "\(other)#0", text: "[10:15:02] Priya: corrected iris")
        second.quotes = [VaultQuote(recording: other, times: [2...5], deletions: 0)]
        corrected.quotes = second.quotes
        var sync = VaultSync(library: library), random = Random(state: seed)
        var folder = fixture.vault
        var destination = try await sync.connect(folder, kind: .markdown, names: NoteNames(), since: .distantPast)
        func run(_ notes: [VaultNote], hiding hidden: UInt32?) async throws -> VaultReport {
            var privacy = VaultPrivacy(.init())
            for id in [Fixture.recording, other] {
                _ = privacy.look(at: id, Fixture.file(hidden == id ? .private : .personal), lines: [], dictated: [])
            }
            return try await sync.sync(destination, during: sync.pass(), under: privacy) { notes }.report
        }
        _ = try await run([Self.transcript, second], hiding: nil)
        let original = try #require(fixture.read(second.path))
        #expect(try await run([], hiding: Fixture.recording).removed == [Self.path])
        let disguised = original.replacing(second.id, with: Self.transcript.id)
        var place = Self.path, userText = disguised
        var updatedSource = false, pickedAtNewPath = false
        try fixture.write(pickCopy ? original : disguised, to: place)
        if pickCopy {
            folder = fixture.home.appendingPathComponent("Picked")
            if Bool.random(using: &random) {
                _ = try await run([corrected], hiding: Fixture.recording)
                updatedSource = true
            }
            try manager.copyItem(at: fixture.vault, to: folder)
            try manager.removeItem(at: folder.appendingPathComponent(second.path))
            if seed != 0, Bool.random(using: &random) {
                pickedAtNewPath = true
                place = "OpenBean/Archive/" + URL(fileURLWithPath: Self.path).lastPathComponent
                let url = folder.appendingPathComponent(place)
                try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try manager.moveItem(at: folder.appendingPathComponent(Self.path), to: url)
            }
            destination = try await sync.connect(folder, kind: .markdown, names: NoteNames(), since: .distantPast)
        } else {
            #expect(try await run([corrected], hiding: Fixture.recording).written == [second.path])
        }
        let file = folder.appendingPathComponent(place)
        if seed != 0, Bool.random(using: &random) { userText = secret }
        try Data(userText.utf8).write(to: file, options: .atomic)
        if seed != 0, Bool.random(using: &random) {
            let moved = "OpenBean/Archive/Moved.md"
            let url = folder.appendingPathComponent(moved)
            try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            // An atomic save and a move between scans give the file a new identity and no known place.
            _ = try await run([], hiding: Fixture.recording)
            try manager.moveItem(at: file, to: url)
            place = moved
        }
        if Bool.random(using: &random) { sync = VaultSync(library: library) }
        let report = try await run([Self.transcript], hiding: other)
        let files = Fixture.files(folder)
        #expect(files[place] == userText, "seed \(seed)")
        let originalWasWritten = files.contains { $0.key != place && $0.value.contains(Self.word) }
        if updatedSource && pickedAtNewPath && userText == disguised {
            #expect(!originalWasWritten, "seed \(seed)")
            let hiddenAgain = try await run([], hiding: Fixture.recording)
            #expect(!hiddenAgain.removed.contains(place), "seed \(seed)")
            #expect(Fixture.files(folder)[place] == userText, "seed \(seed)")
        } else {
            #expect(originalWasWritten, "seed \(seed)")
        }
        #expect(report.stillPrivate[place]?.contains(second.id) == true, "seed \(seed)")

        if !pickCopy && seed == 0 {
            var renamed = Fixture.transcript("Renamed", id: "\(other)#0", text: "[10:15:02] Priya: corrected iris")
            renamed.quotes = second.quotes
            #expect(try await run([renamed], hiding: nil).written == [renamed.path])
            let hiddenAgain = try await run([], hiding: other)
            #expect(hiddenAgain.removed == [renamed.path])
            #expect(hiddenAgain.stillPrivate[place]?.contains(second.id) == true)
            #expect(Fixture.files(folder)[place] == userText)
        }
    }

    private func checkChangedIDAfterStop(seed: UInt64, editsSpeech: Bool) async throws {
        let fixture = try Fixture(kind: .markdown), library = fixture.home.appendingPathComponent("library")
        let second: UInt32 = 1_797_590_000, third = second + 3_600
        func note(_ title: String, _ recording: UInt32, _ word: String) -> VaultNote {
            var note = Fixture.transcript(title, id: "\(recording)#0", text: "[10:15:02] Priya: " + word)
            note.quotes = [VaultQuote(recording: recording, times: [2...5], deletions: 0)]
            return note
        }
        let other = note("Other", second, "secret-iris"), corrected = note("Other", second, "corrected iris")
        let thirdNote = note("Third", third, "public-poppy")
        let updatedThird = note("Third", third, "updated poppy")
        let gate = VaultGate()
        var random = Random(state: seed)
        let stop: VaultWriter.Moment = seed == 0 ? .read : [.read, .exchanged].randomElement(using: &random)!
        var sync = VaultSync(library: library)
        var destination = try await sync.connect(fixture.vault, kind: .markdown, names: NoteNames(), since: .distantPast)
        func run(_ notes: [VaultNote], hiding hidden: UInt32? = nil, pass: VaultPass? = nil) async throws -> VaultReport {
            var privacy = VaultPrivacy(.init())
            for id in [Fixture.recording, second, third] {
                _ = privacy.look(at: id, Fixture.file(hidden == id ? .private : .personal), lines: [], dictated: [])
            }
            return try await sync.sync(destination, during: pass ?? sync.pass(), under: privacy) { notes }.report
        }
        _ = try await run([Self.transcript, other, thirdNote])
        let path = editsSpeech ? "OpenBean/Archive/Copy.md" : Self.path
        let source = try #require(fixture.read(other.path))
        let copy = editsSpeech ? source.replacing("Priya:", with: "Mina:") : source.replacing(other.id, with: Self.transcript.id)
        try fixture.write(copy, to: path)
        sync = VaultSync(library: library) { moment, path in
            guard moment == stop, path == thirdNote.path else { return }
            gate.withdraw()
            throw Fixture.Stop()
        }
        await #expect(throws: VaultPass.Withdrawn.self) { try await run([corrected, updatedThird], pass: gate.pass()) }
        #expect(fixture.read(other.path)?.contains("corrected iris") == true, "seed \(seed)")
        let edited = editsSpeech ? copy.replacing(other.id, with: Self.transcript.id) : copy.replacing(Self.transcript.id, with: thirdNote.id)
        if seed != 0, Bool.random(using: &random) {
            try fixture.write(edited, to: path)
        } else {
            try fixture.edit(path) { _ in edited }
        }
        sync = VaultSync(library: library)
        if seed != 0, Bool.random(using: &random) {
            destination = try await sync.reconnect(destination, since: .distantPast)
        }
        for _ in 0..<2 {
            let report = try await run([], hiding: second)
            #expect(report.stillPrivate[path]?.contains(other.id) == true, "seed \(seed)")
            #expect(fixture.read(path) == edited, "seed \(seed)")
        }
    }

    private func checkRestoredBackupAfterUndo(seed: UInt64, picksCopy: Bool) async throws {
        let fixture = try Fixture(kind: .markdown)
        let library = fixture.home.appendingPathComponent("library")
        var sync = VaultSync(library: library)
        var destination = try await sync.connect(fixture.vault, kind: .markdown, names: NoteNames(), since: .distantPast)
        func run(_ notes: [VaultNote] = [], hiding: Bool = true) async throws -> VaultReport {
            try await sync.sync(destination, during: sync.pass(), under: Fixture.privacy(isPrivate: hiding)) { notes }.report
        }
        _ = try await run([Self.transcript], hiding: false)
        let backup = try #require(fixture.read(Self.path))
        #expect(try await run().removed == [Self.path])
        try fixture.write(backup, to: Self.numbered)
        #expect(try await run().stillPrivate == [Self.numbered: [Self.transcript.id]])
        var random = Random(state: seed)
        let directory = ["Archive", "Sorted"].randomElement(using: &random)!
        let archive = "OpenBean/\(directory)/" + URL(fileURLWithPath: Self.path).lastPathComponent
        try fixture.move(Self.numbered, to: archive)
        if seed != 0, Bool.random(using: &random) { _ = try await run() }
        try fixture.edit(archive) { $0 + "\nThe user's edit\n" }
        _ = try await run()
        try fixture.edit(archive) { _ in backup }
        sync = VaultSync(library: library)
        let picked = picksCopy ? try Fixture(kind: .markdown) : fixture
        if picksCopy {
            try picked.write(backup, to: archive)
            destination = try await sync.connect(picked.vault, kind: .markdown, names: NoteNames(), since: .distantPast, others: [destination])
            #expect(try await run([Self.transcript], hiding: false).written == [Self.numbered], "seed \(seed)")
        } else {
            destination = try await sync.reconnect(destination, since: .distantPast)
        }
        let report = try await run()
        #expect(report.removed == (picksCopy ? [Self.numbered] : []), "seed \(seed)")
        #expect(report.stillPrivate == [archive: [Self.transcript.id]], "seed \(seed)")
        #expect(picked.read(archive) == backup, "seed \(seed)")
    }

    private func checkMovedToKnownFolder(seed: UInt64, picking: Bool) async throws {
        let source = try Fixture(), target = try Fixture()
        let library = source.home.appendingPathComponent("library"), sync = VaultSync(library: library)
        var random = Random(state: seed)
        let path = ["OpenBean/Archive/Copy.md", "OpenBean/Moved/Copy.md"].randomElement(using: &random)!
        func pick(_ fixture: Fixture) async throws -> NoteDestination {
            try await sync.connect(fixture.vault, kind: .markdown, names: NoteNames(), since: .distantPast)
        }
        let first = try await pick(source)
        let second = try await sync.connect(target.vault, kind: .markdown, names: NoteNames(), since: .distantPast, others: [first])
        func run(_ destination: NoteDestination, hiding: Bool, notes: [VaultNote] = []) async throws -> VaultReport {
            try await sync.sync(destination, during: sync.pass(), under: Fixture.privacy(isPrivate: hiding)) { notes }.report
        }
        _ = try await run(first, hiding: false, notes: [Self.transcript])
        _ = try await run(second, hiding: false, notes: [Self.transcript])
        _ = try await run(second, hiding: true)
        try source.edit(Self.path) { _ in Self.word }
        #expect(try await run(first, hiding: true).stillPrivate[Self.path] == [Self.transcript.id])
        try target.write("Unrelated text", to: Self.path)

        let moved = target.vault.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: moved.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: source.vault.appendingPathComponent(Self.path), to: moved)
        if Bool.random(using: &random) || seed == 0 { _ = try await run(first, hiding: true) }
        let picked = try await picking
            ? (Bool.random(using: &random) ? pick(target) : sync.reconnect(second, since: .distantPast, others: [first]))
            : second
        #expect(picked.id == second.id)
        #expect(try await run(picked, hiding: true).stillPrivate[path] == [Self.transcript.id], "seed \(seed)")
        #expect(target.read(path) == Self.word && target.read(Self.path) == "Unrelated text")
    }

    private func checkUnrelatedPlaceInKnownFolder(seed: UInt64) async throws {
        let source = try Fixture(), target = try Fixture()
        let sync = VaultSync(library: source.home.appendingPathComponent("library"))
        var random = Random(state: seed)
        let unrelated = "A shopping list"
        try target.write(unrelated, to: Self.path)
        let second = try await sync.connect(target.vault, kind: .markdown, names: NoteNames(), since: .distantPast)
        let first = try await sync.connect(source.vault, kind: .markdown, names: NoteNames(), since: .distantPast, others: [second])
        func run(_ destination: NoteDestination, hiding: Bool, notes: [VaultNote] = []) async throws -> VaultReport {
            try await sync.sync(destination, during: sync.pass(), under: Fixture.privacy(isPrivate: hiding)) { notes }.report
        }
        _ = try await run(first, hiding: false, notes: [Self.transcript])
        #expect(try await run(first, hiding: true).removed == [Self.path])

        let picked = try await Bool.random(using: &random)
            ? sync.reconnect(second, since: .distantPast, others: [first])
            : sync.connect(target.vault, kind: .markdown, names: NoteNames(), since: .distantPast, others: [first])
        #expect(picked.id == second.id)
        #expect(try await run(picked, hiding: true).stillPrivate.isEmpty)
        #expect(try await run(picked, hiding: false, notes: [Self.transcript]).written == [Self.numbered])
        #expect(target.read(Self.path) == unrelated)
    }

    private func checkUnreadBeforePick(seed: UInt64) async throws {
        let f = try Fixture(), manager = FileManager.default
        let sync = VaultSync(library: f.home.appendingPathComponent("Library"))
        let destination = try await sync.connect(f.vault, kind: .markdown, names: NoteNames(), since: .distantPast)
        func run(_ notes: [VaultNote], hiding: Bool) async throws -> VaultReport {
            try await sync.sync(destination, during: sync.pass(), under: Fixture.privacy(isPrivate: hiding)) { notes }.report
        }
        let note = Self.transcript
        _ = try await run([note], hiding: false)
        let bytes = try #require(f.read(note.path))
        let moved = "OpenBean/Archive/Copy.md"
        try f.move(note.path, to: moved)
        let edited = seed % 2 == 1
        let restored = bytes + (edited ? "\nUser edit\n" : "")
        try f.write(restored, to: note.path)
        let file = f.vault.appendingPathComponent(note.path), entireFolder = seed % 3 == 2
        let locked = entireFolder ? file.deletingLastPathComponent() : file
        try manager.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.path)
        await #expect(throws: VaultProblem.self) { try await sync.reconnect(destination, since: .distantPast) }
        if entireFolder {
            await #expect(throws: VaultProblem.self) { try await run([], hiding: true) }
        } else {
            let waiting = try await run([], hiding: true)
            #expect(waiting.failed[note.path] != nil)
            #expect(waiting.written.isEmpty && waiting.removed.isEmpty)
        }
        try manager.setAttributes([.posixPermissions: entireFolder ? 0o755 : 0o644], ofItemAtPath: locked.path)
        #expect(f.files == [note.path: restored, moved: bytes])
        _ = try await sync.reconnect(destination, since: .distantPast)
        let report = try await run([], hiding: true)
        #expect(report.removed == (edited ? [] : [note.path]))
        #expect(f.files == (edited ? [note.path: restored, moved: bytes] : [moved: bytes]))
        let again = try await run([], hiding: true)
        #expect(again.removed.isEmpty && again.written.isEmpty)
    }

    private func checkEditorInPickedFolder(removing: Bool) async throws {
        let source = try Fixture(), picked = try Fixture(), note = Self.transcript
        let library = source.home.appendingPathComponent("Library"), sync = VaultSync(library: library)
        let first = try await sync.connect(source.vault, kind: .obsidian, names: NoteNames(), since: .distantPast)
        _ = try await sync.sync(first, during: sync.pass(), under: Fixture.privacy()) { [note] }
        let text = try #require(source.read(note.path))
        try picked.write(text, to: note.path)
        let editor = try FileHandle(forWritingTo: picked.vault.appendingPathComponent(note.path))
        defer { try? editor.close() }

        let writer = VaultSync(library: library) { moment, path in
            guard path == note.path else { return }
            if moment == .checked { try Fixture.save("First save", through: editor) }
            if moment == .exchanged { try picked.write("Second save", to: path) }
        }
        let second = try await writer.connect(picked.vault, kind: .obsidian, names: NoteNames(), since: .distantPast, others: [first])
        let updated = Fixture.transcript(text: "[10:15:02] Priya: A new transcript")
        _ = try await writer.sync(second, during: writer.pass(), under: Fixture.privacy(isPrivate: removing)) { removing ? [] : [updated] }
        try Fixture.save("Third save", through: editor)
        await writer.purgeReplacedFiles()

        let store = VaultSync.states(in: library).appendingPathComponent(second.id).appendingPathComponent("replaced")
        #expect(Set(Fixture.files(store).values).isSuperset(of: ["First save", "Third save"]))
        #expect(source.read(note.path) == text)
        #expect(picked.read(note.path) == "Second save")
    }

    private func check(_ history: History, seed: UInt64) async throws {
        switch history {
        case .changedOtherInPlace, .changedOtherInPick:
            return try await checkChangedOther(pickCopy: history == .changedOtherInPick, seed: seed)
        case .changedIDAfterStop, .changedCopyIDAfterStop:
            return try await checkChangedIDAfterStop(seed: seed, editsSpeech: history == .changedCopyIDAfterStop)
        case .restoredBackupAfterUndo, .pickedBackupAfterUndo:
            return try await checkRestoredBackupAfterUndo(seed: seed, picksCopy: history == .pickedBackupAfterUndo)
        case .movedToKnownFolder, .movedDuringOrdinarySync:
            return try await checkMovedToKnownFolder(seed: seed, picking: history == .movedToKnownFolder)
        case .unrelatedPlaceInKnownFolder:
            return try await checkUnrelatedPlaceInKnownFolder(seed: seed)
        case .unreadBeforePick:
            return try await checkUnreadBeforePick(seed: seed)
        case .copyDuringRemoval:
            var random = Random(state: seed)
            return try await VaultUnreadableTests.checkPickedRemoval(interrupted: Bool.random(using: &random),
                                                                     archive: ["Work", "Archive", "Mine"].randomElement(using: &random)!,
                                                                     reconnecting: seed % 3 == 2)
        case .editorInPickedFolder:
            return try await checkEditorInPickedFolder(removing: seed % 2 == 0)
        default: break
        }
        let fixture = try Fixture(kind: .markdown), library = fixture.home.appendingPathComponent("library")
        let manager = FileManager.default
        let first = fixture.vault, second = fixture.home.appendingPathComponent("Second"), picked = fixture.home.appendingPathComponent("Picked")
        var random = Random(state: seed)
        let archive = ["OpenBean/Archive/Copy.md", "OpenBean/Copy 3.md"].randomElement(using: &random)!
        let moveTo = "OpenBean/Moved/Copy.md"
        let moveCopy = Bool.random(using: &random), allFiles = Bool.random(using: &random)
        let stop: VaultWriter.Moment? = seed == 0 ? .exchanged : (VaultWriter.Moment.allCases.map(Optional.some) + [nil]).randomElement(using: &random)!
        var sync = VaultSync(library: library)
        var owned: [URL: [String: String]] = [:]

        func pick(_ folder: URL) async throws -> NoteDestination {
            try await sync.connect(folder, kind: .markdown, names: NoteNames(), since: .distantPast)
        }
        func userWrite(_ text: String, _ path: String, in folder: URL) throws {
            let url = folder.appendingPathComponent(path)
            try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url, options: .atomic)
            owned[folder, default: [:]][path] = text
        }
        @discardableResult
        func run(_ destination: NoteDestination, _ folder: URL, privateSpeech: Bool, notes: [VaultNote] = []) async throws -> VaultReport {
            let report = try await sync.sync(destination, during: sync.pass(), under: Fixture.privacy(isPrivate: privateSpeech)) { notes }.report
            let files = Fixture.files(folder)
            for (path, text) in owned[folder] ?? [:] {
                #expect(files[path] == text, "\(history), \(seed): user's file changed at \(path)")
            }
            if privateSpeech {
                for (path, text) in files where text.contains(Self.word) {
                    #expect(report.stillPrivate[path]?.contains(Self.transcript.id) == true, "\(history), \(seed): speech at \(path)")
                }
            }
            return report
        }
        func writeFirst() async throws -> NoteDestination {
            let destination = try await pick(first)
            try await run(destination, first, privateSpeech: false, notes: [Self.transcript])
            return destination
        }
        func writeSecond() async throws -> NoteDestination {
            try manager.createDirectory(at: second, withIntermediateDirectories: true)
            let destination = try await pick(second)
            try userWrite("Name is taken", Self.path, in: second)
            let transcript = history == .restoredBackup ? Fixture.transcript(text: "[10:15:02] Priya: Different words") : Self.transcript
            #expect(try await run(destination, second, privateSpeech: false, notes: [transcript, Self.anchor]).written.contains(Self.numbered))
            return destination
        }
        func copy(_ folder: URL, to new: URL, keeping paths: Set<String>) throws {
            try manager.createDirectory(at: new, withIntermediateDirectories: true)
            for (path, _) in Fixture.files(folder) where allFiles || paths.contains(path) {
                let item = new.appendingPathComponent(path)
                try manager.createDirectory(at: item.deletingLastPathComponent(), withIntermediateDirectories: true)
                try manager.copyItem(at: folder.appendingPathComponent(path), to: item)
                if let text = owned[folder]?[path] { owned[new, default: [:]][path] = text }
            }
        }

        let source: NoteDestination
        if history == .strippedAfterRemoval {
            source = try await writeFirst()
        } else {
            // Either destination can have written its note first.
            if Bool.random(using: &random) {
                _ = try await writeSecond()
                source = try await writeFirst()
            } else {
                source = try await writeFirst()
                _ = try await writeSecond()
            }
        }
        let speech = try #require(fixture.read(Self.path))
        switch history {
        case .changedOtherInPlace, .changedOtherInPick, .changedIDAfterStop, .changedCopyIDAfterStop, .restoredBackupAfterUndo,
             .pickedBackupAfterUndo, .movedToKnownFolder, .movedDuringOrdinarySync, .unrelatedPlaceInKnownFolder, .unreadBeforePick, .copyDuringRemoval,
             .editorInPickedFolder: return
        case .strippedAfterRemoval:
            try userWrite(speech, archive, in: first)
            let gate = VaultGate()
            let copyURL = first.appendingPathComponent(archive)
            let interrupted = VaultSync(library: library) { moment, _ in
                if stop == nil, moment == .exchanged { try Data(Self.word.utf8).write(to: copyURL, options: .atomic) }
                if moment == stop {
                    gate.withdraw()
                    throw Fixture.Stop()
                }
            }
            do {
                _ = try await interrupted.sync(source, during: gate.pass(), under: Fixture.privacy(isPrivate: true)) { [] }
            } catch is VaultPass.Withdrawn {}
            // When the intent is on disk, the copy has been seen. The user edits it before any recovery.
            let hasSeenCopy = stop == nil || [.recorded, .checked, .exchanged, .kept].contains(stop)
            if stop == nil { owned[first]![archive] = Self.word }
            else if hasSeenCopy { try userWrite(Self.word, archive, in: first) }
            sync = VaultSync(library: library)
            if moveCopy && hasSeenCopy && fixture.read(Self.path) == nil {
                let held = Set([archive] + fixture.hidden)
                try copy(first, to: picked, keeping: held)
                try await run(pick(picked), picked, privateSpeech: true)
            } else {
                try await run(source, first, privateSpeech: true)
                if moveCopy {
                    try fixture.move(archive, to: moveTo)
                    owned[first]![moveTo] = owned[first]!.removeValue(forKey: archive)
                    try await run(source, first, privateSpeech: true)
                }
            }
        case .knownCopyBeforeRemoval:
            try userWrite(speech, Self.numbered, in: first)
            try await run(source, first, privateSpeech: false)
            let file = picked.appendingPathComponent(Self.numbered)
            try manager.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try manager.copyItem(at: first.appendingPathComponent(Self.numbered), to: file)
            owned[picked] = [Self.numbered: speech]
            try await run(pick(picked), picked, privateSpeech: true)
        case .inheritedPlace, .restoredBackup, .joinedRemovals:
            if history == .inheritedPlace || history == .joinedRemovals { try userWrite(speech, Self.numbered, in: first) }
            if history == .joinedRemovals { try userWrite(speech, archive, in: first) }
            try await run(source, first, privateSpeech: true)
            if history == .restoredBackup { try userWrite(speech, Self.numbered, in: first) }
            if history == .inheritedPlace {
                try copy(first, to: picked, keeping: [Self.numbered])
                let old = second.appendingPathComponent(Self.anchor.path)
                let new = picked.appendingPathComponent(Self.anchor.path)
                try manager.createDirectory(at: new.deletingLastPathComponent(), withIntermediateDirectories: true)
                try manager.copyItem(at: old, to: new)
                try manager.removeItem(at: second)
            } else {
                if history == .joinedRemovals {
                    try userWrite(speech, "OpenBean/Other archive.md", in: second)
                    #expect(try await run(pick(second), second, privateSpeech: true).removed == [Self.numbered])
                }
                try copy(first, to: picked, keeping: [Self.numbered, archive])
            }
            let destination = try await pick(picked)
            try await run(destination, picked, privateSpeech: true)
            if moveCopy, Fixture.files(picked)[Self.numbered] != nil {
                let url = picked.appendingPathComponent(moveTo)
                try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try manager.moveItem(at: picked.appendingPathComponent(Self.numbered), to: url)
                owned[picked]![moveTo] = owned[picked]!.removeValue(forKey: Self.numbered)
                try await run(destination, picked, privateSpeech: true)
                try userWrite(Self.word, moveTo, in: picked)
                try await run(destination, picked, privateSpeech: true)
            }
            if seed != 0, Bool.random(using: &random), let stop {
                let gate = VaultGate()
                let interrupted = VaultSync(library: library) { moment, _ in
                    if moment == stop {
                        gate.withdraw()
                        throw Fixture.Stop()
                    }
                }
                do {
                    _ = try await interrupted.sync(destination, during: gate.pass(), under: Fixture.privacy()) { [Self.transcript] }
                } catch is VaultPass.Withdrawn {}
                sync = VaultSync(library: library)
            }
            try await run(destination, picked, privateSpeech: false, notes: [Self.transcript])
            try await run(destination, picked, privateSpeech: true)
        }
    }
}
