// SPDX-License-Identifier: Apache-2.0

import Foundation
import Testing
@testable import OpenBeanLibrary

struct VaultOrderTests {
    @Test(arguments: ["Archive", "Work", "Mine"], [false, true])
    func unreadFileOrders(folder: String, stripBeforeRead: Bool) throws {
        try VaultUnreadableTests.checkUnreadMove(folder: folder, strips: stripBeforeRead)
    }

    fileprivate enum Start: String, CaseIterable {
        case fresh, published, removed, waitingRename
    }

    private enum Event: String, CaseIterable {
        case originalReturns, editedCopyReturns, copyAtAnotherName, backupAtRenameTarget, replaceMovedOriginal, deleteVisible
        case makePrivate, makePublic, knownRun, unrelatedRun, withdrawnUnrelatedRun
        case prepared, recorded, exchanged, kept, originalReturnsDuringRemoval
        case hiddenReturns, evictHidden, downloadHidden
    }

    private struct Snapshot: Hashable {
        let files: [String: String]
        let records: [String: String]
        let kept: Set<String>
        let expectations: [Bool]
    }

    private struct SearchKey: Hashable {
        let snapshot: Snapshot
        let remaining: Int
    }

    private struct Result {
        var orders = 1
        var failures: [String: [Event]]
    }

    @Test func evidenceSettlesAfterAnInterruptedWrite() throws {
        let orders: [[Event]] = [
            [.copyAtAnotherName, .unrelatedRun, .exchanged],
            [.exchanged, .deleteVisible, .editedCopyReturns],
            [.exchanged, .unrelatedRun, .copyAtAnotherName],
        ]
        for order in orders {
            var trial = try Trial.prepare(VaultFixture(), start: .published)
            for event in order {
                let played = try trial.play(event)
                try #require(played)
            }
            #expect(try trial.settle().isEmpty, "\(order)")
        }
    }

    @Test(arguments: [false, true])
    func restoringWrittenBytesIntoAReplacementUsesItsLastObservedRole(readReplacement: Bool) throws {
        let fixture = try VaultFixture(), note = VaultFixture.transcript(), moved = "OpenBean/Mine.md"
        try fixture.sync([note])
        let original = try #require(fixture.read(note.path))
        try fixture.move(note.path, to: moved)
        try fixture.edit(moved) { _ in "My transcript" }
        try fixture.write("Shopping list", to: note.path)
        if readReplacement { #expect(try fixture.sync([note]).edited == [note.path: [note.id]]) }

        try fixture.edit(note.path) { _ in original }
        let updated = VaultFixture.transcript(text: "New public words")
        let report = try fixture.sync([updated])
        if readReplacement {
            #expect(report.edited == [note.path: [note.id]])
            #expect(fixture.read(note.path) == original)
        } else {
            #expect(report.written == [note.path])
            #expect(fixture.read(note.path)?.contains("New public words") == true)
        }
        #expect(fixture.read(moved) == "My transcript")
        #expect(Set(fixture.files.keys) == [note.path, moved])
    }

    @Test(arguments: [false, true])
    func twoReturnedCopiesStayTheUsersWhenTheirTranscriptBecomesPublic(deleteBeforeWriting: Bool) throws {
        let fixture = try VaultFixture(), note = VaultFixture.transcript()
        _ = try fixture.sync([note])
        let text = try #require(fixture.read(note.path))
        #expect(try fixture.sync([], isPrivate: true).removed == [note.path])
        let name = note.path.split(separator: "/").last!
        var copies = ["OpenBean/Work/\(name)", "OpenBean/Personal/\(name)"]
        for path in copies { try fixture.write(text, to: path) }
        let updated = VaultFixture.transcript(text: "New public words")
        let numbered = note.path.replacing(".md", with: " 2.md")
        let privateReport = try fixture.sync([], isPrivate: true)
        #expect(privateReport.removed.isEmpty)
        #expect(privateReport.stillPrivate == Dictionary(uniqueKeysWithValues: copies.map { ($0, [note.id]) }))
        if deleteBeforeWriting {
            try FileManager.default.removeItem(at: fixture.vault.appendingPathComponent(copies.removeFirst()))
            let report = try fixture.sync([], isPrivate: true)
            #expect(report.removed.isEmpty)
            #expect(report.stillPrivate[copies[0]] == [note.id])
        }
        #expect(try fixture.sync([updated]).written == [numbered])
        for path in copies {
            #expect(fixture.read(path) == text)
            try FileManager.default.removeItem(at: fixture.vault.appendingPathComponent(path))
            #expect(try fixture.sync([updated]).written.isEmpty)
            #expect(fixture.read(numbered)?.contains("New public words") == true)
        }
    }

    @Test func unreadableOriginalDefersTheReturn() throws {
        let fixture = try VaultFixture(), note = VaultFixture.transcript()
        try fixture.sync([note])
        let text = try #require(fixture.read(note.path))
        #expect(try fixture.sync([], isPrivate: true).removed == [note.path])
        let archive = "OpenBean/Archive/\(fixture.vault.appendingPathComponent(note.path).lastPathComponent)"
        try fixture.write(text, to: note.path)
        try fixture.write(text, to: archive)
        let original = fixture.vault.appendingPathComponent(note.path).path
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: original)
        #expect(fixture.read(note.path) == nil)
        let unrelated = VaultFixture.note("Unrelated", id: "1797590000#0")
        var backlog = VaultBacklog(.init(recordings: [VaultFixture.recording, 1_797_590_000], days: ["2026-12-18"]))
        for _ in 0..<2 {
            backlog.begin()
            _ = backlog.next()
            let report = try fixture.sync([unrelated], isPrivate: true)
            #expect(report.removed.isEmpty)
            #expect(report.failed[note.path] != nil)
            #expect(fixture.read(archive) == text)
            #expect(fixture.read(unrelated.path) != nil)
            backlog.finish(.init(report))
            var nextRun = backlog
            nextRun.begin()
            #expect(nextRun.next() == .init(recordings: [VaultFixture.recording]))
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: original)
        let report = try fixture.sync([], isPrivate: true)
        #expect(report.removed == [note.path])
        #expect(report.stillPrivate == [archive: [note.id]])
        #expect(fixture.read(archive) == text)
    }

