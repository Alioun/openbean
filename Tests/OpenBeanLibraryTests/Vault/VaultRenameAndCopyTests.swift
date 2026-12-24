// SPDX-License-Identifier: Apache-2.0

import Foundation
@testable import OpenBeanLibrary
import Testing

struct VaultRenameAndCopyTests {
    private typealias F = VaultFixture

    @Test func combinedCopy() throws {
        let f = try F()
        try f.sync([F.transcript(), F.note()])
        let body = try #require(f.read(F.transcriptPath)).components(separatedBy: "---\n").dropFirst(2).joined(separator: "---\n")
        let path = "OpenBean/My archive.md"
        let text = "<!-- openbean:summary -->\nSummary from a note\n<!-- /openbean -->\n" + body
        try f.write(text, to: path)
        let report = try f.sync([], isPrivate: true)
        #expect(report.stillPrivate[path] == [F.id + "/transcript"])
        #expect(f.read(path) == text)
    }

    @Test(arguments: [false, true])
    func hiddenUserLink(evicted: Bool) throws {
        let f = try F(kind: .markdown)
        try f.sync([F.note()], kind: .markdown)
        let link = "[link](<\(F.path)>)"
        try f.write(link, to: ".index.md")
        if evicted { try f.evict(".index.md") }
        let report = try f.sync([F.note("Other")], kind: .markdown)
        #expect(f.read() != nil)
        if evicted {
            #expect(report.unfinished.values.contains(F.path))
            try f.evict(".index.md", back: true)
            try f.sync([F.note("Other")], kind: .markdown)
        }
        #expect(f.read(".index.md") == link)
        #expect(f.read() != nil)
    }

    @Test func aHiddenFolderOutsideOpenBeanDoesNotBlockRenames() throws {
        let f = try F(kind: .markdown)
        let archived = ".trash.md/index.md"
        try f.sync([F.note()], kind: .markdown)
        try f.write("[link](<../\(F.path)>)", to: archived)
        try f.evict(archived)
        try f.sync([F.note("Other")], kind: .markdown)
        #expect(f.read() == nil)
        #expect(f.read(F.path.replacing("Stadtwerke offer", with: "Other")) != nil)
    }

    @Test(arguments: ["&amp;", "&#38;", "&#x26;", "&"])
    func ampersand(reference: String) throws {
        let f = try F(kind: .markdown)
        try f.sync([F.note("A & B")], kind: .markdown)
        let path = F.path.replacing("Stadtwerke offer", with: "A & B")
        let link = "[link](<\(path.replacing("&", with: reference))>)"
        try f.write(link, to: "index.md")
        try f.sync([F.note("Other")], kind: .markdown)
        #expect(f.read(path) != nil)
        #expect(f.read("index.md") == link)
    }

    @Test(arguments: [
        ("100%", "100%"),
        ("té%ä", "t%C3%A9%%C3%A4"),
        ("A%FF B", "A%FF%20B"),
        ("A%FFé", "A%FF%C3%A9")
    ])
    func mixedPercentEscapes(title: String, destination: String) throws {
        let f = try F(kind: .markdown)
        try f.sync([F.note(title)], kind: .markdown)
        let path = F.path.replacing("Stadtwerke offer", with: title)
        let target = F.path.replacing("Stadtwerke offer", with: destination).replacing(" ", with: "%20")
        try f.write("[link](\(target))", to: "index.md")
        try f.sync([F.note("Other")], kind: .markdown)
        #expect(f.read(path) != nil)
    }

    @Test(arguments: ["", "file://", "file://localhost"])
    func absoluteLinkWithDotComponents(scheme: String) throws {
        let f = try F(kind: .markdown)
        try f.sync([F.note()], kind: .markdown)
        let root = f.vault.resolvingSymlinksInPath().path
        let target = F.path.replacing("Work/", with: "Work/../Work/./")
        try f.write("[link](<\(scheme)\(root)/\(target)>)", to: "index.md")
        try f.sync([F.note("Other")], kind: .markdown)
        #expect(f.read() != nil)
    }

    @Test(arguments: ["1", "2"])
    func droppingNumberFromTitle(number: String) throws {
        let f = try F()
        try f.sync([F.note("Offer \(number)")])
        try f.sync([F.note("Offer")])
        #expect(f.read(F.path.replacing("Stadtwerke offer", with: "Offer")) != nil)
        #expect(f.read(F.path.replacing("Stadtwerke offer", with: "Offer \(number)")) == nil)
    }

