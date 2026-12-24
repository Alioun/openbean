// SPDX-License-Identifier: Apache-2.0

import Foundation

enum VaultFileLook {
    case read(FileObservation.Reading), unread(VaultFolder.FileStamp?, String)

    var reading: FileObservation.Reading? { if case .read(let reading) = self { reading } else { nil } }
    var identity: String? { stamp?.file }
    var stamp: VaultFolder.FileStamp? {
        switch self {
        case .read(let reading): reading.stamp
        case .unread(let stamp, _): stamp
        }
    }
}

/// What a run did, and what it left to the user. Paths start at the user's folder.
public struct VaultReport: Equatable, Sendable {
    public var written: [String] = []
    public var removed: [String] = []
    /// Notes with the user's changes, each with the ids it can have. OpenBean leaves them alone. A note can be there more than once.
    public var edited: [String: Set<String>] = [:]
    /// Transcripts still in the folder that may repeat private speech, each with the ids it can have.
    public var stillPrivate: [String: Set<String>] = [:]
    /// Files that couldn't be written although the folder is fine, with the reason
    public var failed: [String: String] = [:]
    /// Notes that still need work, by id, with the last path OpenBean tried
    public var unfinished: [String: String] = [:]
    struct Scan: Sendable {
        let disk: VaultPaths
        let paths: [String: String]
        var unreadable: Set<String> = []
        /// The files, by path, that are just as OpenBean wrote them there
        var asWritten: Set<String> = []
        /// The files that can be the diary of any day
        var someDiaries: Set<String> = []
        var recheckDictation: Set<UInt32> = []
        /// The recordings that the files can repeat speech from although the run couldn't tell whether they may. Nil stands for any.
        var unchecked: Set<UInt32?> = []
    }

    /// The spelling on disk of each file in the completed scan, keyed by its path on that volume.
    var scan: Scan?

    /// Those of these recordings that a file in the folder can repeat speech from, although the run couldn't tell whether it may
    public func unchecked(of recordings: Set<UInt32>) -> Set<UInt32> {
        guard let unchecked = scan?.unchecked else { return [] }
        return unchecked.contains(nil) ? recordings : recordings.intersection(unchecked.compactMap { $0 })
    }

    public static func == (left: Self, right: Self) -> Bool {
        left.written == right.written && left.removed == right.removed && left.edited == right.edited
            && left.stillPrivate == right.stillPrivate && left.failed == right.failed && left.unfinished == right.unfinished
    }
}

/// Writes notes into the user's folder in steps that lose nothing when the user saves at the same moment or the app stops halfway.
///
/// 1. The record of the note says what is about to happen.
/// 2. The new text goes into a hidden file next to the note, and the record says it can be published.
/// 3. The two files are exchanged in one step. The hidden file now has whatever was in the note at that moment.
/// 4. If that isn't what OpenBean had read, the user saved in between and gets the file back. Otherwise it is kept for 30 days.
/// 5. The record says that it is done. A run that stopped earlier is finished or taken back by the next one.
struct VaultWriter {
    /// Where a test can change a file or stop the run
    enum Moment: CaseIterable { case read, prepared, recorded, checked, exchanged, kept }

    let kind: NoteDestination.Kind
    var folder: VaultFolder
    var clock: @Sendable () -> Date = { Date() }
    var reached: (Moment, _ path: String) throws -> Void = { _, _ in }

    /// Names the state of this destination. No other OpenBean has the same, also one that writes to the same synced vault.
    private let owner: String
    private let state: URL
    /// The state of every destination in this library. Their hidden files come along when the user copies a folder.
    private let all: [URL]
    private var active: Set<String> = []
    private var otherRecords: [VaultRecords] = []
    private let replaced: ReplacedFiles
    private var records: VaultRecords
    private var report = VaultReport()
    /// What didn't go through in this run. There is no reason for a note that only needs another round.
    private var problems: [Attempt: (path: String, reason: String?)] = [:]
    /// Where each note is or will be, by id
    private var paths: [String: String] = [:]
    private var finder: NoteFinder
    private var linksUnavailable = false
    private var readings: [String: FileObservation.Reading] = [:]
    private var observed: [String: VaultFileLook] = [:]
    private var deferred: [String: String] = [:]
    private var memory = FileMemory()
    private var savedMemory: Data?

    /// `state` is the folder in the library that belongs to this destination, and `others` has those of the other ones.
    init(root: URL, kind: NoteDestination.Kind, state: URL, others: [URL] = []) throws {
        self.kind = kind
        folder = VaultFolder(root, kind)
        finder = NoteFinder([], planned: [:], disk: folder.paths)
        owner = state.lastPathComponent
        self.state = state
        all = [state] + others.filter { $0 != state }
        replaced = ReplacedFiles(state: state, vault: folder)
        records = try VaultRecords(folder: Self.notes(state))
    }

    private static func notes(_ state: URL) -> URL { state.appendingPathComponent("notes") }

    func knows(_ states: [URL]) -> Bool { Set(all) == Set(states) }

    func matchesDisk() throws -> Bool {
        try records.matchesDisk() && FileMemory.saved(in: state.deletingLastPathComponent()) == savedMemory
    }

    /// The notes OpenBean wrote here, by id, with their paths
    var known: [String: String] { records.paths }
    /// The same notes with the speech they repeat
    var quotes: [String: [VaultQuote]] {
        get throws { records.quotes(using: try FileMemory.read(in: state.deletingLastPathComponent())) }
    }
    /// The speech that OpenBean took out of notes here
    var withheld: [VaultQuote] { records.withheld }

    /// Brings `notes` up to date, and takes the link to the app out of those in `detaching`, whose recording is gone. Then no
    /// other note may repeat what `privacy` forbids: a transcript goes, and a diary loses its marked moments.
    ///
    /// Throws a `VaultProblem` before the first write when the folder or one of these files can't be used, and
    /// `VaultPass.Withdrawn` when something in the notes may have become private.
    mutating func sync(_ notes: [VaultNote], detaching: [String] = [], under privacy: VaultPrivacy, during pass: VaultPass,
                       activeDestinations: Set<String>? = nil) throws -> VaultReport {
        try folder.check()
        active = (activeDestinations ?? Set(all.map(\.lastPathComponent))).union([owner])
        report = VaultReport()
        deferred = [:]
        linksUnavailable = false
        problems = [:]
        otherRecords = all.dropFirst().compactMap { try? VaultRecords(folder: Self.notes($0)) }
        readings = [:]
        let ids = Set(notes.map(\.id) + detaching + forbidden(under: privacy))
        // A file that is only in iCloud can be any note, so nothing changes before all of them are here.
        let hidden = records.all.values.compactMap(workFile)
        let listed = try folder.stamps(in: NoteNames.root)
        let leftovers = try Self.ownTemporaries(in: folder, states: all)
        try folder.requireOnDevice(Array(listed.keys) + hidden + leftovers)
        try pass.check()

        replaced.purge(at: clock())
        try observe(listed, during: pass)
        try settleAll(during: pass)
        let open = Set(records.all.values.compactMap(workFile).map(folder.paths.key))
        try cleanUp(leftovers.filter { !open.contains(folder.paths.key($0)) }, under: privacy, during: pass)
        try updateWithheldSpeech(for: notes, under: privacy, during: pass)
        for _ in 0..<3 {
            // Somebody who takes a new note's name or saves a note at the same moment makes another round necessary. It finds
            // another name, and the links to it know.
            try write(notes, detaching: detaching, privacy, pass)
            guard problems.values.contains(where: { $0.reason == nil }) else { break }
            try settleAll(during: pass)
        }
        try pass.check()
        try reportOthers(ids, privacy, during: pass)
        report.unfinished.merge(deferred) { _, path in path }
        try pass.check()
        for (attempt, problem) in problems {
            if let reason = problem.reason { report.failed[problem.path] = reason } else { report.unfinished[attempt.id] = problem.path }
        }
        return report
    }

