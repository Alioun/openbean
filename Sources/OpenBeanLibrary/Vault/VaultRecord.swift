// SPDX-License-Identifier: Apache-2.0

import Foundation

/// What OpenBean knows about one note file: its state after the last write, and the write under way
struct VaultRecord: Codable, Equatable, Sendable {
    struct State: Codable, Equatable, Sendable {
        var record: NoteSyncRecord
        /// The path the writer wanted before it assigned a collision suffix.
        var wantedPath: String
        /// SHA-256 of the whole file. Until OpenBean reads changes back, a file with other bytes is the user's.
        var digest: String
        /// The speech in the note. `VaultPrivacy` decides by it whether the note may stay, whatever happened to the library since.
        var quotes: [VaultQuote] = []

        var path: String { record.path }

        /// For a note that OpenBean finds in the folder without knowing what is in it. No file has this digest, so it counts as
        /// changed by the user, and its speech can be anything it could ever repeat.
        static func unknown(_ id: String, at path: String) -> State {
            State(record: NoteSyncRecord(noteID: id, path: path), wantedPath: path, digest: "", quotes: VaultQuote.any(in: id))
        }

        /// Whether these are the sections as OpenBean wrote them, so that the user changed only what is around them
        func wrote(_ sections: Sections) -> Bool {
            sections.read.count == record.sections.count && record.sections.allSatisfy { key, own in
                sections.read[key].map { $0[own.holdsTodos ? 1 : 0].keepsArrangement(of: own.written) } == true
            }
        }
    }

    /// The sections of a file, read once to compare them with many notes
    struct Sections {
        /// As a section without to-dos and as one with them, by key
        private(set) var read: [String: [SectionFingerprint]] = [:]

        /// Nil without sections, or when one is there twice
        init?(_ document: NoteDocument, _ resolve: NoteLink.Resolver) {
            for s in document.sections { read[s.key] = [false, true].map { SectionFingerprint(s.contents, holdsTodos: $0, resolve: resolve) } }
            guard !read.isEmpty, read.count == document.sections.count else { return nil }
        }
    }

    /// Stored before the file changes, so that the next run can tell how far a run that stopped got.
    enum Step: Codable, Equatable, Sendable {
        /// The intent is stored before creating the temporary file.
        case prepare(State)
        /// `file` is the staged file, which the write puts in the note's place (`VaultFolder.FileStamp.file`).
        case write(State, file: String)
        /// Only this file at the new place shows that the move took place.
        case move(to: String, file: String, wantedPath: String, savedEdit: String? = nil)
        /// The transcript will move into the temporary file.
        case remove
    }

    let id: String
    /// Nil until the first write is done, and after OpenBean removed the note
    var state: State? {
        didSet {
            wasMissing = nil
            guard let state else { return }
            oldPaths.formUnion([oldValue, removed].compactMap { $0?.path })
            oldPaths.remove(state.path)
            if withheldSpeech == nil { withheldSpeech = removed?.quotes }
            removed = nil
        }
    }
    /// An earlier run saw that the note was gone. A hidden file that comes back later doesn't show that OpenBean removed it.
    var wasMissing: Bool?
    /// The note that OpenBean removed. A copy of the folder may still have it.
    var removed: State?
    /// Once OpenBean withdraws speech, its copies need checking until a run knows it is allowed.
    /// An empty array remembers a cleared withdrawal. Older records derive it from the removal itself.
    var withheldSpeech: [VaultQuote]?
    /// The speech of the note that a run with a full look allowed, although an older text with more had to go.
    private(set) var allowedSpeech: [VaultQuote]?
    var step: Step?
    /// Where the note was before OpenBean renamed it or wrote it anew. Links to these places still mean this note, and a file there
    /// can be it.
    private(set) var oldPaths: Set<String> = []
    /// A first write that stopped can still have a hidden file in a backup, so the record stays. OpenBean never had the place it wanted.
    var wasStaged: Bool?
    /// Other places where a file can be this note. A copy can lose the text that identified it.
    private(set) var copies: Set<String> = []
    /// Transcript paths with a warning about a text that OpenBean doesn't know. It stays until the file is gone or its speech is
    /// allowed. `withheldSpeech` decides about a known text.
    var pendingPrivacy: Set<String>?
    /// A new path OpenBean decided against because the user's own notes link to the old one
    var declinedPath: String?
    /// The note's last verified file identity and the listing OpenBean knew then (`KnownFiles.listing`)
    var placed: Placed?
    /// The last listing whose moves this record took in (`KnownFiles.listing`)
    fileprivate(set) var followed: Int?