    @Test func aCollisionSuffixCanBecomePartOfTheTitle() throws {
        let f = try F()
        let plain = F.path.replacing("Stadtwerke offer", with: "Offer")
        let numbered = F.path.replacing("Stadtwerke offer", with: "Offer 2")
        try f.write("Mine", to: plain)
        try f.sync([F.note("Offer")])
        try FileManager.default.removeItem(at: f.vault.appendingPathComponent(plain))
        try f.sync([F.note("Offer")])
        #expect(f.read(numbered) != nil)
        #expect(f.read(plain) == nil)
        try f.sync([F.note("Offer 2")])
        try f.sync([F.note("Offer")])
        #expect(f.read(plain) != nil)
        #expect(f.read(numbered) == nil)
    }

    @Test func racingEditReturnsToAnEmptyPathAfterRestart() throws {
        let f = try F()
        try f.sync([F.transcript()])
        try f.sync([], isPrivate: true) { moment, _ in
            if moment == .checked { try f.write("My saved transcript", to: F.transcriptPath) }
            if moment == .exchanged { throw F.Stop() }
        }
        #expect(f.read(F.transcriptPath) == nil)
        let report = try f.sync([], isPrivate: true)
        #expect(f.read(F.transcriptPath) == "My saved transcript")
        #expect(report.stillPrivate[F.transcriptPath] == [F.id + "/transcript"])
    }

    @Test(arguments: [false, true])
    func restoredAfterOriginalFinishes(sameFolder: Bool) async throws {
        let f = try F()
        let library = f.home.appendingPathComponent("library")
        let original = try await stoppedRemoval(f, library: library)
        let copy = f.home.appendingPathComponent("Copy")
        try FileManager.default.copyItem(at: f.vault, to: copy)
        let sync = VaultSync(library: library)
        _ = try await sync.sync(original, during: sync.pass(), under: F.privacy(isPrivate: true)) { [] }
        let restored: NoteDestination, folder: URL
        if sameFolder {
            // Restore the same folder after this transcript was written again.
            _ = try await sync.sync(original, during: sync.pass(), under: F.privacy()) { [F.note(), F.transcript()] }
            try #require(F.files(f.vault)[F.transcriptPath] != nil)
            let transcripts = "OpenBean/Transcripts"
            let current = f.vault.appendingPathComponent(transcripts)
            try FileManager.default.removeItem(at: current)
            try FileManager.default.copyItem(at: copy.appendingPathComponent(transcripts), to: current)
            restored = original
            folder = f.vault
        } else {
            restored = try await sync.connect(copy, kind: .obsidian, names: NoteNames(), since: .distantPast, others: [original])
            folder = copy
        }
        let report = try await sync.sync(restored, during: sync.pass(), under: F.privacy(isPrivate: true)) { [] }.report
        #expect(report.stillPrivate.isEmpty)
        #expect(F.files(folder)[F.transcriptPath] == nil)
        #expect(F.files(folder).keys.allSatisfy { !$0.contains("/.openbean-") })
        _ = try await sync.sync(restored, during: sync.pass(), under: F.privacy()) { [F.note(), F.transcript()] }
        #expect(F.files(folder)[F.transcriptPath]?.contains("Priya: Hello") == true)
    }

    @Test func anOlderInterruptedRemovalCanBeRestoredOverANewerOne() throws {
        let f = try F()
        let edit = "My older save"
        let transcripts = f.vault.appendingPathComponent("OpenBean/Transcripts")
        let backup = f.home.appendingPathComponent("Older transcripts")
        try f.sync([F.transcript()])
        let written = try #require(f.read(F.transcriptPath))
        try f.sync([], isPrivate: true) { moment, _ in
            if moment == .checked { try f.write(edit, to: F.transcriptPath) }
            if moment == .exchanged { throw F.Stop() }
        }
        try FileManager.default.copyItem(at: transcripts, to: backup)
        try f.sync([], isPrivate: true)
        try f.write(written, to: F.transcriptPath)
        try f.sync([], isPrivate: true) { moment, _ in
            if moment == .exchanged { throw F.Stop() }
        }
        try FileManager.default.removeItem(at: transcripts)
        try FileManager.default.copyItem(at: backup, to: transcripts)
        let report = try f.sync([], isPrivate: true)
        #expect(f.read(F.transcriptPath) == edit)
        #expect(report.stillPrivate[F.transcriptPath] == [F.id + "/transcript"])
        #expect(f.hidden.isEmpty)
    }

