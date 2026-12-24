// SPDX-License-Identifier: Apache-2.0

import Foundation
import Testing
@testable import OpenBeanLibrary

struct VaultPrivateSpeechTests {
    private typealias F = VaultFixture
    private let unknown = VaultPrivacy(.init())
    private let copy = "OpenBean/Transcripts/Backup.md"

    // MARK: What a run knows about recordings it didn't look at

    @Test func aGlimpseForbidsPrivateSpeechAndAllowsNothing() {
        var privacy = VaultPrivacy(.init())
        // The first conversation takes the first minute, and the private one starts after an hour.
        privacy.glimpse(at: F.recording, F.file(.personal, .private))
        func verdict(_ times: ClosedRange<Double>?, of recording: UInt32? = F.recording) -> VaultPrivacy.Verdict {
            privacy.verdict(on: [VaultQuote(recording: recording, times: times.map { [$0] }, deletions: 0)])
        }
        #expect(verdict(3605...3610) == .forbidden)
        #expect(verdict(nil) == .forbidden)
        #expect(verdict(2...5) == .unknown)
        // A line right before it can be public. Only a look at the transcript tells.
        #expect(verdict(3590...3595) == .unknown)
        #expect(verdict(3605...3610, of: 7) == .unknown)
        #expect(verdict(nil, of: nil) == .forbidden)
        #expect(privacy.known.isEmpty)
    }

    @Test func aLookReplacesAGlimpseWhateverComesFirst() {
        for isLookFirst in [false, true] {
            var privacy = VaultPrivacy(.init())
            if isLookFirst { _ = privacy.look(at: F.recording, F.file(.personal), lines: [], dictated: []) }
            privacy.glimpse(at: F.recording, F.file(.private))
            if !isLookFirst { _ = privacy.look(at: F.recording, F.file(.personal), lines: [], dictated: []) }
            #expect(privacy.verdict(on: F.quotes) == .allowed)
        }
    }

    // MARK: An edit that the user takes back

    /// The transcript became private while the user had changed it. Then its old text comes back, at its place or at another one.
    @Test(arguments: [false, true])
    func aTranscriptThatWasEditedWhenItBecamePrivateIsStillKnown(isMoved: Bool) throws {
        let f = try F()
        func run(_ notes: [VaultNote], _ privacy: VaultPrivacy) throws -> VaultReport {
            var writer = try f.writer()
            return try writer.sync(notes, under: privacy, during: VaultGate().pass())
        }
        _ = try run([F.transcript()], F.privacy())
        let text = try #require(f.read(F.transcriptPath))
        try f.write(text.replacing("Hello", with: "Hello there"), to: F.transcriptPath)
        #expect(try run([], F.privacy(isPrivate: true)).stillPrivate.keys.sorted() == [F.transcriptPath])

        try f.write(text, to: F.transcriptPath)
        if isMoved { try FileManager.default.moveItem(at: f.vault.appendingPathComponent(F.transcriptPath), to: f.vault.appendingPathComponent(copy)) }
        let report = try run([], unknown)
        if isMoved { #expect(report.stillPrivate.keys.sorted() == [copy]) } else { #expect(f.read(F.transcriptPath) == nil) }

        // Once it is public again, the transcript is there and nobody warns.
        let last = try run([F.transcript()], F.privacy())
        #expect(last.stillPrivate.isEmpty && last.failed.isEmpty)
        #expect(f.read(isMoved ? copy : F.transcriptPath) == text)
    }

    // MARK: The same speech under another conversation's id

    private func folder(_ f: F, _ name: String) throws -> URL {
        let folder = f.home.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent(".obsidian"), withIntermediateDirectories: true)
        return folder
    }

    private func transcript(uid: Int, _ times: ClosedRange<Double>) -> VaultNote {
        var note = F.transcript("Part \(uid)", id: "\(F.recording)#\(uid)")
        note.quotes = [VaultQuote(recording: F.recording, times: [times], deletions: 0)]
        return note
    }