    struct Placed: Codable, Equatable, Sendable { let file: String, listing: Int }

    fileprivate func awaitingListing(in known: KnownFiles) -> (file: String, state: State)? {
        guard let last = placed, last.listing == known.listing, let state, known.files[state.path] != last.file else { return nil }
        return (last.file, state)
    }

    /// What the note can be now. While a step is open, nobody knows yet whether it took place.
    var texts: [State] {
        var all = [state].compactMap { $0 }
        switch step {
        case .prepare(let next), .write(let next, _): all.append(next)
        case .move(let new, _, let wantedPath, _):
            if var moved = state {
                moved.record.path = new
                moved.wantedPath = wantedPath
                all.append(moved)
            }
        case .remove, nil: break
        }
        return all
    }

    /// Every text that OpenBean knows the note by, also the one it removed
    var known: [State] { texts + [removed].compactMap { $0 } }

    /// Where OpenBean ever had the note
    var places: Set<String> { oldPaths.union(known.map(\.path)) }

    /// Remembers that a file at this place can be the note.
    mutating func watch(_ path: String, on paths: VaultPaths) {
        guard state != nil || SpeechNote(id) != nil else { return }
        if state.map({ !paths.same(path, $0.path) }) != false { copies.insert(path) }
    }

    /// The user moved files. Each can still be at its old place too, when they put another one there. `moves` goes from the old place's key.
    fileprivate mutating func follow(_ moves: [String: Set<String>], on disk: VaultPaths) {
        func moved(_ paths: Set<String>) -> [String] { paths.flatMap { moves[disk.key($0)] ?? [] } }
        for path in moved(places.union(copies)) { watch(path, on: disk) }
        pendingPrivacy = pendingPrivacy.map { $0.union(moved($0)) }
    }

    /// Forgets the places where no file is anymore.
    mutating func watchOnly(_ paths: [String: String], on disk: VaultPaths) {
        copies = Set(copies.compactMap { paths[disk.key($0)] })
    }

    mutating func finishRemoval(of state: State) {
        (step, self.state, removed) = (nil, nil, state)
        withhold(state)
    }

    /// Where an open step puts the note. Only the next run can tell by the file itself whether the step took place.
    private var target: String? {
        switch step {
        case .write(let next, _): next.path
        case .move(let new, _, _, _): new
        case .prepare, .remove, nil: nil
        }
    }

    /// A known copy or the removed text restored under another name belongs to the user. The file where an open step puts the note
    /// can be the note itself.
    func protects(_ path: String, digest: String? = nil, on disk: VaultPaths) -> Bool {
        if let target, disk.same(target, path) { return false }
        func hasPath(_ paths: Set<String>) -> Bool { paths.contains { disk.same($0, path) } }
        return state.map { !disk.same($0.path, path) && hasPath(copies) } == true
            || removed.map { $0.digest == digest && VaultPaths.noteName(path) != VaultPaths.noteName($0.path) } == true
    }

    func needsPrivacyCheck(at path: String, on disk: VaultPaths) -> Bool {
        pendingPrivacy?.contains(where: { disk.same($0, path) }) == true
    }

    var withheldQuotes: [VaultQuote] {
        if let withheldSpeech { return withheldSpeech }
        if case .remove = step, let state { return state.quotes }
        return removed?.quotes ?? []
    }

