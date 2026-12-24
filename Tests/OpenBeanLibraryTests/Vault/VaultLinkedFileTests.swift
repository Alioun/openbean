// SPDX-License-Identifier: Apache-2.0

import Foundation
import Testing
@testable import OpenBeanLibrary

struct VaultLinkedFileTests {
    private typealias F = VaultFixture
    private let unknown = VaultPrivacy(.init())
    private let copy = "OpenBean/Transcripts/Backup.md"

    /// The first conversation is public and the second one is private.
    private var mixed: VaultPrivacy {
        var privacy = VaultPrivacy(.init())
        _ = privacy.look(at: F.recording, F.file(.personal, .private), lines: [], dictated: [])
        return privacy
    }

    @discardableResult
    private func run(_ f: F, _ notes: [VaultNote], _ privacy: VaultPrivacy) throws -> VaultReport {
        var writer = try f.writer()
        return try writer.sync(notes, under: privacy, during: VaultGate().pass())
    }

    @Test(arguments: [false, true])
    func anUndoneEditTakesTheWarningBack(isCopy: Bool) throws {
        let f = try F(), path = isCopy ? copy : F.transcriptPath
        try run(f, [F.transcript()], mixed)
        let text = try #require(f.read(F.transcriptPath))
        try f.write(text.replacing("Hello", with: "Hello there"), to: path)
        #expect(try run(f, [F.transcript()], mixed).stillPrivate.keys.sorted() == [path])
        #expect(try run(f, [], unknown).stillPrivate.keys.sorted() == [path])
        try f.write(text, to: path)
        for _ in 0..<2 {
            let report = try run(f, [], unknown)
            #expect(report.removed.isEmpty)
            #expect(report.stillPrivate.isEmpty)
            #expect(f.read(path) == text)
            #expect(f.read(F.transcriptPath) == text)
        }
    }

    /// A transcript that couldn't go in the run that saw it as private goes in the next one.
    @Test func aRemovalThatFailedIsDoneWithoutAnotherLook() throws {
        let f = try F(), file = f.vault.appendingPathComponent(F.transcriptPath).path
        try run(f, [F.transcript()], F.privacy())
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: file)
        for privacy in [F.privacy(isPrivate: true), unknown] {
            #expect(try run(f, [], privacy).stillPrivate.keys.sorted() == [F.transcriptPath])
            #expect(f.read(F.transcriptPath) != nil)
        }
        try FileManager.default.setAttributes([.immutable: false], ofItemAtPath: file)
        #expect(try run(f, [], unknown).removed == [F.transcriptPath])
        #expect(f.read(F.transcriptPath) == nil)
    }

    /// The other destination has the same words a few seconds later, because it was written after a new transcription.
    @Test func aWithdrawalCoversTheSameWordsFromAnotherTranscript() async throws {
        let f = try F(), sync = VaultSync(library: f.home.appendingPathComponent("library")), files = FileManager.default
        func make(_ name: String) throws -> URL {
            let folder = f.home.appendingPathComponent(name)
            try files.createDirectory(at: folder.appendingPathComponent(".obsidian"), withIntermediateDirectories: true)
            return folder
        }
        let other = try make("Other")
        let a = try await sync.connect(f.vault, kind: .obsidian, names: NoteNames(), since: .distantPast)
        let b = try await sync.connect(other, kind: .obsidian, names: NoteNames(), since: .distantPast, others: [a])
        var later = F.transcript(text: "[10:15:07] Priya: Hello")
        later.quotes = [VaultQuote(recording: F.recording, times: [7...10], deletions: 0)]
        let new = later
        _ = try await sync.sync(a, during: sync.pass(), under: F.privacy()) { [F.transcript()] }
        _ = try await sync.sync(b, during: sync.pass(), under: F.privacy()) { [new] }
        _ = try await sync.sync(a, during: sync.pass(), under: F.privacy(isPrivate: true)) { [] }

        let copy = f.home.appendingPathComponent("Copy")
        try files.copyItem(at: other, to: copy)
        let picked = try await sync.connect(copy, kind: .obsidian, names: NoteNames(), since: .distantPast, others: [a, b])
        let report = try await sync.sync(picked, during: sync.pass(), under: unknown) { [] }.report
        #expect(!files.fileExists(atPath: copy.appendingPathComponent(F.transcriptPath).path) || report.stillPrivate[F.transcriptPath] != nil)
    }

    // MARK: Linked files

    private func link(_ f: F, _ path: String, to target: URL) throws {
        let link = f.vault.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: target.path)
    }

    /// Whether a changed title moves the note
    private func renames(_ f: F) throws -> Bool {
        let report = try f.sync([F.note("Other"), F.transcript()])
        let isMoved = f.read(F.path) == nil
        #expect((f.read(F.path.replacing("Stadtwerke offer", with: "Other")) != nil) == isMoved)
        #expect(report.failed.isEmpty)
        return isMoved
    }

    @Test(arguments: ["Index.md", "OpenBean/Index.md", "OpenBean/Work/Index.md"])
    func aLinkInALinkedFileStopsTheRename(path: String) throws {
        let f = try F(), index = f.home.appendingPathComponent("Elsewhere.md")
        try f.sync([F.note(), F.transcript()])
        try "See [[2026-12-18 1015 Stadtwerke offer]].".write(to: index, atomically: true, encoding: .utf8)
        try link(f, path, to: index)
        #expect(try !renames(f))
    }

    @Test(arguments: ["Index.md", "OpenBean/Index.md"], [false, true])
    func aLinkedFileWithoutSuchALinkLeavesTheRenameAlone(path: String, isMissing: Bool) throws {
        let f = try F(), index = f.home.appendingPathComponent("Elsewhere.md")
        try f.sync([F.note(), F.transcript()])
        if !isMissing { try "See [[Plan]].".write(to: index, atomically: true, encoding: .utf8) }
        try link(f, path, to: index)
        #expect(try renames(f))
    }

    /// The transcript links to the conversation. OpenBean updates that link itself.
    @Test(arguments: ["Index.md", "OpenBean/Index.md"])
    func aLinkToOpenBeansOwnNoteLeavesTheRenameAlone(path: String) throws {
        let f = try F()
        try f.sync([F.note(), F.transcript()])
        try link(f, path, to: f.vault.appendingPathComponent(F.transcriptPath))
        #expect(try renames(f))
    }

    @Test(arguments: ["Index.md", "OpenBean/Index.md"])
    func theRenameWaitsForALinkedFileInICloud(path: String) throws {
        let f = try F(), index = f.home.appendingPathComponent("Elsewhere.md")
        try f.sync([F.note(), F.transcript()])
        try "See [[Plan]].".write(to: index, atomically: true, encoding: .utf8)
        try link(f, path, to: index)
        try F.evict(index)
        let report = try f.sync([F.note("Other"), F.transcript()])
        #expect(f.read(F.path) != nil)
        #expect(report.unfinished[F.id] == F.path)
        try F.evict(index, back: true)
        #expect(try renames(f))
    }
}
