// SPDX-License-Identifier: Apache-2.0

import Foundation

/// One library's observations, shared by every destination that can see the same file.
struct FileMemory: Codable, Equatable, Sendable {
    private static let lock = NSLock()
    private enum Search: Codable, Equatable, Sendable {
        case held(Set<String>)
        case absent(Set<String>)
    }

    private struct Entry: Codable, Equatable, Sendable {
        var evidence: FileEvidence?
        var predecessor: FileEvidence?
        var search: Search

        var isProtected: Bool { evidence?.backups.isEmpty == false || predecessor?.backups.isEmpty == false }
    }

    private var entries: [String: Entry] = [:]
    func speechByDigest(in readings: some Sequence<FileEvidence>) -> [String: FileEvidence.Speech] {
        var speech: [String: FileEvidence.Speech] = [:]
        func add(_ evidence: FileEvidence?) {
            guard let evidence, !evidence.digest.isEmpty else { return }
            let notes = evidence.possibleSpeech.filter { !$0.value.isEmpty }
            let kinds = evidence.possibleSpeechKinds
            guard !notes.isEmpty || !kinds.isEmpty else { return }
            speech[evidence.digest, default: .init()].quotes.merge(notes) { ($0 + $1).unique }
            speech[evidence.digest, default: .init()].kinds.formUnion(kinds)
        }
        for file in entries.keys.sorted() {
            add(entries[file]?.evidence)
            add(entries[file]?.predecessor)
        }
        for reading in readings { add(reading) }
        return speech
    }

    func earlierEvidence(for file: String) -> FileEvidence? {
        guard let entry = entries[file] else { return nil }
        guard var prior = entry.predecessor else { return entry.evidence }
        if let current = entry.evidence { prior.backups.formUnion(current.backups) }
        return prior
    }

    func lastReadDigest(of file: String) -> String? { entries[file]?.evidence?.digest }

    func speechRechecks(in known: KnownFiles, using speech: [String: FileEvidence.Speech]) -> Set<UInt32?> {
        var recordings: Set<UInt32?> = []
        for (path, file) in known.files where known.unreadAt?[path] == nil {
            guard let seen = entries[file]?.evidence, let learned = speech[seen.digest],
                  known.originals[file] == nil || !seen.exact,
                  seen.exact || seen.noteID.map(VaultID.isNote) == true || !seen.kinds.isEmpty else { continue }
            if !learned.kinds.isSubset(of: seen.possibleSpeechKinds) { recordings.insert(nil) }
            let earlier = seen.possibleSpeech
            for (id, quotes) in learned.quotes {
                recordings.formUnion(quotes.filter { earlier[id]?.contains($0) != true }.map(\.recording))
            }
        }
        return recordings
    }

    static func update<T>(in folder: URL, _ body: (FileMemory, Data?) throws -> T) throws -> T {
        try lock.withLock {
            let data = try saved(in: folder)
            return try body(decode(data), data)
        }
    }

    static func read(in folder: URL) throws -> Self { try decode(saved(in: folder)) }

    static func saved(in folder: URL) throws -> Data? {
        do { return try Data(contentsOf: file(in: folder)) }
        catch CocoaError.fileReadNoSuchFile { return nil }
    }

    static func decode(_ data: Data?) throws -> Self {
        try data.map { try JSONDecoder().decode(Self.self, from: $0) } ?? Self()
    }

    private static func file(in folder: URL) -> URL { folder.appendingPathComponent(".file-evidence.json") }

    @discardableResult
    func save(ifChangedFrom before: Self, in folder: URL) throws -> Data? {
        guard self != before else { return nil }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let data = try encoder.encode(self)
        try data.write(to: Self.file(in: folder), options: .atomic)
        return data
    }

    mutating func record(_ observations: [String: FileEvidence], at destination: String, holding unread: [String: FileEvidence] = [:]) {
        for file in Set(unread.keys).union(observations.keys) {
            let evidence = observations[file] ?? entries[file]?.evidence
            let predecessor = observations[file] == nil ? unread[file] : nil
            var holders: Set<String> = [destination]
            if case .held(let prior) = entries[file]?.search { holders.formUnion(prior) }
            entries[file] = Entry(evidence: evidence, predecessor: predecessor, search: .held(holders))
        }
    }

    mutating func reconnect(_ destination: String) {
        for (file, entry) in entries {
            if case .absent(var searched) = entry.search, searched.remove(destination) != nil {
                entries[file]?.search = .absent(searched)
            }
        }
    }

