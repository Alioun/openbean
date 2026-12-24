// SPDX-License-Identifier: Apache-2.0

import Foundation
import Testing
@testable import OpenBeanLibrary

struct VaultHiddenCopyTests {
    private typealias F = VaultFixture
    private let unknown = VaultPrivacy(.init())
    private let id = F.id + "/transcript"

    /// Two destinations can have different cuts of the same speech.
    @Test func aCopyWithMoreSpeechKeepsTheWithdrawal() async throws {
        let f = try F(), sync = VaultSync(library: f.home.appendingPathComponent("library"))
        let other = f.home.appendingPathComponent("Other"), copy = f.home.appendingPathComponent("Copy")
        try FileManager.default.createDirectory(at: other.appendingPathComponent(".obsidian"), withIntermediateDirectories: true)
        let a = try await sync.connect(f.vault, kind: .obsidian, names: NoteNames(), since: .distantPast)
        let b = try await sync.connect(other, kind: .obsidian, names: NoteNames(), since: .distantPast, others: [a])
        _ = try await sync.sync(a, during: sync.pass(), under: F.privacy()) { [F.transcript()] }
        _ = try await sync.sync(b, during: sync.pass(), under: F.privacy()) {
            var longer = F.transcript(text: "[10:15:02] Priya: Hello\n[10:15:08] Priya: Bye")
            longer.quotes = [VaultQuote(recording: F.recording, times: [2...5, 8...10], deletions: 0)]
            return [longer]
        }
        _ = try await sync.sync(a, during: sync.pass(), under: F.privacy(isPrivate: true)) { [] }

        try FileManager.default.copyItem(at: other, to: copy)
        let picked = try await sync.connect(copy, kind: .obsidian, names: NoteNames(), since: .distantPast, others: [a, b])
        let report = try await sync.sync(picked, during: sync.pass(), under: unknown) { [] }.report
        let isThere = FileManager.default.fileExists(atPath: copy.appendingPathComponent(F.transcriptPath).path)
        #expect(!isThere || report.stillPrivate[F.transcriptPath] == [id])
    }

    @Test func aStagedCopyThatComesBackDoesNotMakeTheNoteAnEdit() throws {
        let f = try F()
        try f.sync([F.transcript()])
        try f.sync([F.transcript(text: "[10:15:02] Priya: Hello there")]) { moment, _ in
            if moment == .exchanged { throw F.Stop() }
        }
        let new = try #require(f.read(F.transcriptPath)), hidden = try #require(f.hidden.first)
        #expect(new.contains("Hello there"))
        try f.write(new, to: hidden)
        #expect(try f.sync([]).edited.isEmpty)
        #expect(try f.sync([], isPrivate: true).removed == [F.transcriptPath])
        #expect(f.read(F.transcriptPath) == nil)
        #expect(f.hidden.isEmpty)
    }

    @Test func anOldHiddenRemovalDoesNotUndoAnObservedDeletion() throws {
        let f = try F()
        try f.sync([F.transcript()])
        let original = try #require(f.read(F.transcriptPath))
        let removal = try f.writer().temporary(for: F.transcriptPath, id: id + "/removal")
        try f.sync([], isPrivate: true)
        try f.sync([F.transcript()])
        try FileManager.default.removeItem(at: f.vault.appendingPathComponent(F.transcriptPath))
        for _ in 0..<2 { try f.sync([F.transcript()]) }

        try f.write(original, to: removal)
        try f.sync([], isPrivate: true)
        #expect(try f.sync([F.transcript()]).written.isEmpty)
        #expect(f.read(F.transcriptPath) == nil)
        #expect(f.kept.contains(original))
    }

    @Test func aFileThatTookTheNameIsNotTheTranscript() throws {
        let f = try F(), own = "My shopping list"
        try f.sync([F.transcript()]) { moment, path in
            if moment == .checked, path == F.transcriptPath { try f.write(own, to: path) }
        }
        let numbered = F.transcriptPath.replacing(".md", with: " 2.md")
        #expect(f.read(numbered)?.contains("Priya: Hello") == true)
        let report = try f.sync([], isPrivate: true)
        #expect(report.removed == [numbered])
        #expect(report.stillPrivate.isEmpty)
        #expect(f.read(F.transcriptPath) == own)
    }

    @Test(arguments: ["Shortcut/2026-12-18 1015 Stadtwerke offer", "Shortcut/2026-12-18 1015 Stadtwerke offer.md#Summary"])
    func aWikilinkThroughALinkedFolderStopsTheRename(target: String) throws {
        let f = try F()
        try f.sync([F.note()])
        try FileManager.default.createSymbolicLink(atPath: f.vault.appendingPathComponent("Shortcut").path, withDestinationPath: "OpenBean/Work")
        try f.write("See [[\(target)]].", to: "Mine/Plan.md")
        try f.sync([F.note("Other")])
        #expect(f.read(F.path) != nil)
        #expect(f.read(F.path.replacing("Stadtwerke offer", with: "Other")) == nil)
    }
}
