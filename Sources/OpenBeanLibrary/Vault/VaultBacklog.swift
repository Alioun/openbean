// SPDX-License-Identifier: Apache-2.0

import Foundation

/// The recordings and days that a destination's notes are about: those from after the user turned it on, and those that have
/// notes there already.
public struct VaultCoverage: Sendable, Equatable {
    fileprivate let since: Date
    fileprivate let recordings: Set<UInt32>
    /// The notes OpenBean wrote there, by id, with the speech they repeat
    public let known: [String: [VaultQuote]]

    public init(_ destination: NoteDestination, known: [String: [VaultQuote]]) {
        since = destination.since
        self.known = known
        // A transcript from another library is there too, but OpenBean didn't write its conversation's note.
        recordings = Set(known.filter { !$0.value.contains { $0.times == nil } }.keys.compactMap(VaultID.recording))
    }

    public func covers(recording id: UInt32, from start: Date) -> Bool { start >= since || recordings.contains(id) }

    /// Every conversation of the day has to be covered, because its diary tells about all of them. `start` says when a recording
    /// began, and nil for one that is gone.
    public func covers(_ day: DayFile, start: (UInt32) -> Date?) -> Bool {
        !day.conversations.isEmpty && day.conversations.allSatisfy { c in
            covers(recording: c.ref.recording, from: start(c.ref.recording) ?? c.wallStart)
        }
    }

    /// Whether a note there is about this recording or repeats something from it
    public func hasNotes(from recording: UInt32) -> Bool {
        recordings.contains(recording) || known.values.contains { $0.contains { ($0.recording ?? recording) == recording } }
    }

    /// What a run has to look at although no change was noted. `present` has the recordings in the library and when they began.
    /// Without `all` only two things can be missing: the notes of a recording whose summary wasn't done when the app quit, and a
    /// deletion that the full disk took no note of in the backlog.
    func missing(from present: [UInt32: Date], under privacy: VaultPrivacy, all: Bool) -> VaultBacklog.Work {
        let covered = present.filter { covers(recording: $0.key, from: $0.value) && (all || !recordings.contains($0.key)) }
        let repeating = known.filter { all || privacy.verdict(on: $0.value) == .forbidden }, days = Set(repeating.keys.compactMap(VaultID.day(ofDiary:)))
        // The file of a diary note can be another text by now, which can repeat any recording.
        let looked = !all ? Set(covered.keys) : recordings.union(days.isEmpty ? covered.keys : present.keys)
        return .init(recordings: looked.union(repeating.values.joined().compactMap(\.recording)), days: days)
    }
}

/// What a destination's notes don't show yet, and what the user has to look at there. The library keeps it in a file, so that
/// nothing is forgotten while the folder is away or when the app quits.
public struct VaultBacklog: Codable, Sendable, Equatable {
    /// What changed. Only the library and the notes themselves tell how, so nothing that happens later can cancel it.
    public struct Work: Codable, Sendable, Equatable {
        /// New, changed and deleted recordings
        public var recordings: Set<UInt32>
        public var days: Set<String>
        fileprivate var scan = false

        public init(recordings: Set<UInt32> = [], days: Set<String> = []) {
            self.recordings = recordings
            self.days = days
        }

        private enum CodingKeys: CodingKey { case recordings, days, scan }

        public func encode(to encoder: any Encoder) throws {
            var fields = encoder.container(keyedBy: CodingKeys.self)
            try fields.encode(recordings.sorted(), forKey: .recordings)
            try fields.encode(days.sorted(), forKey: .days)
            try fields.encode(scan, forKey: .scan)
        }

        public var isEmpty: Bool { recordings.isEmpty && days.isEmpty }
        fileprivate var needsRun: Bool { scan || !isEmpty }

        mutating func add(_ other: Work) {
            recordings.formUnion(other.recordings)
            days.formUnion(other.days)
            scan = scan || other.scan
        }
    }