    private mutating func write(_ notes: [VaultNote], detaching: [String], _ privacy: VaultPrivacy, _ pass: VaultPass) throws {
        // A note with a step that can't be finished yet has to wait.
        let notes = notes.filter { note in
            let record = records[note.id]
            return record?.step == nil && (record?.hasWithheldSpeech() != true || privacy.verdict(on: note.quotes) == .allowed)
        }
        let ids = Set(notes.map(\.id))
        try observe(during: pass)
        deferred = deferred.filter { if case .unread = observed[$0.value] { true } else { false } }
        var places = Places(Array(observed.keys), records.all.values, disk: folder.paths, isBlocked: folder.isBlocked)
        let forbidden = forbidden(under: privacy), goes = forbidden.filter(VaultID.isTranscript)
        let candidates = NoteCandidate.Files(observed, memory: memory)
        let returned = try claim(notes, in: places, candidates: candidates, during: pass)
        for id in ids.union(forbidden).union(detaching) where candidates.hasUnread {
            guard let record = records[id], record.state != nil else { continue }
            if case .notKnownYet(let path) = NoteCandidate.select(for: record, in: candidates, on: folder.paths) {
                deferred[id] = path
            }
        }
        let waiting = Set(deferred.keys)
        // A withheld note that came back stays where it is until the next round.
        for note in notes where !returned.contains(note.id) && !waiting.contains(note.id) {
            try attempt(.renaming, note.id, at: records[note.id]?.state?.path ?? note.path) {
                try $0.rename(note, &places, updating: ids.union(goes), pass)
            }
        }
        paths = records.all.compactMapValues { $0.state.flatMap { places.spelling(of: $0.path) } }
        // No link leads to a transcript that goes. One that the user changed stays, and so does one that nobody can read now.
        for id in goes where !ids.contains(id) {
            if let state = records[id]?.state, (try? folder.digest(state.path)) == state.digest { paths[id] = nil }
        }
        var planned: [String: String] = [:]
        for note in notes where records[note.id]?.state == nil && !records.unreadable.contains(note.id) && !note.updatesOnly {
            guard !waiting.contains(note.id), problems[Attempt(operation: .returning, id: note.id)] == nil else { continue }
            try attempt(.writing, note.id, at: note.path) { _ in
                let path = try places.candidates(for: note).free
                planned[note.id] = path
                places.add(path)
            }
        }
        paths.merge(planned) { $1 }
        finder = NoteFinder(records.all.values, planned: planned, disk: folder.paths)

        for note in notes where !waiting.contains(note.id) {
            guard let path = records[note.id]?.state.map({ places.spelling(of: $0.path) ?? $0.path }) ?? planned[note.id] else { continue }
            try attempt(.writing, note.id, at: path) {
                let wantedPath = note.canMove || $0.records[note.id]?.state == nil ? note.path : nil
                try $0.write(note.id, at: path, wantedPath: wantedPath, note.quotes, pass) { _, links in note.text(links) }
            }
        }
        let forbiddenNow = self.forbidden(under: privacy), going = forbiddenNow.filter(VaultID.isTranscript)
        for id in going.sorted() where !waiting.contains(id) {
            guard let record = records[id], record.step == nil, let state = record.state else { continue }
            try attempt(.removing, id, at: state.path) { try $0.remove(id, pass) }
        }
        // Whether a transcript is gone shows only now, because an editor may have saved it at the same moment.
        for id in Set(detaching).union(forbiddenNow).subtracting(going).sorted() where !waiting.contains(id) {
            guard let record = records[id], record.step == nil, let state = record.state else { continue }
            try attempt(.writing, id, at: state.path) {
                let transcript = ConversationRef(id).map(VaultID.transcript), removal = transcript.flatMap { [records = $0.records] in records[$0] }
                let waiting = transcript.flatMap { [deferred = $0.deferred] in deferred[$0] } != nil
                let isGone = try !waiting && removal?.step == nil
                    && (removal?.state.map { [folder = $0.folder] in try !folder.exists($0.path) } ?? true)
                let resolve = $0.finder.resolver(from: state.path)
                try $0.write(id, at: state.path, VaultID.isTranscript(id) ? state.quotes : [], pass) { doc, _ in
                    .init(doc.detached(state.record) { transcript != nil && isGone && resolve($0) == transcript })
                }
                // Nobody knows yet whether that transcript stays.
                if removal?.step != nil { throw Unfinished() }
            }
        }
    }

    /// The notes that repeat speech they may not repeat
    private func forbidden(under privacy: VaultPrivacy) -> Set<String> {
        Set(records.all.values.compactMap { record in
            guard let state = record.state ?? record.removed else { return nil }
            return mustGo(state.quotes, pending: record.hasWithheldSpeech(in: state), under: privacy) ? record.id : nil
        })
    }

    private mutating func updateWithheldSpeech(for notes: [VaultNote], under privacy: VaultPrivacy, during pass: VaultPass) throws {
        let next = Dictionary(notes.map { ($0.id, $0.quotes) }, uniquingKeysWith: { $1 })
        for var record in records.all.values where record.step != .remove && (record.hasWithheldSpeech() || record.removed != nil) {
            let before = record
            record.updateWithheldSpeech(next: next[record.id], under: privacy)
            guard record != before else { continue }
            try pass.perform { try records.store(record) }
        }
    }

    private func mustGo(_ quotes: [VaultQuote], pending: Bool, under privacy: VaultPrivacy) -> Bool {
        switch privacy.verdict(on: quotes) {
        case .forbidden: true
        // Nobody looked whether that changed.
        case .unknown: pending
        case .allowed: false
        }
    }

    // MARK: Problems

