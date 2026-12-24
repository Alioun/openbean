// SPDX-License-Identifier: Apache-2.0

import Foundation

/// The recordings and days that a destination's notes are about: those from after the user turned it on, and those that have
/// notes there already.
public struct VaultCoverage: Sendable, Equatable {
    private let since: Date
    private let recordings: Set<UInt32>
    /// The ids of the notes OpenBean wrote there
    public let known: Set<String>

    public init(_ destination: NoteDestination, known: Set<String>) {
        since = destination.since
        self.known = known
        recordings = Set(known.compactMap(VaultID.recording))
    }

    public func covers(recording id: UInt32, from start: Date) -> Bool { start >= since || recordings.contains(id) }

    /// `starts` has the recordings of the day's conversations with the time each began.
    public func covers(day: String, starts: [UInt32: Date]) -> Bool {
        known.contains(VaultID.day(day)) || starts.contains { covers(recording: $0.key, from: $0.value) }
    }
}

/// What a destination's notes don't show yet, and what the user has to look at there. The library keeps it in a file, so that
/// nothing is forgotten while the folder is away or when the app quits.
public struct VaultBacklog: Codable, Sendable, Equatable {
    public struct Work: Codable, Sendable, Equatable {
        /// New or changed recordings
        public var recordings: Set<UInt32>
        public var days: Set<String>
        /// Recordings the user deleted. Their notes stay in the folder as files of the user.
        public var deleted: Set<UInt32>

        public init(recordings: Set<UInt32> = [], days: Set<String> = [], deleted: Set<UInt32> = []) {
            self.recordings = recordings
            self.days = days
            self.deleted = deleted
        }

        public var isEmpty: Bool { recordings.isEmpty && days.isEmpty && deleted.isEmpty }

        /// A recording can come back from the recorder after the user deleted it, so the newer word counts.
        mutating func add(_ newer: Work) {
            recordings = recordings.subtracting(newer.deleted).union(newer.recordings)
            deleted = deleted.subtracting(newer.recordings).union(newer.deleted)
            days.formUnion(newer.days)
        }
    }

    /// In the order they came up, oldest first: what a run couldn't write, what it was writing when it stopped, and what is new
    private var later = Work(), current = Work(), new = Work()
    /// Notes with the user's changes, by id, with their paths. OpenBean leaves them alone.
    public private(set) var edited: [String: String] = [:]
    /// Transcripts of private conversations that OpenBean may not remove, because the user changed the file
    public private(set) var stillPrivate: [String: String] = [:]

    public init(_ work: Work = Work()) { new = work }

    public var isEmpty: Bool { later.isEmpty && current.isEmpty && new.isEmpty }

    public mutating func add(_ work: Work) { new.add(work) }

    /// Call once before a run, so that it also takes what earlier ones left.
    public mutating func begin() {
        later.add(current)
        later.add(new)
        (new, later, current) = (later, Work(), Work())
    }

    /// The next part of a run, with the oldest recordings first. Nil when there is no more.
    public mutating func next(limit: Int = 50) -> Work? {
        guard !new.isEmpty else { return nil }
        current = Work(recordings: Set(new.recordings.sorted().prefix(limit)), days: new.days, deleted: new.deleted)
        new = Work(recordings: new.recordings.subtracting(current.recordings))
        return current
    }

    /// The part from `next` went through. `notes` has the ids that were part of it, and `checked` the recordings whose private
    /// transcripts were looked for. `skipped` recordings and everything around a failed file are tried again in the next run.
    public mutating func finish(_ report: VaultReport, notes: Set<String>, checked: Set<UInt32>, skipped: Set<UInt32>) {
        let deleted = current.deleted
        later.add(report.failed.isEmpty ? Work(recordings: skipped) : current)
        current = Work()
        // The notes of deleted recordings are the user's now.
        func isGone(_ id: String) -> Bool { VaultID.recording(of: id).map(deleted.contains) ?? false }
        edited = edited.filter { id, path in !notes.contains(id) && !report.removed.contains(path) && report.stillPrivate[id] == nil }
            .merging(report.edited) { $1 }.filter { !isGone($0.key) }
        stillPrivate = stillPrivate.filter { id, _ in !(VaultID.recording(of: id).map(checked.contains) ?? false) }
            .merging(report.stillPrivate) { $1 }.filter { !isGone($0.key) }
    }

    // MARK: On disk

    private static func file(_ destination: String, in library: URL) -> URL {
        VaultSync.states(in: library).appendingPathComponent(destination).appendingPathComponent("backlog.json")
    }

    /// Nil when nobody knows what is missing there, because the file is missing or damaged
    public static func load(_ destination: String, in library: URL) -> VaultBacklog? {
        (try? Data(contentsOf: file(destination, in: library))).flatMap { try? JSONDecoder().decode(Self.self, from: $0) }
    }

    public func save(_ destination: String, in library: URL) throws {
        let file = Self.file(destination, in: library), encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(self).write(to: file, options: .atomic)
    }
}
