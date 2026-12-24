// SPDX-License-Identifier: Apache-2.0

import Foundation
import Testing
@testable import OpenBeanLibrary

/// A file that OpenBean wrote, or saw with a transcript's words, stays known in every place, whatever the user does with it between the runs.
struct KnownFilesOrderTests {
    private typealias Fixture = VaultFixture

    private static let orders: Range<UInt64> = {
        let environment = ProcessInfo.processInfo.environment, first = UInt64(environment["OPENBEAN_FILE_ORDER_START"] ?? "") ?? 0
        return first..<(first + (UInt64(environment["OPENBEAN_FILE_ORDERS"] ?? "") ?? 400))
    }()

    private enum Event: CaseIterable {
        case run, stoppedRun, privateRun, turnOffAndOn
        case runWithMove, runWithCopy, changeText, stripCopy, save, copy, newFile, move, exchange, link, delete, takeFromDevice, bringBack, setAside, restore
    }

    private struct Random: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    @Test(arguments: Array(0..<24).map(UInt64.init))
    func waitingRenameRetriedOnRandomDays(_ seed: UInt64) throws {
        var random = Random(state: seed)
        let days = (1...62).shuffled(using: &random).prefix(12).sorted()
        let edits = Set(days.filter { _ in Int.random(in: 0..<4, using: &random) == 0 })
        try VaultSavedCopiesTests.checkWaitingRename(retryOn: days, editOn: edits)
    }

    /// What the test itself knows. The hook of a run changes it too.
    private final class Known: @unchecked Sendable {
        var files: Set<String> = []
        var seen: Set<String> = []
        /// Where OpenBean saw one of them. A new identity there can come from an atomic save.
        var places: Set<String> = []
        var momentsLeft = Int.max
        var away: Set<String> = []
        /// Where OpenBean can have seen each file last
        var last: [String: Set<String>] = [:]
        /// Files that the user renamed so that they are no notes. OpenBean knows them again until another file is at a place they had.
        var aside: [String: String] = [:]
        /// Where a file was at the start of the run, or OpenBean put a note during it
        var used: Set<String> = []
        /// Where OpenBean wrote a note. A file there with the note's text counts as the note.
        var ownPlaces: Set<String> = []
        /// The user's copies from before OpenBean removed the note, wherever they are now
        var copies: Set<String> = []
        /// The file that OpenBean is about to write over, move or remove
        var changing: String?
        /// What the user does at one moment of a run
        var user: (moment: Int, act: () throws -> Void)?
        /// The files that OpenBean replaced or removed
        var kept: [String: String] = [:]
        var editor: (file: FileHandle, path: String, first: String)?
        var firstSaves: Set<String> = []
        var lateSaves: Set<String> = []
    }

    /// Some lanes instead of all orders at once, which would leave no thread for the system's file coordinator to answer on.
    @Test(arguments: 0..<8) func `a file stays known whatever happens to it`(lane: UInt64) async throws {
        for seed in Self.orders where seed % 8 == lane {
            do { try await check(seed) }
            catch { Issue.record(error, "file order seed \(seed)") }
        }
    }

    enum Move: CaseIterable { case beforeRemoval, beforeRemovalWithRename, afterRemoval, afterRemovalWithRename }

