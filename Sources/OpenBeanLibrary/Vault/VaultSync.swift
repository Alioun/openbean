// SPDX-License-Identifier: Apache-2.0

import Foundation

/// Does all work in the users' folders on a thread of its own. A slow disk or iCloud keeps only this waiting.
public actor VaultSync {
    private let queue = DispatchSerialQueue(label: "dev.openbean.vault", qos: .utility)
    public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    private let library: URL
    private let gate = VaultGate()
    private var writers: [String: VaultWriter] = [:]
    private var checkedSpeech: (Data?, Set<String>)?
    private let reached: @Sendable (VaultWriter.Moment, _ path: String) throws -> Void

    /// `library` is the folder with OpenBean's recordings.
    public init(library: URL) { self.init(library: library) { _, _ in } }

    /// `reached` is for tests, as in `VaultWriter`.
    init(library: URL, reached: @escaping @Sendable (VaultWriter.Moment, _ path: String) throws -> Void) {
        self.library = library
        self.reached = reached
    }

    /// The library's folder with everything OpenBean remembers about destinations
    static func states(in library: URL) -> URL { library.appendingPathComponent("vaults") }

    /// The ids of every destination the library remembers, also those that are off or that another folder replaced
    static func all(in library: URL) throws -> [String] { try destinationIDs(in: states(in: library)) }

    static func destinationIDs(in folder: URL) throws -> [String] {
        do { return try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { !$0.hasPrefix(".") }.sorted() }
        catch CocoaError.fileReadNoSuchFile { return [] }
    }

    /// Recovers late saves and removes expired files for all saved destinations.
    public func purgeReplacedFiles(at now: Date = .now) {
        for id in (try? Self.all(in: library)) ?? [] { ReplacedFiles(state: state(id)).purge(at: now) }
    }

    /// For the next run. Take it before the first look at the library.
    public nonisolated func pass() -> VaultPass { gate.pass() }

    /// Call this before the library hides something in these recordings: a conversation becomes private, a new cut may move what is
    /// private, or more lines are voice typing. `backlogs` has the work of every destination that is on, by its id. It is saved
    /// first, so that the app can quit at any time.
    ///
    /// From then on no run writes what it read before, and one that is under way throws `VaultPass.Withdrawn`. This waits for the
    /// change of one file at most. Throws when a backlog can't be saved, but does the rest.
    public nonisolated func willHide(_ recordings: Set<UInt32>, in backlogs: inout [String: VaultBacklog]) throws {
        defer { gate.withdraw() }
        guard !recordings.isEmpty else { return }
        var problem: (any Error)?
        for id in backlogs.keys {
            backlogs[id]!.add(.init(recordings: recordings))
            do { try backlogs[id]!.save(id, in: library) } catch { problem = error }
        }
        if let problem { throw problem }
    }

    /// Call this when the user turns a destination off, so that a run writes no more notes there. Runs in other folders throw
    /// `VaultPass.Withdrawn` too, and begin again. This waits for the change of one file at most.
    public nonisolated func withdraw() { gate.withdraw() }

    /// Read this too before the first look at the library. Throws `VaultProblem.lostPrivateTimes` when nobody can tell what was
    /// private in deleted recordings, and then nothing may be written.
    public nonisolated func deletedPrivateTimes() throws -> DeletedPrivateTimes { try .load(in: library) }

    /// Sets up a folder the user picked. Throws a `VaultProblem` when OpenBean can't write there or can't read a note in it, and
    /// changes nothing then. It never changes the folder. Load the destination's backlog afterwards: it says that a run has to look at everything.
    ///
    /// Notes that OpenBean wrote keep their records, also in a copy of a folder or in one that came back from a backup. Otherwise
    /// it would write them twice, and private speech could stay in them.
    public func connect(_ folder: URL, kind: NoteDestination.Kind, names: NoteNames, since: Date,
                        others: [NoteDestination] = []) throws -> NoteDestination {
        try connect(folder, as: nil, kind: kind, names: names, since: since, others: others)
    }

    /// Turns a destination on again after the user turned it off.
    public func reconnect(_ destination: NoteDestination, since: Date, others: [NoteDestination] = []) throws -> NoteDestination {
        var found = destination
        return try connect(Self.resolve(&found), as: found.id, kind: found.kind, names: found.names, since: since, others: others)
    }

    private func connect(_ folder: URL, as known: String?, kind: NoteDestination.Kind, names: NoteNames, since: Date,
                         others: [NoteDestination]) throws -> NoteDestination {
        let vault = VaultFolder(folder, kind)
        try vault.check()
        try Self.requireSeparate(vault, from: others)
        let ids = try Self.all(in: library)
        var sources = try ids.map { (id: $0, records: try VaultRecords(folder: notes($0))) }
        let same = try known ?? earlierID(of: vault, except: Set(others.filter(\.isOn).map(\.id)))
        let paths = try vault.notes(in: NoteNames.root).sorted()
        try vault.requireOnDevice(paths + VaultWriter.ownTemporaries(in: vault, states: ids.map(state)))
        let bookmark = try folder.bookmarkData()
        let listed = try vault.stamps(in: NoteNames.root)
        try vault.requireOnDevice(listed.keys.filter { listed[$0] == .some(nil) })
        let previous = sources
        for index in sources.indices where sources[index].id == same {
            sources[index].records = sources[index].records.following(listed, on: vault.paths)
        }

        let records = sources.map(\.records), local = sources.first { $0.id == same }?.records
        let owners = NoteOwners(records, paths: vault.paths, placesIn: same.map { _ in [local].compactMap { $0 } })
        let finder = NoteFinder(records.flatMap(\.all.values), planned: [:], disk: vault.paths)
        var readings: [String: FileObservation.Reading] = [:]
        for path in listed.keys.sorted() {
            guard let file = try Self.read(path, matching: listed[path] ?? nil, in: vault), let stamp = listed[path] ?? nil else { continue }
            readings[path] = .init(stamp: stamp, evidence: owners.look(at: file, finder.resolver(from: path)))
        }
        let location = Self.states(in: library)
        let observed = try sources.filter { same == nil || $0.id == same }.map { try CopySource($0.records, id: $0.id, in: vault) }
        let (id, picked, candidates, updated, evidence) = try FileMemory.update(in: location) { before, _ in
            var observation = FileObservation(readings, listing: listed, remembering: before, from: previous.first { $0.id == same }?.records,
                                              among: previous.filter { $0.id != same }.map(\.records), copying: observed, in: local, owners: owners, on: vault.paths)
            let (picked, candidates) = Self.classify(&observation, owners, observed, isKnown: same != nil, on: vault.paths)
            let moved = try same ?? movedID(of: picked, sources, except: Set(others.map(\.id)), on: vault.paths)
            let id = moved ?? String(UUID().uuidString.lowercased().prefix(8))
            var destination = try VaultRecords(folder: notes(id))
            var memory = before
            memory.reconnect(id)
            memory.record(observation.evidence, at: id)
            try memory.save(ifChangedFrom: before, in: location)
            try destination.follow(listed, on: vault.paths, observation: observation, externalIDs: candidates)
            if listed.count == readings.count {
                let staged = memory
                try memory.listed(destination.known.evidenceIdentities, at: id, saved: Set(Self.destinationIDs(in: location)))
                try memory.save(ifChangedFrom: staged, in: location)
            }
            return (id, picked, candidates, destination, observation.evidence)
        }
        var destination = updated
        let new = NoteDestination(id: id, kind: kind, bookmark: bookmark, path: vault.root.path, names: names, since: since)
        writers.removeAll()
        let withheld = records.flatMap { $0.all.values.filter { $0.hasWithheldSpeech() }.map(\.id) }
        let identities = Dictionary(listed.compactMap { path, stamp in stamp.map { (vault.paths.key(path), $0.file) } }, uniquingKeysWith: { first, _ in first })
        for note in candidates.union(picked.keys).union(withheld) where !destination.unreadable.contains(note) {
            let found = picked[note] ?? PickedNote()
            let before = destination[note]
            let record = found.record(note, own: before, isKnown: same != nil, records, on: vault.paths) { path in
                identities[vault.paths.key(path)].flatMap { evidence[$0] }?.backups.contains(note) == true
            }
            if record != (before ?? VaultRecord(id: note)), !found.paths.isEmpty || record.removed != nil || record.hasWithheldSpeech() {
                try destination.store(record)
            }
        }
        // Before anybody can count the destination as on, so that a launch right after this one looks at everything.
        var backlog = VaultBacklog.load(id, in: self.library) ?? VaultBacklog()
        backlog.turnOn()
        try backlog.save(id, in: self.library)
        // Last, because a folder without it isn't set up yet.
        try new.bookmark.write(to: Self.bookmark(state(id)), options: .atomic)
        return new
    }

    private func state(_ id: String) -> URL { Self.states(in: library).appendingPathComponent(id) }

    private func notes(_ id: String) -> URL { state(id).appendingPathComponent("notes") }

    /// Remembers in a destination's state which folder it belongs to.
    private static func bookmark(_ state: URL) -> URL { state.appendingPathComponent("folder.bookmark") }

    /// Where the folder of a destination is now. Nil when it is gone or the user never finished picking it.
    private func folder(of id: String) throws -> URL? {
        do { return Self.resolve(try Data(contentsOf: Self.bookmark(state(id))))?.url } catch CocoaError.fileReadNoSuchFile { return nil }
    }

    /// The destination that had this very folder, wherever it is now
    private func earlierID(of vault: VaultFolder, except inUse: Set<String>) throws -> String? {
        try Self.all(in: library).first { id in
            try !inUse.contains(id) && folder(of: id).map { vault.paths.same(VaultFolder($0, vault.kind).root.path, vault.root.path) } == true
        }
    }

    /// The destination whose folder is gone, when this one took its place. Only notes about recordings tell the folders apart.
    private func movedID(of picked: [String: PickedNote], _ sources: [(id: String, records: VaultRecords)],
                         except others: Set<String>, on disk: VaultPaths) throws -> String? {
        let scores = try sources.map { id, records in
            let own = records.all.values.filter { $0.state != nil && VaultID.recording(of: $0.id) != nil }
            let found = own.count { record in
                guard let path = record.state?.path else { return false }
                return picked[record.id]?.file.map { disk.same($0.path, path) } == true
            }
            return (id: id, found: found, missing: own.count - found, isFree: try !others.contains(id) && folder(of: id) == nil)
        }
        let best = scores.filter { $0.found > 0 }.max { ($0.found, -$0.missing, $0.isFree ? 1 : 0, $0.id) < ($1.found, -$1.missing, $1.isFree ? 1 : 0, $1.id) }
        return best?.isFree == true ? best?.id : nil
    }

    private struct PickedNote {
        var file: VaultRecord.State?
        var paths: Set<String> = []
        var sources: [VaultRecord] = []

        func record(_ id: String, own: VaultRecord?, isKnown: Bool,
                    _ library: [VaultRecords], on disk: VaultPaths, blocked: (String) -> Bool) -> VaultRecord {
            var record = own ?? VaultRecord(id: id)

            // A moved destination's state and any unfinished write have to pass the same test as an imported note.
            if !isKnown, record.texts.contains(where: { blocked($0.path) }) { record.step = nil }
            if !isKnown, record.state.map({ blocked($0.path) }) == true { record.state = nil }
            if !isKnown, record.removed.map({ blocked($0.path) }) == true {
                record.withheldSpeech = record.withheldQuotes
                record.removed = nil
            }

            if let file, record.known.isEmpty || !isKnown && record.removed == nil && !record.known.contains(where: { disk.same($0.path, file.path) }) {
                (record.state, record.step) = (file, nil)
            } else if record.known.isEmpty {
                record.removed = sources.compactMap(\.removed).first { !blocked($0.path) }
            }

            let withheld = (record.withheldQuotes + library.flatMap { $0.notes(sharingSpeechWith: id) }.flatMap(\.withheldQuotes)).unique
            if !withheld.isEmpty { record.withheldSpeech = withheld }
            if let state = record.state, record.hasWithheldSpeech(in: state), !library.contains(where: { $0.withholds(state, of: id) }) { record.allow(state) }
            for path in paths {
                if !isKnown, sources.contains(where: { $0.needsPrivacyCheck(at: path, on: disk) }) {
                    record.pendingPrivacy = (record.pendingPrivacy ?? []).union([path])
                }
                record.watch(path, on: disk)
            }
            return record
        }
    }

    /// A known folder follows its records. A new copy uses the roles resolved before it changes any record.
    private static func classify(_ observation: inout FileObservation, _ owners: NoteOwners, _ sources: [CopySource], isKnown: Bool, on disk: VaultPaths)
        -> ([String: PickedNote], Set<String>) {
        let files = NoteCandidate.Files(observation.files.mapValues(VaultFileLook.read))
        var inherited: [String: Set<String>] = [:], originals: [String: [(VaultRecord.State, Bool)]] = [:]
        for (path, reading) in observation.files {
            for note in reading.evidence.inheritedSpeech?.keys.map({ $0 }) ?? [] { inherited[note, default: []].insert(path) }
            if let (original, atPlace) = observation.copied[path],
               !reading.evidence.backups.contains(original.record.noteID) {
                var state = original
                state.record.path = path
                originals[state.record.noteID, default: []].append((state, atPlace))
            }
        }
        let candidates = owners.ids(of: Set(observation.files.values.flatMap(\.evidence.possibleSpeechKinds)))
        let removals = sources.flatMap { $0.records.all.values.filter { $0.removed != nil || $0.step == .remove }.map(\.id) }
        var picked: [String: PickedNote] = [:]
        for note in Set(files.matches.keys).union(removals).union(originals.keys) {
            let paths = files.matches[note] ?? []
            let records = sources.compactMap { $0.settled[note] ?? $0.records[note] }
            var found = PickedNote(paths: paths, sources: records)
            if !isKnown {
                let choices = originals[note] ?? [], atPlace = choices.filter(\.1)
                let eligible = atPlace.isEmpty ? choices : atPlace
                if eligible.count == 1, !atPlace.isEmpty || paths.filter({ files.looks[$0]?.reading?.evidence.backups.contains(note) != true }).count == 1 {
                    found.file = eligible[0].0
                }
                else if eligible.count > 1 {
                    observation.protect(Set(eligible.map(\.0.path)), for: note, in: files, on: disk)
                }
            } else if let record = records.first {
                var copies = paths.filter { NoteCandidate.protects($0, for: record, in: files, on: disk) }
                if let path = sources.first?.settled[note]?.removed?.path {
                    copies.formUnion(paths.union(inherited[note] ?? []).union(record.copies).filter { !disk.same($0, path) })
                }
                observation.protect(copies, for: note, in: files, on: disk)
            }
            picked[note] = found
        }
        return (picked, candidates)
    }

    /// Nil when the file went away.
    private static func read(_ path: String, matching stamp: VaultFolder.FileStamp?, in vault: VaultFolder) throws -> VaultFile? {
        do {
            if let stamp, let file = try vault.file(path, matching: stamp) { return file }
            if try vault.exists(path) { throw VaultProblem.unreadable(path) }
            return nil
        } catch where !(error is VaultProblem) {
            try vault.check()
            throw VaultProblem.unreadable(path)
        }
    }

    /// The notes OpenBean wrote to this destination, by id, with the paths it knows them by. Looks into the library only, so
    /// it also works without the folder.
    public func paths(of destination: String) throws -> [String: String] {
        if let writer = cachedWriter(destination) { return writer.known }
        return try VaultRecords(folder: notes(destination)).paths
    }

    /// The same notes with the speech they repeat
    public func quotes(of destination: String) throws -> [String: [VaultQuote]] {
        if let writer = cachedWriter(destination) { return try writer.quotes }
        return try VaultRecords(folder: notes(destination)).quotes(using: FileMemory.read(in: Self.states(in: library)))
    }

    /// The speech that OpenBean took out of this destination. A copy of a folder brings this along from the folder it came from, where
    /// the label can have been an older one.
    public func withheld(in destination: String) throws -> [VaultQuote] {
        if let writer = cachedWriter(destination) { return writer.withheld }
        return try VaultRecords(folder: notes(destination)).withheld
    }

    /// Checks changed evidence. An empty set for a destination asks for a scan without specific recordings.
    public func speechRechecks(in destinations: Set<String>, recordings: Set<UInt32>) throws -> [String: Set<UInt32>] {
        guard !destinations.isEmpty else { return [:] }
        let saved = try FileMemory.saved(in: Self.states(in: library))
        if let checkedSpeech, checkedSpeech == (saved, destinations) { return [:] }
        let memory = try FileMemory.decode(saved), speech = memory.speechByDigest(in: [])
        var pending: [String: Set<UInt32>] = [:]
        for id in destinations {
            guard let data = try? KnownFiles.saved(in: state(id)), let known = try? JSONDecoder().decode(KnownFiles.self, from: data) else { continue }
            let missing = memory.speechRechecks(in: known, using: speech)
            if !missing.isEmpty { pending[id] = Set(missing.compactMap { $0 }).union(missing.contains(nil) ? recordings : []) }
        }
        checkedSpeech = (saved, destinations)
        return pending
    }

    private func cachedWriter(_ id: String) -> VaultWriter? {
        guard let writer = writers[id], (try? writer.matchesDisk()) == true else {
            writers[id] = nil
            return nil
        }
        return writer
    }

    /// Writes the notes, all in one run, and takes the link to the app out of those in `detaching`. No note that OpenBean wrote here
    /// keeps speech that `privacy` forbids. Returns the destination too, whose folder may have moved.
    ///
    /// `activeDestinations` includes every destination that is on, even if its folder is unavailable. Nil searches every saved
    /// destination for files that no listing has. The user can move one of them into the notes of another at any time, and this
    /// throws `VaultProblem.alreadyUsed` then.
    ///
    /// Throws `VaultPass.Withdrawn` when something became private since the pass was taken. The user's folder is in order then,
    /// and the caller begins again with a new pass and a new look at the library.
    public func sync(_ destination: NoteDestination, during pass: VaultPass, under privacy: VaultPrivacy, detaching: [String] = [],
                     activeDestinations: [NoteDestination]? = nil, notes: @Sendable () -> [VaultNote])
        throws -> (report: VaultReport, destination: NoteDestination) {
        var found = destination
        let root = try Self.resolve(&found)
        let isScoped = root.startAccessingSecurityScopedResource()
        defer { if isScoped { root.stopAccessingSecurityScopedResource() } }
        var folder = VaultFolder(root, destination.kind)
        try folder.check()
        folder.others = try Self.requireSeparate(folder, from: (activeDestinations ?? []).filter { $0.id != destination.id })
        let states = try Self.all(in: library).map(state)
        var writer: VaultWriter
        if let known = cachedWriter(destination.id), known.knows(states),
           folder.paths.same(known.folder.root.path, folder.root.path), known.kind == destination.kind {
            writer = known
        } else {
            writer = try VaultWriter(root: root, kind: destination.kind, state: state(destination.id), others: states)
            writer.reached = reached
        }
        writer.folder = folder
        // The writer's memory may be ahead of its files after an error, so only a run that went through keeps it.
        writers[destination.id] = nil
        let report = try writer.sync(notes(), detaching: detaching, under: privacy, during: pass, activeDestinations: activeDestinations.map { Set($0.map(\.id)) })
        writers[destination.id] = writer
        return (report, found)
    }

    /// Returns where the others are, because the user can move one into this folder while a run is writing.
    @discardableResult
    private static func requireSeparate(_ folder: VaultFolder, from others: [NoteDestination]) throws -> Set<VaultFolder.Place> {
        var places: Set<VaultFolder.Place> = []
        func isInside(_ inner: String, notesOf outer: String) -> Bool {
            (folder.paths.key(inner) + "/").hasPrefix(folder.paths.key(outer + "/" + NoteNames.root) + "/")
        }
        for var other in others where other.isOn {
            _ = try? resolve(&other)
            let root = folder.root.path
            if folder.paths.same(other.path, root) || isInside(root, notesOf: other.path) || isInside(other.path, notesOf: root) {
                throw VaultProblem.alreadyUsed
            }
            if let place = VaultFolder.Place(other.path) { places.insert(place) }
        }
        return places
    }

    /// Finds the folder, also after the user moved or renamed it.
    private static func resolve(_ destination: inout NoteDestination) throws -> URL {
        guard let found = resolve(destination.bookmark) else {
            // An old folder that iCloud removed from the device leaves a placeholder.
            try VaultFolder(URL(fileURLWithPath: destination.path), destination.kind).check()
            throw VaultProblem.missing
        }
        if found.isStale, let new = try? found.url.bookmarkData() { destination.bookmark = new }
        destination.path = VaultFolder(found.url, destination.kind).root.path
        return found.url
    }

    /// Never asks the user and never mounts a disk.
    static func resolve(_ bookmark: Data) -> (url: URL, isStale: Bool)? {
        #if os(macOS)
        let options: URL.BookmarkResolutionOptions = [.withoutUI, .withoutMounting]
        #else
        let options: URL.BookmarkResolutionOptions = .withoutUI
        #endif
        var isStale = false
        return (try? URL(resolvingBookmarkData: bookmark, options: options, bookmarkDataIsStale: &isStale)).map { ($0, isStale) }
    }
}
