// SPDX-License-Identifier: Apache-2.0

import Foundation
import Testing
@testable import OpenBeanLibrary

struct VaultRecoveryRegressionTests {
    private typealias F = VaultFixture
    private let day: TimeInterval = 86_400

    enum Version: CaseIterable { case missing, present, olderInTheStore, expired }

    @Test(arguments: Version.allCases)
    func recoveryRestoresAMissingVersion(_ version: Version) throws {
        let f = try F(), files = FileManager.default
        let start = Date(timeIntervalSince1970: 1_798_500_000), late = "Late user save"
        let store = ReplacedFiles(state: f.state)
        try f.write("First user save")
        let editor = try FileHandle(forWritingTo: f.vault.appendingPathComponent(F.path))
        defer { try? editor.close() }
        try store.keep(f.vault.appendingPathComponent(F.path), from: F.path, at: start)
        try F.save(late, through: editor)
        let held = f.state.appendingPathComponent(".held-files")
        let heldPath = try #require(F.files(held).first { $0.value == late }?.key)
        try files.setAttributes([.modificationDate: start.addingTimeInterval(day)], ofItemAtPath: held.appendingPathComponent(heldPath).path)
        store.purge(at: start.addingTimeInterval(day))
        try #require(f.kept.contains(late))
        if version == .olderInTheStore {
            try store.keepCopy(Data("Different version".utf8), from: F.path, at: start.addingTimeInterval(2 * day))
        }

        let restored = f.home.appendingPathComponent("Restored")
        try files.copyItem(at: f.state, to: restored)
        let copy = ReplacedFiles(state: restored)
        if version == .missing {
            let path = try #require(F.files(copy.folder).first { $0.value == late }?.key)
            let directory = try #require(path.split(separator: "/").first)
            try files.removeItem(at: copy.folder.appendingPathComponent(String(directory)))
        }
        let originalVersions = F.files(copy.folder)
        let now = start.addingTimeInterval(Double(version == .expired ? 32 : 3) * day)
        copy.purge(at: now)
        let recovered = F.files(copy.folder)
        #expect(F.files(restored.appendingPathComponent(".held-files")).isEmpty)
        #expect(recovered.values.filter { $0 == late }.count == (version == .expired ? 0 : 1))
        if version == .present || version == .olderInTheStore { #expect(recovered == originalVersions) }
        copy.purge(at: now)
        #expect(F.files(copy.folder) == recovered)
        if version != .expired {
            copy.purge(at: start.addingTimeInterval(30 * day))
            #expect(F.files(copy.folder).values.contains(late))
        }
        copy.purge(at: start.addingTimeInterval(32 * day))
        #expect(!F.files(copy.folder).values.contains(late))
    }

    enum Scan: CaseIterable {
        case sourceFirst, copyFirst, sourceFirstAfterRestart, copyFirstAfterRestart

        var sourceFirst: Bool { self == .sourceFirst || self == .sourceFirstAfterRestart }
        var restarts: Bool { self == .sourceFirstAfterRestart || self == .copyFirstAfterRestart }
    }

    @Test(arguments: [false, true], Scan.allCases)
    func aMovedTranscriptWarnsAcrossFolders(pickedBefore: Bool, scan: Scan) async throws {
        let source = try F(), target = try F(), library = source.home.appendingPathComponent("Library")
        var sync = VaultSync(library: library)
        let first = try await sync.connect(source.vault, kind: .obsidian, names: NoteNames(), since: .distantPast)
        let original = F.transcript(), publicID: UInt32 = 1_797_590_000
        var other = F.transcript("Other", id: "\(publicID)#0", text: "[10:15:02] Priya: Public")
        other.quotes = [VaultQuote(recording: publicID, times: [2...5], deletions: 0)]
        let publicNote = other
        func privacy(_ hidden: Bool) -> VaultPrivacy {
            var privacy = F.privacy(isPrivate: hidden)
            _ = privacy.look(at: publicID, F.file(.personal), lines: [], dictated: [])
            return privacy
        }
        func run(_ destination: NoteDestination, hiding: Bool) async throws -> VaultReport {
            try await sync.sync(destination, during: sync.pass(), under: privacy(hiding)) {
                hiding ? [publicNote] : [original, publicNote]
            }.report
        }
        _ = try await run(first, hiding: false)
        let text = try #require(source.read(original.path)).replacing(original.id, with: publicNote.id)
            .replacing("Hello", with: "Hello (corrected)")
        try source.write(text, to: original.path)
        _ = try await run(first, hiding: false)
        let path = "OpenBean/Archive/Copy.md"
        if !pickedBefore {
            try target.write(try #require(source.read(publicNote.path)), to: publicNote.path)
            try target.write(text, to: path)
        }
        let second = try await sync.connect(target.vault, kind: .markdown, names: NoteNames(), since: .distantPast, others: [first])
        if pickedBefore {
            _ = try await run(second, hiding: false)
            try target.write(text, to: path)
        }
        try source.write(text, to: path)
        for turn in 0..<2 {
            if scan.restarts { sync = VaultSync(library: library) }
            for destination in scan.sourceFirst ? [first, second] : [second, first] {
                let report = try await run(destination, hiding: true)
                let folder = destination.id == first.id ? source : target
                #expect(folder.read(path) == text)
                #expect(report.stillPrivate[path]?.contains(original.id) == true, "scan \(turn + 1)")
                if destination.id == first.id { #expect(report.stillPrivate[original.path]?.contains(original.id) == true) }
                #expect(report.stillPrivate[publicNote.path] == nil)
                #expect(folder.read(publicNote.path)?.contains("Priya: Public") == true)
            }
        }
    }
}