    @Test(arguments: [false, true], Move.allCases)
    func aProtectedCopyStaysTheUsersInAnotherDestination(picking: Bool, move: Move) async throws {
        let source = try Fixture(), target = try Fixture()
        let library = source.home.appendingPathComponent("library")
        var sync = VaultSync(library: library)
        let first = try await sync.connect(source.vault, kind: .markdown, names: NoteNames(), since: .distantPast)
        var second = try await sync.connect(target.vault, kind: .markdown, names: NoteNames(), since: .distantPast, others: [first])
        let note = Fixture.transcript(), name = note.path.split(separator: "/").last!
        let old = "OpenBean/Archive/\(name)"
        let rename = move == .beforeRemovalWithRename || move == .afterRemovalWithRename
        let moved = "OpenBean/Personal/\(rename ? "My copy.md" : String(name))"
        func run(_ destination: NoteDestination, hiding: Bool) async throws -> VaultReport {
            try await sync.sync(destination, during: sync.pass(), under: Fixture.privacy(isPrivate: hiding)) {
                hiding ? [] : [note]
            }.report
        }
        _ = try await run(first, hiding: false)
        _ = try await run(second, hiding: false)
        let text = try #require(source.read(note.path))
        #expect(target.read(note.path) == text)
        try source.write(text, to: old)
        if move == .beforeRemoval || move == .beforeRemovalWithRename { _ = try await run(first, hiding: false) }
        else { #expect(try await run(first, hiding: true).removed == [note.path]) }
        #expect(try await run(second, hiding: true).removed == [note.path])

        let newFile = target.vault.appendingPathComponent(moved)
        try FileManager.default.createDirectory(at: newFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: source.vault.appendingPathComponent(old), to: newFile)
        sync = VaultSync(library: library)
        if picking { second = try await sync.reconnect(second, since: .distantPast, others: [first]) }
        let report = try await run(second, hiding: true)
        #expect(report.removed.isEmpty)
        #expect(report.stillPrivate == [moved: [note.id]])
        #expect(target.read(moved) == text)
    }

    @Test func concurrentListingsPreserveBothMovedFiles() async throws {
        let source = try Fixture(), target = try Fixture()
        let library = source.home.appendingPathComponent("library")
        let sync = VaultSync(library: library), other = VaultSync(library: library)
        let first = try await sync.connect(source.vault, kind: .markdown, names: NoteNames(), since: .distantPast)
        let second = try await other.connect(target.vault, kind: .markdown, names: NoteNames(), since: .distantPast, others: [first])
        let note = Fixture.transcript(), old = "OpenBean/Old name.md", moved = "OpenBean/New name.md"
        _ = try await sync.sync(first, during: sync.pass(), under: Fixture.privacy()) { [note] }
        _ = try await other.sync(second, during: other.pass(), under: Fixture.privacy()) { [note] }
        try source.move(note.path, to: old)
        try source.edit(old) { _ in "Priya: Hello" }
        try target.move(note.path, to: old)
        try target.edit(old) { _ in "Priya: Hello again" }
        let privacy = Fixture.privacy(isPrivate: true)
        async let observedFirst = sync.sync(first, during: sync.pass(), under: privacy) { [] }
        async let observedSecond = other.sync(second, during: other.pass(), under: privacy) { [] }
        let (firstReport, secondReport) = try await (observedFirst.report, observedSecond.report)
        #expect(firstReport.stillPrivate[old] == [note.id])
        #expect(secondReport.stillPrivate[old] == [note.id])

        let manager = FileManager.default
        try manager.moveItem(at: source.vault.appendingPathComponent(old), to: target.vault.appendingPathComponent(moved))
        try manager.moveItem(at: target.vault.appendingPathComponent(old), to: source.vault.appendingPathComponent(moved))
        try source.write("A different note", to: old)
        #expect(try await sync.sync(first, during: sync.pass(), under: privacy) { [] }.report.stillPrivate[moved] == [note.id])
        #expect(source.read(moved) == "Priya: Hello again")

        let restarted = VaultSync(library: library)
        let report = try await restarted.sync(second, during: restarted.pass(), under: privacy) { [] }.report
        #expect(report.stillPrivate[moved] == [note.id])
        #expect(target.read(moved) == "Priya: Hello")
    }

    @Test(arguments: [false, true])
    func anUnpublishedListingDoesNotEraseAMovedFilesWarning(sourceFirst: Bool) async throws {
        let source = try Fixture(), target = try Fixture()
        let library = source.home.appendingPathComponent("library")
        let sync = VaultSync(library: library)
        let first = try await sync.connect(source.vault, kind: .markdown, names: NoteNames(), since: .distantPast)
        let second = try await sync.connect(target.vault, kind: .markdown, names: NoteNames(), since: .distantPast, others: [first])
        let note = Fixture.transcript(), copied = "OpenBean/Copy.md", moved = "OpenBean/Mine.md"
        _ = try await sync.sync(first, during: sync.pass(), under: Fixture.privacy()) { [note] }
        try source.write(try #require(source.read(note.path)), to: copied)

        let state = VaultSync.states(in: library).appendingPathComponent(first.id)
        let manager = FileManager.default
        try manager.setAttributes([.posixPermissions: 0o500], ofItemAtPath: state.path)
        defer { try? manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: state.path) }
        let error = await #expect(throws: CocoaError.self) {
            try await sync.sync(first, during: sync.pass(), under: Fixture.privacy()) { [] }
        }
        #expect(error?.code == .fileWriteNoPermission)
        #expect(source.read(note.path) == source.read(copied))

        let privacy = Fixture.privacy(isPrivate: true)
        let restarted = VaultSync(library: library)
        if sourceFirst {
            _ = try await restarted.sync(second, during: restarted.pass(), under: privacy) { [] }
        }
        try source.edit(copied) { _ in "Priya: Hello" }
        let newFile = target.vault.appendingPathComponent(moved)
        try manager.createDirectory(at: newFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try manager.moveItem(at: source.vault.appendingPathComponent(copied), to: newFile)
        if sourceFirst {
            try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: state.path)
            try source.write("A different note", to: copied)
            _ = try await restarted.sync(first, during: restarted.pass(), under: privacy) { [] }
        }
        let report = try await restarted.sync(second, during: restarted.pass(), under: privacy) { [] }.report
        #expect(report.stillPrivate[moved] == [note.id])
        #expect(target.read(moved) == "Priya: Hello")
    }

    enum SaveFailure: CaseIterable { case memory, listing, record }

    @Test(arguments: [2, 3], SaveFailure.allCases)
    func aFailedListingOfAKnownCopyKeepsItsWarning(destinationCount: Int, failurePoint: SaveFailure) async throws {
        let fixtures = try (0..<destinationCount).map { _ in try Fixture() }
        let source = fixtures[0], target = fixtures[1]
        let library = source.home.appendingPathComponent("library")
        var sync = VaultSync(library: library)
        var destinations: [NoteDestination] = []
        for fixture in fixtures {
            destinations.append(try await sync.connect(fixture.vault, kind: .markdown, names: NoteNames(), since: .distantPast, others: destinations))
        }
        let first = destinations[0], second = destinations[1]
        let note = Fixture.transcript(), copied = "OpenBean/Copy.md", moved = "OpenBean/Mine.md"
        let unrelated = Fixture.note("Unrelated")
        let privacy = Fixture.privacy(isPrivate: true)
        _ = try await sync.sync(first, during: sync.pass(), under: Fixture.privacy()) { [note] }
        _ = try await sync.sync(second, during: sync.pass(), under: Fixture.privacy()) { [unrelated] }
        try source.write(try #require(source.read(note.path)), to: copied)
        _ = try await sync.sync(first, during: sync.pass(), under: privacy) { [] }

        let manager = FileManager.default
        let from = source.vault.appendingPathComponent(copied), to = target.vault.appendingPathComponent(copied)
        let returned = source.vault.appendingPathComponent(moved)
        try source.edit(copied) { _ in "Priya: Hello" }
        try manager.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
        try manager.moveItem(at: from, to: to)
        let states = VaultSync.states(in: library), state = states.appendingPathComponent(second.id)
        let readOnly: URL
        switch failurePoint {
        case .memory: readOnly = states
        case .listing: readOnly = state
        case .record:
            // A new identity at the record's own place needs a record save after the listing.
            try target.write(try #require(target.read(unrelated.path)), to: unrelated.path)
            readOnly = state.appendingPathComponent("notes")
        }
        try manager.setAttributes([.posixPermissions: 0o500], ofItemAtPath: readOnly.path)
        let failure = await #expect(throws: CocoaError.self) {
            try await sync.sync(second, during: sync.pass(), under: privacy) { [] }
        }
        #expect(failure?.code == .fileWriteNoPermission)
        try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: readOnly.path)

        sync = VaultSync(library: library)
        try source.write("A different note", to: copied)
        _ = try await sync.sync(first, during: sync.pass(), under: privacy) { [] }
        for destination in destinations.dropFirst(2) {
            _ = try await sync.sync(destination, during: sync.pass(), under: privacy) { [] }
        }
        if failurePoint == .memory {
            #expect(try await sync.sync(second, during: sync.pass(), under: privacy) { [] }.report.stillPrivate[copied] == [note.id])
        }
        try manager.moveItem(at: to, to: returned)
        _ = try await sync.sync(second, during: sync.pass(), under: privacy) { [] }
        let report = try await sync.sync(first, during: sync.pass(), under: privacy) { [] }.report
        #expect(report.stillPrivate[moved] == [note.id])
        #expect(source.read(moved) == "Priya: Hello")
    }

