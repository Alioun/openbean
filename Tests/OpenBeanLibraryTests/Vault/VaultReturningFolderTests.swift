// SPDX-License-Identifier: Apache-2.0

import Foundation
import Testing
@testable import OpenBeanLibrary

struct VaultReturningFolderTests {
    private typealias F = VaultFixture
    private static let lunch: UInt32 = 1_797_600_000

    private var lunchNote: VaultNote {
        var note = F.transcript("Lunch", id: "\(Self.lunch)#0", text: "[14:00:02] Tom: Soup again")
        note.quotes = [VaultQuote(recording: Self.lunch, times: [2...5], deletions: 0)]
        return note
    }

    /// The offer is public. The lunch has nothing to do with it.
    private func privacy(isLunchPrivate: Bool) -> VaultPrivacy {
        var privacy = F.privacy()
        _ = privacy.look(at: Self.lunch, F.file(isLunchPrivate ? .private : .personal), lines: [], dictated: [])
        return privacy
    }

    @Test func `turning a folder on again doesn't bring in what nobody could identify in another one`() async throws {
        let f = try F(), sync = VaultSync(library: f.home.appendingPathComponent("library")), other = f.home.appendingPathComponent("Other")
        try FileManager.default.createDirectory(at: other.appendingPathComponent(".obsidian"), withIntermediateDirectories: true)
        let a = try await sync.connect(f.vault, kind: .obsidian, names: NoteNames(), since: .distantPast)
        let b = try await sync.connect(other, kind: .obsidian, names: NoteNames(), since: .distantPast, others: [a])
        for d in [a, b] { _ = try await sync.sync(d, during: sync.pass(), under: privacy(isLunchPrivate: false)) { [F.transcript(), lunchNote] } }
        let changed = try #require(f.read(F.transcriptPath)).replacing("Priya", with: "Priya K.")
        try changed.write(to: other.appendingPathComponent(F.transcriptPath), atomically: true, encoding: .utf8)
        try f.write(changed.components(separatedBy: "---\n").dropFirst(2).joined(separator: "---\n"), to: F.transcriptPath)
        for d in [a, b] { _ = try await sync.sync(d, during: sync.pass(), under: privacy(isLunchPrivate: true)) { [] } }

        let again = try await sync.reconnect(b, since: .distantPast, others: [a])
        let left = try await sync.sync(again, during: sync.pass(), under: privacy(isLunchPrivate: true)) { [] }.report.stillPrivate
        #expect(left == [:])
    }

    @Test func `a note that the user deleted has no path anymore, and one that is back has`() async throws {
        let f = try F(), sync = VaultSync(library: f.home.appendingPathComponent("library"))
        let d = try await sync.connect(f.vault, kind: .obsidian, names: NoteNames(), since: .distantPast)
        func run() async throws { _ = try await sync.sync(d, during: sync.pass(), under: F.privacy()) { [F.note()] } }
        try await run()
        #expect(try await sync.paths(of: d.id) == [F.id: F.path])
        let text = try #require(f.read())
        try FileManager.default.removeItem(at: f.vault.appendingPathComponent(F.path))
        for _ in 0..<2 { try await run() }
        #expect(try await sync.paths(of: d.id) == [F.id: ""])
        #expect(f.read() == nil)

        try f.write(text, to: F.path)
        try await run()
        #expect(try await sync.paths(of: d.id) == [F.id: F.path])
    }
}