    @Test func aWithdrawalCoversTheSameSpeechAfterANewCut() async throws {
        let f = try F(), sync = VaultSync(library: f.home.appendingPathComponent("library")), other = try folder(f, "Other")
        let a = try await sync.connect(f.vault, kind: .obsidian, names: NoteNames(), since: .distantPast)
        let b = try await sync.connect(other, kind: .obsidian, names: NoteNames(), since: .distantPast, others: [a])
        let old = transcript(uid: 0, 2...5), new = transcript(uid: 1, 7...10)
        _ = try await sync.sync(b, during: sync.pass(), under: F.privacy()) { [old] }
        _ = try await sync.sync(a, during: sync.pass(), under: F.privacy()) { [new] }
        _ = try await sync.sync(a, during: sync.pass(), under: F.privacy(isPrivate: true)) { [] }

        let copy = f.home.appendingPathComponent("Copy")
        try FileManager.default.copyItem(at: other, to: copy)
        let picked = try await sync.connect(copy, kind: .obsidian, names: NoteNames(), since: .distantPast, others: [a, b])
        let report = try await sync.sync(picked, during: sync.pass(), under: unknown) { [] }.report
        #expect(!FileManager.default.fileExists(atPath: copy.appendingPathComponent(old.path).path) || report.stillPrivate[old.path] != nil)
    }

    /// The other conversation ends right before the private one, and its own transcript stayed.
    @Test func aWithdrawalLeavesTheNextConversationAlone() async throws {
        let f = try F(), sync = VaultSync(library: f.home.appendingPathComponent("library"))
        let a = try await sync.connect(f.vault, kind: .obsidian, names: NoteNames(), since: .distantPast)
        let stays = transcript(uid: 0, 2...5), goes = transcript(uid: 1, 7...10)
        _ = try await sync.sync(a, during: sync.pass(), under: F.privacy()) { [stays, goes] }
        var privacy = VaultPrivacy(.init())
        let lines = [ConversationFile.Line(start: 2, end: 5, text: "Stays"), .init(start: 7, end: 10, text: "Goes")]
        _ = privacy.look(at: F.recording, nil, lines: lines, dictated: [1])
        _ = try await sync.sync(a, during: sync.pass(), under: privacy) { [] }
        #expect(f.read(stays.path) != nil && f.read(goes.path) == nil)

        let copy = f.home.appendingPathComponent("Copy")
        try FileManager.default.copyItem(at: f.vault, to: copy)
        let picked = try await sync.connect(copy, kind: .obsidian, names: NoteNames(), since: .distantPast, others: [a])
        let report = try await sync.sync(picked, during: sync.pass(), under: unknown) { [] }.report
        #expect(report.stillPrivate.isEmpty && report.removed.isEmpty)
        #expect(FileManager.default.fileExists(atPath: copy.appendingPathComponent(stays.path).path))
    }

    // MARK: Linked files

    private func link(_ f: F, _ path: String, to destination: String) throws {
        try FileManager.default.createSymbolicLink(atPath: f.vault.appendingPathComponent(path).path, withDestinationPath: destination)
    }

    /// Whether a changed title moves the note
    private func renames(_ f: F) throws -> Bool {
        let report = try f.sync([F.note("Other"), F.transcript()])
        #expect(report.failed.isEmpty)
        return f.read(F.path) == nil
    }

    /// `Alias/..` is the folder above the one that the alias leads to.
    @Test func aLinkedFileBehindAnAliasStopsTheRename() throws {
        let f = try F(), shared = f.home.appendingPathComponent("Shared")
        try f.sync([F.note(), F.transcript()])
        try FileManager.default.createDirectory(at: shared.appendingPathComponent("Nested"), withIntermediateDirectories: true)
        try "See [[2026-12-18 1015 Stadtwerke offer]].".write(to: shared.appendingPathComponent("List.md"), atomically: true, encoding: .utf8)
        try link(f, "Alias", to: shared.appendingPathComponent("Nested").path)
        try link(f, "Index.md", to: "Alias/../List.md")
        #expect(try !renames(f))
    }

    /// Reading takes several steps.
    @Test(arguments: [false, true])
    func aLargeLinkedFileIsReadToItsEnd(hasLink: Bool) throws {
        let f = try F(), index = f.home.appendingPathComponent("Elsewhere.md")
        try f.sync([F.note(), F.transcript()])
        let text = String(repeating: "Nothing here.\n", count: 200_000) + (hasLink ? "[[2026-12-18 1015 Stadtwerke offer]]" : "")
        try text.write(to: index, atomically: true, encoding: .utf8)
        try link(f, "Index.md", to: index.path)
        #expect(try renames(f) == !hasLink)
    }

    @Test func aLinkToAFolderThatIsNamedLikeANoteLeavesTheRenameAlone() throws {
        let f = try F()
        try f.sync([F.note(), F.transcript()])
        try link(f, "Folder.md", to: try folder(f, "Elsewhere").path)
        #expect(try renames(f))
    }
}
