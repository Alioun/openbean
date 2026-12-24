// SPDX-License-Identifier: Apache-2.0

import Foundation
import Testing
@testable import OpenBeanLibrary

struct VaultRestoredTranscriptTests {
    private typealias F = VaultFixture
    private let transcript = F.id + "/transcript"
    private let unknown = VaultPrivacy(.init())

    @Test(arguments: [false, true])
    func restoredTranscriptSurvivesWithdrawal(edited: Bool) throws {
        let f = try F(), gate = VaultGate()
        try f.sync([F.transcript()])
        let original = try #require(f.read(F.transcriptPath))
        try f.sync([], isPrivate: true)
        let restored = original + (edited ? "\nMy edit\n" : "")
        try f.write(restored, to: F.transcriptPath)
        var writer = try f.writer { moment, _ in
            if moment == .read { gate.withdraw() }
        }
        #expect(throws: VaultPass.Withdrawn.self) {
            try writer.sync([F.note()], under: unknown, during: gate.pass())
        }
        writer = try f.writer()
        let report = try writer.sync([], under: unknown, during: gate.pass())
        if edited {
            #expect(f.read(F.transcriptPath) == restored)
            #expect(report.stillPrivate[F.transcriptPath] == [transcript])
            #expect(try writer.sync([], under: F.privacy(), during: gate.pass()).stillPrivate.isEmpty)
            #expect(try writer.sync([], under: unknown, during: gate.pass()).stillPrivate.isEmpty)
        } else {
            #expect(report.removed == [F.transcriptPath])
            #expect(f.read(F.transcriptPath) == nil)
        }
    }

    @Test func restoredCopyWarningSurvivesDiscardedReport() throws {
        let f = try F(), gate = VaultGate(), copy = "OpenBean/Transcripts/Restored copy.md"
        try f.sync([F.transcript()])
        let original = try #require(f.read(F.transcriptPath))
        try f.sync([], isPrivate: true)
        try f.write(original, to: copy)
        var writer = try f.writer()
        #expect(try writer.sync([], under: unknown, during: gate.pass()).stillPrivate[copy] == [transcript])
        writer = try f.writer()
        #expect(try writer.sync([], under: unknown, during: gate.pass()).stillPrivate[copy] == [transcript])
        #expect(f.read(copy) == original)
    }

    @Test(arguments: [false, true])
    func pickingABackupCarriesThePendingPrivacyCheck(edited: Bool) async throws {
        let f = try F(), sync = VaultSync(library: f.home.appendingPathComponent("library"))
        let original = try await sync.connect(f.vault, kind: .obsidian, names: NoteNames(), since: .distantPast)
        _ = try await sync.sync(original, during: sync.pass(), under: F.privacy()) { [F.transcript()] }
        let copy = f.home.appendingPathComponent("Backup")
        try FileManager.default.copyItem(at: f.vault, to: copy)
        let file = copy.appendingPathComponent(F.transcriptPath)
        if edited {
            let note = try String(contentsOf: file, encoding: .utf8) + "\nMy edit\n"
            try note.write(to: file, atomically: true, encoding: .utf8)
        }
        _ = try await sync.sync(original, during: sync.pass(), under: F.privacy(isPrivate: true)) { [] }

        let picked = try await sync.connect(copy, kind: .obsidian, names: NoteNames(), since: .distantPast, others: [original])
        let report = try await sync.sync(picked, during: sync.pass(), under: unknown) { [] }.report
        if edited {
            #expect(report.stillPrivate[F.transcriptPath] == [transcript])
            #expect(try String(contentsOf: file, encoding: .utf8).hasSuffix("\nMy edit\n"))
        } else {
            #expect(report.removed == [F.transcriptPath])
            #expect(!FileManager.default.fileExists(atPath: file.path))
        }
    }

    @Test func aWatchedCopyWarnsAfterAnInterruptedRemoval() throws {
        let f = try F(), copy = "OpenBean/Transcripts/Copy.md"
        try f.sync([F.transcript()])
        let original = try #require(f.read(F.transcriptPath))
        try f.write(original, to: copy)
        try f.sync([])
        #expect(throws: VaultPass.Withdrawn.self) {
            try f.sync([], isPrivate: true) { moment, _ in
                if moment == .kept { throw VaultPass.Withdrawn() }
            }
        }
        var writer = try f.writer()
        let report = try writer.sync([], under: unknown, during: VaultGate().pass())
        #expect(report.stillPrivate[copy] == [transcript])
        #expect(f.read(copy) == original)
    }

    @Test func anInterruptedRemovalKeepsItsWarningForARacingSave() throws {
        let f = try F()
        try f.sync([F.transcript()])
        let edit = try #require(f.read(F.transcriptPath)) + "\nThe user's note."
        #expect(throws: VaultPass.Withdrawn.self) {
            try f.sync([], isPrivate: true) { moment, _ in
                if moment == .checked { try f.write(edit, to: F.transcriptPath) }
                if moment == .kept { throw VaultPass.Withdrawn() }
            }
        }
        var writer = try f.writer()
        let report = try writer.sync([], under: unknown, during: VaultGate().pass())
        #expect(report.stillPrivate[F.transcriptPath] == [transcript])
        #expect(f.read(F.transcriptPath) == edit)
    }

    @Test func aSecondHiddenSaveAfterArchiveIsKept() throws {
        let f = try F()
        try f.sync([F.note()])
        let hidden = try f.writer().temporary(for: F.path, id: F.id)
        let restored = "The sync tool brought back a save of mine."
        let report = try f.sync([F.note(summary: "New")]) { moment, _ in
            if moment == .kept { try f.write(restored, to: hidden) }
        }
        #expect(report.failed.isEmpty)
        #expect(f.kept.contains(restored))
        #expect(f.hidden.isEmpty)
    }

    @Test func restoredRemovalSurvivesRecordWriteFailure() throws {
        let f = try F()
        try f.sync([F.transcript()])
        let original = try #require(f.read(F.transcriptPath))
        let hidden = try f.writer().temporary(for: F.transcriptPath, id: transcript + "/removal")
        try FileManager.default.moveItem(at: f.vault.appendingPathComponent(F.transcriptPath), to: f.vault.appendingPathComponent(hidden))
        let notes = f.state.appendingPathComponent("notes")
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: notes.path)
        let report = try f.sync([], isPrivate: true)
        #expect(report.failed[hidden] != nil)
        #expect(f.read(hidden) == original)
        #expect(f.kept.contains(original))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: notes.path)
        try f.sync([F.transcript()])
        #expect(f.read(F.transcriptPath) == original)
        #expect(f.hidden.isEmpty)
    }

    @Test(arguments: [false, true])
    func pickingChecksEvictedHiddenFiles(own: Bool) async throws {
        let f = try F(), library = f.home.appendingPathComponent("library")
        let sync = VaultSync(library: library)
        let source = try await sync.connect(f.vault, kind: .obsidian, names: NoteNames(), since: .distantPast)
        _ = try await sync.sync(source, during: sync.pass(), under: F.privacy()) { [F.transcript()] }
        let state = VaultSync.states(in: library).appendingPathComponent(own ? source.id : "anotherLibrary")
        let hidden = try VaultWriter(root: f.vault, kind: .obsidian, state: state)
            .temporary(for: F.transcriptPath, id: transcript + "/removal")
        try f.write("An edit without an ID", to: hidden)
        try f.evict(hidden)
        let copy = f.home.appendingPathComponent("Copy")
        try FileManager.default.copyItem(at: f.vault, to: copy)
        let before = F.stamps(library)
        if own {
            await #expect(throws: VaultProblem.notDownloaded(hidden)) {
                try await sync.connect(copy, kind: .obsidian, names: NoteNames(), since: .distantPast, others: [source])
            }
            #expect(F.stamps(library) == before)
            try VaultFixture.evict(copy.appendingPathComponent(hidden), back: true)
        }
        _ = try await sync.connect(copy, kind: .obsidian, names: NoteNames(), since: .distantPast, others: [source])
    }

    @Test(arguments: ["autolink", "markdown", "relative", "tmp", "var", "missingExtension", "parentOfSymlink"])
    func localLinksThroughSymlinksProtectRename(form: String) throws {
        let f = try F(kind: .markdown)
        let alias = f.home.appendingPathComponent("Alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: f.vault)
        var writer = try VaultWriter(root: alias, kind: .markdown, state: f.state)
        _ = try writer.sync([F.note()], under: F.privacy(), during: VaultGate().pass())
        let path = alias.path + "/" + F.path
        let link: String
        switch form {
        case "autolink": link = "<file://\(path.replacing(" ", with: "%20"))>"
        case "relative": link = "[link](<../Alias/\(F.path)>)"
        case "var": link = "[link](<\(path.replacingOccurrences(of: "^/private/var/", with: "/var/", options: .regularExpression))>)"
        case "parentOfSymlink":
            let deep = f.home.appendingPathComponent("Deep alias")
            try FileManager.default.createSymbolicLink(at: deep, withDestinationURL: alias.appendingPathComponent("OpenBean"))
            link = "[link](<\(deep.path)/../\(F.path)>)"
        case "tmp":
            let local = "/tmp/openbean-link-\(UUID().uuidString)"
            try FileManager.default.createSymbolicLink(atPath: local, withDestinationPath: alias.path)
            defer { try? FileManager.default.removeItem(atPath: local) }
            try f.write("[link](<\(local)/\(F.path)>)", to: "index.md")
            _ = try writer.sync([F.note("Other")], under: F.privacy(), during: VaultGate().pass())
            #expect(f.read() != nil)
            return
        case "missingExtension": link = "[link](<\(path.dropLast(3))>)"
        default: link = "[link](<\(path)>)"
        }
        try f.write(link, to: "index.md")
        _ = try writer.sync([F.note("Other")], under: F.privacy(), during: VaultGate().pass())
        #expect(f.read() != nil)
    }

    @Test func aRacingSaveWaitsForLinksBeforeReturningToItsOldName() throws {
        let f = try F(), index = "index.md"
        let renamed = F.path.replacing("Stadtwerke offer", with: "Other")
        try f.sync([F.note()])
        try f.write("An unrelated note.", to: index)
        let edit = "The user's racing save"
        let report = try f.sync([F.note("Other")]) { moment, _ in
            if moment == .exchanged {
                try f.write(edit, to: renamed)
                try f.evict(index)
            }
        }
        #expect(report.unfinished[F.id] == F.path)
        #expect(f.read(renamed) == edit)
        try f.evict(index, back: true)
        try f.sync([F.note("Other")])
        #expect(f.read() == edit)
        #expect(f.read(renamed) == nil)
    }
}
