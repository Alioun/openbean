// SPDX-License-Identifier: Apache-2.0

import Foundation
@testable import OpenBeanLibrary
@testable import OpenBeanVoice
import Testing

private let sequenceSeeds = {
    let environment = ProcessInfo.processInfo.environment, first = UInt64(environment["FIRST"] ?? "") ?? 0
    return first..<(first + (UInt64(environment["OPENBEAN_SEQUENCE_SEED_COUNT"] ?? "") ?? 40))
}()
private let movesUnreadFiles = ProcessInfo.processInfo.environment["OPENBEAN_SEQUENCE_UNREAD_MOVES"] != "0"

/// Plays made-up weeks in which everything that changes notes happens in random order: recordings come, get new cuts and labels, go
/// and come back, while the user edits, moves, copies and brings back notes, takes the id, all properties or OpenBean's marks out of them, links to
/// them, picks folders and turns the notes off and on, and the app stops halfway.
///
/// After each run it looks into the folder like the user. What a file has can be told by the words in it.
@MainActor
struct VaultSequenceTests {
    /// To try hundreds of other seeds, add `.serialized`. Each week keeps a thread waiting for files, and a process has at most 512.
    @Test(arguments: sequenceSeeds) func `no order of events leaves private speech in a note or loses the user's text`(seed: UInt64) async throws {
        try await checkWeek(seed)
    }

    @Test func aRestoredTranscriptCanBringEarlierRecordingsIntoTheSameRun() async throws {
        try await checkWeek(18_563, allowsUndo: false)
    }

    private func checkWeek(_ seed: UInt64, allowsUndo: Bool = true) async throws {
        let startsWithCopy = seed % 13 == 0
        let week = try await Week(seed: seed, includesInitialRecordings: startsWithCopy)
        if startsWithCopy {
            switch seed % 65 {
            case 0: try await week.swapTranscriptLabels()
            case 13: try await week.changeCopyIDAfterStop()
            case 26: try await week.undoBackupEdit()
            case 39: try await week.downloadWithTheSameWords(.renamedInCopy)
            default: try await week.retimeWithoutChangingTheNote(.saveAndSync)
            }
        }
        // A long week can hide what went wrong early on.
        for _ in 0..<(10 + seed % 4 * 15) { try await week.play(allowsUndo: allowsUndo) }
        try await week.finish()
        #expect(week.problems.isEmpty, "\(week.story.joined(separator: "\n"))")
    }

    enum Archive: CaseIterable { case unchanged, renamedInCopy, newInOriginal }

    @Test(arguments: Archive.allCases)
    func aCopyKeepsItsWarningWhenTheRecordingReturnsWithTheSameWords(_ archive: Archive) async throws {
        let week = try await Week(seed: 39, includesInitialRecordings: true)
        try await week.downloadWithTheSameWords(archive)
        #expect(week.problems.isEmpty, "\(week.story.joined(separator: "\n"))")
    }

    enum OriginalObservation: CaseIterable { case unchanged, saveAndSync, saveAndPick }

    @Test(arguments: OriginalObservation.allCases)
    func anOriginalUsesNewQuoteTimesWithTheSameBytes(_ observation: OriginalObservation) async throws {
        let week = try await Week(seed: 52, includesInitialRecordings: true)
        try await week.retimeWithoutChangingTheNote(observation)
        #expect(week.problems.isEmpty, "\(week.story.joined(separator: "\n"))")
    }

    @Test func aReplacedTranscriptKeepsItsSpeechWhenLabelsSwap() async throws {
        let week = try await Week(seed: 0)
        try await week.swapTranscriptLabels()
        #expect(week.problems.isEmpty, "\(week.story.joined(separator: "\n"))")
    }

    @Test(arguments: [false, true])
    func aCopyKeepsItsSpeechAfterAnInterruptedUpdateAndIDChange(duplicate: Bool) async throws {
        let week = try await Week(seed: 0, includesInitialRecordings: true)
        try await week.changeCopyIDAfterStop(duplicate: duplicate)
        #expect(week.problems.isEmpty, "\(week.story.joined(separator: "\n"))")
    }

    @Test(arguments: [false, true])
    func identicalAtomicEditsSharePrivateSpeechAfterAnIDChange(scanBeforeCopying: Bool) async throws {
        let week = try await Week(seed: 0)
        try await week.atomicEditAndCopy(scanBeforeCopying: scanBeforeCopying)
    }

    @Test func undoingAnEditBeforeReconnectKeepsTheBackup() async throws {
        let week = try await Week(seed: 0)
        try await week.undoBackupEdit()
        #expect(week.problems.isEmpty, "\(week.story.joined(separator: "\n"))")
    }

    @Test func copiesStayKnownAcrossEditsAndDisappearFromSettingsWhenDeleted() async throws {
        let week = try await Week(seed: 0)
        try await week.copyThenStrip()
        #expect(week.problems.isEmpty, "\(week.story.joined(separator: "\n"))")
    }

    @Test(arguments: [false, true], [false, true])
    func aMovedTranscriptKeepsItsWarning(sourceFirst: Bool, withMarkers: Bool) async throws {
        let week = try await Week(seed: 39, includesInitialRecordings: true)
        try await week.moveEditedTranscript(sourceFirst: sourceFirst, withMarkers: withMarkers)
    }

    @Test func aCombinedFileWarnsUntilDeletedAndTheAppRestarts() async throws {
        let week = try await Week(seed: 0)
        try await week.combineThenDelete()
        #expect(week.problems.isEmpty, "\(week.story.joined(separator: "\n"))")
    }

    @Test(arguments: [false, true])
    func aCopyOfAnInterruptedRemovalIsCleanedUp(finishOriginal: Bool) async throws {
        let week = try await Week(seed: 0)
        try await week.copyInterruptedRemoval(finishOriginal: finishOriginal)
        #expect(week.problems.isEmpty, "\(week.story.joined(separator: "\n"))")
    }

    @Test func aSecondMacCanWriteTheTranscriptUnderANewName() async throws {
        let week = try await Week(seed: 0)
        try await week.secondMac()
        #expect(week.problems.isEmpty, "\(week.story.joined(separator: "\n"))")
    }

    enum SyncStateFile: CaseIterable { case listing, memory, record }

    @Test(arguments: SyncStateFile.allCases)
    func theSameSyncReadsDamagedStateAgain(_ damaged: SyncStateFile) async throws {
        let library = try VaultLibrary()
        let sync = VaultSync(library: library.folder)
        let folder = library.vault
        let destination = try await sync.connect(folder, kind: .markdown, names: NoteNames(), since: .distantPast)
        let states = VaultSync.states(in: library.folder), state = states.appendingPathComponent(destination.id)
        let note = VaultNote(id: "1797590000#0", folder: "OpenBean/Work", name: "First") { _ in
            .init(NoteContent(properties: [], sections: []))
        }
        let another = VaultNote(id: note.id, folder: "OpenBean/Work", name: "First") { _ in
            .init(NoteContent(properties: [.init("title", .text("Updated"))], sections: []))
        }
        let privacy = VaultPrivacy(.init())
        #expect(try await sync.sync(destination, during: sync.pass(), under: privacy) { [note] }.report.written == [note.path])
        let path = folder.appendingPathComponent(note.path), original = try Data(contentsOf: path)
        let file: URL
        switch damaged {
        case .listing: file = state.appendingPathComponent("known-files.json")
        case .memory: file = states.appendingPathComponent(".file-evidence.json")
        case .record:
            file = try #require(FileManager.default.contentsOfDirectory(at: state.appendingPathComponent("notes"), includingPropertiesForKeys: nil).first)
        }
        try Data("damaged".utf8).write(to: file)
        if damaged == .record {
            #expect(try await sync.paths(of: destination.id)[note.id] == "")
            #expect(try await sync.sync(destination, during: sync.pass(), under: privacy) { [another] }.report.written.isEmpty)
        } else {
            await #expect(throws: DecodingError.self) {
                try await sync.sync(destination, during: sync.pass(), under: privacy) { [another] }
            }
        }
        #expect(try Data(contentsOf: path) == original)
    }

    @Test(arguments: [false, true])
    func aRenameWaitsForAnEvictedNoteAndPreservesUserLinks(absolute: Bool) async throws {
        let week = try await Week(seed: 0)
        try await week.downloadBeforeRenaming(absolute: absolute)
        #expect(week.problems.isEmpty, "\(week.story.joined(separator: "\n"))")
    }

    @Test(arguments: [VaultWriter.Moment.read, .recorded, .checked, .exchanged, .kept], [false, true])
    func aRestartCompletesRemovalAndReportsRacingEdits(moment: VaultWriter.Moment, saving: Bool) async throws {
        let week = try await Week(seed: 0)
        try await week.restartRemoval(stoppingAt: moment, saving: saving)
    }

    enum OriginalSave: CaseIterable { case once, stops, repeated }

    @Test(arguments: OriginalSave.allCases)
    func originalBytesSavedAfterTheMoveStillLeaveTheVault(_ save: OriginalSave) async throws {
        let week = try await Week(seed: 0)
        try await week.saveOriginalDuringRemoval(save)
    }

    @Test(arguments: [false, true], [false, true])
    func aRestoredTranscriptStaysPendingAcrossAnInterruptedRun(withdrawn: Bool, edited: Bool) async throws {
        let week = try await Week(seed: 0)
        try await week.restoreBeforeInterruption(withdrawn: withdrawn, edited: edited)
    }

    @Test func aTitleCanReturnToAPreviouslyDeclinedName() async throws {
        let week = try await Week(seed: 0)
        try await week.renameAfterTitleReturns()
    }

    @Test func aBackupAtAnInterruptedRenamesTargetStaysTheUsers() async throws {
        let week = try await Week(seed: 0, includesInitialRecordings: true)
        try await week.restoreAtAnInterruptedRenamesTarget()
        #expect(week.problems.isEmpty, "\(week.story.joined(separator: "\n"))")
    }

    @Test(arguments: VaultWriter.Moment.allCases.map { ($0, false) } + [(.kept, true)])
    func aSaveAndDeletionAcrossAStoppedRun(moment: VaultWriter.Moment, hiddenSave: Bool) throws {
        let library = try VaultLibrary()
        let id = UInt32(VaultLibrary.monday.timeIntervalSince1970)
        let ref = ConversationRef(recording: id, uid: 0)
        let noteID = VaultID.conversation(ref)
        let state = library.home.appendingPathComponent("Writer")
        let path = "OpenBean/Personal/Test.md", file = library.vault.appendingPathComponent(path)
        let save = "The user's new words."
        var privacy = VaultPrivacy(DeletedPrivateTimes())
        library.record(VaultLibrary.monday, "First")
        _ = privacy.look(at: id, library.files[id], lines: library.transcripts[id]!.spoken, dictated: [])
        func note(_ text: String) -> VaultNote {
            VaultNote(id: noteID, folder: "OpenBean/Personal", name: "Test") { _ in
                .init(NoteContent(properties: [.init("openbean_id", .text(noteID))],
                                  sections: [.init(key: "summary", body: text)]))
            }
        }
        var writer = try VaultWriter(root: library.vault, kind: .markdown, state: state)
        _ = try writer.sync([note("First words.")], under: privacy, during: VaultGate().pass())
        let wanted = [note("Changed words.")]
        let temporary = library.vault.appendingPathComponent(writer.temporary(for: path, id: noteID))
        let secondSave = "The user's words that a sync tool brought back."
        var stopped = false
        writer.reached = { step, _ in
            if hiddenSave {
                if step == .kept { try secondSave.write(to: temporary, atomically: true, encoding: .utf8) }
                return
            }
            // After the final comparison the note can still receive a save from an editor.
            if step == (moment == .kept ? moment : .checked) {
                try save.write(to: file, atomically: true, encoding: .utf8)
            }
            if step == moment {
                stopped = true
                throw Disturbance.Stop()
            }
        }
        _ = try writer.sync(wanted, under: privacy, during: VaultGate().pass())
        if hiddenSave {
            #expect(visibleNotes(in: state).values.contains(secondSave))
            return
        }
        #expect(stopped)
        let beforeDelete = try? String(contentsOf: file, encoding: .utf8)
        if beforeDelete != nil { try FileManager.default.removeItem(at: file) }
        writer = try VaultWriter(root: library.vault, kind: .markdown, state: state)
        for _ in 0..<2 {
            let report = try writer.sync(wanted, under: privacy, during: VaultGate().pass())
            #expect(visibleNotes(in: library.vault).isEmpty)
            #expect(report.edited.isEmpty && report.stillPrivate.isEmpty)
        }
        // If the user deleted their visible save, it need not be kept. A displaced save must be.
        if moment == .exchanged {
            #expect(visibleNotes(in: state).values.contains(save))
        }
    }
}

/// Every line has a text of its own that says where it is from, such as `q1797586500t120q`.
private struct Line: Hashable, CustomStringConvertible {
    /// When the lines of a group begin. Some groups also have one inside the first line and one across the next two.
    static let group = [0, 10, 20], overlaps = [3, 15]
    /// The lines that fill the pause after a group
    static let pause = [100, 200, 300, 400, 500]

    var recording: UInt32
    var second: Int
    var span: ClosedRange<Double> { Double(second)...Double(second) + (second % 600 == 3 ? 2 : 8) }
    var description: String { "q\(recording)t\(second)q" }