    func hasWithheldSpeech(in text: State? = nil) -> Bool {
        let withheld = withheldQuotes
        guard let text else { return !withheld.isEmpty }
        if let allowedSpeech, text.quotes.allSatisfy(allowedSpeech.contains) { return false }
        return text.quotes.contains { quote in withheld.contains(where: quote.shares) }
    }

    /// OpenBean takes this text out of the folder.
    mutating func withhold(_ text: State) {
        withheldSpeech = (withheldQuotes + text.quotes).unique
        allowedSpeech = nil
    }

    /// Every other destination that has this text knows that it may stay.
    mutating func allow(_ text: State) { allowedSpeech = text.quotes }

    /// Goes by what the library says now. `next` is the speech of the note that this run writes, if it writes one.
    mutating func updateWithheldSpeech(next: [VaultQuote]?, under privacy: VaultPrivacy) {
        let withheld = withheldQuotes
        let forbidden = (removed?.quotes ?? []).filter { privacy.verdict(on: [$0]) == .forbidden }
        let remaining = (withheld.filter { privacy.verdict(on: [$0]) != .allowed } + forbidden).unique
        if remaining != withheld { withheldSpeech = remaining }
        let allowed = ((next ?? []) + quotes).unique.filter { quote in
            switch privacy.verdict(on: [quote]) {
            case .allowed: true
            case .forbidden: false
            case .unknown: allowedSpeech?.contains(quote) == true
            }
        }
        allowedSpeech = allowed.isEmpty || remaining.isEmpty ? nil : allowed
    }

    mutating func clearPrivacyCheck(at path: String, on disk: VaultPaths) {
        let pending = pendingPrivacy?.filter { !disk.same($0, path) }
        pendingPrivacy = pending?.isEmpty == false ? pending : nil
    }

    /// All speech that can be in the note
    var quotes: [VaultQuote] { texts.flatMap(\.quotes).unique }
}

extension [VaultQuote] {
    /// Each quote once
    var unique: [VaultQuote] {
        var seen: Set<VaultQuote> = []
        return filter { seen.insert($0).inserted }
    }
}

/// The records of one destination, one file each, in the library
struct VaultRecords: Sendable {
    private let folder: URL
    private var saved: [String: Data] = [:]
    private var savedListing: Data?
    private(set) var all: [String: VaultRecord] = [:]
    /// Notes whose record can't be read. Nobody knows what is in their files, so OpenBean leaves them alone.
    private(set) var unreadable: Set<String> = []
    private(set) var known = KnownFiles()

    /// Changes nothing on the disk.
    init(folder: URL) throws {
        self.folder = folder
        for id in try Self.ids(in: folder) {
            let data = try? Data(contentsOf: file(id))
            saved[id] = data
            if let data, let record = try? JSONDecoder().decode(VaultRecord.self, from: data), record.id == id {
                all[id] = record
            } else {
                unreadable.insert(id)
            }
        }
        // Without it nobody knows which files can repeat private speech, so a damaged one stops the run.
        savedListing = try KnownFiles.saved(in: folder.deletingLastPathComponent())
        if let savedListing { known = try JSONDecoder().decode(KnownFiles.self, from: savedListing) }
    }

    private var knownFile: URL { folder.deletingLastPathComponent().appendingPathComponent("known-files.json") }

    func matchesDisk() throws -> Bool {
        guard try KnownFiles.saved(in: folder.deletingLastPathComponent()) == savedListing,
              try Set(Self.ids(in: folder)) == Set(saved.keys) else { return false }
        return try saved.allSatisfy { id, data in try Data(contentsOf: file(id)) == data }
    }