    private enum Operation { case settling, tidying, returning, renaming, writing, removing }
    private struct Attempt: Hashable {
        var operation: Operation
        var id: String
    }

    /// The user or somebody else was faster, so that the note needs another round.
    private struct Unfinished: Error {}

    /// One file that can't be written doesn't stop the others. A folder that went away does. A problem stays in the report until
    /// a later round gets the same operation done.
    private mutating func attempt(_ operation: Operation, _ id: String, at path: String, _ body: (inout Self) throws -> Void) throws {
        let attempt = Attempt(operation: operation, id: id)
        do {
            try body(&self)
            problems[attempt] = nil
        } catch where error is VaultPass.Withdrawn { throw error }
        catch let error as VaultProblem where operation != .tidying && operation != .settling { throw error }
        catch is Unfinished {
            problems[attempt] = (path, nil)
        } catch {
            try folder.check()
            problems[attempt] = (path, Self.reason(error))
        }
    }

    private static func reason(_ error: any Error) -> String { (error as? LocalizedError)?.errorDescription ?? error.localizedDescription }

    /// OpenBean removes and changes only the files that it knows by their very bytes, each at its place. The user hears of every other one
    /// that may repeat something that has to go. `ids` has the notes that the run is about.
    private mutating func reportOthers(_ ids: Set<String>, _ privacy: VaultPrivacy, during pass: VaultPass) throws {
        let disk = folder.paths
        let owners = try observe(during: pass, refreshing: true), files = observed.keys.sorted()
        let present = Dictionary(files.map { (disk.key($0), $0) }, uniquingKeysWith: { first, _ in first })
        // What is known about a file that is gone stays with its last place, because it can come back.
        let watched = present.merging(records.known.missing.values.joined().map { (disk.key($0), $0) }) { path, _ in path }
        var copies: [String: Set<String>] = [:]
        var pendingPrivacy: [String: Set<String>] = [:], withdrawn: [String: [VaultRecord.State]] = [:]
        var unread: Set<String> = [], asWritten: Set<String> = [], someDiaries: Set<String> = [], unchecked: Set<UInt32?> = []
        let recordingsWithHidden = privacy.recordingsWithHidden
        let blocked = Set(deferred.values)
        for path in files {
            switch observed[path]! {
            case .unread(_, let reason):
                unread.insert(disk.key(path))
                unchecked.insert(nil)
                if blocked.contains(path) || !recordingsWithHidden.isEmpty { report.failed[path] = reason }
            case .read(let reading):
                let file = reading.evidence
                let original = file.originalText(in: records, at: path, on: disk)
                if original != nil { asWritten.insert(path) }
                for id in file.notes.keys { copies[id, default: []].insert(path) }
                let kinds = file.possibleSpeechKinds
                let notes = owners.ids(of: kinds).reduce(into: file.possibleSpeech) { $0[$1, default: []] += VaultQuote.any(in: $1) }
                for (id, quotes) in notes {
                    unchecked.formUnion(quotes.filter { privacy.verdict(on: [$0]) == .unknown }.map(\.recording))
                    let record = records[id], isTranscript = VaultID.isTranscript(id)
                    let isOwn = original?.record.noteID == id
                    // Only the very bytes tell which speech is in a copy. A warning about other bytes at the same place doesn't count then.
                    var known = record?.known.first { $0.digest == file.digest }
                    known?.quotes = quotes
                    let withheld = record?.hasWithheldSpeech(in: known) == true
                    let pending = withheld || known == nil && record?.needsPrivacyCheck(at: path, on: disk) == true
                    if mustGo(quotes, pending: pending, under: privacy) {
                        if isOwn { report.unfinished[id] = path }
                        if isTranscript {
                            report.stillPrivate[path, default: []].insert(id)
                            if let known { if !withheld { withdrawn[id, default: []].append(known) } }
                            else { pendingPrivacy[id, default: []].insert(path) }
                        }
                        else if !isOwn { report.edited[path, default: []].insert(id) }
                    } else if !isOwn, ids.contains(id), records.unreadable.contains(id) || !isTranscript && privacy.verdict(on: quotes) == .unknown {
                        report.edited[path, default: []].insert(id)
                    }
                }
                // Another Mac can have written it, also about a recording or a day that never had such a note here.
                if kinds.contains(.diary) {
                    someDiaries.insert(path)
                    unchecked.insert(nil)
                    if !recordingsWithHidden.isEmpty { report.edited[path, default: []].formUnion(recordingsWithHidden.map(VaultID.someDiary)) }
                }
                if kinds.contains(.transcript) {
                    unchecked.insert(nil)
                    let missing = recordingsWithHidden.subtracting(notes.keys.compactMap { VaultID.conversation(ofTranscript: $0)?.recording })
                    if !missing.isEmpty { report.stillPrivate[path, default: []].formUnion(missing.map { VaultID.transcript(.init(recording: $0, uid: 0)) }) }
                }
            }
        }
        for id in Set(copies.keys).subtracting(records.unreadable).union(records.all.keys) {
            var record = records[id] ?? VaultRecord(id: id)
            let before = record
            for path in copies[id] ?? [] { record.watch(path, on: disk) }
            record.watchOnly(watched, on: disk)
            // The user can have changed the file, and can still take that back.
            let forbidden = VaultID.isTranscript(id) ? record.known.filter { privacy.verdict(on: $0.quotes) == .forbidden && !record.hasWithheldSpeech(in: $0) } : []
            for text in (withdrawn[id] ?? []) + forbidden {
                record.withhold(text)
                record.updateWithheldSpeech(next: nil, under: privacy)
            }
            var pending = pendingPrivacy[id] ?? []
            var warned = record.pendingPrivacy ?? []
            if record.hasWithheldSpeech() {
                warned.formUnion(record.copies)
                warned.formUnion(record.places)
            }
            pending.formUnion(warned.filter { present[disk.key($0)] == nil && watched[disk.key($0)] != nil && record.needsPrivacyCheck(at: $0, on: disk) })
            for path in warned where unread.contains(disk.key(path)) {
                if let spelling = present[disk.key(path)] {
                    if record.needsPrivacyCheck(at: spelling, on: disk) { pending.insert(spelling) }
                    report.stillPrivate[spelling, default: []].insert(id)
                }
            }
            record.pendingPrivacy = pending.isEmpty ? nil : pending
            guard record != before else { continue }
            do {
                try pass.perform { try records.store(record) }
            } catch where !(error is VaultPass.Withdrawn) {
                // The next run looks at its recording again.
                guard let path = record.known.first?.path else { throw error }
                report.failed[path] = Self.reason(error)
            }
        }
        let incomplete = unread.isEmpty ? nil : NoteCandidate.Files(observed, memory: memory)
        for var record in records.all.values where record.step == nil {
            guard let path = record.state?.path, deferred[record.id] == nil, !unread.contains(disk.key(path)) else { continue }
            // A hidden removal that was there first can be OpenBean's own. One that comes later can't.
            let isMissing = try present[disk.key(path)] == nil
                && (record.wasMissing == true || !folder.exists(removalTemporary(for: path, id: record.id)))
            guard isMissing != (record.wasMissing == true) else { continue }
            if let incomplete, case .notKnownYet = NoteCandidate.select(for: record, in: incomplete, on: disk) {
                continue
            }
            record.wasMissing = isMissing ? true : nil
            // The next run sees it again.
            try? records.store(record)
        }
        // The warning says more than that the user changed the file.
        for (path, ids) in report.stillPrivate { report.edited[path]?.subtract(ids) }
        report.edited = report.edited.filter { !$0.value.isEmpty }
        report.scan = .init(disk: disk, paths: present, unreadable: Set(files.filter { unread.contains(disk.key($0)) }).union(blocked),
                            asWritten: asWritten, someDiaries: someDiaries,
                            recheckDictation: unread.isEmpty ? [] : privacy.recordingsWithDictation, unchecked: unchecked)
        report.edited = Dictionary(report.edited.compactMap { path, ids in
            present[disk.key(path)].map { ($0, ids) }
        }, uniquingKeysWith: { $0.union($1) })
    }