    /// Forgets a file that no folder in use has. The user's own copy of a note stays known until every saved folder looked, because it
    /// can be in one that is off.
    mutating func listed(_ identities: Set<String>, at destination: String, saved: Set<String>, active: Set<String>? = nil) {
        for (file, entry) in entries {
            var held: Set<String> = [], searched: Set<String> = [destination]
            switch entry.search {
            case .held(let prior): held = prior.intersection(saved).subtracting([destination])
            case .absent(let prior): searched.formUnion(prior.intersection(saved))
            }
            if identities.contains(file) { held.insert(destination) }
            if !held.isEmpty { entries[file]?.search = .held(held) }
            else if let active, (entry.isProtected ? saved : active).isSubset(of: searched) { entries[file] = nil }
            else { entries[file]?.search = .absent(searched) }
        }
    }

    mutating func protect(_ files: Set<String>, for id: String) {
        for file in files {
            entries[file]?.evidence?.backups.insert(id)
            entries[file]?.predecessor?.backups.insert(id)
        }
    }
}

/// A pick reads each source's listing and note records as they stood before the pick.
struct CopySource {
    let records: VaultRecords
    let paths: [String: String]
    let unread: Set<String>
    let settled: [String: VaultRecord]

    init(_ records: VaultRecords, id: String, in vault: VaultFolder) throws {
        self.records = records
        paths = records.known.lastAt(vault.paths)
        unread = Set((records.known.unreadAt ?? [:]).keys.map(vault.paths.key))
        settled = try records.all.compactMapValues { try VaultWriter.settledRemoval($0, of: id, in: vault) }
    }

    enum Role {
        case original(VaultRecord.State, atPlace: Bool)
        case copy(Set<String>)
        case unknown
    }

    /// Path evidence and file identity come from the same source, before its records see the new folder.
    static func role(at path: String, reading: FileObservation.Reading, from sources: [Self], memory: FileMemory,
                     on disk: VaultPaths, carrying evidence: inout FileEvidence) -> Role {
        let seen = reading.evidence, key = disk.key(path)
        var knownOwners: Set<String> = []
        let matches = sources.compactMap { source -> (rank: Int, role: Role)? in
            let file = source.paths[key], prior = file.flatMap { memory.earlierEvidence(for: $0) }
            let lastRead = file.flatMap { memory.lastReadDigest(of: $0) }
            let unread = source.unread.contains(key)
            // First a listed file with matching bytes, then any listed file, then a removal or exact text without a listing.
            let rank = file == nil ? 2 : !unread && lastRead == seen.digest ? 0 : 1
            if rank == 0, let match = prior?.match, match.digest == seen.digest {
                knownOwners.formUnion(match.owners)
            }
            if let prior, evidence.match == nil || evidence.digest == prior.digest {
                let unchanged = evidence.digest == prior.digest
                evidence.inherit(prior.speechFromFile, unchanged: unchanged)
                if let speech = prior.speechFromMatchingBytes { evidence.rememberSpeechFromMatchingBytes(speech, unchanged: unchanged) }
                evidence.kinds.formUnion(prior.kinds)
            }
            let ids = Set(seen.notes.keys).union(prior?.notes.keys.map { $0 } ?? []).union([seen.noteID].compactMap { $0 })
            let records = ids.compactMap { source.records[$0] }
            let copies = (prior?.backups ?? []).union(records.filter {
                source.settled[$0.id] != nil || ($0.removed != nil || file != nil) && $0.protects(path, digest: lastRead ?? seen.digest, on: disk)
            }.map(\.id))
            if !copies.isEmpty { return (rank, .copy(copies)) }
            if unread { return (rank, .unknown) }
            let exact = records.flatMap(\.known).filter { $0.digest == seen.digest }
            let atPlace = exact.filter { disk.same($0.path, path) }
            if let original = atPlace.first, Set(atPlace.map(\.record.noteID)).count == 1 {
                return (rank, .original(original, atPlace: true))
            }
            if file != nil {
                let active = records.compactMap(\.state).filter { disk.same($0.path, path) && prior?.canBe($0.record.noteID) == true }
                if lastRead == seen.digest, active.count == 1, let original = active.first, seen.canBe(original.record.noteID) {
                    return (rank, .original(.unknown(original.record.noteID, at: path), atPlace: true))
                }
                return (rank, .unknown)
            }
            let owners = Set(exact.map(\.record.noteID))
            if owners.count == 1, let id = owners.first {
                return (rank, .original(.unknown(id, at: path), atPlace: false))
            }
            return nil
        }
        if evidence.match?.digest != seen.digest, !knownOwners.isEmpty {
            evidence.match = .init(digest: seen.digest, owners: knownOwners)
        }
        let rank = matches.map(\.rank).min()
        let chosen = matches.filter { $0.rank == rank }
        // A removal can still protect a backup if no listed file matches its bytes.
        let protecting = rank == 0 ? chosen : matches
        let copies: Set<String> = protecting.reduce(into: memory.earlierEvidence(for: reading.stamp.file)?.backups ?? []) {
            if case .copy(let ids) = $1.role { $0.formUnion(ids) }
        }
        if !copies.isEmpty { return .copy(copies) }
        let originals = chosen.compactMap { source -> (VaultRecord.State, Bool)? in
            guard case .original(let state, let atPlace) = source.role else { return nil }
            return (state, atPlace)
        }
        func priority(_ state: VaultRecord.State) -> (Int, Int, String) {
            let edited = state.digest.isEmpty, collision = disk.isNumbered(path, for: state.wantedPath)
            return (edited ? 0 : 1, collision ? 0 : 1, state.wantedPath)
        }
        guard let (state, atPlace) = originals.min(by: { priority($0.0) < priority($1.0) }) else { return .unknown }
        let owners = Set(originals.map(\.0.record.noteID))
        guard owners.count == 1 else { return .copy(owners) }
        var merged = state
        merged.quotes = originals.flatMap(\.0.quotes).unique
        return .original(merged, atPlace: atPlace)
    }
}

