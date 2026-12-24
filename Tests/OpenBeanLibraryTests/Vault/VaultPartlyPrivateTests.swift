// SPDX-License-Identifier: Apache-2.0

import Foundation
import Testing
@testable import OpenBeanLibrary

struct VaultPartlyPrivateTests {
    private typealias F = VaultFixture
    private let unknown = VaultPrivacy(.init())
    private let id = F.id + "/transcript"
    private let first = VaultQuote(recording: F.recording, times: [0...60], deletions: 0)
    private let both = VaultQuote(recording: F.recording, times: [0...60, 3600...3660], deletions: 0)

    private func privacy(_ labels: ConversationLabel...) -> VaultPrivacy {
        var privacy = VaultPrivacy(.init())
        let file = labels.count == 1 ? F.file(labels[0]) : F.file(labels[0], labels[1])
        _ = privacy.look(at: F.recording, file, lines: [], dictated: [])
        return privacy
    }

    private func transcript(_ quote: VaultQuote, text: String = "[10:15:02] Priya: Hello") -> VaultNote {
        var note = F.transcript(text: text)
        note.quotes = [quote]
        return note
    }

    @discardableResult
    private func run(_ f: F, _ notes: [VaultNote], _ privacy: VaultPrivacy,
                     _ reached: @escaping (VaultWriter.Moment, String) throws -> Void = { _, _ in }) throws -> VaultReport {
        var writer = try f.writer(reached)
        return try writer.sync(notes, under: privacy, during: VaultGate().pass())
    }

    /// A transcript of two parts went, and one part is public again.
    private func split(_ f: F) throws -> String {
        try run(f, [transcript(both, text: "[10:15:02] Priya: Hello\n[11:15:02] Priya: Secret")], privacy(.personal, .personal))
        let longer = try #require(f.read(F.transcriptPath))
        try run(f, [], privacy(.private, .private))
        try #require(f.read(F.transcriptPath) == nil)
        return longer
    }

    @Test(arguments: [false, true])
    func thePublicPartOfAWithdrawnTranscriptStays(stops: Bool) throws {
        let f = try F(), longer = try split(f)
        if stops {
            try run(f, [transcript(first)], privacy(.personal, .private)) { moment, _ in if moment == .exchanged { throw F.Stop() } }
        } else {
            try run(f, [transcript(first)], privacy(.personal, .private))
        }
        let short = try #require(f.read(F.transcriptPath))
        for _ in 0..<2 {
            let report = try run(f, [], unknown)
            #expect(report.removed.isEmpty)
            #expect(report.stillPrivate.isEmpty)
            #expect(f.read(F.transcriptPath) == short)
        }
        // An older copy still has the other part.
        try f.write(longer, to: "OpenBean/Transcripts/Backup.md")
        #expect(try run(f, [], unknown).stillPrivate.keys.sorted() == ["OpenBean/Transcripts/Backup.md"])
        try f.write(longer, to: F.transcriptPath)
        #expect(try run(f, [], unknown).stillPrivate.keys.sorted() == [F.transcriptPath, "OpenBean/Transcripts/Backup.md"])
    }

    @Test func thePublicPartGoesOnceItIsPrivateToo() throws {
        let f = try F()
        _ = try split(f)
        try run(f, [transcript(first)], privacy(.personal, .private))
        let short = try #require(f.read(F.transcriptPath))
        #expect(try run(f, [], privacy(.private, .private)).removed == [F.transcriptPath])
        try f.write(short, to: F.transcriptPath)
        let report = try run(f, [], unknown)
        #expect(f.read(F.transcriptPath) == nil || report.stillPrivate[F.transcriptPath] == [id])
    }