    // MARK: Hidden files

    /// The file next to a note that holds the new text before the exchange and the old text after it. Obsidian doesn't show
    /// hidden files.
    func temporary(for path: String, id: String) -> String { Self.hiddenPath(for: path, id: id, of: owner) }

    private static func hiddenPath(for path: String, id: String, of owner: String) -> String {
        (path.split(separator: "/").dropLast().map(String.init) + [hiddenName(id, of: owner)]).joined(separator: "/")
    }

    private func removalTemporary(for path: String, id: String) -> String { temporary(for: path, id: id + "/removal") }

    /// The copied hidden file can show that a removal went through before the app stopped.
    static func settledRemoval(_ record: VaultRecord, of owner: String, in folder: VaultFolder) throws -> VaultRecord? {
        guard case .remove = record.step, let state = record.state ?? record.removed, try !folder.exists(state.path),
              try folder.digest(hiddenPath(for: state.path, id: record.id + "/removal", of: owner)) == state.digest else { return nil }
        var record = record
        record.finishRemoval(of: state)
        return record
    }

    private func workFile(_ record: VaultRecord) -> String? {
        switch record.step {
        case .prepare(let next), .write(let next, _): return temporary(for: next.path, id: record.id)
        case .remove: return (record.state ?? record.removed).map { removalTemporary(for: $0.path, id: record.id) }
        case .move, nil: return nil
        }
    }

    private static func hiddenName(_ id: String, of owner: String) -> String {
        ".openbean-\(VaultFolder.digest(Data("\(owner)/\(id)".utf8)).prefix(12)).md"
    }

    static func ownTemporaries(in folder: VaultFolder, states: [URL]) throws -> [String] {
        let left = try folder.temporaries()
        guard !left.isEmpty else { return [] }
        // The file can have a text that the user saved, and the id in it can be another one.
        let known = try states.reduce(into: Set<String>()) { names, state in
            for id in try VaultRecords.ids(in: Self.notes(state)) {
                names.insert(folder.paths.key(hiddenName(id, of: state.lastPathComponent)))
                names.insert(folder.paths.key(hiddenName(id + "/removal", of: state.lastPathComponent)))
            }
        }
        return left.filter { path in
            known.contains(folder.paths.key(String(path.split(separator: "/").last!)))
        }
    }

    /// Moves leftover temporary files of this library's notes into the 30-day store.
    private mutating func cleanUp(_ paths: [String], under privacy: VaultPrivacy, during pass: VaultPass) throws {
        for path in paths {
            try attempt(.tidying, path, at: path) { writer in
                // A restored removal can still be evidence when the transcript's speech is forbidden, unless the note was gone before.
                if let record = writer.records.all.values.first(where: { record in
                    record.state.map { writer.folder.paths.same(path, writer.removalTemporary(for: $0.path, id: record.id)) } == true
                }), let state = record.state, record.wasMissing != true, record.withheldSpeech == nil || privacy.verdict(on: state.quotes) == .forbidden,
                   try !writer.folder.exists(state.path),
                   let bytes = try writer.folder.readUncoordinated(path), VaultFolder.digest(bytes) == state.digest {
                    _ = try writer.finishRemoval(record.id, state, hidden: path, keeping: bytes, during: pass)
                } else if try writer.folder.exists(path) {
                    try writer.replaced.keep(writer.folder.url(path), from: path, at: writer.clock())
                }
            }
        }
    }

    // MARK: Places

    /// The notes in OpenBean's folders. A name is taken in all of these folders at once, because a wikilink has only the name. Case
    /// doesn't count on most disks.
    ///
    /// A name that another note ever had stays taken too. The user's links to it mean that note, and an editor can bring its text back.
    private struct Places {
        private let disk: VaultPaths
        private var paths: [String: [String: String]] = [:]
        /// The notes that had a name, by id
        private var owners: [String: Set<String>] = [:]
        /// Whether a folder has the name
        private let isBlocked: (String) throws -> Bool

        init(_ paths: [String], _ records: some Collection<VaultRecord>, disk: VaultPaths, isBlocked: @escaping (String) throws -> Bool) {
            self.disk = disk
            self.isBlocked = isBlocked
            for path in paths { add(path) }
            for record in records { for path in record.places { owners[Self.name(path), default: []].insert(record.id) } }
        }

        static func name(_ path: String) -> String { VaultPaths.noteName(path) }

        func spelling(of path: String) -> String? { paths[Self.name(path)]?[disk.key(path)] }
        mutating func add(_ path: String) { paths[Self.name(path), default: [:]][disk.key(path)] = path }
        mutating func remove(_ path: String) { paths[Self.name(path)]?.removeValue(forKey: disk.key(path)) }

        /// The first free place for a note, and the files that have the names before it
        func candidates(for note: VaultNote) throws -> (taken: [String], free: String) {
            var taken: [String] = [], path = note.path, n = 2
            while true {
                let name = Self.name(path), files = paths[name] ?? [:]
                if files.isEmpty, (owners[name] ?? []).isSubset(of: [note.id]), try !isBlocked(path) { return (taken, path) }
                taken += files.values.sorted()
                path = "\(note.folder)/\(note.name) \(n).md"
                n += 1
            }
        }
    }

