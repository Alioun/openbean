// SPDX-License-Identifier: Apache-2.0

import Foundation
import Testing
@testable import OpenBeanLibrary

struct VaultPrivacyReportTests {
    private typealias F = VaultFixture
    private static let lunch: UInt32 = 1_797_600_000
    private let lunchID = "\(lunch)#0/transcript"

    /// The second folder has only the transcript of a public lunch
    private var lunchNote: VaultNote {
        var note = F.transcript("Lunch", id: "\(Self.lunch)#0", text: "[14:00:02] Tom: Soup again")
        note.quotes = [VaultQuote(recording: Self.lunch, times: [2...5], deletions: 0)]
        return note
    }

    private func privacy() -> VaultPrivacy {
        var privacy = F.privacy(isPrivate: true)
        _ = privacy.look(at: Self.lunch, F.file(.personal), lines: [], dictated: [])
        return privacy
    }

    private func change(_ lunch: String, in f: F, _ text: (_ offer: String, _ lunch: String) -> String) async throws -> [String: Set<String>] {
        let sync = VaultSync(library: f.home.appendingPathComponent("library")), other = f.home.appendingPathComponent("Other")
        try FileManager.default.createDirectory(at: other.appendingPathComponent(".obsidian"), withIntermediateDirectories: true)
        let a = try await sync.connect(f.vault, kind: .obsidian, names: NoteNames(), since: .distantPast)
        _ = try await sync.sync(a, during: sync.pass(), under: F.privacy()) { [F.transcript()] }
        let offer = try #require(f.read(F.transcriptPath))
        _ = try await sync.sync(a, during: sync.pass(), under: privacy()) { [] }

        let b = try await sync.connect(other, kind: .obsidian, names: NoteNames(), since: .distantPast, others: [a])
        _ = try await sync.sync(b, during: sync.pass(), under: privacy()) { [lunchNote] }
        let url = other.appendingPathComponent(lunch)
        try text(offer, String(contentsOf: url, encoding: .utf8)).write(to: url, atomically: true, encoding: .utf8)
        _ = try await sync.sync(b, during: sync.pass(), under: privacy()) { [] }
        return try await sync.sync(b, during: sync.pass(), under: privacy()) { [] }.report.stillPrivate
    }

    private let path = "OpenBean/Transcripts/2026-12-18 1015 Lunch (transcript).md"

    private static func withoutProperties(_ text: String) -> String { text.components(separatedBy: "---\n").dropFirst(2).joined(separator: "---\n") }

    @Test func aPrivateTranscriptOverAPublicOneIsReported() async throws {
        let left = try await change(path, in: F()) { offer, _ in Self.withoutProperties(offer).replacing("Priya", with: "Priya K.") }
        #expect(left[path]?.contains(F.id + "/transcript") == true)
    }

    /// The id says which transcript it is, and so does its text when the user removed the id only.
    @Test(arguments: [false, true])
    func aChangedPublicTranscriptIsNotReported(hasID: Bool) async throws {
        let left = try await change(path, in: F()) { _, lunch in hasID ? lunch.replacing("Tom", with: "Tom B.") : Self.withoutProperties(lunch) }
        #expect(left.isEmpty)
    }
}