    @Test func theUserTakesThePublicPartAwayWhileItBecomesPrivate() throws {
        let f = try F()
        _ = try split(f)
        try run(f, [transcript(first)], privacy(.personal, .private))
        let short = try #require(f.read(F.transcriptPath))
        try FileManager.default.removeItem(at: f.vault.appendingPathComponent(F.transcriptPath))
        try run(f, [], privacy(.private, .private))
        try f.write(short, to: F.transcriptPath)
        let report = try run(f, [], unknown)
        #expect(f.read(F.transcriptPath) == nil || report.stillPrivate[F.transcriptPath] == [id])
    }

    /// The recording came back from the recorder, so its speech counts anew. The deleted one stays private for good.
    @Test func aTranscriptOfARecordingThatCameBackStays() throws {
        let f = try F()
        try run(f, [F.transcript()], F.privacy())
        try run(f, [], F.privacy(isPrivate: true))
        var again = F.transcript(text: "[10:15:02] Priya: Hello again")
        again.quotes = [VaultQuote(recording: F.recording, times: [2...5], deletions: 1)]
        try run(f, [again], F.privacy(try deletedOnce(f)))
        #expect(f.read(F.transcriptPath)?.contains("Hello again") == true)
        #expect(try run(f, [], VaultPrivacy(try deletedOnce(f))).removed.isEmpty)
        #expect(f.read(F.transcriptPath)?.contains("Hello again") == true)
    }