    private mutating func claim(_ notes: [VaultNote], in places: Places, candidates: NoteCandidate.Files, during pass: VaultPass) throws -> Set<String> {
        var withheld: Set<String> = []
        let pending = Dictionary(notes.filter { records[$0.id]?.state == nil }.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let removed = records.all.values.filter { $0.state == nil && $0.removed != nil }.map(\.id)
        for id in Set(removed).union(pending.keys).subtracting(records.unreadable).sorted() {
            var record = records[id] ?? VaultRecord(id: id)
            guard record.step == nil else { continue }
            try attempt(.returning, id, at: record.removed?.path ?? pending[id]?.path ?? id) { writer in
                let taken = try pending[id].map { try places.candidates(for: $0).taken } ?? []
                switch NoteCandidate.select(for: record, in: candidates, taken: taken, on: writer.folder.paths) {
                case .none: break
                case .notKnownYet(let path): writer.deferred[id] = path
                case .several(let paths):
                    try writer.protectCopies(paths, for: id, during: pass)
                case .file(let path):
                    let reading = writer.observed[path]!.reading!
                    guard try writer.folder.digest(path) == reading.evidence.digest else { throw Unfinished() }
                    var state = record.removed ?? .unknown(id, at: path)
                    state.record.path = path
                    if record.hasWithheldSpeech(in: state) { withheld.insert(id) }
                    record.state = state
                    record.placed = .init(file: reading.stamp.file, listing: writer.records.known.listing)
                    try pass.perform { try writer.records.store(record) }
                }
            }
        }
        return withheld
    }

    /// Moves a note whose title or label changed, unless a link would then lead nowhere. That can be a link in the user's own text, to the
    /// note or in it, or one in another note of OpenBean's that isn't among the `updated` ones, whose links the run brings up to date.
    private mutating func rename(_ note: VaultNote, _ places: inout Places, updating updated: Set<String>, _ pass: VaultPass) throws {
        guard var record = records[note.id], note.canMove, let state = record.state else { return }
        let old = places.spelling(of: state.path)
        let isAtWantedPath = old.map { note.isAt($0, wantedPath: state.wantedPath, on: folder.paths) } == true
        if let declined = record.declinedPath, isAtWantedPath || !folder.paths.same(declined, note.path) {
            record.declinedPath = nil
            try records.store(record)
        }
        guard let old, !isAtWantedPath, record.declinedPath == nil, !protects(note.id, at: old, digest: state.digest),
              let file = try folder.identity(of: old), try folder.digest(old) == state.digest else { return }
        var others = places
        others.remove(old)
        let new = try others.candidates(for: note).free
        if folder.paths.same(new, old) {
            record.state?.wantedPath = note.path
            return try records.store(record)
        }
        switch try links(at: old, breakWhenMovedTo: new, updating: updated) {
        case nil:
            report.unfinished[note.id] = old
            return
        case .user:
            record.declinedPath = note.path
            return try records.store(record)
        case .own: return
        case .some(.none): break
        }
        record.step = .move(to: new, file: file, wantedPath: note.path)
        let folder = folder
        try folder.createFolder(note.folder)
        // `settle` takes a file there for the note.
        guard try !folder.exists(new) else { throw Unfinished() }
        try step(note.id, at: old, .forMoving, during: pass) {
            try $0.records.store(record)
            try $0.reached(.recorded, old)
            guard try folder.digest(old) == state.digest else { return false }
            try $0.reached(.checked, old)
            guard try pass.perform({ try folder.move(old, to: new) }) else { return false }
            return true
        }
        guard records[note.id]?.state.map({ folder.paths.same($0.path, new) }) == true else { throw Unfinished() }
        places = others
        places.add(new)
    }

    /// Whose link a move would break. One in the user's text comes before one in a note of OpenBean's.
    private enum BrokenLink { case none, user, own }

    /// A scan that could not read every note leaves the rename for a later sync. Without `updated` only the user's text counts.
    private mutating func links(at old: String, breakWhenMovedTo new: String, updating updated: Set<String>? = nil) throws -> BrokenLink? {
        guard !linksUnavailable else { return nil }
        do {
            var linked: [String] = []
            let paths = try folder.notes { linked.append($0) }
            // Ask for evicted files before reading any note bodies.
            let linkedFiles = folder.readLinked(Set(paths).intersection(linked))
            try folder.requireOnDevice(paths.filter { !linked.contains($0) })
            guard let linkedFiles else { throw VaultProblem.unreadable(old) }
            let own = Dictionary(records.all.values.compactMap { r in r.state.map { ([folder.paths.key($0.path), $0.digest], (id: r.id, record: $0.record)) } },
                                 uniquingKeysWith: { first, _ in first })
            var isLinkedByOwn = false
            func key(_ s: String) -> String { "/" + folder.paths.key(NoteLink.withoutExtension(s)).drop { $0 == "/" } }
            let oldKey = key(old), newKey = key(new), absoluteOld = folder.url(old).path
            let absoluteKey = key(absoluteOld)
            // Symbolic links by their last name
            let aliases = Dictionary(grouping: linked.map { key($0) }) { "/" + ($0.split(separator: "/").last ?? "") }
            var targets: Set<String> = [], leaving: [(old: String, new: String)] = []
            func beside(_ path: String, _ target: String) -> String { folder.url(path).deletingLastPathComponent().path + "/" + target }
            for path in paths {
                let linkedFile = linkedFiles[path]
                guard let file = try linkedFile.map(\.data) ?? folder.readUncoordinated(path) else { continue }
                var text = String(decoding: file, as: UTF8.self)
                // OpenBean updates its own text itself, also when a link leads to the note. The user's template can have added more.
                let place = linkedFile.map(\.place) ?? folder.paths.key(path)
                // An editor can go from the link's place or from where the file really is.
                let sources = [folder.url(path)] + (linkedFile.map { [URL(fileURLWithPath: $0.path)] } ?? [])
                func breaks(_ link: NoteLink) -> Bool {
                    // Obsidian finds a note by the end of its path.
                    if oldKey.hasSuffix(key(link.target)), !newKey.hasSuffix(key(link.target)) { return true }
                    return (link.style == .markdown || link.target.hasPrefix("/") || link.target.hasPrefix("./") || link.target.hasPrefix("../"))
                        && sources.contains { key(NoteFinder.path(link.target, from: $0.path)) == absoluteKey }
                }
                if let place, let known = own[[place, VaultFolder.digest(file)]], let note = NoteDocument(utf8: file) {
                    if let updated, !updated.contains(known.id), !isLinkedByOwn { isLinkedByOwn = NoteLink.destinations(in: text).contains(where: breaks) }
                    text = note.usersText(since: known.record).joined(separator: "\n")
                }
                for link in NoteLink.destinations(in: text) {
                    let target = key(link.target), absolute = link.target.hasPrefix("/")
                    if breaks(link) { return .user }
                    // The end of a path can also name a linked note or go through a linked folder.
                    if !aliases.isEmpty {
                        let parts = target.split(separator: "/")
                        for n in parts.indices {
                            let start = "/" + parts[...n].joined(separator: "/"), rest = parts[(n + 1)...].map { "/" + $0 }.joined()
                            for alias in aliases["/" + parts[n]] ?? [] where alias.hasSuffix(start) { targets.insert(folder.root.path + alias + rest + ".md") }
                        }
                    }
                    guard link.style == .markdown || absolute || link.target.hasPrefix("./") || link.target.hasPrefix("../") else { continue }
                    if !absolute, folder.paths.same(path, old) {
                        for target in [link.target, link.target + ".md"] { leaving.append((beside(old, target), beside(new, target))) }
                    }
                    for source in sources {
                        let target = absolute ? link.target : source.deletingLastPathComponent().path + "/" + link.target
                        targets.formUnion([target, target + ".md"])
                    }
                }
            }
            if let linked = folder.followsLink(from: targets, to: absoluteOld), let breaks = linked ? true : folder.breaks(leaving) {
                return breaks ? .user : isLinkedByOwn ? .own : BrokenLink.none
            }
        } catch {
            try folder.check()
        }
        linksUnavailable = true
        return nil
    }

    // MARK: Writing

    private mutating func write(_ id: String, at path: String, wantedPath: String? = nil, _ quotes: [VaultQuote], _ pass: VaultPass,
                                _ text: (NoteDocument, NoteLinks) -> VaultNote.Text) throws {
        let state = records[id]?.state, data = try folder.read(path)
        let doc: NoteDocument
        if let state {
            // The user deleted or moved it. OpenBean doesn't write it again.
            guard let data else { return }
            guard VaultFolder.digest(data) == state.digest, !protects(id, at: path, digest: state.digest),
                  let read = NoteDocument(utf8: data) else { return report.edited[path] = [id] }
            doc = read
        } else {
            // Somebody took the name.
            guard data == nil else { throw Unfinished() }
            doc = NoteDocument("")
        }
        try reached(.read, path)

        let resolve = finder.resolver(from: path)
        var wanted = text(doc, NoteLinks(style: kind.links, source: path, paths: paths))
        var base = doc, since = state?.record ?? NoteSyncRecord(noteID: id, path: path)
        if state == nil, let arranged = wanted.arranged {
            base = NoteDocument(arranged.text)
            let todos = Set(wanted.content.sections.filter(\.holdsTodos).map(\.key))
            since = NoteSyncRecord(noteID: id, path: path, writing: base, arranged: arranged, todoSections: todos, resolve: resolve)
        }
        for i in wanted.content.sections.indices where since.bare.contains(wanted.content.sections[i].key) { wanted.content.sections[i].heading = nil }
        if state != nil { since.followLinks(in: doc, resolve: resolve) }
        let merge = base.merged(with: wanted.content, since: since, path: path, resolve: resolve)
        let name = if let wantedPath, folder.paths.same(path, wantedPath) { wantedPath }
            else { state?.wantedPath ?? wantedPath ?? path }
        let new = Data(merge.document.text.utf8)
        let next = VaultRecord.State(record: merge.record, wantedPath: name, digest: VaultFolder.digest(new), quotes: quotes)
        var record = records[id] ?? VaultRecord(id: id)
        if new == data {
            if next != state {
                record.state = next
                try records.store(record)
            }
            return
        }

        record.step = .prepare(next)
        let folder = folder, temporary = temporary(for: path, id: id)
        try folder.createFolder(path.split(separator: "/").dropLast().joined(separator: "/"))
        try step(id, at: path, .forReplacing, during: pass) {
            try $0.records.store(record)
            // A synced folder may upload the hidden file too, so it also needs the pass, and nothing waits while it is there.
            try pass.perform { try folder.create(temporary, new, like: state == nil ? nil : path) }
            let file = try folder.identity(of: temporary)
            try $0.reached(.prepared, path)
            guard let file else { return false }
            record.step = .write(next, file: file)
            try $0.records.store(record)
            try $0.reached(.recorded, path)
            guard try folder.digest(path) == state?.digest else { return false }
            try $0.reached(.checked, path)
            if state == nil, try folder.identity(of: temporary) != file { return false }
            return try pass.perform {
                if state == nil { return try folder.move(temporary, to: path) }
                try folder.swap(temporary, path)
                return true
            }
        }
        guard records[id]?.state == next else { throw Unfinished() }
        if !report.written.contains(where: { folder.paths.same($0, path) }) { report.written.append(path) }
    }

    /// A file that the user changed stays, and `reportOthers` tells about it.
    private mutating func remove(_ id: String, _ pass: VaultPass) throws {
        guard let before = records[id], let state = before.state,
              !protects(id, at: state.path, digest: state.digest),
              try folder.read(state.path).map(VaultFolder.digest) == state.digest else { return }
        try reached(.read, state.path)
        guard let copies = try copies(of: id, at: state.path, during: pass),
              var record = records[id], !protects(id, at: state.path, digest: state.digest) else { return }
        try protectCopies(copies, for: id, during: pass)
        record.step = .remove
        record.withhold(state)
        let folder = folder, temporary = removalTemporary(for: state.path, id: id)
        try step(id, at: state.path, .forDeleting, during: pass, temporary: temporary) {
            try $0.records.store(record)
            try $0.reached(.recorded, state.path)
            guard try folder.digest(state.path) == state.digest else { return false }
            try $0.reached(.checked, state.path)
            guard try pass.perform({ try folder.move(state.path, to: temporary) }) else { return false }
            return true
        }
        let digest = try folder.digest(state.path)
        if digest == state.digest { throw Unfinished() }
        if digest == nil, records[id]?.state == nil { report.removed.append(state.path) }
    }

    private func protects(_ id: String, at path: String, digest: String) -> Bool {
        if records[id]?.protects(path, digest: digest, on: folder.paths) == true { return true }
        let seen = observed[path] ?? observed.first { folder.paths.same($0.key, path) }?.value
        guard let file = seen?.reading?.evidence, file.digest == digest else { return false }
        return file.backups.contains(id) || !file.canBe(id)
    }

    /// Store the library's evidence before publishing the listing or changing any note.
    @discardableResult
    private mutating func observe(_ listed: [String: VaultFolder.FileStamp?]? = nil, during pass: VaultPass, refreshing: Bool = false) throws -> NoteOwners {
        let found = try listed ?? folder.stamps(in: NoteNames.root), disk = folder.paths
        let view = records.following(found, on: disk)
        let owners = NoteOwners([view] + otherRecords, paths: disk, placesIn: [view])
        let links = NoteFinder(view.all.values, planned: [:], disk: disk)
        var next: [String: VaultFileLook] = [:]
        for (path, stamp) in found {
            do {
                guard let stamp else {
                    if try folder.exists(path) { next[path] = .unread(nil, Self.reason(VaultProblem.unreadable(path))) }
                    continue
                }
                let seen: FileEvidence
                if let before = readings[path], stamp == before.stamp, !refreshing || before.evidence.exact {
                    seen = refreshing ? owners.exactEvidence(at: path, digest: before.evidence.digest) ?? before.evidence : before.evidence
                } else if let file = try folder.file(path, matching: stamp) {
                    seen = owners.look(at: file, links.resolver(from: path))
                } else {
                    if try folder.exists(path) { next[path] = .unread(stamp, Self.reason(VaultProblem.unreadable(path))) }
                    continue
                }
                next[path] = .read(.init(stamp: stamp, evidence: seen))
            } catch {
                try folder.check()
                next[path] = .unread(stamp, Self.reason(error))
            }
        }
        let read = next.compactMapValues(\.reading)
        let location = state.deletingLastPathComponent()
        try FileMemory.update(in: location) { before, saved in
            let observation = FileObservation(read, listing: next.mapValues(\.stamp), remembering: before, from: records, among: otherRecords, in: view, owners: owners, on: disk)
            let externalIDs = try observation.files.values.contains { !$0.evidence.possibleSpeechKinds.isEmpty }
                ? Set(all.dropFirst().flatMap { try VaultRecords.ids(in: Self.notes($0)) }) : []
            try pass.check()
            var updated = before
            updated.record(observation.evidence, at: owner, holding: observation.unread)
            let published = try updated.save(ifChangedFrom: before, in: location) ?? saved
            try records.follow(next.mapValues { $0.reading?.stamp }, on: disk, observation: observation, externalIDs: externalIDs) { save in
                try pass.check()
                try save()
            }
            savedMemory = published
            if found.count == read.count {
                let staged = updated
                let saved = try Set(VaultSync.destinationIDs(in: location)).union([owner])
                updated.listed(records.known.evidenceIdentities, at: owner, saved: saved, active: active.intersection(saved))
                savedMemory = try updated.save(ifChangedFrom: staged, in: location) ?? published
            }
            memory = updated
            readings = read
            observed = next.merging(observation.files.mapValues(VaultFileLook.read)) { _, seen in seen }
        }
        return owners
    }

    private mutating func copies(of id: String, at path: String, during pass: VaultPass) throws -> Set<String>? {
        try observe(during: pass)
        if observed.values.contains(where: { $0.reading == nil }), let record = records[id],
           case .notKnownYet(let unread) = NoteCandidate.select(for: record, in: .init(observed, memory: memory), on: folder.paths) {
            deferred[id] = unread
            return nil
        }
        let name = Places.name(path), kind = SpeechNote(id)
        let missing = records.known.missing.filter { file, _ in
            guard let seen = memory.earlierEvidence(for: file) else { return false }
            return seen.speechFromFile[id] != nil || kind.map(seen.kinds.contains) == true
        }.values.joined()
        return Set(missing).union(records[id]?.copies ?? []).union(observed.compactMap { file, look in
            guard let seen = look.reading?.evidence else { return nil }
            return Places.name(file) == name || seen.speechFromFile[id] != nil || kind.map(seen.kinds.contains) == true ? file : nil
        }).filter { !folder.paths.same($0, path) }
    }

    private func protectCopies(_ paths: Set<String>, for id: String, during pass: VaultPass) throws {
        let last = records.known.lastAt(folder.paths)
        let copies = Set(paths.compactMap { last[folder.paths.key($0)] })
        guard !copies.isEmpty else { return }
        let location = state.deletingLastPathComponent()
        try FileMemory.update(in: location) { before, _ in
            var updated = before
            updated.protect(copies, for: id)
            try pass.check()
            try updated.save(ifChangedFrom: before, in: location)
        }
    }

    // MARK: Steps

    /// Finishes or takes back what an earlier run or round left open.
    private mutating func settleAll(during pass: VaultPass) throws {
        for record in records.all.values.filter({ $0.step != nil }) {
            try attempt(.settling, record.id, at: workFile(record) ?? record.state?.path ?? record.id) {
                try $0.settle(record.id, during: pass)
            }
        }
    }

    /// Changes a file while other apps leave it alone, and finishes the step that `body` stored before. `body` returns whether it changed
    /// the file. A run that has to stop here takes the step back.
    private mutating func step(_ id: String, at path: String, _ options: NSFileCoordinator.WritingOptions,
                               during pass: VaultPass, temporary workFile: String? = nil,
                               _ body: (inout Self) throws -> Bool) throws {
        let folder = folder, left = workFile ?? temporary(for: path, id: id)
        // A backup can put a file back at this name. Keep it before beginning a new step.
        if try folder.exists(left) { try replaced.keep(folder.url(left), from: path, at: clock()) }
        var isDone = false
        do {
            try folder.coordinate(writing: path, options) {
                isDone = try body(&self)
                if isDone { try reached(.exchanged, path) }
            }
        } catch let stop as VaultPass.Withdrawn {
            try settle(id, isDone: isDone, during: pass)
            throw stop
        }
        try settle(id, isDone: isDone, during: pass)
    }

    /// Finds out from the files how far the stored step of a note got, and finishes it or takes it back. This also ends every
    /// step that went well, so that a run after a stop takes no path of its own. The hidden file shows everything about a step but a rename.
    /// There `isDone` counts, which is nil when the run stopped since.
    private mutating func settle(_ id: String, isDone: Bool? = nil, during pass: VaultPass) throws {
        guard var record = records[id], let step = record.step else { return }
        let old = record.state, quotes = record.quotes
        record.step = nil
        let folder = folder
        switch step {
        case .prepare(let next), .write(let next, _):
            var next = next
            let path = next.path, temporary = temporary(for: path, id: id)
            if old == nil { record.wasStaged = true }
            // The user may have saved a text there that comes from the old note, with all it repeats.
            if case .write(_, let file) = step {
                if isDone == false { try folder.discardStaged(temporary, file: file, digest: next.digest) }
                let visible = try folder.digest(path)
                if quotes != next.quotes, visible != next.digest { next.quotes = quotes }
                if old == nil {
                    // The exclusive move consumes the staged file. An unrelated file restored there is never a displaced save.
                    if try visible == next.digest || isDone == true || isDone != false && folder.identity(of: temporary) != file { record.state = next }
                } else if isDone != false, let displaced = try folder.digest(temporary) {
                    if displaced == old?.digest {
                        try replaced.keep(folder.url(temporary), from: path, at: clock())
                        try reached(.kept, path)
                        record.state = next
                    } else if displaced == next.digest {
                        // A backup can bring the hidden file back as it was before the exchange.
                        if visible == next.digest { record.state = next }
                    } else if try folder.coordinate(writing: path, .forReplacing, { try giveBack(temporary, to: path, over: next.digest) }) == false {
                        record.state = next
                    }
                } else if visible == next.digest || (isDone != false && visible != old?.digest) {
                    record.state = next
                }
                // Also when the user changed or moved it since
                if record.state == next { record.placed = .init(file: file, listing: records.known.listing) }
            }
            try records.store(record)
            if try folder.exists(temporary) {
                try replaced.keep(folder.url(temporary), from: path, at: clock())
            }
        case .move(let new, let file, let wantedPath, let savedEdit):
            let saved = try isDone == false ? nil : folder.readWithIdentity(new)
            let digest = saved.map { VaultFolder.digest($0.bytes) }
            guard let old, try isDone ?? (saved?.file == file || saved != nil && !folder.exists(old.path)
                && (digest == old.digest || saved.flatMap { NoteDocument(utf8: $0.bytes)?.noteID } == old.record.noteID)) else {
                // A file there can still be the note, without anything that shows it. When the move just failed with the note in its old place,
                // it is the user's own.
                let isInPlace = try old.map { try folder.exists($0.path) } ?? false
                if isDone == nil || !isInPlace { record.watch(new, on: folder.paths) }
                return try records.store(record)
            }
            // The user saved it between the last look and the move. It goes back, unless they saved it there once more. After a stop
            // they can have linked to its new name since.
            if let saved, let digest, digest != old.digest {
                if savedEdit != digest { try replaced.keepCopy(saved.bytes, from: old.path, at: clock()) }
                if savedEdit != digest || saved.file != file {
                    record.step = .move(to: new, file: saved.file, wantedPath: wantedPath, savedEdit: digest)
                    try records.store(record)
                    record.step = nil
                }
                guard let linked = try links(at: new, breakWhenMovedTo: old.path) else { throw Unfinished() }
                if try linked == .none && folder.coordinate(writing: new, .forMoving, { try pass.perform { try folder.move(new, to: old.path) } }) {
                    return try records.store(record)
                }
            }
            if record.needsPrivacyCheck(at: old.path, on: folder.paths) {
                record.clearPrivacyCheck(at: old.path, on: folder.paths)
                record.pendingPrivacy = (record.pendingPrivacy ?? []).union([new])
            }
            record.state?.record.path = new
            record.state?.wantedPath = wantedPath
            record.declinedPath = nil
            record.placed = .init(file: saved?.file ?? file, listing: records.known.listing)
            try records.store(record)
        case .remove:
            guard let state = record.state ?? record.removed else { return try records.store(record) }
            let path = state.path, temporary = removalTemporary(for: path, id: id)
            record.withhold(state)
            guard let displaced = try folder.digest(temporary) else { return try records.store(record) }
            if displaced == state.digest {
                if try !folder.exists(path) {
                    guard try finishRemoval(id, state, hidden: temporary, during: pass) else { return }
                } else {
                    try records.store(record)
                    try replaced.keep(folder.url(temporary), from: path, at: clock())
                }
                try reached(.kept, path)
            } else {
                let returned = try folder.coordinate(writing: path, .forReplacing) {
                    try pass.perform { try folder.move(temporary, to: path) }
                }
                if !returned { try replaced.keep(folder.url(temporary), from: path, at: clock()) }
                try reached(.kept, path)
                try records.store(record)
            }
        }
    }

    /// Once the note is hidden, the next complete read can identify its copies.
    private mutating func finishRemoval(_ id: String, _ state: VaultRecord.State, hidden: String, keeping bytes: Data? = nil, during pass: VaultPass) throws -> Bool {
        guard let copies = try copies(of: id, at: state.path, during: pass), var record = records[id] else { return false }
        deferred[id] = nil
        record.finishRemoval(of: state)
        try protectCopies(copies, for: id, during: pass)
        if let bytes { try replaced.keepCopy(bytes, from: state.path, at: clock()) }
        try records.store(record)
        if try folder.exists(hidden) {
            try replaced.keep(folder.url(hidden), from: state.path, at: clock())
        }
        return true
    }

    /// The user saved the note between OpenBean's last look and the exchange. Their file goes back to its place, and a later
    /// save that arrives meanwhile replaces an earlier one. Every save has a copy in the 30-day store.
    ///
    /// Returns false when the note has newer text of the user's already.
    private func giveBack(_ temporary: String, to path: String, over ours: String) throws -> Bool {
        guard var theirs = try folder.readUncoordinated(temporary), try folder.digest(path) == ours else { return false }
        try replaced.keepCopy(theirs, from: path, at: clock())
        var expected = ours
        while true {
            do {
                try folder.swap(temporary, path)
            } catch POSIXError.ENOENT {
                if try !folder.exists(path) { return false }
                throw POSIXError(.ENOENT)
            }
            guard let displaced = try folder.readUncoordinated(temporary), VaultFolder.digest(displaced) != expected else { return true }
            // They saved once more. This text is the later one.
            try replaced.keepCopy(displaced, from: path, at: clock())
            expected = VaultFolder.digest(theirs)
            theirs = displaced
        }
    }
}

extension NoteDocument {
    var noteID: String? { if case .text(let id)? = property("openbean_id") { id } else { nil } }