    @Test(arguments: [false, true], [false, true])
    func anUnreadableReplacementKeepsItsEvidenceWhenMoved(sourceFirst: Bool, replacesKnownFile: Bool) async throws {
        let source = try Fixture(), target = try Fixture()
        let sync = VaultSync(library: source.home.appendingPathComponent("library"))
        let first = try await sync.connect(source.vault, kind: .markdown, names: NoteNames(), since: .distantPast)
        let second = try await sync.connect(target.vault, kind: .markdown, names: NoteNames(), since: .distantPast, others: [first])
        let note = Fixture.transcript(), copied = "OpenBean/Copy.md", moved = "OpenBean/Mine.md"
        let privacy = Fixture.privacy(isPrivate: true)
        if replacesKnownFile {
            try target.write("Shopping list", to: moved)
            _ = try await sync.sync(second, during: sync.pass(), under: privacy) { [] }
        }
        _ = try await sync.sync(first, during: sync.pass(), under: Fixture.privacy()) { [note] }
        try source.write(try #require(source.read(note.path)), to: copied)
        _ = try await sync.sync(first, during: sync.pass(), under: privacy) { [] }

        let manager = FileManager.default
        let replacement = source.vault.appendingPathComponent(copied)
        try Data("Priya: Hello".utf8).write(to: replacement, options: .atomic)
        try manager.setAttributes([.posixPermissions: 0o000], ofItemAtPath: replacement.path)
        let failed = try await sync.sync(first, during: sync.pass(), under: privacy) { [] }.report
        #expect(failed.failed[copied] != nil)
        let newFile = target.vault.appendingPathComponent(moved)
        try manager.createDirectory(at: newFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        if replacesKnownFile { try manager.removeItem(at: newFile) }
        try manager.moveItem(at: replacement, to: newFile)
        try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: newFile.path)
        if sourceFirst { _ = try await sync.sync(first, during: sync.pass(), under: privacy) { [] } }
        let report = try await sync.sync(second, during: sync.pass(), under: privacy) { [] }.report
        #expect(report.stillPrivate[moved] == [note.id])
        #expect(target.read(moved) == "Priya: Hello")
    }

    @Test func anUnreadOriginalCanBeRecognizedForPrivacyWhenItsNewFolderIsFirstPicked() async throws {
        let source = try Fixture(), target = try Fixture(), note = Fixture.transcript()
        let sync = VaultSync(library: source.home.appendingPathComponent("library"))
        let first = try await sync.connect(source.vault, kind: .markdown, names: NoteNames(), since: .distantPast)
        _ = try await sync.sync(first, during: sync.pass(), under: Fixture.privacy()) { [note] }

        let files = FileManager.default, original = source.vault.appendingPathComponent(note.path)
        let path = "OpenBean/Mine.md", moved = target.vault.appendingPathComponent(path)
        let privacy = Fixture.privacy(isPrivate: true)
        try files.setAttributes([.posixPermissions: 0], ofItemAtPath: original.path)
        _ = try await sync.sync(first, during: sync.pass(), under: privacy) { [] }
        try files.createDirectory(at: moved.deletingLastPathComponent(), withIntermediateDirectories: true)
        try files.moveItem(at: original, to: moved)
        try source.write("Shopping list", to: note.path)
        _ = try await sync.sync(first, during: sync.pass(), under: privacy) { [] }

        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: moved.path)
        let stripped = "Priya: Hello\nMy edit\n"
        try Data(stripped.utf8).write(to: moved)
        let picked = try await sync.connect(target.vault, kind: .markdown, names: NoteNames(), since: .distantPast)
        #expect(try await sync.paths(of: picked.id)[note.id] == nil)
        let report = try await sync.sync(picked, during: sync.pass(), under: privacy) { [] }.report
        #expect(report.stillPrivate[path] == [note.id])
        #expect(target.read(path) == stripped)
    }

    @Test func aSaveAtAnUnreadMoveKeepsItsSpeechEvidence() async throws {
        let fixture = try Fixture(), sync = VaultSync(library: fixture.home.appendingPathComponent("library"))
        let destination = try await sync.connect(fixture.vault, kind: .markdown, names: NoteNames(), since: .distantPast)
        let note = Fixture.transcript(), copied = "OpenBean/Copy.md", moved = "OpenBean/Mine.md"
        let privacy = Fixture.privacy(isPrivate: true)
        _ = try await sync.sync(destination, during: sync.pass(), under: Fixture.privacy()) { [note] }
        try fixture.write(try #require(fixture.read(note.path)), to: copied)
        _ = try await sync.sync(destination, during: sync.pass(), under: privacy) { [] }

        try fixture.move(copied, to: moved)
        let replacement = fixture.vault.appendingPathComponent(moved)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: replacement.path)
        let failed = try await sync.sync(destination, during: sync.pass(), under: privacy) { [] }.report
        #expect(failed.failed[moved] != nil)
        try Data("Priya: Hello".utf8).write(to: replacement, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: replacement.path)

        let report = try await sync.sync(destination, during: sync.pass(), under: privacy) { [] }.report
        #expect(report.stillPrivate[moved] == [note.id])
        #expect(fixture.read(moved) == "Priya: Hello")
    }