    private mutating func save(_ next: KnownFiles) throws {
        guard next != known else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        try FileManager.default.createDirectory(at: knownFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try encoder.encode(next)
        try data.write(to: knownFile, options: .atomic)
        savedListing = data
        known = next
    }

    /// Everything that OpenBean knows about a file by its place goes along when the user moves the file. `found` has the files in the folder.
    /// `perform` runs each change by itself, so that nobody waits for all of them. Returns whether a file moved.
    @discardableResult
    mutating func follow(_ found: [String: VaultFolder.FileStamp?], on disk: VaultPaths,
                         observation: FileObservation? = nil, externalIDs: Set<String> = [],
                         _ perform: (() throws -> Void) throws -> Void = { try $0() }) throws -> Bool {
        try finishMoves(on: disk, perform)
        var next = listing(found, on: disk)
        if let observation {
            var unread = observation.unreadAt
            if let earlier = known.unreadAt {
                let paths = Set(observation.files.keys.map(disk.key)).union(unread.keys.map(disk.key))
                let identities = Set(observation.files.values.map(\.stamp.file)).union(unread.values)
                unread.merge(earlier.filter { !paths.contains(disk.key($0.key)) && !identities.contains($0.value) }) { current, _ in current }
            }
            next.unreadAt = unread.isEmpty ? nil : unread
            for reading in observation.files.values { next.originals[reading.stamp.file] = observation.originals[reading.stamp.file] }
            let kinds = Set(observation.files.values.flatMap(\.evidence.possibleSpeechKinds))
            next.externalIDs.formUnion(externalIDs)
            if KnownFiles.isCertain(found) { next.externalIDs = next.externalIDs.filter { SpeechNote($0).map(kinds.contains) == true } }
        }
        try perform { try save(next) }
        let moved = try finishMoves(on: disk, perform)
        for (path, reading) in observation?.files ?? [:] {
            let file = reading.stamp.file, seen = reading.evidence
            guard let id = seen.noteID,
                  var record = all[id], record.placed?.file != file,
                  seen.originalText(in: self, at: path, on: disk) != nil else { continue }
            record.placed = .init(file: file, listing: next.listing)
            try perform { try store(record) }
        }
        return moved
    }

    /// Folder picking compares destinations before it knows which one to update on disk.
    func following(_ found: [String: VaultFolder.FileStamp?], on disk: VaultPaths) -> Self {
        var records = self
        for record in records.followedRecords(on: disk) { records.all[record.id] = record }
        records.known.finishMoves()
        records.known = records.listing(found, on: disk)
        for record in records.followedRecords(on: disk) { records.all[record.id] = record }
        return records
    }

    private func listing(_ found: [String: VaultFolder.FileStamp?], on disk: VaultPaths) -> KnownFiles {
        let placed = all.values.compactMap { $0.awaitingListing(in: known) }.map { ($0.state.path, $0.file) }
        let staged = all.values.compactMap { record -> (path: String, file: String)? in
            switch record.step {
            // Nobody knows yet whether an open step took place. When it did, the user can have moved the file since.
            case .write(let next, let file): return (next.path, file)
            case .move(let new, let file, _, _) where found[new]??.file == file: return (new, file)
            default: return nil
            }
        }
        return known.listed(found, placed: placed + staged, on: disk, consumePlacements: !placed.isEmpty)
    }

    /// A note can move after publication and before its first listing.
    var awaitingListing: [String: FileEvidence] {
        var files: [String: FileEvidence] = [:]
        for record in all.values {
            func remember(_ text: VaultRecord.State, _ file: String) {
                guard !text.digest.isEmpty else { return }
                let id = record.id
                let seen = FileEvidence(digest: text.digest, noteID: id, notes: [id: text.quotes], kinds: text.record.copiedSpeech,
                                        match: .init(digest: text.digest, owners: [id]), exact: true)
                files[file] = files[file].map { seen.remembering($0) } ?? seen
            }
            if record.wasMissing != true, let next = record.awaitingListing(in: known) { remember(next.state, next.file) }
            if case .write(let next, let file) = record.step { remember(next, file) }
        }
        return files
    }

    /// A stop can leave some records behind, and each may take a move in only once: the user can have moved another file to the old place.
    @discardableResult
    private mutating func finishMoves(on disk: VaultPaths, _ perform: (() throws -> Void) throws -> Void) throws -> Bool {
        guard !known.moves.isEmpty else { return false }
        for record in followedRecords(on: disk) { try perform { try store(record) } }
        var next = known
        next.finishMoves()
        try perform { try save(next) }
        return true
    }

    private func followedRecords(on disk: VaultPaths) -> [VaultRecord] {
        guard !known.moves.isEmpty else { return [] }
        return all.values.compactMap { before in
            guard before.followed != known.listing else { return nil }
            var record = before
            record.follow(known.moves, on: disk)
            guard record != before else { return nil }
            record.followed = known.listing
            return record
        }
    }

    /// The notes that have a record, also one that can't be read
    static func ids(in folder: URL) throws -> [String] {
        do {
            return try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".json") }.compactMap { String($0.dropLast(5)).removingPercentEncoding }
        } catch CocoaError.fileReadNoSuchFile { return [] }
    }

    subscript(id: String) -> VaultRecord? { all[id] }

    /// The note itself, and for a transcript those of the recording's other conversations
    func notes(sharingSpeechWith id: String) -> [VaultRecord] {
        guard let recording = VaultID.conversation(ofTranscript: id)?.recording else { return [all[id]].compactMap { $0 } }
        return all.values.filter { VaultID.conversation(ofTranscript: $0.id)?.recording == recording }
    }

    /// Whether OpenBean took this text out of the destination. The note of another conversation tells about a text that the
    /// destination never had under this id.
    func withholds(_ text: VaultRecord.State, of id: String) -> Bool {
        if let own = all[id], own.known.contains(where: { $0.quotes == text.quotes }) { return own.hasWithheldSpeech(in: text) }
        return notes(sharingSpeechWith: id).contains { $0.hasWithheldSpeech(in: text) }
    }

    /// The notes that are or can be in the folder
    private var present: [String: VaultRecord] { all.filter { !$0.value.texts.isEmpty } }

    /// Empty for a note that is gone, whose first write isn't done or whose record can't be read
    var paths: [String: String] {
        present.mapValues { $0.wasMissing == true ? "" : $0.state?.path ?? "" }.merging(unreadable.map { ($0, "") }) { known, _ in known }
    }

    /// The speech in every note. One that is gone can still be in another file, with anything that it could ever repeat.
    func quotes(using memory: FileMemory) -> [String: [VaultQuote]] {
        var copied = Set(all.values.filter { !$0.copies.isEmpty && SpeechNote($0.id) != nil }.map(\.id)).union(unreadable).union(known.externalIDs)
        let evidence = known.evidenceIdentities.compactMap { memory.earlierEvidence(for: $0) }
        let kinds = Set(evidence.flatMap(\.possibleSpeechKinds))
        copied.formUnion(all.keys.filter { SpeechNote($0).map(kinds.contains) == true })
        for file in evidence { copied.formUnion(file.possibleSpeech.keys.filter { SpeechNote($0) != nil }) }
        return present.mapValues(\.quotes).merging(copied.map { ($0, VaultQuote.any(in: $0)) }) { known, _ in known }
    }

    /// The speech that OpenBean took out of notes, by what it knew when it did
    var withheld: [VaultQuote] { all.values.flatMap(\.withheldQuotes).unique }

    mutating func store(_ record: VaultRecord) throws {
        if record.known.isEmpty, record.copies.isEmpty, record.oldPaths.isEmpty, record.wasStaged != true, !record.hasWithheldSpeech() {
            try FileManager.default.removeItem(at: file(record.id))
            all[record.id] = nil
            saved[record.id] = nil
            return
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let data = try encoder.encode(record)
        try data.write(to: file(record.id), options: .atomic)
        saved[record.id] = data
        all[record.id] = record
        unreadable.remove(record.id)
    }

    private func file(_ id: String) -> URL {
        let safe = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-")
        return folder.appendingPathComponent(id.addingPercentEncoding(withAllowedCharacters: safe)! + ".json")
    }
}