    /// The same text without what only the library can back: links to the recording in the app, and in a diary note the marked moments.
    /// A line of the user's template keeps its place without the link, because the recording can come back.
    /// `isGone` tells about a link to a note that OpenBean takes away.
    func detached(_ record: NoteSyncRecord, isGone: (NoteLink) -> Bool = { _ in false }) -> NoteContent {
        let recording = VaultID.recording(of: record.noteID)
        func unlinked(_ s: String) -> String? { if let recording { Self.withoutLinks(s, to: recording, where: isGone) } else { s } }
        var places: [String: [ListPlace]] = [:]
        var out = NoteContent(
            properties: record.properties.compactMap { name, known in
                guard let value = property(name) else { return nil }
                guard known.template != nil else { return NoteProperty(name, value) }
                switch value {
                case .text(let s): return NoteProperty(name, .text(unlinked(s) ?? ""))
                case .list(let items):
                    let ours = (known.written?.items ?? []).map { ListPlace(item: $0, next: unlinked($0)) }
                    places[name] = ours
                    let left = items.map { PropertyValue.plain($0, of: name) }.compactMap { item in ours.first { $0.item == item }.map(\.next) ?? item }
                    return NoteProperty(name, .list(left))
                }
            },
            sections: sections(of: record).filter { $0.key != "marks" }.map { s in
                if record.sections[s.key]?.block != nil {
                    return .init(blockWithKey: s.key, body: s.contents.map(NoteMarker.unescape).compactMap(unlinked).joined(separator: "\n"))
                }
                let (heading, body) = record.bare.contains(s.key) ? (nil, s.shown.joined(separator: "\n")) : s.content
                let left = switch s.key {
                case "links": body.components(separatedBy: " · ").filter { !$0.contains("](openbean://") }.joined(separator: " · ")
                case "transcript": unlinked(body) ?? ""
                default: body
                }
                return .init(key: s.key, heading: heading, body: left, holdsTodos: record.sections[s.key]?.holdsTodos ?? false)
            })
        out.places = places
        return out
    }
}