    @Test func anUnreadReplacementKeepsItsEvidenceWhenSetAsideAndRestored() async throws {
        let fixture = try Fixture(), sync = VaultSync(library: fixture.home.appendingPathComponent("library"))
        let destination = try await sync.connect(fixture.vault, kind: .markdown, names: NoteNames(), since: .distantPast)
        let note = Fixture.transcript(), copied = "OpenBean/Copy.md", aside = "OpenBean/Aside.bak", restored = "OpenBean/Mine.md"
        let privacy = Fixture.privacy(isPrivate: true)
        _ = try await sync.sync(destination, during: sync.pass(), under: Fixture.privacy()) { [note] }
        try fixture.write(try #require(fixture.read(note.path)), to: copied)
        _ = try await sync.sync(destination, during: sync.pass(), under: privacy) { [] }

        try Data("Priya: Hello".utf8).write(to: fixture.vault.appendingPathComponent(copied), options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: fixture.vault.appendingPathComponent(copied).path)
        let failed = try await sync.sync(destination, during: sync.pass(), under: privacy) { [] }.report
        #expect(failed.failed[copied] != nil)
        try fixture.move(copied, to: aside)
        _ = try await sync.sync(destination, during: sync.pass(), under: privacy) { [] }
        try fixture.move(aside, to: restored)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fixture.vault.appendingPathComponent(restored).path)

        let report = try await sync.sync(destination, during: sync.pass(), under: privacy) { [] }.report
        #expect(report.stillPrivate[restored] == [note.id])
        #expect(fixture.read(restored) == "Priya: Hello")
    }

    @Test(arguments: [false, true], [false, true])
    func aStrippedOriginalWarnsAfterReturningFromOutsideTheVault(reusesName: Bool, keepsIdentity: Bool) async throws {
        let fixture = try Fixture(), sync = VaultSync(library: fixture.home.appendingPathComponent("library"))
        let destination = try await sync.connect(fixture.vault, kind: .markdown, names: NoteNames(), since: .distantPast)
        let note = Fixture.transcript(), moved = "OpenBean/Mine.md"
        let original = fixture.vault.appendingPathComponent(note.path)
        let aside = fixture.home.appendingPathComponent("Outside the vault.md")
        let manager = FileManager.default
        _ = try await sync.sync(destination, during: sync.pass(), under: Fixture.privacy()) { [note] }

        try manager.moveItem(at: original, to: aside)
        try fixture.write("Shopping list", to: note.path)
        if reusesName { try fixture.write("A different list", to: moved) }
        let privacy = Fixture.privacy(isPrivate: true)
        _ = try await sync.sync(destination, during: sync.pass(), under: privacy) { [] }

        let target = fixture.vault.appendingPathComponent(moved), stripped = "[10:15:02] Priya: Hello"
        if reusesName { try manager.removeItem(at: target) }
        if keepsIdentity {
            try manager.moveItem(at: aside, to: target)
            try fixture.edit(moved) { _ in stripped }
        } else {
            try fixture.write(stripped, to: moved)
        }
        let report = try await sync.sync(destination, during: sync.pass(), under: privacy) { [] }.report
        #expect(report.stillPrivate[moved] == (keepsIdentity ? [note.id] : nil))
        #expect(fixture.files == [note.path: "Shopping list", moved: stripped])
    }

