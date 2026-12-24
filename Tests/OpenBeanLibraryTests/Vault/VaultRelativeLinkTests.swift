// SPDX-License-Identifier: Apache-2.0

import Foundation
import Testing
@testable import OpenBeanLibrary

struct VaultRelativeLinkTests {
    private typealias F = VaultFixture
    private let copy = "OpenBean/Archive/Copy.md"

    // MARK: A transcript that another destination had

    /// The user brings it back from a backup, without the id, before or after they connect the second folder.
    @Test(arguments: [false, true])
    func aRestoredTranscriptOfAnotherDestinationIsReported(isThereBefore: Bool) async throws {
        let f = try F(), sync = VaultSync(library: f.home.appendingPathComponent("library")), other = f.home.appendingPathComponent("Other")
        try FileManager.default.createDirectory(at: other.appendingPathComponent(".obsidian"), withIntermediateDirectories: true)
        let a = try await sync.connect(f.vault, kind: .obsidian, names: NoteNames(), since: .distantPast)
        _ = try await sync.sync(a, during: sync.pass(), under: F.privacy()) { [F.transcript()] }
        let body = try #require(f.read(F.transcriptPath)).components(separatedBy: "---\n").dropFirst(2).joined(separator: "---\n")
        func restore() throws {
            let url = other.appendingPathComponent(copy)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try body.replacing("Priya", with: "Priya K.").write(to: url, atomically: true, encoding: .utf8)
        }
        _ = try await sync.sync(a, during: sync.pass(), under: F.privacy(isPrivate: true)) { [] }

        if isThereBefore { try restore() }
        let b = try await sync.connect(other, kind: .obsidian, names: NoteNames(), since: .distantPast, others: [a])
        if !isThereBefore {
            #expect(try await sync.sync(b, during: sync.pass(), under: F.privacy(isPrivate: true)) { [] }.report == VaultReport())
            try restore()
        }
        for _ in 0..<2 {
            let report = try await sync.sync(b, during: sync.pass(), under: F.privacy(isPrivate: true)) { [] }.report
            #expect(report.stillPrivate[copy] == [F.id + "/transcript"])
        }
        // The next run looks at its recording, whatever the run is about.
        #expect(try await sync.quotes(of: b.id)[F.id + "/transcript"] == VaultQuote.any(in: F.id + "/transcript"))
        // Nobody warns once it is public again.
        #expect(try await sync.sync(b, during: sync.pass(), under: F.privacy()) { [] }.report.stillPrivate.isEmpty)
    }

    // MARK: Links through linked files

    private func link(_ f: F, _ path: String, to destination: String) throws {
        let url = f.vault.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: url.path, withDestinationPath: destination)
    }

    /// Whether a changed title moves the note
    private func renames(_ f: F) throws -> Bool {
        let report = try f.sync([F.note("Other"), F.transcript()])
        #expect(report.failed.isEmpty)
        return f.read(F.path) == nil
    }

    @Test(arguments: ["[[./Shortcut]]", "[[../Mine/Shortcut]]", "[[./Shortcut.md]]", "[[./Shortcut#Summary|the offer]]", "[go](./Shortcut.md)"])
    func aRelativeLinkToALinkedNoteStopsTheRename(target: String) throws {
        let f = try F()
        try f.sync([F.note(), F.transcript()])
        try link(f, "Mine/Shortcut.md", to: f.vault.appendingPathComponent(F.path).path)
        try f.write("See \(target).", to: "Mine/Plan.md")
        #expect(try !renames(f))
    }

    @Test func aRelativeLinkToAnotherLinkedNoteLeavesTheRenameAlone() throws {
        let f = try F()
        try f.sync([F.note(), F.transcript()])
        try f.write("Mine", to: "Mine/Own.md")
        try link(f, "Mine/Shortcut.md", to: "Own.md")
        try f.write("See [[./Shortcut]].", to: "Mine/Plan.md")
        #expect(try renames(f))
    }

    /// An editor can take the link from the place of the alias or from where the file is.
    @Test(arguments: [("../../../My vault/Offers/", false), ("../Offers/", false), ("../Nowhere/", true)])
    func aRelativeLinkInALinkedFileCanStartAtEitherPlace(start: String, isFree: Bool) throws {
        let f = try F(), index = f.home.appendingPathComponent("Shared/Lists/Deep/Index.md")
        try f.sync([F.note(), F.transcript()])
        // The end of this path isn't the note's.
        try link(f, "Offers/Offer.md", to: f.vault.appendingPathComponent(F.path).path)
        try FileManager.default.createDirectory(at: index.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "See [the offer](<\(start)Offer.md>).".write(to: index, atomically: true, encoding: .utf8)
        try link(f, "Mine/Index.md", to: index.path)
        #expect(try renames(f) == isFree)
    }
}