    @Test(arguments: [false, true])
    func unreadableFirstWriteDoesNotCreateAnotherNote(wantedName: Bool) throws {
        let fixture = try VaultFixture(), other = try VaultFixture(), note = VaultFixture.note()
        try other.sync([note])
        let text = try #require(other.read(note.path))
        let path = wantedName ? note.path : "OpenBean/Archive/An earlier title.md"
        try fixture.write(text, to: path)
        if !wantedName { try fixture.sync([]) }
        let file = fixture.vault.appendingPathComponent(path).path
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file)
        let pending = try fixture.sync([note])
        #expect(pending.written.isEmpty)
        #expect(pending.failed[path] != nil)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file)
        #expect(try fixture.sync([note]).written.isEmpty)
        #expect(fixture.files == [path: text])
    }

    @Test func unreadableUnrelatedFileDoesNotBlockAReturn() throws {
        let fixture = try VaultFixture(), note = VaultFixture.transcript()
        try fixture.sync([note])
        let text = try #require(fixture.read(note.path))
        #expect(try fixture.sync([], isPrivate: true).removed == [note.path])
        let unrelated = "OpenBean/Archive/Shopping list.md"
        try fixture.write("Shopping list", to: unrelated)
        try fixture.sync([])
        let locked = fixture.vault.appendingPathComponent(unrelated).path
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked)
        let returned = "OpenBean/Archive/\(fixture.vault.appendingPathComponent(note.path).lastPathComponent)"
        try fixture.write(text, to: returned)
        let report = try fixture.sync([], isPrivate: true)
        #expect(report.removed == [returned])
        #expect(report.failed[unrelated] != nil && report.unfinished.isEmpty && report.stillPrivate.isEmpty)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: locked)
        #expect(fixture.read(unrelated) == "Shopping list")
    }

    @Test func aRetryOfAWaitingRenameKeepsTheOriginalRecoveryDate() throws {
        let fixture = try VaultFixture()
        let trial = try Trial.prepare(fixture, start: .waitingRename)
        let first = try trial.run(knows: true)
        let before = VaultFixture.stamps(fixture.state)
        let nextMinute = Date.now.addingTimeInterval(60)
        var writer = try fixture.writer()
        writer.clock = { nextMinute }
        let retry = try writer.sync([Trial.other], under: VaultFixture.privacy(isPrivate: true), during: VaultGate().pass())
        #expect(!first.unfinished.isEmpty && retry.unfinished == first.unfinished)
        #expect(VaultFixture.stamps(fixture.state) == before)
    }

    @Test(arguments: Start.allCases)
    fileprivate func shortOrders(start: Start) throws {
        let environment = ProcessInfo.processInfo.environment
        if let selected = environment["OPENBEAN_VAULT_ORDER_START"], start.rawValue != selected { return }
        let depth = Int(environment["OPENBEAN_VAULT_ORDER_LENGTH"] ?? "") ?? 3
        let fixture = try VaultFixture()
        let initial = try Trial.prepare(fixture, start: start)
        let ordersStart = ContinuousClock.now
        var verified: [Snapshot: Set<String>] = [:], searched: [SearchKey: Result] = [:]
        let fm = FileManager.default

        // Checkpoints preserve file numbers. All file changes in the trial use moves, exchanges or fresh writes.
        func checkpoint(_ source: URL, to destination: URL) throws {
            try fm.createDirectory(at: destination, withIntermediateDirectories: false)
            for entry in try fm.contentsOfDirectory(at: source, includingPropertiesForKeys: [.isDirectoryKey]) {
                let target = destination.appendingPathComponent(entry.lastPathComponent)
                if try entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true {
                    try checkpoint(entry, to: target)
                } else {
                    try fm.linkItem(at: entry, to: target)
                }
            }
        }

        func visit(_ trial: Trial, remaining: Int) throws -> Result {
            let snapshot = trial.snapshot
            let key = SearchKey(snapshot: snapshot, remaining: remaining)
            if let result = searched[key] { return result }
            let next = remaining > 0 ? trial.nextEvents() : []
            let saved = fixture.home.appendingPathComponent("prefix-\(remaining)")
            let folders = [fixture.state, fixture.vault]
            defer { if !next.isEmpty { try? fm.removeItem(at: saved) } }
            if !next.isEmpty {
                try fm.createDirectory(at: saved, withIntermediateDirectories: false)
                for folder in folders where fm.fileExists(atPath: folder.path) {
                    try checkpoint(folder, to: saved.appendingPathComponent(folder.lastPathComponent))
                }
            }
            let problems: Set<String>
            if let earlier = verified[snapshot] {
                problems = earlier
            } else {
                problems = try trial.settle()
                verified[snapshot] = problems
            }
            var result = Result(failures: Dictionary(uniqueKeysWithValues: problems.map { ($0, []) }))
            for event in next {
                for folder in folders {
                    if fm.fileExists(atPath: folder.path) { try fm.removeItem(at: folder) }
                    let copy = saved.appendingPathComponent(folder.lastPathComponent)
                    if fm.fileExists(atPath: copy.path) { try checkpoint(copy, to: folder) }
                }
                var branch = trial
                if try branch.play(event) {
                    let child = try visit(branch, remaining: remaining - 1)
                    result.orders += child.orders
                    for (problem, order) in child.failures where order.count + 1 < (result.failures[problem]?.count ?? Int.max) {
                        result.failures[problem] = [event] + order
                    }
                }
            }
            searched[key] = result
            return result
        }

        let result = try visit(initial, remaining: depth)
        print("Vault orders \(start.rawValue), length \(depth): \(result.orders) (\(verified.count) states) in \(ordersStart.duration(to: .now))")
        for (problem, order) in result.failures.sorted(by: { $0.key < $1.key }) {
            Issue.record("\(start.rawValue), \(order.map(\.rawValue).joined(separator: ", ")): \(problem)")
        }
    }

    private struct Trial {
        typealias F = VaultFixture
        static let speech = "ShortOrderSpeech"
        static let edit = "Words the user put in this transcript."
        static let hiddenEdit = "Words the user put in the hidden file."
        static let other = F.note("Unrelated", id: "987654321#0")
        static let copy = "OpenBean/Transcripts/Backup.md"
        static let renamed = F.transcript("New title", text: "\(speech) 0")
        static let index = "index.md"

        let f: F
        let original: String
        let hidden: String
        let start: Start
        var isPrivate: Bool
        var appRemoved: Bool
        var managed: Bool
        var userDeleted = false
        var owesEdit = false
        var owesHiddenEdit = false
        var triedWrite = false
        var lastRunWasUnknown = false
        var unreportedRacingReturn = false

        static func prepare(_ f: F, start: Start) throws -> Self {
            let isPrivate = start == .removed || start == .waitingRename
            let original: String
            if start == .fresh {
                original = ""
            } else {
                try f.sync([Self.note(), Self.other])
                original = try #require(f.read(F.transcriptPath))
            }
            let hidden = try f.writer().temporary(for: F.transcriptPath, id: F.id + "/transcript")
            if isPrivate { try f.sync([], isPrivate: true) }
            if start == .waitingRename {
                let renamed = F.note("Renamed", id: Self.other.id)
                let old = try #require(f.read(Self.other.path))
                try f.write(original + "\n" + Self.edit, to: F.transcriptPath)
                try f.write("An unrelated index", to: Self.index)
                try f.sync([renamed], isPrivate: true) { moment, path in
                    if moment == .exchanged, path == Self.other.path {
                        try f.write(old + "\nA racing save", to: renamed.path)
                        try f.evict(Self.index)
                    }
                }
            }
            var trial = Self(f: f, original: original, hidden: hidden, start: start, isPrivate: isPrivate,
                             appRemoved: isPrivate, managed: start == .published)
            if start == .waitingRename {
                _ = try trial.run(knows: false)
                trial.managed = true
                trial.owesEdit = true
                trial.lastRunWasUnknown = true
            }
            return trial
        }

        static func note(_ version: Int = 0) -> VaultNote { F.transcript(text: "\(speech) \(version)") }

        /// A restarted writer sees the vault and the saved record bytes. Archives matter to the assertions by their contents.
        var snapshot: Snapshot {
            let state = F.files(f.state)
            return Snapshot(files: f.files, records: state.filter {
                !$0.key.hasPrefix("replaced/") && !$0.key.hasPrefix(".held-displacements/") && !$0.key.hasPrefix(".held-files/")
            },
                            kept: Set(state.filter { $0.key.hasPrefix("replaced/") }.values),
                            expectations: [isPrivate, appRemoved, managed, userDeleted, owesEdit, owesHiddenEdit, triedWrite,
                                           lastRunWasUnknown, unreportedRacingReturn])
        }

        var evicted: String {
            let path = f.vault.appendingPathComponent(hidden)
            return "OpenBean/Transcripts/.\(path.lastPathComponent).icloud"
        }

        func nextEvents() -> [Event] {
            let visible = f.read(F.transcriptPath)
            let hasHidden = f.read(hidden) != nil, hasEvicted = f.read(evicted) != nil
            return Event.allCases.filter { event in
                switch event {
                case .originalReturns: start != .fresh && visible == nil
                case .editedCopyReturns: start != .fresh && visible?.contains(Self.edit) != true
                case .copyAtAnotherName: start != .fresh && f.read(Self.copy) == nil
                case .backupAtRenameTarget: start == .published && !hasEvicted && !isPrivate && visible == original && f.read(Self.renamed.path) == nil
                case .replaceMovedOriginal: start == .published && visible == original && f.read(Self.copy) == nil
                case .deleteVisible: visible != nil
                case .makePrivate: !isPrivate
                case .makePublic: isPrivate
                case .knownRun, .unrelatedRun: !hasEvicted
                case .withdrawnUnrelatedRun:
                    !hasEvicted && appRemoved && visible != nil && start != .waitingRename
                case .prepared, .recorded, .exchanged, .kept:
                    !hasEvicted && (isPrivate ? visible != nil && event != .prepared : !userDeleted)
                case .originalReturnsDuringRemoval:
                    !hasEvicted && isPrivate && visible?.contains(Self.speech) == true && visible?.contains(Self.edit) == false
                case .hiddenReturns: (start != .fresh || triedWrite) && !hasHidden && !hasEvicted
                case .evictHidden: hasHidden
                case .downloadHidden: hasEvicted
                }
            }
        }

        mutating func play(_ event: Event) throws -> Bool {
            let visible = f.read(F.transcriptPath)
            if event == .unrelatedRun || event == .withdrawnUnrelatedRun { lastRunWasUnknown = true }
            if event == .knownRun { lastRunWasUnknown = false }
            switch event {
            case .originalReturns:
                guard start != .fresh, visible == nil else { return false }
                try f.write(original, to: F.transcriptPath)
            case .editedCopyReturns:
                guard start != .fresh, visible?.contains(Self.edit) != true else { return false }
                try f.write((visible ?? original) + "\n" + Self.edit, to: F.transcriptPath)
                owesEdit = true
            case .copyAtAnotherName:
                guard start != .fresh, f.read(Self.copy) == nil else { return false }
                try f.write(original, to: Self.copy)
            case .backupAtRenameTarget:
                var writer = try f.writer { moment, path in
                    if moment == .recorded, path == F.transcriptPath { throw F.Stop() }
                }
                let report = try writer.sync([Self.other, Self.renamed], under: F.privacy(), during: VaultGate().pass())
                guard report.failed[F.transcriptPath] != nil, f.read(F.transcriptPath) == original else { return false }
                try f.write(original, to: Self.renamed.path)
            case .replaceMovedOriginal:
                try f.move(F.transcriptPath, to: Self.copy)
                try f.write(Self.edit, to: F.transcriptPath)
                owesEdit = true
            case .deleteVisible:
                guard let visible else { return false }
                try FileManager.default.removeItem(at: f.vault.appendingPathComponent(F.transcriptPath))
                if managed { userDeleted = true }
                managed = false
                if visible.contains(Self.edit) { owesEdit = false }
            case .makePrivate, .makePublic:
                let next = event == .makePrivate
                guard isPrivate != next else { return false }
                isPrivate = next
            case .knownRun, .unrelatedRun:
                _ = try run(knows: event == .knownRun)
                if event == .knownRun, !isPrivate {
                    triedWrite = true
                    appRemoved = false
                    if !userDeleted, f.read(F.transcriptPath) != nil { managed = true }
                }
            case .withdrawnUnrelatedRun:
                let gate = VaultGate()
                var writer = try f.writer { moment, _ in
                    if moment == .read { gate.withdraw() }
                }
                do {
                    _ = try writer.sync([Self.other], under: VaultPrivacy(.init()), during: gate.pass())
                    return false
                } catch is VaultPass.Withdrawn {}
            case .prepared, .recorded, .exchanged, .kept:
                let moment: VaultWriter.Moment = switch event {
                case .prepared: .prepared
                case .recorded: .recorded
                case .exchanged: .exchanged
                default: .kept
                }
                var stopped = false
                _ = try run(knows: true, version: 1) { now, path in
                    if now == moment, path == F.transcriptPath {
                        stopped = true
                        throw F.Stop()
                    }
                }
                guard stopped else { return false }
                if !isPrivate {
                    triedWrite = true
                    appRemoved = false
                    if event == .exchanged || visible == original && visible != nil { managed = true }
                }
            case .originalReturnsDuringRemoval:
                guard let visible else { return false }
                let fixture = f
                var restored = false
                let report = try run(knows: true) { moment, path in
                    if moment == .exchanged, path == F.transcriptPath {
                        restored = true
                        try fixture.write(visible, to: path)
                    }
                }
                guard restored else { return false }
                appRemoved = true
                if f.read(F.transcriptPath) != nil, report.stillPrivate[F.transcriptPath] == nil {
                    unreportedRacingReturn = true
                }
            case .hiddenReturns:
                guard start != .fresh || triedWrite, f.read(hidden) == nil, f.read(evicted) == nil else { return false }
                let text = start == .fresh ? Self.speech : original
                try f.write(text + "\n" + Self.hiddenEdit, to: hidden)
                owesHiddenEdit = true
            case .evictHidden:
                guard f.read(hidden) != nil else { return false }
                try f.evict(hidden)
            case .downloadHidden:
                guard f.read(evicted) != nil else { return false }
                try f.evict(hidden, back: true)
            }
            // A run takes a file there for the note, whatever its speech may do, and deleting it is then the user's decision.
            if [.knownRun, .unrelatedRun, .withdrawnUnrelatedRun, .prepared, .recorded, .exchanged, .kept, .originalReturnsDuringRemoval].contains(event), f.read(F.transcriptPath) != nil {
                managed = true
            }
            if visible?.contains(Self.speech) == true, f.read(F.transcriptPath) == nil, event != .deleteVisible {
                appRemoved = true
                managed = false
                userDeleted = false
            }
            return true
        }

        func run(knows: Bool, version: Int = 0, _ reached: @escaping (VaultWriter.Moment, String) throws -> Void = { _, _ in }) throws -> VaultReport {
            var writer = try f.writer(reached)
            let notes = knows && !isPrivate ? [Self.other, Self.note(version)] : [Self.other]
            return try writer.sync(notes, under: knows ? F.privacy(isPrivate: isPrivate) : VaultPrivacy(.init()), during: VaultGate().pass())
        }

        func settle() throws -> Set<String> {
            var problems: Set<String> = []
            if unreportedRacingReturn { problems.insert("original returned during removal without a warning") }
            let renameBackup = f.read(F.transcriptPath) == nil ? nil : f.read(Self.renamed.path)
            let knows = !lastRunWasUnknown
            if f.read(evicted) != nil {
                do {
                    if try run(knows: knows).failed[hidden] == nil { problems.insert("evicted hidden file went unreported") }
                } catch VaultProblem.notDownloaded(let path) {
                    if path != hidden { problems.insert("download warning named a different file") }
                }
                try f.evict(hidden, back: true)
            }

            func checkPrivacy(_ report: VaultReport) {
                let speech = f.files.filter { $0.value.contains(Self.speech) }
                if speech.keys.contains(where: { report.stillPrivate[$0] == nil && report.failed[$0] == nil }) {
                    let hiddenSpeech = speech.keys.contains(hidden) && report.failed[hidden] == nil
                    problems.insert(hiddenSpeech ? "hidden private speech went unreported" : "visible private speech went unreported")
                }
            }

            let last = try run(knows: knows)
            if knows ? isPrivate : appRemoved { checkPrivacy(last) }
            let settled = knows ? last : try run(knows: true)
            if isPrivate { checkPrivacy(settled) }
            if !isPrivate, f.read(F.transcriptPath) == Self.edit, settled.edited[F.transcriptPath] != [Self.note().id] {
                problems.insert("the replacement at the recorded name went unreported")
            }
            // OpenBean can take a restored file away again before it knows that the speech is allowed.
            let userDeleted = userDeleted && !last.removed.contains(F.transcriptPath)
            if !isPrivate, !userDeleted, !f.files.contains(where: { !$0.key.contains("/.") && $0.value.contains(Self.speech) }) {
                problems.insert("public transcript did not return")
            }
            if userDeleted, f.read(F.transcriptPath) != nil {
                // A manual restore may already have put a file back at that path. Only an OpenBean write counts.
                if last.written.contains(F.transcriptPath) || settled.written.contains(F.transcriptPath) {
                    problems.insert("OpenBean rewrote a transcript the user deleted")
                }
            }
            let texts = Array(f.files.values) + f.kept
            if let renameBackup, f.read(Self.renamed.path) != renameBackup { problems.insert("backup at the interrupted rename target changed") }
            if owesEdit, !texts.contains(where: { $0.contains(Self.edit) }) { problems.insert("user's visible edit disappeared") }
            if owesHiddenEdit, !texts.contains(where: { $0.contains(Self.hiddenEdit) }) { problems.insert("user's hidden edit disappeared") }
            if start == .waitingRename, !texts.contains(where: { $0.contains("A racing save") }) { problems.insert("user's renamed edit disappeared") }

            let before = [F.stamps(f.vault), F.stamps(f.state)]
            let again = try run(knows: true)
            if before != [F.stamps(f.vault), F.stamps(f.state)] || !again.written.isEmpty || !again.removed.isEmpty
                || again.stillPrivate != settled.stillPrivate || again.edited != settled.edited
                || again.failed != settled.failed || again.unfinished != settled.unfinished {
                problems.insert("second run changed files or warnings")
            }
            return problems
        }
    }
}