    @Test func removalWithRacingSaveInCopy() async throws {
        let f = try F()
        let library = f.home.appendingPathComponent("library")
        let edit = "Priya: Hello, with my edit"
        let original = try await stoppedRemoval(f, library: library, saving: edit)
        let copy = f.home.appendingPathComponent("Copy")
        try FileManager.default.createDirectory(at: copy.appendingPathComponent("OpenBean"), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: f.vault.appendingPathComponent("OpenBean/Transcripts"),
                                         to: copy.appendingPathComponent("OpenBean/Transcripts"))
        let sync = VaultSync(library: library)
        let second = try await sync.connect(copy, kind: .markdown, names: NoteNames(), since: .distantFuture, others: [original])
        _ = try await sync.sync(second, during: sync.pass(), under: .init(.init())) { [] }
        let restarted = VaultSync(library: library)
        var backlog = try #require(VaultBacklog.load(second.id, in: library))
        let coverage = VaultCoverage(second, known: try await restarted.quotes(of: second.id))
        backlog.open(coverage, present: [F.recording: Date(timeIntervalSince1970: Double(F.recording))], under: .init(.init()))
        backlog.begin()
        let work = backlog.next()
        #expect(work?.isEmpty == true)
        let report = try await restarted.sync(second, during: restarted.pass(), under: .init(.init())) { [] }.report
        backlog.finish(.init(report))
        #expect(F.files(copy)[F.transcriptPath] == nil)
        #expect(F.files(library.appendingPathComponent("vaults/\(second.id)/replaced")).values.contains(edit))
        #expect(backlog.stillPrivate.isEmpty)
        #expect(F.files(f.vault)[F.transcriptPath] != edit)
    }

    @Test func copiedOnlyRemoval() async throws {
        let f = try F()
        let library = f.home.appendingPathComponent("library")
        let original = try await stoppedRemoval(f, library: library)
        let copy = f.home.appendingPathComponent("Copy")
        try FileManager.default.createDirectory(at: copy.appendingPathComponent("OpenBean"), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: f.vault.appendingPathComponent("OpenBean/Transcripts"),
                                         to: copy.appendingPathComponent("OpenBean/Transcripts"))
        let sync = VaultSync(library: library)
        let second = try await sync.connect(copy, kind: .markdown, names: NoteNames(), since: .now, others: [original])
        var backlog = try #require(VaultBacklog.load(second.id, in: library))
        let coverage = VaultCoverage(second, known: try await sync.quotes(of: second.id))
        backlog.open(coverage, present: [F.recording: Date(timeIntervalSince1970: Double(F.recording))], under: .init(.init()))
        if !backlog.isEmpty {
            backlog.begin()
            while let work = backlog.next() {
                #expect(work.isEmpty)
                let report = try await sync.sync(second, during: sync.pass(), under: .init(.init())) { [] }.report
                backlog.finish(.init(report))
            }
        }
        #expect(F.files(copy).isEmpty)
        #expect(backlog.isEmpty)
    }

    @Test func launchWithDeletedWarning() throws {
        let f = try F()
        let d = NoteDestination(id: "state", kind: .obsidian, bookmark: Data(), path: f.vault.path, names: NoteNames(), since: .distantPast)
        let present = [F.recording: Date(timeIntervalSince1970: Double(F.recording))]
        var backlog = VaultBacklog()
        backlog.open(.init(d, known: [:]), present: present, under: .init(.init()))
        backlog.begin()
        _ = backlog.next()
        try f.sync([F.note(), F.transcript()])
        try f.write("Priya: Hello", to: F.transcriptPath)
        let report = try f.sync([], isPrivate: true)
        backlog.finish(.init(report, looked: [F.recording]))
        try #require(!backlog.stillPrivate.isEmpty)
        try backlog.save(d.id, in: f.home)
        try FileManager.default.removeItem(at: f.vault.appendingPathComponent(F.transcriptPath))
        backlog = try #require(VaultBacklog.load(d.id, in: f.home))
        backlog.open(.init(d, known: try f.writer().quotes), present: present, under: .init(.init()))
        if !backlog.isEmpty {
            backlog.begin()
            while backlog.next() != nil {
                backlog.finish(.init(try f.sync([], isPrivate: true), looked: [F.recording]))
            }
        }
        #expect(backlog.stillPrivate.isEmpty)
    }

    private func stoppedRemoval(_ f: F, library: URL, saving edit: String? = nil) async throws -> NoteDestination {
        let vault = f.vault
        let stopped = VaultSync(library: library) { moment, path in
            if moment == .checked, let edit {
                try edit.write(to: vault.appendingPathComponent(path), atomically: true, encoding: .utf8)
            }
            if moment == .exchanged { throw F.Stop() }
        }
        let sync = VaultSync(library: library)
        let first = try await sync.connect(vault, kind: .obsidian, names: NoteNames(), since: .distantPast)
        _ = try await sync.sync(first, during: sync.pass(), under: F.privacy()) { [F.note(), F.transcript()] }
        let report = try await stopped.sync(first, during: stopped.pass(), under: F.privacy(isPrivate: true)) { [] }.report
        try #require(report.failed[F.transcriptPath] != nil)
        return first
    }
}
