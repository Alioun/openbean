// SPDX-License-Identifier: Apache-2.0

import Foundation
import Testing
@testable import OpenBeanLibrary

struct VaultSpeechRecheckTests {
    private typealias F = VaultFixture

    @Test(arguments: [false, true], [false, true])
    func aFolderSeenBeforeTheEditedOriginalGetsItsPrivacyWarning(sourceFirst: Bool, restart: Bool) async throws {
        for copies in 1...2 { try await checkRecheck(sourceFirst: sourceFirst, restart: restart, copies: copies) }
    }

    enum Obstacle: CaseIterable { case unread, unavailable }

    @Test(arguments: Obstacle.allCases)
    func aBlockedFolderDoesNotGetTheSameRecheckAgain(_ obstacle: Obstacle) async throws {
        try await checkRecheck(sourceFirst: false, restart: false, copies: 1, obstacle: obstacle)
    }

    private func checkRecheck(sourceFirst: Bool, restart: Bool, copies: Int, obstacle: Obstacle? = nil) async throws {
        let source = try F(), targets = try (0..<copies).map { _ in try F() }
        let library = source.home.appendingPathComponent("Library")
        var sync = VaultSync(library: library)
        var destinations: [NoteDestination] = []
        for folder in targets {
            let dest = try await sync.connect(folder.vault, kind: .markdown, names: NoteNames(), since: .distantPast, others: destinations)
            destinations.append(dest)
        }
        let targetIDs = Set(destinations.map(\.id))
        let first = try await sync.connect(source.vault, kind: .obsidian, names: NoteNames(), since: .distantPast, others: destinations)
        destinations.insert(first, at: sourceFirst ? 0 : destinations.endIndex)
        let active = Set(destinations.map(\.id))
        let original = F.transcript(), originalID = try #require(VaultID.recording(of: original.id)), publicID: UInt32 = 1_797_590_000
        var other = F.transcript("Other", id: "\(publicID)#0", text: "[10:15:02] Priya: Public")
        other.quotes = [VaultQuote(recording: publicID, times: [2...5], deletions: 0)]
        let publicNote = other, recordings: Set<UInt32> = [originalID, publicID]
        func privacy(_ hidden: Bool) -> VaultPrivacy {
            var privacy = F.privacy(isPrivate: hidden)
            _ = privacy.look(at: publicID, F.file(.personal), lines: [], dictated: [])
            return privacy
        }
        func run(_ destination: NoteDestination, hiding: Bool) async throws -> VaultReport {
            try await sync.sync(destination, during: sync.pass(), under: privacy(hiding), activeDestinations: destinations) {
                hiding ? [publicNote] : [original, publicNote]
            }.report
        }
        for destination in destinations { _ = try await run(destination, hiding: false) }
        let text = try #require(source.read(original.path)).replacing(original.id, with: publicNote.id)
            .replacing("Hello", with: "Hello (corrected)")
        let path = "OpenBean/Archive/Copy.md"
        try source.write(text, to: original.path)
        for target in targets { try target.write(text, to: path) }

        var backlogs = Dictionary(uniqueKeysWithValues: active.map { ($0, VaultBacklog()) })
        for destination in destinations {
            let report = try await run(destination, hiding: true)
            backlogs[destination.id]?.finish(.init(report, looked: recordings))
        }
        if restart { sync = VaultSync(library: library) }
        let work = try await sync.speechRechecks(in: active, recordings: recordings)
        #expect(Set(work.keys) == (sourceFirst ? [] : targetIDs))
        for (id, recheck) in work {
            #expect(recheck == [originalID])
            #expect(backlogs[id]?.addSpeechRecheck(recheck) == true)
            try backlogs[id]?.save(id, in: library)
        }
        if restart {
            sync = VaultSync(library: library)
            for id in work.keys {
                let saved = try #require(VaultBacklog.load(id, in: library))
                backlogs[id] = saved
            }
        }
        if let obstacle {
            let target = try #require(targets.first)
            let destination = try #require(destinations.first { targetIDs.contains($0.id) })
            let id = destination.id, file = target.vault.appendingPathComponent(path)
            let attempt = backlogs[id]?.next()
            #expect(attempt?.recordings == [originalID])
            switch obstacle {
            case .unread:
                try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
                defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path) }
                let report = try await run(destination, hiding: true)
                #expect(report.failed[path] != nil)
                backlogs[id]?.finish(.init(report, looked: recordings))
                #expect(try await sync.speechRechecks(in: active, recordings: recordings).isEmpty)
            case .unavailable:
                try target.evict(path)
                defer { try? target.evict(path, back: true) }
                await #expect(throws: VaultProblem.self) { try await run(destination, hiding: true) }
                #expect(try await sync.speechRechecks(in: active, recordings: recordings).isEmpty)
                sync = VaultSync(library: library)
                let stillNeeded = try await sync.speechRechecks(in: active, recordings: recordings)
                let recheck = try #require(stillNeeded[id])
                #expect(backlogs[id]?.addSpeechRecheck(recheck) == false)
            }
            backlogs[id]?.begin()
        }
        let before = targets.map { F.stamps($0.vault) }
        for destination in destinations where backlogs[destination.id]?.next() != nil {
            let report = try await run(destination, hiding: true)
            #expect(report.written.isEmpty)
            #expect(report.removed.isEmpty)
            backlogs[destination.id]?.finish(.init(report, looked: recordings))
        }
        #expect(targets.map { F.stamps($0.vault) } == before)
        #expect(backlogs[first.id]?.stillPrivate[original.path] == [original.id])
        for id in targetIDs { #expect(backlogs[id]?.stillPrivate[path] == [original.id]) }
        for backlog in backlogs.values {
            #expect(backlog.stillPrivate[publicNote.path] == nil)
            #expect(backlog.isEmpty)
        }

        let stable = ([source] + targets).map { F.stamps($0.vault) }
        for _ in 0..<2 {
            #expect(try await VaultSync(library: library).speechRechecks(in: active, recordings: recordings).isEmpty)
            for destination in destinations {
                let report = try await run(destination, hiding: true)
                #expect(report.written.isEmpty)
                #expect(report.removed.isEmpty)
            }
            #expect(([source] + targets).map { F.stamps($0.vault) } == stable)
            #expect(try await sync.speechRechecks(in: active, recordings: recordings).isEmpty)
        }
    }
}