/// Resolves file identity and in-place saves the same way for a picker and a sync.
struct FileObservation {
    struct Reading {
        let stamp: VaultFolder.FileStamp
        let evidence: FileEvidence
    }

    private(set) var files: [String: Reading] = [:]
    private(set) var evidence: [String: FileEvidence] = [:]
    private(set) var originals: [String: String] = [:]
    private(set) var unread: [String: FileEvidence] = [:]
    private(set) var copied: [String: (VaultRecord.State, Bool)] = [:]
    let unreadAt: [String: String]

    mutating func protect(_ copies: Set<String>, for note: String, in candidates: NoteCandidate.Files, on disk: VaultPaths) {
        for file in Set(copies.compactMap { candidates.looks[$0]?.identity }) {
            evidence[file]?.backups.insert(note)
            for path in candidates.identities[file] ?? [] {
                guard let reading = files[path] else { continue }
                var seen = reading.evidence
                seen.backups.insert(note)
                files[path] = Reading(stamp: reading.stamp, evidence: seen)
                if seen.noteID == note, originals[file] == disk.key(path) { originals[file] = nil }
            }
        }
    }

    init(_ readings: [String: Reading], listing: [String: VaultFolder.FileStamp?], remembering memory: FileMemory, from previous: VaultRecords?,
         among others: [VaultRecords], copying sources: [CopySource] = [], in own: VaultRecords?, owners: NoteOwners, on disk: VaultPaths) {
        let previousPaths = previous?.known.lastAt(disk) ?? [:]
        let elsewhere = Set(others.flatMap { $0.known.files.values })
        let localWrites = previous?.awaitingListing ?? [:]
        let placed = others.reduce(into: localWrites) { files, records in
            files.merge(records.awaitingListing) { first, second in first.remembering(second) }
        }
        let byPath = Dictionary(readings.map { (disk.key($0.key), $0.value) }, uniquingKeysWith: { first, _ in first })
        let stamps = listing.compactMapValues { $0 }
        unreadAt = stamps.filter { readings[$0.key] == nil }.mapValues(\.file)
        let places = Dictionary(grouping: stamps.keys, by: { stamps[$0]!.file })
        let recordedSpeech = (previous.map { [$0] } ?? others).flatMap(\.all.values).reduce(into: [String: Set<String>]()) { files, record in
            guard let file = record.placed?.file, places[file] != nil, SpeechNote(record.id) != nil,
                  record.hasWithheldSpeech() || record.known.contains(where: { !$0.quotes.isEmpty }) else { return }
            files[file, default: []].insert(record.id)
        }
        evidence = localWrites.filter { memory.earlierEvidence(for: $0.key) == nil }
        let recordedOriginals = own?.all.compactMapValues { record -> (path: String, file: String)? in
            guard record.step == nil, let state = record.state, !state.digest.isEmpty else { return nil }
            let path = disk.key(state.path)
            let previous = record.placed?.file
            if let previous, let locations = places[previous] {
                return locations.contains { readings[$0] != nil } ? (path, previous) : nil
            }
            if let current = byPath[path], current.evidence.digest == state.digest { return (path, current.stamp.file) }
            return previous.map { (path, $0) }
        } ?? [:]
        for (file, names) in places {
            let paths = names.sorted()
            let first = paths.first(where: { readings[$0] != nil }) ?? paths[0]
            let earlierIdentity = memory.earlierEvidence(for: file) ?? placed[file]
            // A file can return after every active folder has stopped listing it, also through one whose records don't name it.
            let recorded = (recordedSpeech[file] ?? []).filter { earlierIdentity?.notes[$0] == nil }
            var prior = earlierIdentity
            var savedAtOriginal = false
            if prior == nil, let previous {
                let earlier = Set(paths.compactMap { previousPaths[disk.key($0)] })
                let predecessors = earlier.sorted().compactMap { memory.earlierEvidence(for: $0) }
                if predecessors.count == 1 {
                    prior = predecessors.first
                    let key = disk.key(first)
                    savedAtOriginal = previousPaths[key].flatMap { previous.known.originals[$0] } == key
                } else if !predecessors.isEmpty {
                    // A hard link can replace a different file at each place. The places do not identify its text.
                    prior = predecessors.reduce(FileEvidence(digest: "", noteID: nil, notes: [:], kinds: [])) { $0.remembering($1) }
                    prior?.match = nil
                }
            }
            guard readings[first] != nil else {
                evidence[file] = nil
                let notes = recorded.union(paths.flatMap(owners.speech(atUnreadPath:))).map { ($0, VaultQuote.any(in: $0)) }
                let possible = FileEvidence(digest: "", noteID: nil, notes: Dictionary(uniqueKeysWithValues: notes), kinds: [])
                unread[file] = notes.isEmpty ? prior : prior.map { possible.remembering($0) } ?? possible
                continue
            }
            var combined = prior
            for path in paths {
                guard var seen = readings[path]?.evidence else { continue }
                if previous == nil { seen.backups = [] }
                if let combined { seen = seen.remembering(combined, replacingOriginal: savedAtOriginal) }
                combined = seen
                savedAtOriginal = false
            }
            guard var combined else { continue }
            if !combined.exact, !recorded.isEmpty {
                combined.inherit(Dictionary(uniqueKeysWithValues: recorded.map { ($0, VaultQuote.any(in: $0)) }), unchanged: true)
            }
            if previous == nil {
                for path in paths {
                    guard let reading = readings[path] else { continue }
                    switch CopySource.role(at: path, reading: reading, from: sources, memory: memory, on: disk, carrying: &combined) {
                    case .original(let state, let atPlace): copied[path] = (state, atPlace)
                    case .copy(let ids): combined.backups.formUnion(ids)
                    case .unknown: break
                    }
                }
            }
            combined.backups.formUnion(combined.notes.keys.filter { id in
                guard let original = recordedOriginals[id], original.file != file, combined.canBe(id) else { return false }
                let atOriginal = paths.contains { disk.key($0) == original.path }
                return !atOriginal || (places[original.file] != nil && combined.digest != own?[id]?.state?.digest)
            })
            for path in paths {
                guard let reading = readings[path] else { continue }
                let seen = own.map { combined.quotingOriginal(in: $0, at: path, on: disk) } ?? combined
                files[path] = Reading(stamp: reading.stamp, evidence: seen)
                if let id = seen.noteID, seen.match?.owners.contains(id) == true, !seen.backups.contains(id),
                   let record = own?[id],
                   record.known.contains(where: { disk.same($0.path, path) }) {
                    originals[file] = disk.key(path)
                }
            }
            evidence[file] = paths.count == 1 && !elsewhere.contains(file) ? files[first]?.evidence ?? combined : combined
        }
        let speech = memory.speechByDigest(in: placed.keys.sorted().compactMap { placed[$0] }
            + files.keys.sorted().compactMap { files[$0]?.evidence })
        for (path, reading) in files {
            var seen = reading.evidence
            let original = own.flatMap { seen.originalText(in: $0, at: path, on: disk) }
            guard let text = readings[path]?.evidence, text.exact || text.noteID.map(VaultID.isNote) == true || !text.kinds.isEmpty,
                  let same = speech[text.digest], original == nil else { continue }
            seen.rememberSpeechFromMatchingBytes(same, unchanged: true)
            files[path] = Reading(stamp: reading.stamp, evidence: seen)
            evidence[reading.stamp.file]?.rememberSpeechFromMatchingBytes(same, unchanged: true)
        }
    }
}