    static func all(in text: String) -> Set<Line> {
        Set(text.matches(of: #/q(\d+)t(\d+)q/#).map { Line(recording: UInt32($0.1)!, second: Int($0.2)!) })
    }
}

private extension String {
    /// The lines that only a transcript has. They begin with the time.
    var transcriptLines: Set<Line> { Line.all(in: split(separator: "\n").filter { $0.starts(with: #/\[\d/#) }.joined(separator: "\n")) }

    /// The marked sections that have lines
    var speechSections: [String] { matches(of: #/<!-- openbean:\w+ -->(?s:.*?)<!-- \/openbean -->/#).map { String($0.0) }.filter { !Line.all(in: $0).isEmpty } }

    /// Whether the id or the marks still tell what the lines in the text are from
    var tellsItsNote: Bool {
        let lines = Line.all(in: self), transcript = transcriptLines
        guard !lines.isEmpty else { return true }
        guard let id = NoteDocument(self).noteID else { return !speechSections.isEmpty }
        return transcript.isEmpty ? VaultID.day(ofDiary: id) != nil : VaultID.isTranscript(id) && transcript.contains { $0.recording == VaultID.recording(of: id) }
    }
}

/// What the user does to the text of a note
private struct Edit: CustomStringConvertible {
    enum Kind: String, CaseIterable { case append, inside, newID, otherID, noID, noProperties, noMarks }

    var kinds: [Kind]
    /// Tells this edit from every other one
    var word: String
    /// The id of another note
    var id: String
    var description: String { "\(kinds.map(\.rawValue)) \(word)" }

    func callAsFunction(_ text: String) -> String {
        let new = kinds.reduce(text, change)
        return new == text ? "\(text)\n\(word)\n" : new
    }

    private func change(_ text: String, _ kind: Kind) -> String {
        let idLine = #/(?m)^openbean_id: .*\n/#
        return switch kind {
        case .append: "\(text)\n\(word)\n"
        case .inside: text.replacing(#/q\d+t\d+q|They talked\./#, maxReplacements: 1) { "\($0.0) \(word)" }
        case .newID: text.replacing(idLine, with: "openbean_id: \(word)\n")
        case .otherID: text.replacing(idLine, with: "openbean_id: \"\(id)\"\n")
        case .noID: text.replacing(idLine, with: "")
        case .noProperties: text.replacing(#/\A---\n(?s:.*?)\n---\n/#, with: "")
        case .noMarks: text.replacing(#/(?m)^<!-- .*-->\n?/#, with: "")
        }
    }
}

/// A link to a file, read without OpenBean's code
private struct Link: CustomStringConvertible {
    var target: String
    var isMarkdown: Bool
    var description: String { target }

    static func all(in text: String) -> [Link] {
        text.matches(of: #/\]\((?:<([^>\n]+)>|([^\s]*))\)/#).compactMap { m in
            (m.1 ?? m.2).flatMap { String($0).removingPercentEncoding }.map { Link(target: $0, isMarkdown: true) }
        }.filter { !$0.target.contains("://") } + text.matches(of: #/\[\[([^\]|\n]+)/#).map { Link(target: String($0.1), isMarkdown: false) }
    }

    /// The files that the link leads to, by the folder of its own file and by the end of the path. Apps differ in how they read it.
    func places(from source: String, in files: some Collection<String>) -> [String?] {
        var path = String(target.prefix { $0 != "#" })
        if !path.hasSuffix(".md") { path += ".md" }
        guard isMarkdown || path.hasPrefix(".") else { return [nil, Self.file(files, endingIn: path)] }
        var folder = source.split(separator: "/").dropLast()
        for part in path.split(separator: "/") where part != "." { if part == ".." { _ = folder.popLast() } else { folder.append(part) } }
        let place = folder.joined(separator: "/")
        return [files.contains(place) ? place : nil, path.hasPrefix(".") ? nil : Self.file(files, endingIn: path)]
    }

    private static func file(_ files: some Collection<String>, endingIn path: String) -> String? { files.filter { "/\($0)".hasSuffix("/\(path)") }.min() }
}

/// What was said in a recording, and how its last transcript has it
private struct Speech {
    /// Groups of lines, ten minutes apart
    let groups: Int
    let overlaps: Bool
    /// The pauses after these groups are full of lines, so that the groups are one conversation.
    var joined: Set<Int> = []
    /// Lines that the transcript lacks
    var missing: Set<Int> = []
    var dictated: Set<Int> = []
    var version = 1

    var seconds: [Int] {
        (0..<groups).flatMap { g in
            (Line.group + (overlaps ? Line.overlaps : []) + (joined.contains(g) && g + 1 < groups ? Line.pause : [])).sorted().map { g * 600 + $0 }
        }.filter { !missing.contains($0) }
    }

    /// Every other transcript has the same lines half a second later.
    func lines(_ id: UInt32) -> [ConversationFile.Line] {
        seconds.map { t in
            let line = Line(recording: id, second: t), shift = Double(version % 2) / 2
            return .init(start: line.span.lowerBound + shift, end: line.span.upperBound + shift, text: "\(line) v\(version)")
        }
    }
}

/// Happens once while a run writes. The test waits for the run, so nothing else uses this at the same time.
private final class Disturbance: @unchecked Sendable {
    struct Stop: Error {}
    enum Kind {
        case none
        /// The app quits.
        case stop
        /// The user saves the file that the run is about to change. The app may quit at the next step. Some editors write into the
        /// file, others replace it.
        case save(Edit, replaces: Bool, quits: Bool)
        case saveThroughOpenFile(Edit)
        case saveOriginal
        /// The user deletes that file.
        case delete(quits: Bool)
        /// Something becomes private.
        case withdraw(VaultSync)
        /// The user turns the notes off.
        case turnOff(VaultSync)
    }

    var kind = Kind.none
    var countdown = 0
    /// Only the steps of a rename count.
    var isAtRename = false
    /// Where the run writes
    var folder: URL?
    /// What was there before. An editor that has a note open can save it although the file is gone.
    var before: [String: String] = [:]
    /// OpenBean's records about the folder
    var records: URL?
    var hasStopped = false
    /// `opened` is where the file was when the run began to change it.
    var saved: (path: String, opened: String, old: String?, new: String)?
    var editor: (file: FileHandle, path: String, first: String, last: String)?
    var deleted: (path: String, text: String)?
    /// What was in the folder when the user turned the notes off
    var atTurnOff: [String: String]?

    func reached(_ moment: VaultWriter.Moment, _ path: String) throws {
        if hasStopped { throw Stop() }
        if moment == .exchanged, let editor, editor.path == path, let folder {
            let file = folder.appendingPathComponent(path)
            let old = try? String(contentsOf: file, encoding: .utf8), new = editor.first + "\nSecond editor save\n"
            try new.write(to: file, atomically: true, encoding: .utf8)
            saved = (path, path, old, new)
        }
        if isAtRename, newPlace(of: path) == nil { return }
        countdown -= 1
        guard countdown < 0, let folder else { return }
        let now = kind, file = folder.appendingPathComponent(path), old = try? String(contentsOf: file, encoding: .utf8)
        kind = .none
        switch now {
        case .none: return
        case .stop:
            hasStopped = true
            throw Stop()
        case .save(let edit, let replaces, let quits):
            // Many editors follow a file that moves.
            let moved = newPlace(of: path).flatMap { FileManager.default.fileExists(atPath: folder.appendingPathComponent($0).path) ? $0 : nil }
            let place = old == nil ? moved ?? path : path, file = folder.appendingPathComponent(place)
            let there = try? String(contentsOf: file, encoding: .utf8), new = edit(there ?? before[path] ?? "")
            if (try? new.write(to: file, atomically: replaces, encoding: .utf8)) != nil { saved = (place, path, there, new) }
            if quits { kind = .stop }
        case .saveThroughOpenFile(let edit):
            guard moment == .checked, let old, newPlace(of: path) == nil else { kind = now; return }
            let handle = try FileHandle(forWritingTo: file), first = edit(old)
            try save(first, through: handle)
            editor = (handle, path, first, first + "\nLate editor save\n")
        case .saveOriginal:
            guard moment == .exchanged, old == nil, let original = before[path], !original.transcriptLines.isEmpty,
                  newPlace(of: path) == nil else { kind = now; return }
            try original.write(to: file, atomically: true, encoding: .utf8)
        case .delete(let quits):
            if let old {
                try FileManager.default.removeItem(at: file)
                deleted = (path, old)
            }
            if quits { kind = .stop }
        case .withdraw(let sync): sync.withdraw()
        case .turnOff(let sync):
            sync.withdraw()
            atTurnOff = visibleNotes(in: folder)
        }
    }

    func save(_ text: String, through file: FileHandle) throws {
        try file.truncate(atOffset: 0)
        try file.seek(toOffset: 0)
        try file.write(contentsOf: Data(text.utf8))
    }

    /// Where the run is moving the file
    private func newPlace(of path: String) -> String? {
        records.flatMap { try? VaultRecords(folder: $0) }?.all.values.lazy.compactMap { record in
            if record.state?.path == path, case .move(let new, _, _, _) = record.step { new } else { nil }
        }.first
    }
}

/// The Markdown files that the user sees in a folder, by path
private func visibleNotes(in folder: URL) -> [String: String] {
    let paths = ((try? FileManager.default.subpathsOfDirectory(atPath: folder.path)) ?? []).filter {
        $0.lowercased().hasSuffix(".md") && !$0.contains("/.openbean-")
    }
    return Dictionary(uniqueKeysWithValues: paths.compactMap { path in
        (try? String(contentsOf: folder.appendingPathComponent(path), encoding: .utf8)).map { (path, $0) }
    })
}

private struct SplitMix: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// A folder of the user's, and what the user did there
private struct Folder {
    var isAway = false
    /// Every file that the user made, changed, moved, copied or brought back, by path. It stays like this until the user or a backup
    /// changes it again, or until it is the very text of the note that OpenBean has there. A recognised replacement keeps its role.
    var own: [String: String] = [:]
    /// Texts that the user saved while a run was writing the file. The app stopped then, and they wrote the file once more.
    var overwritten: [String] = []
    /// Every text that OpenBean had at a place, here or in the folder that this one is a copy of
    var written: [String: Set<String>] = [:]
    /// Older texts of the files, for a backup
    var history: [String: [String]] = [:]
    /// Files of the user's with the recordings in them that no run looked at since
    var unseen: [String: Set<UInt32>] = [:]
    /// The recordings that the ids in the user's files ever named, by path
    var named: [String: Set<UInt32>] = [:]
    /// The files that were there in the last run
    var seen: Set<String> = []
    /// Places where the user put a new file since that run. OpenBean knows it only by its place, until it moves.
    var replaced: Set<String> = []
    /// Places where the user moved a file since that run. OpenBean knows it only as that file, until another one replaces it.
    var moved: Set<String> = []
    /// Files that don't tell their note, at a place where OpenBean never saw them. They count as the user's own, unless they have
    /// a section just as OpenBean wrote it last.
    var disguised: Set<String> = []
    /// The sections with speech that OpenBean wrote last, by note
    var sections: [String: [String]] = [:]
    /// Paths of notes that iCloud took from this Mac
    var evicted: Set<String> = []
    /// Notes that the user deleted or moved while OpenBean knew the folder
    var deleted: Set<String> = []
    /// The old names of notes that the app was renaming when it quit, by the new name. Nobody can tell whether the user changed such a
    /// note before or after it moved, so it may go back to its old name.
    var renaming: [String: String] = [:]
    /// The destination that OpenBean has for it since the user picked it
    var destination: String?

    /// A file of the user's went along when OpenBean renamed the note or took that back.
    mutating func follow(_ path: String, to place: String) {
        own[place] = own.removeValue(forKey: path)
        unseen[place] = unseen.removeValue(forKey: path)
        named[place, default: []].formUnion(named[path] ?? [])
        if disguised.remove(path) != nil { disguised.insert(place) }
    }
}

/// A destination as the app's `VaultService` has it
private struct Service {
    var destination: NoteDestination
    var backlog = VaultBacklog()
    /// Nil until the app has read which notes there are
    var coverage: VaultCoverage?

    /// The name of the user's folder
    var folder: String { (destination.path as NSString).lastPathComponent }
}

@MainActor
private final class Week {
    typealias Kind = NoteDestination.Kind
    /// Where the app quits while it hides something: right after it noted that, with a new transcript that has no cut yet, or before
    /// it begins a run
    private enum Quit: CaseIterable { case noted, uncut, changed }

    /// What happened, for the message of a failed test
    private(set) var story: [String] = []
    private(set) var problems: [String] = []

    private let library: VaultLibrary
    private var random: SplitMix
    private var now = VaultLibrary.monday
    private var startHour = 4
    private var number = 0

    private var speech: [UInt32: Speech] = [:]
    private var starts: [UInt32: Date] = [:]
    private var onRecorder: Set<UInt32> = []
    /// What was private or dictated in a recording when the user deleted it
    private var hiddenAtDeletion: [UInt32: Set<Line>] = [:]
    /// Deleted recordings that had something private or dictated once
    private var hadHidden: Set<UInt32> = []

    // The app's `VaultService`
    private var sync: VaultSync
    private let disturbance = Disturbance()
    private var services: [Kind: Service] = [:]
    private var quit: Quit?

    /// By name
    private var unreadFile: (folder: String, path: String, text: String)?
    private var lastEdit: (folder: String, path: String, before: String, after: String)?
    private var editorSaves: [(file: FileHandle, folder: String, text: String, at: Date)] = []
    private var folders: [String: Folder] = [:]
    /// Files that took a note's place while its original was still in the folder, by note ID and file identity.
    private var replacements: [String: Set<String>] = [:]
    /// The week is over, and nothing goes wrong any more.
    private var isCalm = true

    init(seed: UInt64, includesInitialRecordings: Bool = false) async throws {
        random = SplitMix(state: seed)
        library = try VaultLibrary()
        let disturbance = disturbance
        sync = VaultSync(library: library.folder) { try disturbance.reached($0, $1) }
        try FileManager.default.createDirectory(at: library.vault.appendingPathComponent(".obsidian"), withIntermediateDirectories: true)
        folders["Vault"] = Folder()
        // Like `VaultService.willHide`
        library.hiding = { [unowned self] id in
            var backlogs = Dictionary(uniqueKeysWithValues: active.map { (services[$0]!.destination.id, services[$0]!.backlog) })
            defer { for kind in active { services[kind]!.backlog = backlogs[services[kind]!.destination.id]! } }
            try sync.willHide([id], in: &backlogs)
            if quit == .noted { throw Disturbance.Stop() }
        }
        // The label swap needs transcripts even if all three recordings start before the usual cutoff.
        try await connect("Vault", .markdown, since: includesInitialRecordings ? .distantPast : now.addingTimeInterval(7200))
        for _ in 0..<3 { record() }
        try await write(.markdown)
        isCalm = false
    }

    // MARK: Events

    private func firstTranscript() throws -> (path: String, text: String, ref: ConversationRef) {
        let files = visibleNotes(in: url("Vault"))
        let path = try #require(files.keys.sorted().first { $0.hasPrefix("OpenBean/Transcripts/") })
        let text = try #require(files[path])
        let id = try #require(Self.noteID(text))
        let ref = try #require(VaultID.conversation(ofTranscript: id))
        return (path, text, ref)
    }

    func swapTranscriptLabels() async throws {
        let folder = "Vault"
        let files = visibleNotes(in: url(folder))
        let transcripts = files.sorted(by: { $0.key < $1.key }).compactMap { path, text in
            Self.noteID(text).flatMap(VaultID.conversation(ofTranscript:)).map { (path, text, $0) }
        }
        let (path, _, first) = try #require(transcripts.first)
        let (_, secondText, second) = try #require(transcripts.first { $0.2.recording != first.recording })
        tell("the user puts \(second) at \(first)'s removed path with its id")
        let wasCalm = isCalm
        isCalm = true
        defer { isCalm = wasCalm }
        library.label(.private, first.uid, of: first.recording)
        changed(first.recording)
        try await write(.markdown)
        try #require(isFree(path, in: folder))

        let disguised = secondText.replacing(VaultID.transcript(second), with: VaultID.transcript(first))
        put(disguised, at: path, in: folder, over: nil)
        speech[second.recording]!.version += 1
        transcribe(second.recording)
        changed(second.recording)
        try await write(.markdown)
        try await restart()
        library.label(.personal, first.uid, of: first.recording)
        library.label(.private, second.uid, of: second.recording)
        changed(first.recording)
        changed(second.recording)
        let reports = try await write(.markdown)

        #expect(text(at: path, in: folder) == disguised)
        #expect(visibleNotes(in: url(folder)).contains { $0.key != path && Self.noteID($0.value) == VaultID.transcript(first) })
        #expect(reports.contains { $0.stillPrivate[path]?.contains(VaultID.transcript(second)) == true })
    }

    func changeCopyIDAfterStop(duplicate: Bool = false) async throws {
        let folder = "Vault", wasCalm = isCalm
        isCalm = true
        defer { isCalm = wasCalm }
        let transcripts = visibleNotes(in: url(folder)).sorted { $0.key < $1.key }.compactMap { path, text in
            Self.noteID(text).flatMap(VaultID.conversation(ofTranscript:)).map { (path, text, $0) }
        }
        let recordings = Dictionary(grouping: transcripts, by: { $0.2.recording })
        let first = try #require(recordings.keys.min())
        let second = try #require(recordings.keys.filter { $0 > first }.min())
        let third = try #require(recordings.keys.filter { $0 > second }.min())
        let (path, firstText, oldID) = try #require(recordings[first]?.first)
        let (original, copiedText, sourceID) = try #require(recordings[second]?.first)
        let (later, _, newID) = try #require(recordings[third]?.first)
        let disguised = copiedText.replacing(VaultID.transcript(sourceID), with: VaultID.transcript(oldID))
        tell("the user puts \(sourceID) at \(oldID)'s path and gives it that id")
        put(disguised, at: path, in: folder, over: firstText)
        for id in [second, third] {
            speech[id]!.version += 1
            transcribe(id)
            changed(id)
        }
        tell("the app stops after updating \(second) and before reporting copies")
        let interrupted = VaultSync(library: library.folder) { moment, changedPath in
            if moment == .read, changedPath == later { throw VaultPass.Withdrawn() }
        }
        let service = services[.markdown]!
        let reader = VaultReader(library, coverage: service.coverage!, boundary: boundary, words: VaultWords(), now: now)
        await #expect(throws: VaultPass.Withdrawn.self) {
            try await reader.write(.init(recordings: [second, third]), to: service.destination, with: interrupted)
        }
        let updated = try #require(text(at: original, in: folder))
        #expect(updated != copiedText)
        let edited = disguised.replacing(VaultID.transcript(oldID), with: VaultID.transcript(newID))
        put(edited, at: path, in: folder, over: disguised)
        let copied = NoteLink.withoutExtension(path) + " (conflict).md"
        if duplicate { put(edited, at: copied, in: folder, over: nil) }
        try await restart()
        library.label(.private, sourceID.uid, of: sourceID.recording)
        changed(second)
        let reports = try await write(.markdown)
        #expect(text(at: path, in: folder) == edited)
        #expect(reports.contains { $0.stillPrivate[path]?.contains(VaultID.transcript(sourceID)) == true })
        if duplicate {
            #expect(text(at: copied, in: folder) == edited)
            #expect(reports.contains { $0.stillPrivate[copied]?.contains(VaultID.transcript(sourceID)) == true })
        }
    }

    func atomicEditAndCopy(scanBeforeCopying: Bool) async throws {
        let folder = "Vault"
        isCalm = true
        let (path, original, first) = try firstTranscript()
        let publicNotes = visibleNotes(in: url(folder)).filter { _, text in
            Self.noteID(text).flatMap(VaultID.conversation(ofTranscript:))?.recording != first.recording
                && Self.noteID(text).map(VaultID.isTranscript) == true
        }
        let publicPath = try #require(publicNotes.keys.sorted().first)
        let publicText = try #require(publicNotes[publicPath]), publicID = try #require(Self.noteID(publicText))
        let line = try #require(original.split(separator: "\n").first { $0.starts(with: #/\[\d/#) })
        let edited = original.replacing(VaultID.transcript(first), with: publicID).replacing(line, with: "\(line) (corrected)")
        try Data(edited.utf8).write(to: url(folder).appendingPathComponent(path), options: .atomic)
        if scanBeforeCopying {
            add(.init(recordings: [first.recording]))
            _ = try await write(.markdown)
        }
        let copy = NoteLink.withoutExtension(path) + " (copy).md"
        put(edited, at: copy, in: folder, over: nil)
        library.label(.private, first.uid, of: first.recording)
        for _ in 0..<2 {
            add(.init(recordings: [first.recording]))
            let reports = try await write(.markdown)
            for name in [path, copy] {
                #expect(text(at: name, in: folder) == edited)
                #expect(reports.contains { $0.stillPrivate[name]?.contains(VaultID.transcript(first)) == true }, Comment(rawValue: name))
            }
            #expect(text(at: publicPath, in: folder) == publicText)
            #expect(reports.allSatisfy { $0.stillPrivate[publicPath] == nil })
        }
    }

    func downloadWithTheSameWords(_ variation: VaultSequenceTests.Archive) async throws {
        let folder = "Vault", (path, original, ref) = try firstTranscript(), wasCalm = isCalm
        isCalm = true
        defer { isCalm = wasCalm }
        let id = ref.recording, noteID = VaultID.transcript(ref)
        let recording = try #require(library.recordings[id])
        let archive = "OpenBean/Archive/Before deletion.md"
        tell("the user archives the transcript of \(ref)")
        put(original, at: archive, in: folder, over: nil)
        changed(id)
        try await write(.markdown)

        tell("the user makes \(ref) private and deletes the local recording")
        library.label(.private, ref.uid, of: id)
        hadHidden.insert(id)
        hiddenAtDeletion[id] = hidden(id)
        try library.delete(id, isOnRecorder: true)
        add(.init(recordings: [id]))
        try await write(.markdown)
        try #require(isFree(path, in: folder))
        try #require(services[.markdown]!.backlog.stillPrivate[archive]?.contains(noteID) == true)

        tell("the user downloads \(id) with the same words and makes it public")
        library.recordings[id] = recording
        transcribe(id)
        library.label(.personal, ref.uid, of: id)
        changed(id)
        try await write(.markdown)
        let restored = try #require(try await sync.paths(of: services[.markdown]!.destination.id)[noteID])
        try #require(text(at: restored, in: folder) == original)
        changed(id)
        try await write(.markdown)
        #expect(text(at: archive, in: folder) == original)
        #expect(services[.markdown]!.backlog.stillPrivate[archive]?.contains(noteID) == true)
        #expect(services[.markdown]!.backlog.stillPrivate[restored] == nil)

        let renamed = "OpenBean/Archive/Saved transcript.md"
        switch variation {
        case .unchanged: break
        case .renamedInCopy:
            let copy = "Copied vault"
            tell("the user copies the folder, renames the archived transcript and picks the copy")
            try FileManager.default.copyItem(at: url(folder), to: url(copy))
            try FileManager.default.moveItem(at: url(copy, archive), to: url(copy, renamed))
            folders[copy] = Folder(own: visibleNotes(in: url(copy)), written: folders[folder]!.written)
            try await connect(copy, .obsidian, since: .distantPast)
            try await write(.obsidian)
            #expect(text(at: renamed, in: copy) == original)
            #expect(services[.obsidian]!.backlog.stillPrivate[renamed]?.contains(noteID) == true)
            #expect(services[.obsidian]!.backlog.stillPrivate[restored] == nil)
        case .newInOriginal:
            tell("the user makes a second copy of the archived transcript under a new name")
            put(original, at: renamed, in: folder, over: nil)
            changed(id)
            try await write(.markdown)
            #expect(text(at: renamed, in: folder) == original)
            #expect(services[.markdown]!.backlog.stillPrivate[renamed]?.contains(noteID) == true)
            #expect(services[.markdown]!.backlog.stillPrivate[restored] == nil)
        }
    }

    func retimeWithoutChangingTheNote(_ observation: VaultSequenceTests.OriginalObservation) async throws {
        let folder = "Vault", (path, original, ref) = try firstTranscript(), wasCalm = isCalm
        isCalm = true
        defer { isCalm = wasCalm }
        let id = ref.recording, noteID = VaultID.transcript(ref)
        if observation != .unchanged {
            tell("the user saves the original atomically with the same bytes")
            try Data(original.utf8).write(to: url(folder, path), options: .atomic)
            if observation == .saveAndPick {
                try await connect(folder, .markdown)
            } else {
                changed(id)
                try await write(.markdown)
            }
            let identity = try #require(try VaultFolder(url(folder), .markdown).identity(of: path))
            #expect(records(of: folder).first { $0.id == noteID }?.placed?.file == identity)
        }
        let last = try #require(original.transcriptLines.map(\.second).max())
        var lines = try #require(library.transcripts[id]?.spoken)
        let i = try #require(lines.firstIndex { Int($0.start) == last })
        lines[i].end -= 0.1
        let end = lines[i].end
        lines.insert(.init(start: end + 1, end: end + 2, text: "Voice typing"), at: i + 1)
        tell("the transcript of \(ref) shortens the last line and adds nearby voice typing")
        library.transcribe(id, lines, dictated: [i + 1])
        changed(id)
        let reports = try await write(.markdown)
        try #require(text(at: path, in: folder) == original)
        #expect(reports.allSatisfy { $0.stillPrivate[path] == nil && $0.unfinished[noteID] == nil })
    }

    func undoBackupEdit() async throws {
        let folder = "Vault", (path, backup, ref) = try firstTranscript(), wasCalm = isCalm
        isCalm = true
        defer { isCalm = wasCalm }
        library.label(.private, ref.uid, of: ref.recording)
        changed(ref.recording)
        try await write(.markdown)
        try #require(isFree(path, in: folder))

        let numbered = path.replacing(".md", with: " 99.md")
        let archive = "OpenBean/Archive/" + URL(fileURLWithPath: path).lastPathComponent
        tell("the user restores a numbered backup of \(ref)")
        put(backup, at: numbered, in: folder, over: nil)
        changed(ref.recording)
        try await write(.markdown)
        try FileManager.default.createDirectory(at: url(folder, archive).deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: url(folder, numbered), to: url(folder, archive))
        folders[folder]!.follow(numbered, to: archive)
        let edited = backup + "\nThe user's edit\n"
        tell("the user moves the backup under its old name, edits it and undoes the edit")
        try Data(edited.utf8).write(to: url(folder, archive))
        put(edited, at: archive, in: folder, over: backup, saves: false)
        changed(ref.recording)
        try await write(.markdown)
        try Data(backup.utf8).write(to: url(folder, archive))
        put(backup, at: archive, in: folder, over: edited, saves: false)
        let old = services[.markdown]!.destination
        turnOff(.markdown)
        try await turnOn(.markdown, in: folder) { others in
            try await sync.reconnect(old, since: old.since, others: others)
        }
        let reports = try await write(.markdown)
        #expect(text(at: archive, in: folder) == backup)
        #expect(reports.contains { $0.stillPrivate[archive]?.contains(VaultID.transcript(ref)) == true })
    }

    func moveEditedTranscript(sourceFirst: Bool, withMarkers: Bool) async throws {
        let (path, text, ref) = try firstTranscript()
        let id = VaultID.transcript(ref), destination = "Second"
        try FileManager.default.createDirectory(at: url(destination, ".obsidian"), withIntermediateDirectories: true)
        folders[destination] = Folder()
        try await connect(destination, .obsidian, since: .distantPast)
        _ = try await write(.obsidian)
        let copy = text.replacing(#/\A---\n(?s:.*?)\n---\n/#, with: "")
        let edited = withMarkers ? copy : copy.replacing(#/(?m)^<!-- .*-->\n?/#, with: "")
        try Data(edited.utf8).write(to: url("Vault", path))
        library.label(.private, ref.uid, of: ref.recording)
        changed(ref.recording)
        #expect(try await write(.markdown).contains { $0.stillPrivate[path]?.contains(id) == true })
        _ = try await write(.obsidian)

        let new = "OpenBean/Archive/Moved.md"
        try FileManager.default.createDirectory(at: url(destination, "OpenBean/Archive"), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: url("Vault", path), to: url(destination, new))
        changed(ref.recording)
        if sourceFirst { _ = try await write(.markdown) }
        #expect(try await write(.obsidian).contains { $0.stillPrivate[new]?.contains(id) == true })
        #expect(self.text(at: new, in: destination) == edited)
        let returned = "OpenBean/Archive/\(path.split(separator: "/").last!)"
        try FileManager.default.createDirectory(at: url("Vault", returned).deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: url(destination, new), to: url("Vault", returned))
        changed(ref.recording)
        if sourceFirst { _ = try await write(.obsidian) }
        #expect(try await write(.markdown).contains { $0.stillPrivate[returned]?.contains(id) == true })
        #expect(self.text(at: returned, in: "Vault") == edited)
    }

    func copyThenStrip() async throws {
        let name = "Vault", (path, text, ref) = try firstTranscript()
        let hidden = "OpenBean/.trash/.copy.md", copy = "OpenBean/Transcripts/Duplicated speech.md"
        let marked = text.replacing(#/\A---\n(?s:.*?)\n---\n/#, with: "")
            .replacing(#/q\d+t\d+q/#, maxReplacements: 1) { "\($0.0) edit" }
        put(text, at: hidden, in: name, over: nil)
        put(marked, at: copy, in: name, over: nil)
        var paths = [hidden, copy]
        if !VaultFolder(url(name), .markdown).paths.caseSensitive {
            let pieces = path.split(separator: "/")
            let capitals = (pieces.dropLast().map(String.init) + [pieces.last!.uppercased()]).joined(separator: "/")
            try FileManager.default.moveItem(at: url(name, path), to: url(name, capitals))
            put(marked.replacing(#/(?m)^<!-- .*-->\n?/#, with: ""), at: capitals, in: name, over: text)
            folders[name]!.seen.insert(capitals)
            paths.append(capitals)
        }
        library.label(.private, ref.uid, of: ref.recording)
        changed(ref.recording)
        evict(hidden, in: name)
        let blocked = try await write(.markdown)
        #expect(blocked.isEmpty)
        download(name)
        for round in 0..<3 {
            changed(ref.recording)
            let reports = try await write(.markdown)
            for path in paths { #expect(reports.contains { $0.stillPrivate[path]?.contains(VaultID.transcript(ref)) == true }) }
            if round == 0 {
                folders[name]!.seen.insert(copy)
                put(marked.replacing(#/(?m)^<!-- .*-->\n?/#, with: ""), at: copy, in: name, over: marked)
            }
            if round > 0 { #expect(reports.allSatisfy { $0.written.isEmpty && $0.removed.isEmpty }) }
        }
        cut(ref.recording)
        for path in paths {
            let there = try #require(self.text(at: path, in: name))
            try FileManager.default.removeItem(at: url(name, path))
            take(path, there, from: name)
        }
        changed(ref.recording)
        _ = try await write(.markdown)
        for path in paths {
            #expect(services[.markdown]!.backlog.edited[path] == nil)
            #expect(services[.markdown]!.backlog.stillPrivate[path] == nil)
        }
    }

    func combineThenDelete() async throws {
        let (path, text, ref) = try firstTranscript()
        let folder = "Vault", combined = "OpenBean/Combined.md"
        let transcript = text.replacing(#/\A---\n(?s:.*?)\n---\n/#, with: "")
        let summary = "<!-- openbean:summary -->\nA summary.\n<!-- /openbean -->\n"
        put(summary + transcript, at: combined, in: folder, over: nil)
        library.label(.private, ref.uid, of: ref.recording)
        changed(ref.recording)
        let reports = try await write(.markdown)
        #expect(reports.contains { $0.stillPrivate[combined]?.contains(VaultID.transcript(ref)) == true })
        #expect(!FileManager.default.fileExists(atPath: url(folder, path).path))
        try FileManager.default.removeItem(at: url(folder, combined))
        take(combined, summary + transcript, from: folder)
        try await restart()
        try await write(.markdown)
        #expect(services[.markdown]!.backlog.stillPrivate[combined] == nil)
    }

    func copyInterruptedRemoval(finishOriginal: Bool) async throws {
        let (path, _, ref) = try firstTranscript()
        let first = services[.markdown]!.destination
        let reader = VaultReader(library, coverage: services[.markdown]!.coverage!, boundary: boundary, words: VaultWords(), now: now)
        let stopped = VaultSync(library: library.folder) { moment, changedPath in
            if moment == .exchanged, changedPath == path { throw Disturbance.Stop() }
        }
        library.label(.private, ref.uid, of: ref.recording)
        let work = VaultBacklog.Work(recordings: [ref.recording])
        let (outcome, _) = try await reader.write(work, to: first, with: stopped)
        try #require(outcome.report.failed[path] != nil)
        try #require(text(at: path, in: "Vault") == nil)
        let copy = "Copied transcripts"
        let transcripts = "OpenBean/Transcripts"
        try FileManager.default.createDirectory(at: url(copy, "OpenBean"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: url(copy, ".obsidian"), withIntermediateDirectories: false)
        try FileManager.default.copyItem(at: url("Vault", transcripts), to: url(copy, transcripts))
        if finishOriginal {
            try await restart()
            try await write(.markdown)
            #expect(text(at: path, in: "Vault") == nil)
        }
        folders[copy] = Folder()
        try await connect(copy, .obsidian, since: .distantFuture)
        let reports = try await write(.obsidian)
        #expect(!reports.isEmpty)
        #expect(reports.allSatisfy { $0.stillPrivate[path] == nil })
        #expect(!FileManager.default.fileExists(atPath: url(copy, path).path))
        let files = try FileManager.default.contentsOfDirectory(atPath: url(copy, transcripts).path)
        #expect(files.allSatisfy { !$0.hasPrefix(".openbean-") })
    }

    func restartRemoval(stoppingAt stop: VaultWriter.Moment, saving: Bool) async throws {
        let name = "Vault", (path, original, ref) = try firstTranscript()
        let destination = services[.markdown]!.destination, coverage = services[.markdown]!.coverage!
        let file = url(name, path), edit = original + "\nThe user's saved words.\n"
        let stopped = VaultSync(library: library.folder) { moment, changedPath in
            guard changedPath == path else { return }
            if saving, moment == ([.exchanged, .kept].contains(stop) ? .checked : stop) {
                try edit.write(to: file, atomically: true, encoding: .utf8)
            }
            if moment == stop { throw Disturbance.Stop() }
        }
        library.label(.private, ref.uid, of: ref.recording)
        let pending = VaultBacklog.Work(recordings: [ref.recording])
        var backlog = VaultBacklog(pending)
        try backlog.save(destination.id, in: library.folder)
        backlog.begin()
        let next = backlog.next()
        let work = try #require(next)
        let reader = VaultReader(library, coverage: coverage, boundary: boundary, words: VaultWords(), now: now)
        let (interrupted, _) = try await reader.write(work, to: destination, with: stopped)
        try #require(interrupted.report.failed[path] != nil)
        if stop == .exchanged { #expect(text(at: path, in: name) == nil) }

        backlog = try #require(VaultBacklog.load(destination.id, in: library.folder))
        backlog.begin()
        let nextAfterRestart = backlog.next()
        let retry = try #require(nextAfterRestart)
        #expect(retry.recordings == pending.recordings)
        let restarted = VaultSync(library: library.folder)
        let (outcome, _) = try await reader.write(retry, to: destination, with: restarted)
        backlog.finish(outcome)
        #expect(text(at: path, in: name) == (saving ? edit : nil))
        #expect(backlog.stillPrivate[path] == (saving ? [VaultID.transcript(ref)] : nil))
        #expect(backlog.isEmpty)

        if !saving {
            library.label(.personal, ref.uid, of: ref.recording)
            _ = try await reader.write(pending, to: destination, with: restarted)
            #expect(text(at: path, in: name) == original)
            library.label(.private, ref.uid, of: ref.recording)
            _ = try await reader.write(pending, to: destination, with: restarted)
            #expect(text(at: path, in: name) == nil)
        }
    }

    func saveOriginalDuringRemoval(_ save: VaultSequenceTests.OriginalSave) async throws {
        let (path, original, ref) = try firstTranscript()
        let file = url("Vault", path), destination = services[.markdown]!.destination
        let saved = Locked(false)
        let racing = VaultSync(library: library.folder) { moment, changedPath in
            guard moment == .exchanged, changedPath == path, save == .repeated || !saved.value else { return }
            try original.write(to: file, atomically: true, encoding: .utf8)
            saved.mutate { $0 = true }
            if save == .stops { throw Disturbance.Stop() }
        }
        library.label(.private, ref.uid, of: ref.recording)
        let reader = VaultReader(library, coverage: services[.markdown]!.coverage!, boundary: boundary, words: VaultWords(), now: now)
        var backlog = VaultBacklog(.init(recordings: [ref.recording]))
        backlog.begin()
        let next = backlog.next()
        let work = try #require(next)
        var (outcome, _) = try await reader.write(work, to: destination, with: racing)
        backlog.finish(outcome)
        #expect(saved.value)
        if save != .once {
            #expect(backlog.stillPrivate[path] == [VaultID.transcript(ref)])
            if save == .repeated { #expect(outcome.report.unfinished[VaultID.transcript(ref)] == path) }
            backlog.begin()
            let pending = backlog.next()
            let retry = try #require(pending)
            #expect(retry.recordings == [ref.recording])
            let restarted = VaultSync(library: library.folder)
            (outcome, _) = try await reader.write(retry, to: destination, with: restarted)
            backlog.finish(outcome)
        }
        #expect(outcome.report.removed == [path])
        #expect(outcome.report.unfinished.isEmpty && outcome.report.stillPrivate.isEmpty)
        #expect(backlog.isEmpty && backlog.stillPrivate.isEmpty)
        #expect(text(at: path, in: "Vault") == nil)
    }

    func restoreBeforeInterruption(withdrawn: Bool, edited: Bool) async throws {
        let (path, original, ref) = try firstTranscript()
        let destination = services[.markdown]!.destination
        library.label(.private, ref.uid, of: ref.recording)
        _ = try await write(.markdown)
        try #require(text(at: path, in: "Vault") == nil)
        let restored = original + (edited ? "\nThe user's note.\n" : "")
        try restored.write(to: url("Vault", path), atomically: true, encoding: .utf8)

        let gate = VaultGate(), unknown = VaultPrivacy(DeletedPrivateTimes())
        let interrupted = VaultSync(library: library.folder) { moment, changedPath in
            guard moment == .read else { return }
            if withdrawn { gate.withdraw() } else { throw VaultProblem.unreadable(changedPath) }
        }
        let unrelated = VaultNote(id: "unrelated", folder: "OpenBean/Work", name: "Unrelated") { _ in
            .init(NoteContent(properties: [.init("openbean_id", .text("unrelated"))], sections: []))
        }
        do {
            _ = try await interrupted.sync(destination, during: gate.pass(), under: unknown) { [unrelated] }
            Issue.record("The run should stop before it checks the restored transcript.")
        } catch is VaultPass.Withdrawn where withdrawn {
        } catch VaultProblem.unreadable where !withdrawn {}

        let restarted = VaultSync(library: library.folder)
        let report = try await restarted.sync(destination, during: restarted.pass(), under: unknown) { [] }.report
        if edited {
            #expect(report.stillPrivate[path] == [VaultID.transcript(ref)])
            #expect(text(at: path, in: "Vault") == restored)
        } else {
            #expect(report.removed == [path])
            #expect(text(at: path, in: "Vault") == nil)
        }
    }

    func secondMac() async throws {
        let name = "Vault", (old, text, ref) = try firstTranscript()
        let id = ref.recording
        library.label(.private, ref.uid, of: id)
        changed(id)
        _ = try await write(.markdown)
        #expect(self.text(at: old, in: name) == nil)
        library.label(.personal, ref.uid, of: id)
        library.recordings[id]!.title = "From the second Mac"
        let i = try #require(library.files[id]!.segments.firstIndex { $0.uid == ref.uid })
        library.files[id]!.segments[i].summary = .init(title: "From the second Mac", summary: "They talked.", keyPoints: [])
        let second = VaultSync(library: library.home.appendingPathComponent("Second Mac"))
        let destination = try await second.connect(url(name), kind: .markdown, names: NoteNames(), since: .distantPast)
        let reader = VaultReader(library, coverage: VaultCoverage(destination, known: [:]), boundary: boundary, words: VaultWords(), now: now)
        let (snapshot, _, _) = await reader.snapshot(for: .init(recordings: [id]), under: VaultPrivacy(DeletedPrivateTimes()))
        let notes = VaultNotes(snapshot, names: destination.names, kind: .markdown, words: VaultWords()).all.filter { $0.id == VaultID.transcript(ref) }
        _ = try await second.sync(destination, during: second.pass(), under: snapshot.privacy) { notes }
        let foreign = try #require(visibleNotes(in: url(name)).first {
            $0.key.contains("From the second Mac") && Self.noteID($0.value) == VaultID.transcript(ref)
        })
        put(foreign.value, at: foreign.key, in: name, over: nil, saves: false)
        changed(id)
        _ = try await write(.markdown)
        put(text.replacing(#/\A---\n(?s:.*?)\n---\n/#, with: "").replacing(#/(?m)^<!-- .*-->\n?/#, with: ""),
            at: old, in: name, over: nil)
        library.label(.private, ref.uid, of: id)
        changed(id)
        let reports = try await write(.markdown)
        #expect(reports.contains { $0.stillPrivate[old]?.contains(VaultID.transcript(ref)) == true })
    }

    func downloadBeforeRenaming(absolute: Bool) async throws {
        let name = "Vault", (_, _, ref) = try firstTranscript()
        let old = try #require(visibleNotes(in: url(name)).first { Self.noteID($0.value) == VaultID.conversation(ref) }?.key)
        let backup = "Archive/" + old
        put("Archived project.", at: backup, in: name, over: nil)
        let root = url(name).resolvingSymlinksInPath().path
        let link = absolute ? "file://\(root)/Archive/../\(old)" : backup
        put("[call](<\(link)>)", at: "Index.md", in: name, over: nil)
        put("A note from iCloud.", at: "Shopping.md", in: name, over: nil)
        evict("Shopping.md", in: name)
        library.recordings[ref.recording]!.title = "A new title"
        let i = try #require(library.files[ref.recording]!.segments.firstIndex { $0.uid == ref.uid })
        library.files[ref.recording]!.segments[i].summary = .init(title: "A new title", summary: "They talked.", keyPoints: [])
        changed(ref.recording)
        _ = try await write(.markdown)
        #expect(text(at: old, in: name) != nil)
        download(name)
        // The postponed rename is still in the backlog, without a new library change.
        _ = try await write(.markdown)
        #expect((text(at: old, in: name) != nil) == absolute)
        let renamed = visibleNotes(in: url(name)).contains { $0.key.contains("A new title") && Self.noteID($0.value) == VaultID.conversation(ref) }
        #expect(renamed != absolute)
        #expect(text(at: backup, in: name) == "Archived project.")
    }

    func renameAfterTitleReturns() async throws {
        let name = "Vault", (_, _, ref) = try firstTranscript()
        let old = try #require(visibleNotes(in: url(name)).first { Self.noteID($0.value) == VaultID.conversation(ref) }?.key)
        let i = try #require(library.files[ref.recording]!.segments.firstIndex { $0.uid == ref.uid })
        let original = library.files[ref.recording]!.segments[i].summary
        let originalTitle = library.recordings[ref.recording]!.title
        let revised = ConversationSummary(title: "A new title", summary: "They talked.", keyPoints: [])
        try "See [the call](<\(old)>)".write(to: url(name, "Index.md"), atomically: true, encoding: .utf8)
        for (title, summary) in [("A new title", revised), (originalTitle, original), ("A new title", revised)] {
            library.recordings[ref.recording]!.title = title
            library.files[ref.recording]!.segments[i].summary = summary
            changed(ref.recording)
            _ = try await write(.markdown)
            if text(at: "Index.md", in: name) != nil {
                #expect(text(at: old, in: name)?.contains("A new title") == true)
                try FileManager.default.removeItem(at: url(name, "Index.md"))
            }
        }
        #expect(text(at: old, in: name) == nil)
        #expect(visibleNotes(in: url(name)).contains { $0.key.contains("A new title") && Self.noteID($0.value) == VaultID.conversation(ref) })
    }

    func restoreAtAnInterruptedRenamesTarget() async throws {
        isCalm = true
        let folder = "Vault", (path, backup, ref) = try firstTranscript(), noteID = VaultID.transcript(ref)
        let i = try #require(library.files[ref.recording]!.segments.firstIndex { $0.uid == ref.uid })
        let original = library.files[ref.recording]!.segments[i].summary, title = library.recordings[ref.recording]!.title
        let service = services[.markdown]!
        let reader = VaultReader(library, coverage: service.coverage!, boundary: boundary, words: VaultWords(), now: now)
        let work = VaultBacklog.Work(recordings: [ref.recording])
        library.recordings[ref.recording]!.title = "A new title"
        library.files[ref.recording]!.segments[i].summary = ConversationSummary(title: "A new title", summary: "They talked.", keyPoints: [])
        let moved = VaultSync(library: library.folder) { moment, changedPath in
            if moment == .exchanged, changedPath == path { throw Disturbance.Stop() }
        }
        _ = try await reader.write(work, to: service.destination, with: moved)
        let renamed = try #require(visibleNotes(in: url(folder)).first { Self.noteID($0.value) == noteID }?.key)
        try #require(renamed != path && isFree(path, in: folder) && text(at: renamed, in: folder) == backup)

        library.recordings[ref.recording]!.title = title
        library.files[ref.recording]!.segments[i].summary = original
        let stopping = VaultSync(library: library.folder) { moment, changedPath in
            if moment == .recorded, changedPath == renamed { throw Disturbance.Stop() }
        }
        _ = try await reader.write(work, to: service.destination, with: stopping)
        let record = try #require(records(of: folder).first { $0.id == noteID })
        guard case .move(let target, _, _, _) = record.step else {
            Issue.record("Expected an interrupted rename")
            return
        }
        try #require(target == path && !isFree(renamed, in: folder))

        put(backup, at: path, in: folder, over: nil)
        let before = try #require(text(at: renamed, in: folder))
        let stripped = Edit(kinds: [.noProperties, .noMarks], word: "The user's edit", id: "")(before)
        put(stripped, at: renamed, in: folder, over: before)
        library.label(.private, ref.uid, of: ref.recording)
        try await connect(folder, .markdown)
        let reports = try await write(.markdown)
        #expect(text(at: renamed, in: folder) == stripped)
        #expect(text(at: path, in: folder) == backup)
        #expect(reports.last?.stillPrivate[renamed] == [noteID])
        #expect(reports.last?.stillPrivate[path] == [noteID])
    }

    func play(allowsUndo: Bool) async throws {
        await saveOpenFiles(through: now)
        var events: [(Int, () async throws -> Void)] = [
            (5, record), (4, { try await self.change(nil, self.cut) }), (8, { try await self.change(nil, self.label) }), (4, { try await self.change(nil, self.type) }),
            (3, delete), (3, comeBack), (3, rename), (6, writeDiary), (1, changeStartHour), (2, changeLate),
            (8, edit), (allowsUndo ? 2 : 0, undoLastEdit), (6, hideEdited), (2, removeNote), (1, moveNote), (4, duplicate), (3, restoreNote), (4, link), (3, takeName),
            (2, toggleFolder), (2, evict), (2, download), (2, copyFolder), (2, pickFolder), (2, pickAgain),
            (4, toggleDestination), (2, restart), (16, run), (2, lookTwice),
        ]
        if ProcessInfo.processInfo.environment["OPENBEAN_SEQUENCE_READ_ERRORS"] != "0" {
            events += [(5, toggleUnreadFile)]
            if movesUnreadFiles { events += [(5, moveUnreadFile)] }
        }
        var n = Int.random(in: 0..<events.map(\.0).reduce(0, +), using: &random)
        for (weight, event) in events {
            n -= weight
            if n < 0 { return try await event() }
        }
    }

    private func tell(_ event: String) { story.append(event) }

    private func newNumber() -> Int { number += 1; return number }

    /// Conversations that begin in the same minute and have the same title want the same file name.
    private func newTitle() -> String { "Title \(Int.random(in: 0..<3, using: &random) == 0 ? 0 : newNumber())" }

    private func present() -> UInt32? { library.recordings.keys.sorted().randomElement(using: &random) }

    private func record() {
        now += Double(Int.random(in: 0..<4, using: &random) == 0 ? 3 : Int.random(in: 1...14, using: &random) * 3600)
        let id = UInt32(now.timeIntervalSince1970)
        starts[id] = now
        speech[id] = Speech(groups: Int.random(in: 1...3, using: &random), overlaps: Bool.random(using: &random))
        library.recordings[id] = VaultRecording(start: now, title: newTitle())
        if Bool.random(using: &random) { onRecorder.insert(id) }
        tell("record \(id) with \(speech[id]!.groups) groups\(speech[id]!.overlaps ? " and overlaps" : "")")
        transcribe(id)
        changed(id)
    }

    /// The transcript as `speech` has it now, and its new cut
    private func transcribe(_ id: UInt32) {
        let s = speech[id]!
        library.transcribe(id, s.lines(id), dictated: Set(s.seconds.indices.filter { s.dictated.contains(s.seconds[$0]) }))
    }

    /// Something changes that may be hidden from then on. The app can quit at any point of it.
    private func change(_ id: UInt32?, _ body: (UInt32) -> Void) async throws {
        guard let id = id ?? present() else { return }
        let speech = speech[id], transcript = library.transcripts[id]!, file = library.files[id]!
        quit = Int.random(in: 0..<3, using: &random) == 0 ? Quit.allCases.randomElement(using: &random) : nil
        defer { quit = nil }
        body(id)
        let new = library.transcripts[id]!, isNew = new.spoken != transcript.spoken || new.dictated != transcript.dictated
        switch quit {
        // The change didn't take place.
        case .noted: (self.speech[id], library.transcripts[id], library.files[id]) = (speech, transcript, file)
        case .uncut where isNew: library.files[id] = file
        // Only a change that hides something is noted before it takes place.
        case .changed where library.files[id]!.hidesMore(than: file): break
        default: return changed(id)
        }
        tell("the app quits when the change is \(quit!)")
        try await restart()
    }

    private func cut(_ id: UInt32) {
        let all = 0..<speech[id]!.groups
        speech[id]!.joined.formSymmetricDifference([Int.random(in: all, using: &random)])
        if Int.random(in: 0..<3, using: &random) == 0 {
            speech[id]!.missing.formSymmetricDifference((Line.group + Line.overlaps).map { Int.random(in: all, using: &random) * 600 + $0 })
        }
        if Bool.random(using: &random) { speech[id]!.version += 1 }
        tell("cut \(id) from \(speech[id]!.seconds)")
        transcribe(id)
    }

    private func label(_ id: UInt32) {
        guard let c = library.files[id]!.segments.randomElement(using: &random) else { return }
        let label = [ConversationLabel.private, .private, .work, .personal].randomElement(using: &random)!
        tell("label \(id)#\(c.uid) \(label)")
        library.label(label, c.uid, of: id)
    }

    /// A conversation becomes private whose words are in a transcript that the user changed, copied or moved.
    private func hideEdited() async throws {
        let files = folders.sorted { $0.key < $1.key }.flatMap { $0.value.own.sorted { $0.key < $1.key }.map(\.value.transcriptLines) }
        guard let lines = files.filter({ $0.contains { library.recordings[$0.recording] != nil } }).randomElement(using: &random),
              let line = lines.filter({ library.recordings[$0.recording] != nil }).min(by: { ($0.recording, $0.second) < ($1.recording, $1.second) }) else { return }
        let id = line.recording, i = library.transcripts[id]!.spoken.firstIndex { Int($0.start) == line.second }
        guard let c = library.files[id]!.segments.first(where: { c in i.map(c.lines.contains) == true }) else { return }
        try await change(id) { id in
            self.tell("label \(id)#\(c.uid) private, which the user has a file of")
            self.library.label(.private, c.uid, of: id)
        }
    }

    private func type(_ id: UInt32) {
        let seconds = speech[id]!.seconds
        let typed = Bool.random(using: &random) ? Set(seconds) : Set(seconds.filter { _ in Int.random(in: 0..<3, using: &random) == 0 })
        speech[id]!.dictated.formUnion(typed)
        tell("\(typed.sorted()) of \(id) were voice typing")
        transcribe(id)
    }

    private func delete() async throws {
        guard let id = present() else { return }
        tell("delete \(id)" + (onRecorder.contains(id) ? ", still on the recorder" : ""))
        hiddenAtDeletion[id] = hidden(id)
        if hasHidden(id) { hadHidden.insert(id) }
        try library.delete(id, isOnRecorder: onRecorder.contains(id))
        if Int.random(in: 0..<5, using: &random) == 0 {
            tell("the app quits")
            try await restart()
        } else {
            add(.init(recordings: [id]))
        }
    }

    private func comeBack() {
        guard let id = onRecorder.sorted().filter({ library.recordings[$0] == nil }).randomElement(using: &random) else { return }
        library.recordings[id] = VaultRecording(start: starts[id]!, title: newTitle())
        speech[id]!.version += 1
        tell("\(id) comes back from the recorder")
        transcribe(id)
        changed(id)
    }

    private func rename() {
        guard let id = present() else { return }
        library.recordings[id]!.title = newTitle()
        for i in library.files[id]!.segments.indices where Bool.random(using: &random) {
            library.files[id]!.segments[i].summary = ConversationSummary(title: newTitle(), summary: "They talked.", keyPoints: [])
        }
        tell("new titles for \(id)")
        changed(id)
    }

    /// A summary that was under way ends, or the title of a recording that is only on the recorder changes.
    private func changeLate() {
        guard let id = speech.keys.sorted().randomElement(using: &random) else { return }
        tell("late change to \(id)")
        changed(id)
    }

    private var boundary: DayBoundary {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = VaultLibrary.zone
        return DayBoundary(startHour: startHour, calendar: calendar)
    }

    private func writeDiary() {
        var days: [String: [Conversation: UInt32]] = [:]
        for id in library.recordings.keys { for c in library.files[id]!.segments { days[DayFile.key(boundary.day(of: c.wallStart), calendar: boundary.calendar), default: [:]][c] = id } }
        guard let key = days.keys.sorted().randomElement(using: &random) else { return }
        let all = days[key]!.sorted { $0.key.wallStart < $1.key.wallStart }
        let marks = all.compactMap { c, id -> DiaryMark? in
            guard let i = c.lines.randomElement(using: &random) else { return nil }
            let line = library.transcripts[id]!.spoken[i]
            return DiaryMark(ref: ConversationRef(recording: id, uid: c.uid), at: line.start + 1, wall: c.wallStart, quote: [line.text])
        }
        library.addDay(key, all.map { ConversationRef(recording: $0.value, uid: $0.key.uid) }, marks: marks)
        tell("diary for \(key)")
        // Like `VaultService.changed(_: DayFile)`
        let isCovered = active.contains { kind in services[kind]!.coverage.map { $0.covers(library.days[key]!) { library.recordings[$0]?.start } } ?? true }
        if isCovered { add(.init(days: [key])) }
    }

    /// The app doesn't show diaries from another start hour.
    private func changeStartHour() {
        startHour = [0, 4, 12].filter { $0 != startHour }.randomElement(using: &random)!
        library.days = [:]
        tell("days start at \(startHour)")
    }

    // MARK: The user's folders

    /// One that the user can look into now
    private func openFolder() -> String? { folders.keys.sorted().filter { !folders[$0]!.isAway }.randomElement(using: &random) }

    private func url(_ folder: String, _ path: String = "") -> URL { library.home.appendingPathComponent(folder).appendingPathComponent(path) }

    private func notes(in folder: String) -> [String] { visibleNotes(in: url(folder)).keys.filter { $0.hasPrefix("OpenBean/") }.sorted() }

    private func text(at path: String, in folder: String) -> String? { try? String(contentsOf: url(folder, path), encoding: .utf8) }

    private static func noteID(_ text: String) -> String? { NoteDocument(text).noteID }

    /// What OpenBean knows about the notes in this folder
    private func records(of folder: String) -> [VaultRecord] {
        guard let id = folders[folder]!.destination else { return [] }
        let all = try? VaultRecords(folder: VaultSync.states(in: library.folder).appendingPathComponent("\(id)/notes"))
        return (all?.all.values.sorted { $0.id < $1.id }) ?? []
    }

    /// A file with the recorded bytes can become the note again unless a scan already saw it as a replacement.
    private func handOver(_ folder: String) {
        guard !folders[folder]!.isAway else { return }
        let vault = VaultFolder(url(folder), .obsidian)
        for record in records(of: folder) {
            // The app can have quit after it moved or exchanged the file. What has its old text and place now is from the user.
            var old: VaultRecord.State?
            var occupiedTarget: String?
            if let state = record.state {
                switch record.step {
                case .move(let new, let file, _, _):
                    guard let there = text(at: new, in: folder) else { break }
                    let isSame = (try? VaultFolder(url(folder), .obsidian).identity(of: new)) == file
                    let oldIsFree = isFree(state.path, in: folder)
                    if !isSame && !oldIsFree {
                        occupiedTarget = new
                        break
                    }
                    if isSame { old = state }
                    if isSame || Self.noteID(there) == record.id {
                        folders[folder]!.renaming[new] = state.path
                    } else if VaultFolder.digest(Data(there.utf8)) != state.digest {
                        // Nothing shows that this is the note.
                        folders[folder]!.deleted.insert(record.id)
                    }
                case .write:
                    let place = url(folder, state.path).deletingLastPathComponent()
                    let hidden = ((try? FileManager.default.contentsOfDirectory(at: place, includingPropertiesForKeys: nil)) ?? [])
                        .filter { $0.lastPathComponent.hasPrefix(".openbean-") }
                    if hidden.contains(where: { (try? Data(contentsOf: $0)).map(VaultFolder.digest) == state.digest }) { old = state }
                case .prepare, .remove, nil: break
                }
            }
            for state in record.known where state != old && state.path != occupiedTarget {
                guard let own = folders[folder]!.own[state.path], folders[folder]!.written[state.path]?.contains(own) == true,
                      VaultFolder.digest(Data(own.utf8)) == state.digest else { continue }
                if let file = try? vault.identity(of: state.path), replacements[record.id]?.contains(file) == true { continue }
                folders[folder]!.own[state.path] = nil
            }
        }
    }

    private func rememberReplacements(in folder: String, files: [String: String]) {
        let owned = folders[folder]!.own
        let vault = VaultFolder(url(folder), .obsidian)
        let identities = Set(owned.keys.compactMap { path -> String? in
            guard files[path] != nil else { return nil }
            return try? vault.identity(of: path)
        })
        for record in records(of: folder) {
            guard record.step == nil, let state = record.state, !state.digest.isEmpty,
                  let original = record.placed?.file, identities.contains(original),
                  let text = files[state.path], owned[state.path] == text, VaultFolder.digest(Data(text.utf8)) != state.digest,
                  let file = try? vault.identity(of: state.path), file != original else { continue }
            replacements[record.id, default: []].insert(file)
        }
    }

    /// The user writes, copies or brings back a file. `old` is what was there.
    private func put(_ text: String, at path: String, in folder: String, over old: String?, saves: Bool = true) {
        if saves {
            let file = url(folder, path)
            do {
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                let replaces = text.utf8.count % 2 == 0
                if replaces || !FileManager.default.fileExists(atPath: file.path) {
                    folders[folder]!.replaced.insert(path)
                    if folders[folder]!.moved.remove(path) != nil { folders[folder]!.seen.remove(path) }
                }
                try text.write(to: file, atomically: replaces, encoding: .utf8)
            } catch { return problem("the test can't write \(path): \(error)") }
        }
        if let own = folders[folder]!.own[path], own != old { folders[folder]!.overwritten.append(own) }
        folders[folder]!.own[path] = text
        noteUnseen(text, at: path, in: folder)
    }

    private func noteUnseen(_ text: String, at path: String, in folder: String) {
        folders[folder]!.unseen[path] = Set(Line.all(in: text).map(\.recording))
        if let id = Self.noteID(text).flatMap(VaultID.recording) { folders[folder]!.named[path, default: []].insert(id) }
        if folders[folder]!.seen.contains(path) || text.tellsItsNote { folders[folder]!.disguised.remove(path) } else { folders[folder]!.disguised.insert(path) }
    }

    /// A run went through that looked at these recordings, and at every file.
    private func noteSeen(_ looked: Set<UInt32>, in folder: String) {
        let files = visibleNotes(in: url(folder))
        rememberReplacements(in: folder, files: files)
        for text in files.filter({ folders[folder]!.own[$0.key] == nil }).values { if let id = Self.noteID(text) { folders[folder]!.sections[id] = text.speechSections } }
        let written = Set(folders[folder]!.sections.values.joined())
        folders[folder]!.disguised = folders[folder]!.disguised.filter { path in files[path]?.speechSections.contains(where: written.contains) != true }
        folders[folder]!.unseen = folders[folder]!.unseen.mapValues { $0.subtracting(looked) }.filter { !$0.value.isEmpty }
        var seen = Set(files.keys).subtracting(folders[folder]!.disguised)
        if movesUnreadFiles, let unreadFile, unreadFile.folder == folder, folders[folder]!.seen.contains(unreadFile.path) {
            seen.insert(unreadFile.path)
        }
        folders[folder]!.seen = seen
        folders[folder]!.replaced = []
        folders[folder]!.moved = []
    }

    /// The user deletes a file or moves it away.
    private func take(_ path: String, _ text: String, from folder: String) {
        // The app can have stopped while it held a text of the user's. That one comes back, or after a write it goes to the 30-day store.
        let isWriting = records(of: folder).contains { if $0.state?.path == path, case .write = $0.step { true } else { false } }
        if let own = folders[folder]!.own[path], own == text || isWriting {
            folders[folder]!.own[path] = nil
            if own != text { folders[folder]!.overwritten.append(own) }
        }
        for record in records(of: folder) where record.texts.contains(where: { $0.path == path }) {
            // A write or a rename that stopped too early left nothing there. Then the file was only the user's.
            let isThere = record.state.map { $0.path == path || isFree($0.path, in: folder) }
            guard isThere ?? (folders[folder]!.written[path]?.contains { Self.noteID($0) == record.id } == true) else { continue }
            folders[folder]!.deleted.insert(record.id)
        }
    }

    /// A note in a folder that the user can look into now
    private func anyNote() -> (folder: String, path: String, text: String)? {
        guard let folder = openFolder(), let path = notes(in: folder).randomElement(using: &random), let text = text(at: path, in: folder) else { return nil }
        return (folder, path, text)
    }

    private func isFree(_ path: String, in folder: String) -> Bool {
        text(at: path, in: folder) == nil && !folders[folder]!.evicted.contains(path)
            && !(unreadFile?.folder == folder && unreadFile?.path == path)
    }

    private func edit() {
        guard let (folder, path, old) = anyNote() else { return }
        let edit = newEdit(in: folder)
        let text = edit(old)
        tell("the user edits \(path) in \(folder): \(edit)")
        put(text, at: path, in: folder, over: old)
        lastEdit = (folder, path, old, text)
    }

    private func undoLastEdit() {
        guard let edit = lastEdit, folders[edit.folder]?.own[edit.path] == edit.after,
              text(at: edit.path, in: edit.folder) == edit.after else { return }
        lastEdit = nil
        tell("the user undoes an edit to \(edit.path) in \(edit.folder)")
        put(edit.before, at: edit.path, in: edit.folder, over: edit.after)
    }

    /// The user edits a file at its new name after the app quit during the rename.
    private func editRenamed(in folder: String) {
        for case (let old?, .move(let new, _, _, _)) in records(of: folder).map({ ($0.state?.path, $0.step) }) {
            guard let text = text(at: new, in: folder), folders[folder]!.own[new] == nil else { continue }
            let edit = newEdit(in: folder)
            tell("the user edits \(new) in \(folder), which was \(old): \(edit)")
            if folders[folder]!.seen.contains(old) { folders[folder]!.seen.insert(new) }
            put(edit(text), at: new, in: folder, over: text)
        }
    }

    private func newEdit(in folder: String) -> Edit {
        let ids = visibleNotes(in: url(folder)).values.compactMap(Self.noteID).sorted()
        // After the first of these only the place tells what the text is from.
        return Edit(kinds: Int.random(in: 0..<4, using: &random) == 0 ? [.noProperties, .noMarks] : Edit.Kind.allCases.filter { _ in Int.random(in: 0..<3, using: &random) == 0 },
                    word: "u\(newNumber())u", id: ids.randomElement(using: &random) ?? "")
    }

    private func removeNote() throws {
        guard let (folder, path, text) = anyNote() else { return }
        tell("the user deletes \(path) in \(folder)")
        try FileManager.default.removeItem(at: url(folder, path))
        take(path, text, from: folder)
    }

    private func moveNote() throws {
        guard let (folder, path, text) = anyNote() else { return }
        let target = "OpenBean/\(["Work", "Mine"].randomElement(using: &random)!)/Moved \(newNumber())"
        // Finder keeps the file. An editor or a sync tool can write a new one and delete the old.
        let keeps = Bool.random(using: &random)
        let other = active.map { services[$0]!.folder }.first { $0 != folder && !folders[$0]!.isAway }
        let destination = keeps && folders[folder]!.own[path] == text && folders[folder]!.seen.contains(path)
            && !folders[folder]!.replaced.contains(path) ? other ?? folder : folder
        let new = destination != folder && Bool.random(using: &random) ? "\(target)/\(path.split(separator: "/").last!)" : "\(target).md"
        tell("the user moves \(path) in \(folder) to \(new) in \(destination)\(keeps ? "" : " as a new file")")
        if keeps {
            try FileManager.default.createDirectory(at: url(destination, new).deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: url(folder, path), to: url(destination, new))
            if folders[folder]!.replaced.contains(path) { folders[destination]!.replaced.insert(new) } else if folders[folder]!.seen.contains(path) {
                folders[destination]!.seen.insert(new)
                folders[destination]!.moved.insert(new)
                folders[destination]!.named[new] = folders[folder]!.named[path]
            }
        } else {
            try FileManager.default.removeItem(at: url(folder, path))
        }
        take(path, text, from: folder)
        put(text, at: new, in: destination, over: nil, saves: !keeps)
    }

    /// Finder or a sync tool makes a second file of a note.
    private func duplicate() {
        guard let (folder, path, text) = anyNote() else { return }
        let new = NoteLink.withoutExtension(path) + [" copy", " 2", " (conflict)"].randomElement(using: &random)! + ".md"
        guard isFree(new, in: folder) else { return }
        tell("\(path) in \(folder) gets the copy \(new)")
        put(text, at: new, in: folder, over: nil)
        // Another Mac can have made it, and this one doesn't have it yet.
        if Int.random(in: 0..<3, using: &random) == 0 { evict(new, in: folder) }
        if folders[folder]!.own[path] == text {
            let second = NoteLink.withoutExtension(new) + " (second copy).md"
            if isFree(second, in: folder) {
                tell("\(path) in \(folder) gets another copy \(second)")
                put(text, at: second, in: folder, over: nil)
            }
        }
    }

    /// A backup brings an older text of one file back to its place.
    private func restoreNote() {
        guard let folder = openFolder() else { return }
        let now = visibleNotes(in: url(folder)), all = folders[folder]!.history.filter { !folders[folder]!.evicted.contains($0.key) }
        let other = all.filter { unreadFile?.folder != folder || unreadFile?.path != $0.key }.flatMap { path, texts in
            texts.enumerated().filter { $0.element != now[path] }.map { (path: path, n: $0.offset, text: $0.element) }
        }
        guard let (path, n, text) = other.sorted(by: { ($0.path, $0.n) < ($1.path, $1.n) }).randomElement(using: &random) else { return }
        let old = now[path]
        tell("a backup brings text \(n + 1) of \(path) back in \(folder)\(old == nil ? ", which was gone" : "")")
        put(text, at: path, in: folder, over: old)
        for record in records(of: folder) where record.known.contains(where: { $0.path == path }) { folders[folder]!.deleted.remove(record.id) }
    }

    /// Notes what is in the folder, for the backup.
    private func backUp(_ folder: String) {
        for (path, text) in visibleNotes(in: url(folder)) where path.hasPrefix("OpenBean/") && folders[folder]!.history[path]?.contains(text) != true {
            folders[folder]!.history[path, default: []].append(text)
        }
    }

    /// A file of the user's links to a note, also one beside it.
    private func link() {
        guard let (folder, path, _) = anyNote() else { return }
        let parts = path.split(separator: "/").map(String.init), name = parts.last!, place = parts.dropLast().joined(separator: "/")
        func escaped(_ s: String) -> String { s.replacing(" ", with: "%20") }
        let links = [
            ("", "[[\(NoteLink.stem(path))]]"), ("", "[Call [notes]](<\(path)>)"), ("", "![a \\] b](\(escaped(path)))"),
            (place, "[[\(NoteLink.stem(path))]]"), (place, "[call](\(escaped(name)))"), (place, "[call](<./\(name)>)"),
            (place, "[call](../\(parts.dropLast().last!)/\(escaped(name))#Summary)"), (place, "[[./\(NoteLink.stem(path))]]"),
            ("OpenBean/Mine", "[call](\(String(repeating: "../", count: 2))\(escaped(path)))"),
        ]
        let (at, link) = links.randomElement(using: &random)!, new = (at.isEmpty ? "" : at + "/") + "Mine \(newNumber()).md"
        tell("the user makes \(new) in \(folder) with the link \(link)")
        put("See \(link), u\(newNumber())u", at: new, in: folder, over: nil)
    }

    /// A file of the user's gets a name that OpenBean wants, for the next title or for a step that a run didn't finish.
    private func takeName() throws {
        guard let folder = openFolder() else { return }
        let steps = records(of: folder).compactMap { record -> (new: String, old: String?)? in
            switch record.step {
            case .move(let new, _, _, _): (new, record.state?.path)
            case .prepare(let next), .write(let next, _): (next.path, nil)
            case .remove, nil: nil
            }
        }
        let new: String
        if let step = steps.filter({ isFree($0.new, in: folder) }).randomElement(using: &random) {
            new = step.new
            if let old = step.old, let text = text(at: old, in: folder), Bool.random(using: &random) {
                tell("the user deletes \(old) in \(folder)")
                try FileManager.default.removeItem(at: url(folder, old))
                take(old, text, from: folder)
            }
        } else if let path = notes(in: folder).randomElement(using: &random) {
            new = path.replacing(#/Title \d+/#) { _ in "Title \(self.number + 1)" }
        } else { return }
        guard isFree(new, in: folder) else { return }
        tell("the user makes \(new) in \(folder)")
        put("u\(newNumber())u", at: new, in: folder, over: nil)
    }

    private func toggleFolder() { if let folder = folders.keys.sorted().randomElement(using: &random) { setAway(folder, !folders[folder]!.isAway) } }

    private func toggleUnreadFile() throws {
        if let file = unreadFile {
            guard !folders[file.folder]!.isAway else { return }
            try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url(file.folder, file.path).path)
            #expect(text(at: file.path, in: file.folder) == file.text)
            tell("\(file.path) in \(file.folder) can be read again")
            unreadFile = nil
            if movesUnreadFiles, !isCalm, Bool.random(using: &random) {
                let edit = Edit(kinds: [.noProperties, .noMarks], word: "u\(newNumber())u", id: "")
                let text = edit(file.text)
                try Data(text.utf8).write(to: url(file.folder, file.path))
                put(text, at: file.path, in: file.folder, over: file.text, saves: false)
                tell("the user strips \(file.path) in \(file.folder)")
            }
            return
        }
        guard let folder = openFolder(),
              let path = notes(in: folder).filter({ $0.hasPrefix("OpenBean/") }).randomElement(using: &random),
              let text = text(at: path, in: folder) else { return }
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: url(folder, path).path)
        unreadFile = (folder, path, text)
        tell("\(path) in \(folder) can't be read")
    }

    private func moveUnreadFile() throws {
        guard let file = unreadFile, !folders[file.folder]!.isAway else { return }
        let destination = openFolder() ?? file.folder
        let path = "OpenBean/Mine/Unread \(newNumber()).md"
        let manager = FileManager.default
        try manager.createDirectory(at: url(destination, path).deletingLastPathComponent(), withIntermediateDirectories: true)
        try manager.moveItem(at: url(file.folder, file.path), to: url(destination, path))
        take(file.path, file.text, from: file.folder)
        if folders[file.folder]!.seen.contains(file.path) {
            folders[destination]!.seen.insert(path)
            folders[destination]!.moved.insert(path)
            folders[destination]!.named[path] = folders[file.folder]!.named[file.path]
        }
        put(file.text, at: path, in: destination, over: nil, saves: false)
        unreadFile = (destination, path, file.text)
        tell("the user moves unread \(file.path) in \(file.folder) to \(path) in \(destination)")
        if Bool.random(using: &random) {
            put("Shopping list u\(newNumber())u", at: file.path, in: file.folder, over: nil)
            tell("the user puts a shopping list at \(file.path) in \(file.folder)")
        }
    }

    private func setAway(_ folder: String, _ isAway: Bool) {
        guard folders[folder]!.isAway != isAway else { return }
        folders[folder]!.isAway = isAway
        try? FileManager.default.setAttributes([.posixPermissions: isAway ? 0 : 0o755], ofItemAtPath: url(folder).path)
        tell("\(folder) \(isAway ? "can't be read" : "is back")")
    }

    /// iCloud takes a note from this Mac and leaves a placeholder.
    private func evict() {
        if let folder = openFolder(), let path = notes(in: folder).randomElement(using: &random) { evict(path, in: folder) }
    }

    private func evict(_ path: String, in folder: String) {
        if unreadFile?.folder == folder, unreadFile?.path == path { return }
        try? FileManager.default.moveItem(at: url(folder, path), to: placeholder(path, in: folder))
        folders[folder]!.evicted.insert(path)
        tell("iCloud takes \(path) in \(folder)")
    }

    private func placeholder(_ path: String, in folder: String) -> URL {
        let file = url(folder, path)
        return file.deletingLastPathComponent().appendingPathComponent(".\(file.lastPathComponent).icloud")
    }

    private func download() { if let folder = openFolder() { download(folder) } }

    private func download(_ folder: String) {
        for path in folders[folder]!.evicted {
            do { try FileManager.default.moveItem(at: placeholder(path, in: folder), to: url(folder, path)) }
            catch { problem("\(path) can't come back: \(error)") }
        }
        if !folders[folder]!.evicted.isEmpty { tell("iCloud brings everything back to \(folder)") }
        folders[folder]!.evicted = []
    }

    /// The whole folder, or only some of its notes
    private func copyFolder() throws {
        guard folders.count < 3, let folder = openFolder(), movesUnreadFiles || unreadFile?.folder != folder else { return }
        let copy = "Copy \(folders.count)"
        tell("the user copies \(folder) to \(copy)")
        let unread = unreadFile.flatMap { $0.folder == folder ? url(folder, $0.path) : nil }
        do {
            if let unread { try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: unread.path) }
            defer { if let unread { try? FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: unread.path) } }
            try FileManager.default.copyItem(at: url(folder), to: url(copy))
        }
        let left = [[""], ["Diary/"], ["Diary/"], ["Transcripts/"], ["1.md", "3.md", "5.md", "7.md", "9.md"]].randomElement(using: &random)!
        for path in notes(in: copy) where !left.contains(where: path.contains) {
            tell("  without \(path)")
            try FileManager.default.removeItem(at: url(copy, path))
        }
        if Bool.random(using: &random) {
            tell("  as it was at first")
            for path in notes(in: copy) { if let text = folders[folder]!.history[path]?.first { try text.write(to: url(copy, path), atomically: true, encoding: .utf8) } }
        }
        folders[copy] = Folder(written: folders[folder]!.written, evicted: folders[folder]!.evicted)
        folders[copy]!.own = visibleNotes(in: url(copy))
        for path in folders[copy]!.evicted { folders[copy]!.own[path] = try String(contentsOf: placeholder(path, in: copy), encoding: .utf8) }
        for (path, text) in folders[copy]!.own { noteUnseen(text, at: path, in: copy) }
    }

    private func pickFolder() async throws {
        try await connect(folders.keys.sorted().randomElement(using: &random)!, Kind.allCases.randomElement(using: &random)!)
    }

    /// The user picks the folder that is on already.
    private func pickAgain() async throws {
        if let kind = active.randomElement(using: &random) { try await connect(services[kind]!.folder, kind) }
    }

    // MARK: The app's service

    private var active: [Kind] { Kind.allCases.filter { services[$0]?.destination.isOn == true } }

    private func concerns(_ id: UInt32) -> Bool {
        active.contains { kind in
            guard let coverage = services[kind]!.coverage else { return true }
            return coverage.hasNotes(from: id) || library.recordings[id].map { coverage.covers(recording: id, from: $0.start) } == true
                || services[kind]!.backlog.stillPrivate.values.joined().contains { VaultID.recording(of: $0) == id }
                || services[kind]!.backlog.hasWork(about: id)
        }
    }

    private func changed(_ id: UInt32) { if concerns(id) { add(.init(recordings: [id])) } }

    private func add(_ work: VaultBacklog.Work) {
        for kind in active {
            services[kind]!.backlog.add(work)
            try? saveBacklog(kind)
        }
    }

    private func saveBacklog(_ kind: Kind) throws { try services[kind]!.backlog.save(services[kind]!.destination.id, in: library.folder) }

    private func readNotes(_ kind: Kind) async throws {
        let destination = services[kind]!.destination
        let coverage = VaultCoverage(destination, known: try await sync.quotes(of: destination.id))
        services[kind]!.coverage = coverage
        services[kind]!.backlog.updateCoverage(coverage) { library.recording($0)?.start }
    }

    private func open(_ kind: Kind) async throws {
        let privacy = VaultPrivacy(try sync.deletedPrivateTimes())
        try await readNotes(kind)
        services[kind]!.backlog.open(services[kind]!.coverage!, present: library.recordings.mapValues(\.start), under: privacy)
        try saveBacklog(kind)
    }

    private func connect(_ folder: String, _ kind: Kind, since: Date? = nil) async throws {
        let old = services[kind]?.destination
        try await turnOn(kind, in: folder) { [self] others in
            try await sync.connect(url(folder), kind: kind, names: NoteNames(), since: since ?? (old?.isOn == true ? old!.since : now), others: others)
        }
    }

    private func toggleDestination() async throws {
        guard let kind = services.keys.sorted(by: { $0.rawValue < $1.rawValue }).randomElement(using: &random) else { return }
        if services[kind]!.destination.isOn {
            turnOff(kind)
            if Bool.random(using: &random) { return }
        }
        let old = services[kind]!.destination
        try await turnOn(kind, in: services[kind]!.folder) { [self] others in try await sync.reconnect(old, since: now, others: others) }
    }

    private func turnOff(_ kind: Kind) {
        services[kind]!.destination.isOn = false
        tell("the user turns \(kind) off")
    }

    private func turnOn(_ kind: Kind, in folder: String, _ connect: ([NoteDestination]) async throws -> NoteDestination) async throws {
        setAway(folder, false)
        tell("the user picks \(folder) for \(kind)")
        let before = visibleNotes(in: url(folder))
        defer { if visibleNotes(in: url(folder)) != before { problem("\(folder) changed when the user picked it") } }
        do {
            let new = try await connect(services.filter { $0.key != kind }.map(\.value.destination))
            folders[folder]!.destination = new.id
            // From now on somebody has to look at every file.
            folders[folder]!.unseen = [:]
            rememberReplacements(in: folder, files: before)
            handOver(folder)
            let quits = !isCalm && Int.random(in: 0..<4, using: &random) == 0
            // Otherwise the app quits before the destination counts as on.
            if !quits || Bool.random(using: &random) { services[kind] = Service(destination: new, backlog: VaultBacklog.load(new.id, in: library.folder) ?? VaultBacklog()) }
            if quits {
                tell("  the app quits")
                return try await restart()
            }
        } catch VaultProblem.alreadyUsed {
            #expect(active.contains { $0 != kind && services[$0]!.folder == folder })
            return tell("  the other notes are there")
        } catch VaultProblem.notDownloaded(let path) {
            #expect(folders[folder]!.evicted.contains(path))
            return tell("  \(path) isn't there")
        } catch VaultProblem.unreadable(let path) where unreadFile?.folder == folder {
            #expect(unreadFile?.path == path)
            return tell("  \(path) can't be read")
        }
        services[kind]!.backlog.turnOn()
        try saveBacklog(kind)
        try await open(kind)
    }

    /// The app quits or crashes, and starts again.
    private func restart() async throws {
        tell("the app starts")
        disturbance.hasStopped = false
        let disturbance = disturbance
        sync = VaultSync(library: library.folder) { try disturbance.reached($0, $1) }
        for kind in active {
            services[kind]!.backlog = VaultBacklog.load(services[kind]!.destination.id, in: library.folder) ?? VaultBacklog()
            try await open(kind)
        }
        // Like `ConversationStore.backfill`
        quit = nil
        for id in library.recordings.keys.sorted() {
            let transcript = library.transcripts[id]!
            guard !library.files[id]!.isCurrent(transcriptHash: ConversationFile.fingerprint(transcript.spoken), voiceTyping: transcript.dictated) else { continue }
            tell("  \(id) gets its new cut")
            transcribe(id)
            changed(id)
        }
    }

    private func run() async throws {
        if active.isEmpty { try await toggleDestination() }
        guard let first = active.first else { return }
        if active.allSatisfy({ services[$0]!.backlog.isEmpty }) { rename() }
        let quits = Bool.random(using: &random), edit = newEdit(in: services[first]!.folder)
        let save = Disturbance.Kind.save(edit, replaces: Bool.random(using: &random), quits: quits)
        disturbance.kind = [.none, .saveOriginal, .stop, .stop, save, .saveThroughOpenFile(edit), .delete(quits: quits),
                            .withdraw(sync), .turnOff(sync)].randomElement(using: &random)!
        disturbance.isAtRename = Int.random(in: 0..<3, using: &random) == 0
        if disturbance.isAtRename { rename() }
        disturbance.countdown = Int.random(in: 0..<(disturbance.isAtRename ? 9 : [6, 30].randomElement(using: &random)!), using: &random)
        tell("run, and after \(disturbance.countdown) steps\(disturbance.isAtRename ? " of renames" : "") \(disturbance.kind)")
        var untilChange = Int.random(in: 0..<30, using: &random)
        // The library also changes while a run reads it.
        library.reading = { [unowned self] _ in
            untilChange -= 1
            guard untilChange == 0, let id = present() else { return }
            [cut, label, type].randomElement(using: &random)!(id)
            changed(id)
        }
        for kind in active { try await write(kind) }
        library.reading = { _ in }
        (disturbance.kind, disturbance.isAtRename) = (.none, false)
    }

    /// The second of two runs about everything finds nothing to do.
    private func lookTwice() async throws {
        for kind in active {
            tell("two runs about everything for \(kind)")
            var last: [VaultReport] = []
            var before: [String: Data]?
            for _ in 0..<2 {
                let work = VaultBacklog.Work(recordings: Set(speech.keys), days: Set(library.days.keys))
                if movesUnreadFiles { services[kind]!.backlog.add(work) } else { add(work) }
                let reports = try await write(kind)
                let after = diskBytes()
                if movesUnreadFiles, last == reports, let before, after != before {
                    let changed = Set(after.keys).union(before.keys).filter { after[$0] != before[$0] }
                    problem("an unchanged run changed \(changed.map { String($0.dropFirst(library.home.path.count + 1)) }.sorted())")
                }
                (last, before) = (reports, after)
            }
            for report in last where !(report.written.isEmpty && report.removed.isEmpty) { problem("another run changes \(report)") }
        }
    }

    private func diskBytes() -> [String: Data] {
        let roots = folders.keys.sorted().map { url($0) } + [VaultSync.states(in: library.folder)]
        return Dictionary(uniqueKeysWithValues: roots.flatMap { root in
            let paths = (try? FileManager.default.subpathsOfDirectory(atPath: root.path)) ?? []
            return paths.compactMap { path in
                let file = root.appendingPathComponent(path)
                return (try? Data(contentsOf: file)).map { (file.path, $0) }
            }
        })
    }

    /// Notes what the user and OpenBean did in this folder while a part of a run wrote there.
    private func meanwhile(in folder: String, _ kind: Kind) {
        defer { for (path, text) in visibleNotes(in: url(folder)) where folders[folder]!.own[path] == nil { folders[folder]!.written[path, default: []].insert(text) } }
        if let editor = disturbance.editor.take() {
            if disturbance.saved?.path == editor.path {
                folders[folder]!.overwritten.append(editor.first)
                let delay: TimeInterval = editor.first.utf8.count.isMultiple(of: 2) ? 0 : 2 * 86_400
                editorSaves.append((editor.file, folder, editor.last, now.addingTimeInterval(delay)))
            } else { try? editor.file.close() }
        }
        if let (path, opened, old, new) = disturbance.saved.take() {
            tell("  the user saved \(path) meanwhile\(old == nil ? ", which was gone" : "")")
            // OpenBean knows the new name of a note too.
            if path != opened, folders[folder]!.seen.contains(opened) { folders[folder]!.seen.insert(path) }
            put(new, at: path, in: folder, over: old, saves: false)
            if path != opened { folders[folder]!.renaming[path] = opened }
            // The app can have moved the file after that and quit.
            for record in records(of: folder) where record.state?.path == path {
                guard case .move(let place, _, _, _) = record.step, text(at: path, in: folder) == nil, text(at: place, in: folder) == new else { continue }
                folders[folder]!.follow(path, to: place)
            }
        }
        followRenames(folder)
        if let (path, text) = disturbance.deleted.take() {
            tell("  the user deleted \(path) meanwhile")
            take(path, text, from: folder)
        }
        if let before = disturbance.atTurnOff.take() {
            turnOff(kind)
            let after = visibleNotes(in: url(folder))
            for path in Set(before.keys).union(after.keys).sorted() where before[path] != after[path] { problem("a run changed \(path) after the user turned the notes off") }
        }
    }

    private func saveOpenFiles(through date: Date) async {
        let due = editorSaves.filter { $0.at <= date }
        editorSaves.removeAll { $0.at <= date }
        for edit in due {
            defer { try? edit.file.close() }
            do {
                tell("the editor saves through its original handle in \(edit.folder) at \(edit.at)")
                try disturbance.save(edit.text, through: edit.file)
                folders[edit.folder]!.overwritten.append(edit.text)
            } catch { problem("the editor couldn't save through its open file: \(error)") }
        }
        if !due.isEmpty { await sync.purgeReplacedFiles() }
    }

    /// Like `VaultService.write`. Returns what the parts of the run did.
    @discardableResult
    private func write(_ kind: Kind) async throws -> [VaultReport] {
        var reports: [VaultReport] = []
        let folder = services[kind]!.folder
        disturbance.folder = url(folder)
        disturbance.records = VaultSync.states(in: library.folder).appendingPathComponent("\(services[kind]!.destination.id)/notes")
        while services[kind]!.destination.isOn, !services[kind]!.backlog.isEmpty {
            services[kind]!.backlog.begin()
            handOver(folder)
            do {
                while let work = services[kind]!.backlog.next(limit: 4) {
                    disturbance.before = visibleNotes(in: url(folder))
                    let reader = VaultReader(library, coverage: services[kind]!.coverage!, boundary: boundary, words: VaultWords(), now: now)
                    let on = active.map { services[$0]!.destination }
                    let (outcome, found) = try await reader.write(work, to: services[kind]!.destination, with: sync, activeDestinations: on)
                    meanwhile(in: folder, kind)
                    await saveOpenFiles(through: now)
                    checkLinks(folder, since: disturbance.before)
                    guard services[kind]!.destination.isOn else { return reports }
                    if disturbance.hasStopped {
                        tell("  stopped in \(work)")
                        if Bool.random(using: &random) { try takeName() } else { editRenamed(in: folder) }
                        try await restart()
                        return reports
                    }
                    services[kind]!.destination = found
                    try await readNotes(kind)
                    services[kind]!.backlog.finish(outcome)
                    try saveBacklog(kind)
                    if let file = unreadFile, file.folder == folder {
                        #expect(FileManager.default.fileExists(atPath: url(folder, file.path).path))
                        let hidesSpeech = library.files.values.contains { $0.holdsPrivate } || !hadHidden.isEmpty
                            || outcome.looked.contains { library.transcripts[$0]?.dictated.isEmpty == false }
                        if hidesSpeech { #expect(outcome.report.failed[file.path] != nil, "\(file.path) after \(story)") }
                    }
                    reports.append(outcome.report)
                    if outcome.report.failed.isEmpty, outcome.report.unfinished.isEmpty { checkOwnFiles(folder) }
                    noteSeen(outcome.looked, in: folder)
                    backUp(folder)
                    tell("  \(kind) \(work): wrote \(outcome.report.written), removed \(outcome.report.removed), edited \(outcome.report.edited), private \(outcome.report.stillPrivate), failed \(outcome.report.failed) \(outcome.report.unfinished)")
                }
                if services[kind]!.backlog.isEmpty { check(folder, services[kind]!, isLast: false) }
                return reports
            } catch is VaultPass.Withdrawn {
                tell("  a run begins again")
                meanwhile(in: folder, kind)
                checkLinks(folder, since: disturbance.before)
                // A run that ends before it writes doesn't recover from a quit. The user's save comes back in the next one.
                checkOwnFiles(folder, except: Set(records(of: folder).filter { $0.step != nil }.compactMap(\.state?.path)))
                try await readNotes(kind)
                try saveBacklog(kind)
                if case .none = disturbance.kind, let id = present() {
                    label(id)
                    changed(id)
                }
            } catch let problem as VaultProblem {
                tell("  \(problem)")
                meanwhile(in: folder, kind)
                #expect(folders[folder]!.isAway || !folders[folder]!.evicted.isEmpty)
                if visibleNotes(in: url(folder)) != disturbance.before { self.problem("a run changed \(folder) although \(problem)") }
                try await readNotes(kind)
                try saveBacklog(kind)
                return reports
            }
        }
        return reports
    }

    // MARK: The end

    /// What no note may have. Whether a line at the edge of private time is private depends on the transcript, because not all have
    /// it at the same time. It counts when it is private in all of them, or with `inAny` in one.
    private func hidden(_ id: UInt32, inAny: Bool = false) -> Set<Line> {
        guard library.recordings[id] != nil, let file = library.files[id] else { return hiddenAtDeletion[id] ?? [] }
        let all = Set((0..<speech[id]!.groups).flatMap { g in (Line.group + Line.overlaps + Line.pause).map { Line(recording: id, second: g * 600 + $0) } })
        let dictated = speech[id]!.dictated.intersection(speech[id]!.seconds)
        return all.filter { line in
            let isPrivate = [0, 0.5].map { shift in file.privateSpans!.contains {
                ConversationMatching.shareTime(line.span.lowerBound + shift, line.span.upperBound + shift, $0.lowerBound, $0.upperBound)
            } }
            return dictated.contains(line.second) || (inAny ? isPrivate.contains(true) : !isPrivate.contains(false))
        }
    }

    /// Whether anything in a recording is private or voice typing
    private func hasHidden(_ id: UInt32) -> Bool {
        library.files[id]?.privateSpans?.isEmpty == false || library.transcripts[id]?.dictated.isEmpty == false
    }

    /// Looks at every folder once all is well again.
    func finish() async throws {
        isCalm = true
        await saveOpenFiles(through: now.addingTimeInterval(2 * 86_400))
        for folder in folders.keys.sorted() {
            setAway(folder, false)
            download(folder)
        }
        if unreadFile != nil { try toggleUnreadFile() }
        if Bool.random(using: &random) { try await restart() }
        for folder in folders.keys.sorted() {
            var kind = active.first { services[$0]!.folder == folder }
            if kind == nil {
                kind = Kind.allCases.randomElement(using: &random)!
                try await connect(folder, kind!)
            }
            tell("last run in \(folder)")
            for _ in 0..<3 { for kind in active { try await write(kind) } }
            for kind in active where !services[kind]!.backlog.isEmpty { problem("something is left to write for \(kind)") }
            // The first of these runs sees which notes the user deleted.
            var last: [VaultReport] = []
            var before: [String: Data]?
            for _ in 0..<2 {
                let work = VaultBacklog.Work(recordings: Set(speech.keys), days: Set(library.days.keys))
                if movesUnreadFiles { services[kind!]!.backlog.add(work) } else { add(work) }
                let reports = try await write(kind!)
                let after = diskBytes()
                if movesUnreadFiles, last == reports, let before, after != before {
                    let changed = Set(after.keys).union(before.keys).filter { after[$0] != before[$0] }
                    problem("an unchanged last run changed \(changed.map { String($0.dropFirst(library.home.path.count + 1)) }.sorted()) in \(folder)")
                }
                (last, before) = (reports, after)
            }
            // The runs looked at everything.
            folders[folder]!.unseen = [:]
            check(folder, services[kind!]!, isLast: true)
            for report in last where !(report.written.isEmpty && report.removed.isEmpty && report.failed.isEmpty) { problem("another run changes \(report)") }
            let hidden = try FileManager.default.subpathsOfDirectory(atPath: url(folder).path).filter { $0.contains("/.openbean-") }
            if !last.isEmpty, !hidden.isEmpty { problem("\(hidden) are left over") }
        }
    }

    private func problem(_ text: String) {
        problems.append(text)
        tell("PROBLEM: \(text)")
    }

    /// The app took back a rename, and the user's file went along. Another note can have the new name since.
    private func followRenames(_ name: String) {
        for (new, old) in folders[name]!.renaming {
            guard let own = folders[name]!.own[new], text(at: new, in: name) != own, text(at: old, in: name) == own else { continue }
            folders[name]!.follow(new, to: old)
        }
    }

    /// Every file that the user made or changed is still where they put it, as they left it.
    private func checkOwnFiles(_ name: String, except open: Set<String> = []) {
        followRenames(name)
        for (path, text) in folders[name]!.own.sorted(by: { $0.key < $1.key }) where !folders[name]!.evicted.contains(path) && !open.contains(path) {
            if unreadFile?.folder == name, unreadFile?.path == path { continue }
            let now = self.text(at: path, in: name)
            guard now != text else { continue }
            problem("the user's \(path) in \(name) \(now == nil ? "is gone" : "changed")")
            folders[name]!.own[path] = nil
        }
        folders[name]!.renaming = [:]
    }

    /// Every link in a file of the user's that led to a note before a run still does, in whichever way an app reads it.
    private func checkLinks(_ name: String, since before: [String: String]) {
        let after = visibleNotes(in: url(name)), own = folders[name]!.own
        let new = after.filter { before[$0.key] == nil }.values
        for (source, text) in after.sorted(by: { $0.key < $1.key }) where own[source] == text && before[source] == text {
            for link in Link.all(in: text) {
                for case (let old?, nil) in zip(link.places(from: source, in: before.keys), link.places(from: source, in: after.keys)) {
                    // A transcript can go for good. The user can give its id to another note of theirs.
                    let gone = before[old]!, id = Self.noteID(gone)
                    if id != nil, new.contains(where: { $0 == gone || Self.noteID($0) == id && !own.values.contains($0) }) { problem("the link to \(link) in \(source) led to \(old)") }
                }
            }
        }
    }

    private func check(_ name: String, _ service: Service, isLast: Bool) {
        checkOwnFiles(name)
        let folder = folders[name]!, hidden = Set(speech.keys.flatMap { self.hidden($0) })
        var files = visibleNotes(in: url(name))
        if let file = unreadFile, file.folder == name { files[file.path] = file.text }
        for (path, text) in files.sorted(by: { $0.key < $1.key }) where folder.unseen[path] == nil {
            let lines = Line.all(in: text).intersection(hidden), reported = service.backlog.stillPrivate[path] ?? []
            guard !lines.isEmpty else { continue }
            let transcribed = Set(text.transcriptLines.intersection(hidden).map(\.recording))
            if folder.own[path] == nil {
                problem("\(path) has \(lines) although it is as OpenBean wrote it")
            } else if folder.disguised.contains(path) {
                continue
            } else if transcribed.isEmpty {
                if service.backlog.edited[path] == nil, reported.isEmpty { problem("\(path) has \(lines) and isn't reported") }
            } else if !transcribed.isSubset(of: reported.compactMap(VaultID.recording)) {
                problem("\(path) has \(lines), and nobody says that it is private")
            }
        }
        for (path, ids) in service.backlog.stillPrivate {
            func isPrivate(_ id: UInt32) -> Bool { hasHidden(id) || hadHidden.contains(id) }
            // It can be any note whose id or words were ever there. When the id once named no note, or named one without a transcript although
            // there was one, it can be more, and its place remembers that.
            let texts = [files[path] ?? ""] + (folder.history[path] ?? []), named = folder.named[path] ?? []
            func canBeAny(_ text: String) -> Bool {
                guard let id = Self.noteID(text), VaultID.recording(of: id) != nil else { return true }
                return !text.transcriptLines.isEmpty && !VaultID.isTranscript(id)
            }
            let possible = texts.flatMap { Line.all(in: $0).map(\.recording) } + named + (texts.contains(where: canBeAny) ? ids.compactMap(VaultID.recording) : [])
            if !possible.contains(where: isPrivate) { problem("a warning about \(path), where nothing was ever private") }
            if isLast, files[path] == nil { problem("a warning about \(path), which is gone") }
            if isLast, files[path] != nil, folder.own[path] == nil { problem("a warning about \(path), which is as OpenBean wrote it") }
        }

        let notes = Dictionary(files.filter { folder.own[$0.key] == nil }.compactMap { path, text in Self.noteID(text).map { ($0, [path]) } }) { $0 + $1 }
        for (id, paths) in notes where paths.count > 1 { problem("OpenBean wrote \(id) more than once: \(paths)") }
        for id in folder.deleted where notes[id] != nil { problem("\(id) is back although the user deleted it") }
        let kept = visibleNotes(in: VaultSync.states(in: library.folder)).values
        for text in folder.overwritten where !files.values.contains(text) && !kept.contains(text) { problem("\(text.suffix(6)) is lost") }

        // The notes also have everything they may have.
        let edited = Set(records(of: name).filter { $0.texts.contains { folder.own[$0.path] != nil } }.map(\.id))
        for (id, recording) in library.recordings where service.coverage!.covers(recording: id, from: recording.start) {
            for c in library.files[id]!.segments where !c.isPrivate {
                let note = VaultID.transcript(ConversationRef(recording: id, uid: c.uid))
                guard !edited.contains(note), !folder.deleted.contains(note) else { continue }
                let transcript = library.transcripts[id]!
                let wanted = Set(c.lines.filter { !transcript.dictated.contains($0) }.map { Line(recording: id, second: Int(transcript.spoken[$0].start)) })
                    .subtracting(self.hidden(id, inAny: true))
                let lacking = wanted.subtracting(Line.all(in: notes[note]?.first.flatMap { files[$0] } ?? ""))
                if !lacking.isEmpty { problem("\(note) lacks \(lacking)") }
            }
        }
    }
}
