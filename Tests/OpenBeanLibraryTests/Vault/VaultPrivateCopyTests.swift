// SPDX-License-Identifier: Apache-2.0

import Foundation
import Testing
@testable import OpenBeanLibrary

struct VaultPrivateCopyTests {
    private typealias F = VaultFixture
    private static let lunch: UInt32 = 1_797_600_000

    private var lunchNote: VaultNote {
        var note = F.transcript("Lunch", id: "\(Self.lunch)#0", text: "[14:00:02] Tom: Soup again")
        note.quotes = [VaultQuote(recording: Self.lunch, times: [2...5], deletions: 0)]
        return note
    }

    private func bothPrivate() -> VaultPrivacy {
        var privacy = F.privacy(isPrivate: true)
        _ = privacy.look(at: Self.lunch, F.file(.private), lines: [], dictated: [])
        return privacy
    }

    private func bothPublic() -> VaultPrivacy {
        var privacy = F.privacy()
        _ = privacy.look(at: Self.lunch, F.file(.personal), lines: [], dictated: [])
        return privacy
    }

    @Test(arguments: [true, false]) func `a private transcript goes although another one can't be read`(isLunchLocked: Bool) async throws {
        let f = try F(), sync = VaultSync(library: f.home.appendingPathComponent("library"))
        let d = try await sync.connect(f.vault, kind: .obsidian, names: NoteNames(), since: .distantPast)
        _ = try await sync.sync(d, during: sync.pass(), under: bothPublic()) { [F.transcript(), lunchNote] }
        let lunchPath = lunchNote.path, (locked, open) = isLunchLocked ? (lunchPath, F.transcriptPath) : (F.transcriptPath, lunchPath)
        let file = f.vault.appendingPathComponent(locked).path
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file)
        let report = try await sync.sync(d, during: sync.pass(), under: bothPrivate()) { [] }.report
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file)
        #expect(f.read(open) == nil)
        #expect(f.read(locked) != nil)
        #expect(report.stillPrivate.keys.contains(locked) || report.failed.keys.contains(locked))

        _ = try await sync.sync(d, during: sync.pass(), under: bothPrivate()) { [] }
        #expect(f.read(locked) == nil)
    }

    @Test func `a file at the place of another folder's copy is the user's own`() async throws {
        let f = try F(), sync = VaultSync(library: f.home.appendingPathComponent("library")), other = f.home.appendingPathComponent("Other")
        try FileManager.default.createDirectory(at: other.appendingPathComponent(".obsidian"), withIntermediateDirectories: true)
        let a = try await sync.connect(f.vault, kind: .obsidian, names: NoteNames(), since: .distantPast)
        let b = try await sync.connect(other, kind: .obsidian, names: NoteNames(), since: .distantPast, others: [a])
        let copy = "OpenBean/Archive/Copy.md"
        for d in [a, b] { _ = try await sync.sync(d, during: sync.pass(), under: F.privacy()) { [F.transcript()] } }
        try f.write(#require(f.read(F.transcriptPath)), to: copy)
        try FileManager.default.createDirectory(at: other.appendingPathComponent("OpenBean/Archive"), withIntermediateDirectories: true)
        try "- Milk\n- Bread\n".write(to: other.appendingPathComponent(copy), atomically: true, encoding: .utf8)
        for privacy in [F.privacy(), F.privacy(isPrivate: true)] {
            for d in [a, b] { _ = try await sync.sync(d, during: sync.pass(), under: privacy) { [] } }
        }

        let again = try await sync.reconnect(b, since: .distantPast, others: [a])
        let left = try await sync.sync(again, during: sync.pass(), under: F.privacy(isPrivate: true)) { [] }.report.stillPrivate
        #expect(left[copy] == nil)
    }
}