    /// What became of one part of a run
    public struct Outcome: Sendable {
        public var report: VaultReport
        /// The ids of the notes it wrote or would have written
        public var notes: Set<String>
        /// The recordings it looked at, with everything that is private in them
        public var looked: Set<UInt32>
        /// The recordings that can't be read right now
        public var skipped: Set<UInt32>
        /// The recordings that can't be read and that files in the folder can repeat speech from. It can be private by now.
        public var unchecked: Set<UInt32>
        public init(_ report: VaultReport, notes: Set<String> = [], looked: Set<UInt32> = [], skipped: Set<UInt32> = [],
                    unchecked: Set<UInt32> = []) {
            self.report = report
            self.notes = notes
            self.looked = looked
            self.skipped = skipped
            self.unchecked = unchecked
        }
    }

    /// Nobody knows what is missing, because the user just turned the destination on or its backlog is lost.
    private var isNew = true
    /// What a run couldn't write, what it was writing when it stopped, and what is new
    private var later = Work(), current = Work(), new = Work()
    /// Recordings the last read found note records for. Nil until the first read, including for backlogs saved before this field existed.
    private var coveredRecordings: Set<UInt32>?
    /// Notes with the user's changes, by path, each with the ids it can have. OpenBean leaves them alone.
    public private(set) var edited: [String: Set<String>] = [:]
    /// Transcripts that may repeat private speech and that OpenBean leaves alone, by path, each with the ids it can have. It didn't write
    /// these files as they are.
    public private(set) var stillPrivate: [String: Set<String>] = [:]

    public init(_ work: Work = Work()) { new = work }

    private enum CodingKeys: CodingKey { case isNew, later, current, new, edited, stillPrivate, coveredRecordings }

    public func encode(to encoder: any Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(isNew, forKey: .isNew)
        try fields.encode(later, forKey: .later)
        try fields.encode(current, forKey: .current)
        try fields.encode(new, forKey: .new)
        try fields.encode(edited.mapValues { $0.sorted() }, forKey: .edited)
        try fields.encode(stillPrivate.mapValues { $0.sorted() }, forKey: .stillPrivate)
        try fields.encodeIfPresent(coveredRecordings?.sorted(), forKey: .coveredRecordings)
    }

    public var isEmpty: Bool { !later.needsRun && !current.needsRun && !new.needsRun }

    public mutating func add(_ work: Work) { new.add(work) }

    public mutating func addSpeechRecheck(_ recordings: Set<UInt32>) -> Bool {
        var work = Work(recordings: recordings.filter { !hasWork(about: $0) })
        work.scan = recordings.isEmpty && ![later, current, new].contains(where: \.scan)
        guard work.needsRun else { return false }
        add(work)
        return true
    }

    /// The user turns the destination on. Anything can have happened since a run looked at it last.
    public mutating func turnOn() { isNew = true }

    /// Call once before the first run after the app starts or the user turns the destination on. `present` is as for `missing`.
    public mutating func open(_ coverage: VaultCoverage, present: [UInt32: Date], under privacy: VaultPrivacy) {
        updateCoverage(coverage) { present[$0] }
        new.add(coverage.missing(from: present, under: privacy, all: isNew))
        if isNew || !stillPrivate.isEmpty { new.scan = true }
        isNew = false
    }

    /// Call after reading note records, even after an interrupted write. A restored note can bring an older recording into scope.
    public mutating func updateCoverage(_ coverage: VaultCoverage, start: (UInt32) -> Date?) {
        if let coveredRecordings, coveredRecordings != coverage.recordings {
            let added = coverage.recordings.subtracting(coveredRecordings)
            new.recordings.formUnion(added.filter { id in start(id).map { $0 < coverage.since } ?? false })
        }
        coveredRecordings = coverage.recordings
    }

    /// Call once before a run, so that it also takes what earlier ones left. It looks again at every transcript that the user was warned
    /// about, because they may have deleted the file. Nothing else may bring up the recording again.
    public mutating func begin() {
        new.add(later)
        new.add(current)
        new.add(Work(recordings: Set(stillPrivate.values.joined().compactMap(VaultID.recording))))
        (later, current) = (Work(), Work())
    }