    @Test(arguments: [false, true])
    func aPublishedTranscriptIsKnownBeforeItsFirstListing(sourceFirst: Bool) async throws {
        let source = try Fixture(), target = try Fixture()
        let library = source.home.appendingPathComponent("library")
        let note = Fixture.transcript(), moved = "OpenBean/Mine.md"
        let original = source.vault.appendingPathComponent(note.path), new = target.vault.appendingPathComponent(moved)
        try FileManager.default.createDirectory(at: new.deletingLastPathComponent(), withIntermediateDirectories: true)
        let gate = VaultGate(), sync = VaultSync(library: library) { moment, path in
            guard moment == .exchanged, path == note.path else { return }
            try FileManager.default.moveItem(at: original, to: new)
            try Data("Priya: Hello".utf8).write(to: new)
            gate.withdraw()
            throw Fixture.Stop()
        }
        let first = try await sync.connect(source.vault, kind: .markdown, names: NoteNames(), since: .distantPast)
        let second = try await sync.connect(target.vault, kind: .markdown, names: NoteNames(), since: .distantPast, others: [first])
        await #expect(throws: VaultPass.Withdrawn.self) {
            try await sync.sync(first, during: gate.pass(), under: Fixture.privacy()) { [note] }
        }
        let restarted = VaultSync(library: library)
        if sourceFirst {
            _ = try await restarted.sync(first, during: restarted.pass(), under: Fixture.privacy(isPrivate: true)) { [] }
        }
        let report = try await restarted.sync(second, during: restarted.pass(), under: Fixture.privacy(isPrivate: true)) { [] }.report
        #expect(report.stillPrivate[moved] == [note.id])
        #expect(target.read(moved) == "Priya: Hello")
    }

    @Test func completeListingsReleaseAnOldIdentity() async throws {
        let source = try Fixture(), target = try Fixture()
        let sync = VaultSync(library: source.home.appendingPathComponent("library"))
        let first = try await sync.connect(source.vault, kind: .markdown, names: NoteNames(), since: .distantPast)
        let second = try await sync.connect(target.vault, kind: .markdown, names: NoteNames(), since: .distantPast, others: [first])
        let note = Fixture.transcript(), aside = source.home.appendingPathComponent("Aside.txt")
        _ = try await sync.sync(first, during: sync.pass(), under: Fixture.privacy()) { [note] }
        try source.edit(note.path) { _ in "A shopping list" }
        try FileManager.default.moveItem(at: source.vault.appendingPathComponent(note.path), to: aside)
        try source.write("A different note", to: note.path)
        let privacy = Fixture.privacy(isPrivate: true)
        _ = try await sync.sync(first, during: sync.pass(), under: privacy) { [] }
        _ = try await sync.sync(second, during: sync.pass(), under: privacy) { [] }

        let moved = "OpenBean/Unrelated.md", new = target.vault.appendingPathComponent(moved)
        try FileManager.default.createDirectory(at: new.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: aside, to: new)
        #expect(try await sync.sync(second, during: sync.pass(), under: privacy) { [] }.report.stillPrivate.isEmpty)
        #expect(target.read(moved) == "A shopping list")
    }

    @Test func searchingForAnAbsentFileWaitsOnlyForFoldersInUse() async throws {
        let source = try Fixture(), peer = try Fixture(), replacement = try Fixture()
        let library = source.home.appendingPathComponent("library"), sync = VaultSync(library: library)
        let first = try await sync.connect(source.vault, kind: .markdown, names: NoteNames(), since: .distantPast)
        var second = try await sync.connect(peer.vault, kind: .obsidian, names: NoteNames(), since: .distantPast, others: [first])
        let note = Fixture.transcript(), disk = VaultFolder(source.vault, .markdown)
        let state = VaultSync.states(in: library), both = [first, second]
        let privacy = Fixture.privacy(isPrivate: true)
        _ = try await sync.sync(first, during: sync.pass(), under: Fixture.privacy(), activeDestinations: both) { [note] }
        let id = try #require(try disk.identity(of: note.path))
        try source.move(note.path, to: "OpenBean/Aside.bak")
        try source.write("A different note", to: note.path)
        let away = peer.home.appendingPathComponent("Away")
        try FileManager.default.moveItem(at: peer.vault, to: away)
        _ = try await sync.sync(first, during: sync.pass(), under: privacy, activeDestinations: both) { [] }
        #expect(try FileMemory.read(in: state).earlierEvidence(for: id) != nil)

        second.isOn = false
        let new = try await sync.connect(replacement.vault, kind: .obsidian, names: NoteNames(), since: .distantPast, others: [first])
        _ = try await sync.sync(new, during: sync.pass(), under: privacy, activeDestinations: [first, new]) { [] }
        #expect(try FileMemory.read(in: state).earlierEvidence(for: id) == nil)

        try FileManager.default.moveItem(at: away, to: peer.vault)
        let returned = "OpenBean/Returned.md"
        let to = peer.vault.appendingPathComponent(returned)
        try FileManager.default.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: source.vault.appendingPathComponent("OpenBean/Aside.bak"), to: to)
        let restored = try await sync.reconnect(second, since: .distantPast, others: [first])
        #expect(try await sync.sync(restored, during: sync.pass(), under: privacy, activeDestinations: both) { [] }
            .report.stillPrivate[returned] == [note.id])
    }

    @Test func aTurnedOffFolderKeepsItsEvidenceUntilItsStateIsRemoved() async throws {
        let source = try Fixture(), peer = try Fixture()
        let library = source.home.appendingPathComponent("library"), sync = VaultSync(library: library)
        var first = try await sync.connect(source.vault, kind: .markdown, names: NoteNames(), since: .distantPast)
        let second = try await sync.connect(peer.vault, kind: .obsidian, names: NoteNames(), since: .distantPast, others: [first])
        let note = Fixture.transcript(), disk = VaultFolder(source.vault, .markdown)
        let state = VaultSync.states(in: library), both = [first, second]
        let privacy = Fixture.privacy(isPrivate: true)
        _ = try await sync.sync(first, during: sync.pass(), under: Fixture.privacy(), activeDestinations: both) { [note] }
        try source.edit(note.path) { _ in "User text with the original speech" }
        let identity = try #require(try disk.identity(of: note.path))
        #expect(try await sync.sync(first, during: sync.pass(), under: privacy, activeDestinations: both) { [] }
            .report.stillPrivate[note.path] == [note.id])
        first.isOn = false
        _ = try await sync.sync(second, during: sync.pass(), under: privacy, activeDestinations: [second]) { [] }
        #expect(try FileMemory.read(in: state).earlierEvidence(for: identity) != nil)
        let restored = try await sync.reconnect(first, since: .distantPast, others: [second])
        #expect(try await sync.sync(restored, during: sync.pass(), under: privacy, activeDestinations: both) { [] }
            .report.stillPrivate[note.path] == [note.id])

        try FileManager.default.removeItem(at: state.appendingPathComponent(first.id))
        _ = try await sync.sync(second, during: sync.pass(), under: privacy, activeDestinations: [second]) { [] }
        #expect(try FileMemory.read(in: state).earlierEvidence(for: identity) == nil)
        #expect(source.read(note.path) == "User text with the original speech")
    }

    @Test func allShortOrdersOfMovingLookingAndTurningOff() {
        let folders: Set<String> = ["A", "B", "C"], file = "file"
        let evidence = FileEvidence(digest: "", noteID: nil, notes: [:], kinds: [])
        var initial = FileMemory()
        initial.record([file: evidence], at: "A")
        var orders = 0, failure: [String]?

        func check(_ before: FileMemory, at place: String?, active: Set<String>, held: Set<String>, searched: Set<String>, order: [String]) {
            guard failure == nil else { return }
            orders += 1
            if !held.isEmpty && before.earlierEvidence(for: file) == nil {
                failure = order
            }
            if order.last?.hasPrefix("list ") == true && held.isEmpty && active.isSubset(of: searched) && before.earlierEvidence(for: file) != nil {
                failure = order
            }
            guard order.count < 6 else { return }
            for folder in folders.sorted() {
                if folder != place {
                    check(before, at: folder, active: active, held: held, searched: searched, order: order + ["move to \(folder)"])
                }
                if active.contains(folder) {
                    var observed = before
                    if folder == place { observed.record([file: evidence], at: folder) }
                    let seen = folder == place ? held.union([folder]) : held
                    check(observed, at: place, active: active, held: seen, searched: seen.isEmpty ? searched : [], order: order + ["stop in \(folder)"])
                    observed.listed(folder == place ? [file] : [], at: folder, saved: folders, active: active)
                    check(observed, at: place, active: active, held: folder == place ? seen : seen.subtracting([folder]),
                          searched: (seen.isEmpty ? searched : []).union([folder]),
                          order: order + ["list \(folder)"])
                    check(before, at: place, active: active.subtracting([folder]), held: held, searched: searched, order: order + ["turn off \(folder)"])
                } else {
                    var returned = before
                    returned.reconnect(folder)
                    if folder == place { returned.record([file: evidence], at: folder) }
                    check(returned, at: place, active: active.union([folder]), held: folder == place ? held.union([folder]) : held,
                          searched: folder == place ? [] : searched.subtracting([folder]),
                          order: order + ["turn on \(folder)"])
                }
            }
            if place != nil { check(before, at: nil, active: active, held: held, searched: searched, order: order + ["move out"]) }
        }

        check(initial, at: "A", active: folders, held: ["A"], searched: [], order: [])
        #expect(failure == nil, "\(failure ?? [])")
        #expect(orders > 0)
    }

    @Test func aListingCanKeepEvidenceWithoutReadingTheFileAgain() {
        let file = "file", saved: Set<String> = ["A", "B"]
        var memory = FileMemory()
        memory.record([file: FileEvidence(digest: "", noteID: nil, notes: [:], kinds: [])], at: "B")
        memory.listed([], at: "B", saved: saved, active: saved)
        memory.listed([file], at: "A", saved: saved, active: saved)
        memory.listed([], at: "B", saved: saved, active: ["B"])
        #expect(memory.earlierEvidence(for: file) != nil)
    }

    private func check(_ seed: UInt64) async throws {
        let fixture = try Fixture(), vault = VaultFolder(fixture.vault, .obsidian), library = fixture.home.appendingPathComponent("library")
        var random = Random(state: seed), log: [String] = [], names: Set<String> = [], n = 0
        var unread: (path: String, text: String)?
        let known = Known()
        var destination = try await VaultSync(library: library).connect(fixture.vault, kind: .obsidian, names: NoteNames(), since: .distantPast)

        @Sendable func paths() throws -> [String] { try vault.stamps(in: NoteNames.root).compactMap { $1 == nil ? nil : $0 }.sorted() }
        /// Often a name that another file had before. OpenBean can take its own names during a run.
        func newPath(duringRun: Bool = false) throws -> String {
            let taken = try known.places.union(known.away).union(paths())
            let free = names.subtracting(taken).filter { !duringRun || $0.contains("Mine") }.sorted()
            if Bool.random(using: &random), let old = free.randomElement(using: &random) { return old }
            n += 1
            return "OpenBean/\(["", "Sorted/", "Transcripts/"].randomElement(using: &random)!)Mine \(n).md"
        }
        /// Any name for a copy, often the one it has already, in another folder
        func copyPath(of path: String, duringRun: Bool = false) throws -> String {
            let same = "OpenBean/Personal/" + path.split(separator: "/").last!
            let isFree = try !known.away.union(paths()).contains(same)
            return try isFree && Bool.random(using: &random) ? same : newPath(duringRun: duringRun)
        }
        /// Words that the user copied without OpenBean's markers are their own text.
        @Sendable func isTranscript(_ path: String) -> Bool { fixture.read(path).map { $0.contains("Priya: Hello") && $0.contains("openbean") } == true }
        @Sendable func url(_ path: String) -> URL { fixture.vault.appendingPathComponent(path) }

        /// `stop` is the moment after which the app quits.
        func run(isPrivate: Bool, stopAfter stop: Int = .max, moving: (old: String, new: String)? = nil,
                 keepsEditorOpen: Bool = false) async throws -> VaultReport? {
            let gate = VaultGate()
            // A user action between runs can overwrite a late save that still has a name in the vault.
            let unreadText = [unread?.text].compactMap { $0 }
            known.lateSaves.formIntersection(Set(fixture.files.values).union(known.kept.values).union(unreadText))
            (known.momentsLeft, known.used) = (stop, try Set(paths()))
            let sync = VaultSync(library: library) { moment, path in
                if moment == .checked {
                    known.changing = try vault.identity(of: path)
                    if keepsEditorOpen, known.editor == nil, let text = fixture.read(path), isTranscript(path) {
                        let file = try FileHandle(forWritingTo: url(path)), first = text + "\nUser save before displacement\n"
                        try Fixture.save(first, through: file)
                        known.editor = (file, path, first)
                    }
                }
                if moment == .exchanged, path.hasSuffix(".md") {
                    let there = try paths(), isWritten = there.contains(path)
                    // Removed when it has its hidden name now, and renamed otherwise
                    let isRemoved = try !isWritten && fixture.hidden.contains { try vault.identity(of: $0) == known.changing }
                    if let editor = known.editor, editor.path == path, isRemoved || isWritten {
                        try fixture.write(editor.first + "\nUser save at the visible path\n", to: path)
                    }
                    if isRemoved {
                        known.copies.formUnion(try there.compactMap(vault.identity))
                        for copy in there where isTranscript(copy) {
                            if let file = try vault.identity(of: copy) { known.files.insert(file) }
                        }
                    }
                    let new = try isWritten ? [path] : there.filter { try !isRemoved && $0.contains("2026-12-18 1015") && vault.identity(of: $0) == known.changing }
                    for path in new {
                        known.files.insert(try #require(try vault.identity(of: path)))
                        known.ownPlaces.insert(path)
                        known.used.insert(path)
                        known.places.insert(path)
                    }
                }
                if let (moment, act) = known.user {
                    known.user = moment > 0 ? (moment - 1, act) : nil
                    if moment == 0 { try act() }
                }
                known.momentsLeft -= 1
                guard known.momentsLeft < 0 else { return }
                gate.withdraw()
                throw Fixture.Stop()
            }
            let title = ["Stadtwerke offer", "New"].randomElement(using: &random)!
            let notes = isPrivate ? [] : [Fixture.transcript(title, text: "[10:15:02] Priya: Hello \(n)")]
            let own = Set(try paths().filter { path in
                guard fixture.read(path)?.contains("openbean_id") == true else { return true }
                return try !known.ownPlaces.contains(path) && vault.identity(of: path).map(known.copies.contains) == true
            }.compactMap { fixture.read($0) })
            /// Copies that OpenBean must leave where they are. One at a place of the note's counts as the note.
            let copies = Dictionary(uniqueKeysWithValues: try paths().compactMap { path -> (String, String)? in
                guard !known.ownPlaces.contains(path), try vault.identity(of: path).map(known.copies.contains) == true else { return nil }
                return fixture.read(path).map { (path, $0) }
            })
            defer {
                known.user = nil
                for (path, text) in copies {
                    let isThere = fixture.read(path) == text
                        || moving.map { $0.old == path && (fixture.read($0.new) == text || known.away.contains($0.new)) } == true
                    #expect(isThere, "\(seed): the copy \(path) changed after \(log.joined(separator: ", "))")
                }
                known.places = known.places.filter { fixture.read($0) != nil || known.away.contains($0) || $0 == unread?.path }
                // Renewal changes the date of the version, while its order, original path and bytes stay the same.
                let kept = Dictionary(uniqueKeysWithValues: Fixture.files(library).compactMap { path, text -> (String, String)? in
                    guard let version = path.firstMatch(of: #/\/replaced\/(\d{4}-\d{2}-\d{2} \d{6})/#) else { return nil }
                    return (path.replacingCharacters(in: version.output.1.startIndex..<version.output.1.endIndex, with: ""), text)
                })
                for (path, text) in known.kept { #expect(kept[path] == text, "\(seed): \(path) changed after \(log.joined(separator: ", "))") }
                known.kept = kept
                #expect(known.firstSaves.isSubset(of: Set(kept.values)), "\(seed): \(log)")
                let left = own.union(known.lateSaves).subtracting(fixture.files.values).subtracting(kept.values).subtracting(unreadText)
                #expect(left.isEmpty, "\(seed): lost a text after \(log.joined(separator: ", "))")
                let now = (try? paths()) ?? []
                for path in now { if let file = try? vault.identity(of: path) { known.last[file, default: []].insert(path) } }
                known.aside = known.aside.filter { known.last[$1, default: []].isDisjoint(with: known.away.union(known.used).union(now)) }
            }
            let result = try? await sync.sync(destination, during: gate.pass(), under: Fixture.privacy(isPrivate: isPrivate), notes: { notes })
            if let editor = known.editor {
                defer { try? editor.file.close() }
                known.editor = nil
                let later = editor.first + "\nUser save through the open file\n"
                if fixture.read(editor.path) == editor.first + "\nUser save at the visible path\n" {
                    try Fixture.save(later, through: editor.file)
                    await sync.purgeReplacedFiles()
                    known.firstSaves.insert(editor.first)
                    known.lateSaves.insert(later)
                }
            }
            guard let report = result?.report,
                  stop == .max else { return nil }
            known.last = known.last.filter { known.aside.values.contains($0.key) }
            var seen: Set<String> = []
            for path in try paths() {
                let file = try #require(try vault.identity(of: path))
                // OpenBean may have looked before the file came here.
                if path == moving?.new { continue }
                seen.insert(file)
                if isTranscript(path) || known.places.contains(path) && !known.seen.contains(file) { known.files.insert(file) }
                if known.files.contains(file) { known.places.insert(path) }
                else { known.places.remove(path) }
            }
            known.seen.formUnion(seen)
            return report
        }

        func restoreAccess(stripping: Bool = false) throws {
            guard let file = unread else { return }
            try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url(file.path).path)
            #expect(fixture.read(file.path) == file.text, "\(seed): \(log)")
            if stripping, file.text.contains("Priya: Hello") {
                try fixture.edit(file.path) { $0.split(separator: "\n").filter { $0.contains("Priya: Hello") }.joined(separator: "\n") }
                log.append("strips \(file.path)")
            }
            unread = nil
        }

        for _ in 0..<14 {
            if Int.random(in: 0..<5, using: &random) == 0 {
                if let file = unread {
                    if Bool.random(using: &random) {
                        let new = try newPath()
                        try fixture.move(file.path, to: new)
                        unread = (new, file.text)
                        log.append("moves unread \(file.path) to \(new)")
                        if Bool.random(using: &random) { try fixture.write("Shopping list", to: file.path) }
                    } else {
                        try restoreAccess(stripping: Bool.random(using: &random))
                    }
                } else if let path = try paths().randomElement(using: &random), let text = fixture.read(path),
                          let identity = try vault.identity(of: path), try paths().count(where: { try vault.identity(of: $0) == identity }) == 1 {
                    try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: url(path).path)
                    unread = (path, text)
                    log.append("can't read \(path)")
                    if let report = try await run(isPrivate: true) {
                        #expect(report.failed[path] != nil, "\(seed): \(log)")
                        #expect(FileManager.default.fileExists(atPath: url(path).path))
                    }
                }
            }
            let event = Event.allCases.randomElement(using: &random)!
            let locked = try unread.flatMap { try vault.identity(of: $0.path) }
            let files = try paths().filter { path in
                guard path != unread?.path else { return false }
                return try locked.map { try vault.identity(of: path) != $0 } ?? true
            }
            switch event {
            case .run: _ = try await run(isPrivate: false, keepsEditorOpen: seed % 11 == 0)
            case .stoppedRun: _ = try await run(isPrivate: Bool.random(using: &random), stopAfter: Int.random(in: 0..<6, using: &random))
            case .privateRun: _ = try await run(isPrivate: true, keepsEditorOpen: seed % 11 == 0)
            case .turnOffAndOn: destination = (try? await VaultSync(library: library).reconnect(destination, since: .distantPast)) ?? destination
            case .restore:
                guard let (path, _) = known.aside.sorted(by: { $0.key < $1.key }).randomElement(using: &random) else { continue }
                try fixture.move(path, to: try newPath())
                known.aside[path] = nil
            case .newFile: try fixture.write("Mine \(names.count)", to: try newPath())
            case .bringBack:
                guard let path = known.away.sorted().randomElement(using: &random) else { continue }
                try fixture.evict(path, back: true)
                known.away.remove(path)
            default:
                guard let path = files.randomElement(using: &random) else { continue }
                log.append(path)
                switch event {
                case .runWithMove:
                    let new = try newPath(duringRun: true), isTaken = Bool.random(using: &random)
                    known.user = (Int.random(in: 0..<6, using: &random), {
                        guard fixture.read(path) != nil, fixture.read(new) == nil else { return }
                        try fixture.move(path, to: new)
                        guard isTaken else { return }
                        try fixture.evict(new)
                        known.away.insert(new)
                    })
                    _ = try await run(isPrivate: Bool.random(using: &random), moving: (path, new))
                case .runWithCopy:
                    let new = try copyPath(of: path, duringRun: true)
                    known.user = (Int.random(in: 0..<6, using: &random), {
                        guard let text = fixture.read(path), fixture.read(new) == nil else { return }
                        try fixture.write(text, to: new)
                    })
                    _ = try await run(isPrivate: Bool.random(using: &random))
                case .changeText: try fixture.edit(path) { _ in "Hello \(log.count)\n" }
                case .stripCopy:
                    if let file = try vault.identity(of: path), known.copies.contains(file), known.files.contains(file) {
                        try fixture.edit(path) { $0.split(separator: "\n").filter { $0.contains("Priya: Hello") }.joined(separator: "\n") }
                    }
                case .save: try fixture.write("Hello \(log.count)\n", to: path)
                case .copy: try fixture.write(try #require(fixture.read(path)), to: try copyPath(of: path))
                case .move: try fixture.move(path, to: try newPath())
                case .exchange:
                    guard let other = files.filter({ $0 != path }).randomElement(using: &random) else { continue }
                    log.append(other)
                    try fixture.move(path, to: "Aside.md")
                    try fixture.move(other, to: path)
                    try fixture.move("Aside.md", to: other)
                case .link:
                    let new = try newPath()
                    try FileManager.default.createDirectory(at: url(new).deletingLastPathComponent(), withIntermediateDirectories: true)
                    try FileManager.default.linkItem(at: url(path), to: url(new))
                case .setAside:
                    n += 1
                    known.aside["OpenBean/Aside \(n).bak"] = try vault.identity(of: path)
                    try fixture.move(path, to: "OpenBean/Aside \(n).bak")
                case .delete: try FileManager.default.removeItem(at: url(path))
                case .takeFromDevice:
                    try fixture.evict(path)
                    known.away.insert(path)
                default: break
                }
            }
            log.append("\(event)")
            names.formUnion(try paths())
        }
        try restoreAccess()
        for path in known.away { try fixture.evict(path, back: true) }
        var before: (report: VaultReport, files: [String: [Int]])?
        for _ in 0..<2 {
            let report = try #require(try await run(isPrivate: true)), reported = Set(report.stillPrivate.keys)
            let files = Fixture.stamps(fixture.home)
            if let before, before.report == report { #expect(before.files == files, "\(seed): writes after \(log)") }
            before = (report, files)
            for path in try paths() where known.files.contains(try #require(try vault.identity(of: path))) {
                #expect(reported.contains(path), "\(seed): \(path) after \(log.joined(separator: ", "))")
            }
        }
    }

    /// The second folder never had the transcript, so it learns nothing about the file it lists for a while.
    @Test(arguments: [true, false])
    func `a transcript edited in another folder still warns after its return`(readableThere: Bool) async throws {
        let f = try Fixture(), g = try Fixture(), sync = VaultSync(library: f.state), files = FileManager.default
        let first = try await sync.connect(f.vault, kind: .obsidian, names: NoteNames(), since: .distantPast)
        let second = try await sync.connect(g.vault, kind: .markdown, names: NoteNames(), since: .distantPast, others: [first])
        func run(_ destination: NoteDestination, _ notes: [VaultNote] = [], isPrivate: Bool = false) async throws -> VaultReport {
            try await sync.sync(destination, during: sync.pass(), under: Fixture.privacy(isPrivate: isPrivate), activeDestinations: [first, second]) { notes }.report
        }
        let note = Fixture.transcript(), returned = "OpenBean/Mine.md", outside = f.home.appendingPathComponent("Outside.md")
        _ = try await run(first, [note])
        try files.moveItem(at: f.vault.appendingPathComponent(note.path), to: outside)
        try f.write("Shopping list", to: note.path)
        _ = try await run(first, [note])
        _ = try await run(second)
        let there = g.vault.appendingPathComponent(returned)
        try files.createDirectory(at: there.deletingLastPathComponent(), withIntermediateDirectories: true)
        try files.moveItem(at: outside, to: there)
        try g.edit(returned) { _ in "[10:15:02] Priya: Hello" }
        if !readableThere { try files.setAttributes([.posixPermissions: 0], ofItemAtPath: there.path) }
        _ = try await run(second)
        try files.setAttributes([.posixPermissions: 0o644], ofItemAtPath: there.path)
        try files.moveItem(at: there, to: f.vault.appendingPathComponent(returned))
        for _ in 0..<2 { #expect(try await run(first, isPrivate: true).stillPrivate[returned] == [note.id]) }
    }
}