    private func deletedOnce(_ f: F) throws -> DeletedPrivateTimes {
        let library = f.home.appendingPathComponent("library-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: VaultSync.states(in: library).appendingPathComponent("any"), withIntermediateDirectories: true)
        try DeletedPrivateTimes.willDelete(F.recording, F.file(.private), lines: [], dictated: [], in: library)
        return try DeletedPrivateTimes.load(in: library)
    }

    @Test func anExactCopyOfThePublicPartIsNotReported() throws {
        let f = try F(), copy = "OpenBean/Transcripts/Backup.md"
        _ = try split(f)
        try run(f, [transcript(first)], privacy(.personal, .private))
        try f.write(try #require(f.read(F.transcriptPath)), to: copy)
        for _ in 0..<2 { #expect(try run(f, [], unknown).stillPrivate.isEmpty) }
        try f.write(try #require(f.read(copy)) + "\nMine", to: copy)
        #expect(try run(f, [], unknown).stillPrivate == [copy: [id]])
    }

    /// The first run after picking a folder can have too many recordings to look at all of them.
    @Test(arguments: [false, true])
    func thePublicPartStaysInAPickedCopy(isWithdrawnElsewhere: Bool) async throws {
        let f = try F(), sync = VaultSync(library: f.home.appendingPathComponent("library"))
        func make(_ name: String) throws -> URL {
            let folder = f.home.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: folder.appendingPathComponent(".obsidian"), withIntermediateDirectories: true)
            return folder
        }
        let a = try await sync.connect(f.vault, kind: .obsidian, names: NoteNames(), since: .distantPast)
        let b = try await sync.connect(make("Other"), kind: .obsidian, names: NoteNames(), since: .distantPast, others: [a])
        let long = transcript(both), short = transcript(first, text: "[10:15:02] Priya: Hello there")
        for destination in isWithdrawnElsewhere ? [a, b] : [a] {
            _ = try await sync.sync(destination, during: sync.pass(), under: privacy(.personal, .personal)) { [long] }
            _ = try await sync.sync(destination, during: sync.pass(), under: privacy(.private, .private)) { [] }
        }
        _ = try await sync.sync(a, during: sync.pass(), under: privacy(.personal, .private)) { [short] }

        let copy = f.home.appendingPathComponent("Copy")
        try FileManager.default.copyItem(at: f.vault, to: copy)
        let picked = try await sync.connect(copy, kind: .obsidian, names: NoteNames(), since: .distantPast, others: [a, b])
        _ = try await sync.sync(picked, during: sync.pass(), under: unknown) { [] }
        // The other destination doesn't know that this part is public again, so it counts as withdrawn there.
        #expect(FileManager.default.fileExists(atPath: copy.appendingPathComponent(F.transcriptPath).path) == !isWithdrawnElsewhere)
    }

    @Test func aFailedCleanupKeepsAnObservedDeletion() throws {
        let f = try F()
        try f.sync([F.transcript()])
        let original = try #require(f.read(F.transcriptPath))
        let removal = try f.writer().temporary(for: F.transcriptPath, id: id + "/removal")
        try f.sync([], isPrivate: true)
        try f.sync([F.transcript()])
        try FileManager.default.removeItem(at: f.vault.appendingPathComponent(F.transcriptPath))
        for _ in 0..<2 { try f.sync([F.transcript()]) }

        try f.write(original, to: removal)
        let store = f.state.appendingPathComponent("replaced")
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: store.path)
        #expect(try !f.sync([F.transcript()]).failed.isEmpty)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: store.path)
        try f.sync([], isPrivate: true)
        #expect(try f.sync([F.transcript()]).written.isEmpty)
        #expect(f.read(F.transcriptPath) == nil)
    }

    @Test(arguments: [("Shortcut.md", "[[Shortcut]]"), ("Mine/Shortcut.md", "[[Shortcut]]"), ("Mine/Shortcut.md", "[[Mine/Shortcut|the offer]]"),
                      ("Mine/Shortcut.md", "[[shortcut#Summary]]"), ("Mine/Shortcut.md", "[offer](Shortcut.md)")])
    func aLinkToALinkedFileStopsTheRename(link: String, target: String) throws {
        let f = try F()
        try f.sync([F.note()])
        try FileManager.default.createDirectory(at: f.vault.appendingPathComponent("Mine"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: f.vault.appendingPathComponent(link).path, withDestinationPath: f.vault.appendingPathComponent(F.path).path)
        try f.write("See \(target).", to: "Plan.md")
        try f.sync([F.note("Other")])
        #expect(f.read(F.path) != nil)
        #expect(f.read(F.path.replacing("Stadtwerke offer", with: "Other")) == nil)
    }

    @Test func aWikilinkThroughALinkedFolderInAnotherFolderStopsTheRename() throws {
        let f = try F()
        try f.sync([F.note()])
        try FileManager.default.createDirectory(at: f.vault.appendingPathComponent("Mine"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: f.vault.appendingPathComponent("Mine/Shortcut").path, withDestinationPath: "../OpenBean/Work")
        try f.write("See [[Shortcut/2026-12-18 1015 Stadtwerke offer]].", to: "Plan.md")
        try f.sync([F.note("Other")])
        #expect(f.read(F.path) != nil)
    }

    @Test func anUnrelatedLinkedFileLeavesTheRenameAlone() throws {
        let f = try F()
        try f.sync([F.note()])
        try f.write("Mine", to: "Mine/Own.md")
        try FileManager.default.createSymbolicLink(atPath: f.vault.appendingPathComponent("Shortcut.md").path, withDestinationPath: "Mine/Own.md")
        try f.write("See [[Shortcut]].", to: "Plan.md")
        try f.sync([F.note("Other")])
        #expect(f.read(F.path) == nil)
        #expect(f.read(F.path.replacing("Stadtwerke offer", with: "Other")) != nil)
    }

    private enum Event: String, CaseIterable {
        case shortCopy, longCopy, shortReturns, longReturns, edit, copyEditToOtherFolder, delete, makePrivate, makePublic, knownRun, unrelatedRun
    }

    /// Starts from a transcript whose first part is public again or always was, and plays every short order of what can happen to it
    /// and its copies.
    @Test(arguments: [false, true])
    func noOrderHidesTheSecretPartOrTakesThePublicOne(wasWithdrawn: Bool) throws {
        let length = Int(ProcessInfo.processInfo.environment["OPENBEAN_VAULT_ORDER_LENGTH"] ?? "") ?? 3
        let f = try F(), long = try wasWithdrawn ? split(f) : nil, place = F.transcriptPath, files = FileManager.default
        try run(f, [transcript(first)], privacy(.personal, .private))
        let short = try #require(f.read(place)), saved = f.home.appendingPathComponent("saved")
        try files.createDirectory(at: saved, withIntermediateDirectories: true)
        for folder in [f.vault, f.state] { try files.copyItem(at: folder, to: saved.appendingPathComponent(folder.lastPathComponent)) }

        func problem(in order: [Event]) throws -> String? {
            let other = f.home.appendingPathComponent("Other vault"), otherState = f.home.appendingPathComponent("Other state")
            let copy = "OpenBean/Archive/Edited copy.md", copiedFile = other.appendingPathComponent(copy)
            defer {
                try? files.removeItem(at: other)
                try? files.removeItem(at: otherState)
            }
            for folder in [f.vault, f.state] {
                try files.removeItem(at: folder)
                try files.copyItem(at: saved.appendingPathComponent(folder.lastPathComponent), to: folder)
            }
            // What the library says about the first part, and what the last run with a look at it saw
            var isPrivate = false, sawPrivate = false
            var copied: String?
            for event in order {
                switch event {
                case .shortCopy: try f.write(short, to: "OpenBean/Transcripts/Short.md")
                case .longCopy: try f.write(try #require(long), to: "OpenBean/Transcripts/Long.md")
                case .shortReturns: try f.write(short, to: place)
                case .longReturns: try f.write(try #require(long), to: place)
                case .edit: if let text = f.read(place) { try f.write(text.replacing("Hello", with: "Hello there"), to: place) }
                case .copyEditToOtherFolder:
                    if let text = f.read(place), text.contains("Hello there") {
                        try files.createDirectory(at: copiedFile.deletingLastPathComponent(), withIntermediateDirectories: true)
                        try text.write(to: copiedFile, atomically: true, encoding: .utf8)
                        copied = text
                    }
                case .delete: try? files.removeItem(at: f.vault.appendingPathComponent(place))
                case .makePrivate: isPrivate = true
                case .makePublic: isPrivate = false
                case .knownRun, .unrelatedRun:
                    let before = f.files, report: VaultReport
                    if event == .knownRun {
                        sawPrivate = isPrivate
                        report = try run(f, isPrivate ? [] : [transcript(first)], privacy(isPrivate ? .private : .personal, .private))
                    } else {
                        report = try run(f, [], unknown)
                    }
                    for (path, text) in f.files where !path.hasPrefix(".") {
                        let isReported = report.stillPrivate[path] != nil
                        if text.contains("Secret") || sawPrivate && text.contains("Hello"), !isReported { return "\(path) went unreported" }
                        if !sawPrivate, text == short, isReported { return "\(path) is reported although it is public" }
                    }
                    if !sawPrivate, before.contains(where: { $0.value == short && f.files[$0.key] == nil }) { return "a public transcript went" }
                    if let copied {
                        var writer = try VaultWriter(root: other, kind: .markdown, state: otherState, others: [f.state])
                        let report = try writer.sync([], under: privacy(sawPrivate ? .private : .personal, .private), during: VaultGate().pass())
                        if (try? String(contentsOf: copiedFile, encoding: .utf8)) != copied { return "the edited copy changed" }
                        if copied.contains("Secret") || sawPrivate && copied.contains("Hello"), report.stillPrivate[copy]?.contains(id) != true {
                            return "the edited copy in the other folder went unreported"
                        }
                    }
                }
            }
            return nil
        }

        let events = Event.allCases.filter { long != nil || ![.longCopy, .longReturns].contains($0) }
        func visit(_ order: [Event]) throws {
            if order.last == .knownRun || order.last == .unrelatedRun, let problem = try problem(in: order) {
                Issue.record("\(order.map(\.rawValue).joined(separator: ", ")): \(problem)")
                return
            }
            if order.count < length { for event in events where event != order.last { try visit(order + [event]) } }
        }
        try visit([])
    }
}