    /// The next part of a run, with the oldest recordings first. Nil when there is no more.
    public mutating func next(limit: Int = 50) -> Work? {
        guard new.needsRun else { return nil }
        let rest = Work(recordings: Set(new.recordings.sorted().dropFirst(limit)))
        current = new
        current.recordings.subtract(rest.recordings)
        new = rest
        return Work(recordings: current.recordings, days: current.days)
    }

    /// Whether there is still work about this recording. A run that goes on or that stopped may have written its notes already, although
    /// the coverage doesn't have them yet.
    public func hasWork(about recording: UInt32) -> Bool { [later, current, new].contains { $0.recordings.contains(recording) } }

    /// The part from `next` went through. Recordings that can't be read, and everything around a file that isn't as it should be, wait for the
    /// next run.
    public mutating func finish(_ outcome: Outcome) {
        let report = outcome.report
        edited = Self.update(edited, with: report.edited, in: report) { path, id in
            report.failed[path] == nil && (outcome.notes.contains(id) || report.scan?.asWritten.contains(path) == true
                || VaultID.recordingInSomeDiary(id).map { outcome.looked.contains($0) || report.scan?.someDiaries.contains(path) == false } == true)
        }
        // Each run looks at every file in the folder, but can tell only about the recordings it looked at.
        stillPrivate = Self.update(stillPrivate, with: report.stillPrivate, in: report) { path, id in
            report.failed[path] == nil && VaultID.recording(of: id).map(outcome.looked.contains) == true
        }
        let unreadable = report.scan?.unreadable ?? []
        if report.failed.keys.contains(where: { !unreadable.contains($0) }) || report.unfinished.values.contains(where: { !unreadable.contains($0) }) {
            later.add(current)
        }
        let waiting = report.unfinished.filter { unreadable.contains($0.value) }
        if report.failed.keys.contains(where: { unreadable.contains($0) && !waiting.values.contains($0) }) { later.scan = true }
        for id in waiting.keys {
            if let recording = VaultID.recording(of: id) { later.recordings.insert(recording) }
            else if let day = VaultID.day(ofDiary: id) { later.days.insert(day) }
            else { later.scan = true }
        }
        later.add(Work(recordings: outcome.skipped.union(outcome.unchecked).union(report.scan?.recheckDictation ?? [])))
        current = Work()
    }

    /// `isOver` tells whether the run would have found the same again.
    private static func update(_ files: [String: Set<String>], with new: [String: Set<String>], in report: VaultReport,
                               _ isOver: (_ path: String, _ id: String) -> Bool) -> [String: Set<String>] {
        var left: [String: Set<String>] = [:]
        for (path, ids) in files {
            let spelling: String
            if let scan = report.scan {
                guard let found = scan.paths[scan.disk.key(path)] else { continue }
                spelling = found
            } else {
                spelling = path
            }
            left[spelling, default: []].formUnion(ids.filter { !isOver(spelling, $0) })
        }
        return left.merging(new) { $0.union($1) }.filter { !$0.value.isEmpty }
    }

    // MARK: On disk

    private static func file(_ destination: String, in library: URL) -> URL {
        VaultSync.states(in: library).appendingPathComponent(destination).appendingPathComponent("backlog.json")
    }

    /// Nil when nobody knows what is missing there, because the file is missing or damaged
    public static func load(_ destination: String, in library: URL) -> VaultBacklog? {
        (try? Data(contentsOf: file(destination, in: library))).flatMap { try? JSONDecoder().decode(Self.self, from: $0) }
    }

    /// When the disk is too full for it, the old file goes away, and the next start looks at everything. Throws when the old one
    /// stays, because nobody would know then what is new here.
    public func save(_ destination: String, in library: URL) throws {
        guard Self.load(destination, in: library) != self else { return }
        let files = FileManager.default, file = Self.file(destination, in: library), encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        do {
            try files.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try encoder.encode(self).write(to: file, options: .atomic)
        } catch {
            do { try files.removeItem(at: file) } catch CocoaError.fileNoSuchFile {}
        }
    }
}
