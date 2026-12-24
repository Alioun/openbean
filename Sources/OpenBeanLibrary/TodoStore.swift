// SPDX-License-Identifier: Apache-2.0

import Foundation
import Observation

/// Owns every to-do record on disk, one file per to-do: `todos/<id>.json`. Nothing else writes there.
///
/// Deciding is up to `TodoMatching`. This class applies a decision: it writes the files first, then its own copy.
/// It is not thread-safe, so one actor keeps it.
@Observable
public final class TodoStore {
    public enum Failure: Error, Equatable {
        /// The folder exists but can't be listed, so nobody knows which to-dos there are
        case folderUnreadable
        /// The file of this to-do can't be read, so it must not be overwritten
        case unreadable(String)
        case unknown(TodoID)
    }

    static let folderName = "todos"

    public private(set) var todos: [TodoID: Todo] = [:]
    /// Names of the files that exist but can't be read. They stay as they are, and their ids stay taken.
    public private(set) var unreadable: Set<String> = []
    /// False when the folder exists but can't be listed
    public private(set) var isReadable = true
    /// Set by `TodoMigration.run`
    var gaps = TodoGaps.folders([])

    /// Hears which recordings mention the to-dos that are about to change, before anything is saved. The notes of all of them can change:
    /// when a to-do loses its first conversation, it begins in the next one.
    @ObservationIgnored public var willChange: (Set<UInt32>) -> Void = { _ in }

    @ObservationIgnored private let folder: URL
    /// A test sets it, so that the same steps give the same ids
    @ObservationIgnored var randomID: () -> TodoID = { .random() }
    /// Which to-dos each recording mentions
    @ObservationIgnored private var byRecording: [UInt32: Set<TodoID>] = [:]
    /// What `withoutRecord` found for a recording, until its records or its summaries change
    @ObservationIgnored var foundWithoutRecord: [UInt32: (kept: KeptTodos, isWaiting: Bool, rows: [ListedTodo])] = [:]

    /// `library`: the folder that holds the recordings
    public init(library: URL) {
        folder = library.appendingPathComponent(Self.folderName)
        let names: [String]
        do { names = try FileManager.default.contentsOfDirectory(atPath: folder.path) } catch CocoaError.fileReadNoSuchFile { return } catch {
            isReadable = false
            return
        }
        let files = names.filter { $0.hasPrefix("ob-") && $0.hasSuffix(".json") }
        for (name, t) in zip(files, Self.read(files, in: folder)) {
            if let t, Self.isWhole(t, name) {
                todos[t.id] = t
                index(t)
            } else {
                unreadable.insert(name)
            }
        }
    }

    /// Reads four files at a time. Opening thousands of them one by one would hold up the app's launch.
    private static func read(_ files: [String], in folder: URL) -> [Todo?] {
        let width = 4
        var found = [Todo?](repeating: nil, count: files.count)
        found.withUnsafeMutableBufferPointer { found in
            DispatchQueue.concurrentPerform(iterations: width) { part in
                for i in stride(from: part, to: files.count, by: width) {
                    found[i] = (try? Data(contentsOf: folder.appendingPathComponent(files[i])))
                        .flatMap { try? JSONDecoder().decode(Todo.self, from: $0) }
                }
            }
        }
        return found
    }

    private static func isWhole(_ t: Todo, _ file: String) -> Bool { !t.history.isEmpty && fileName(t.id) == file }

    /// Reads the files again that couldn't be read. Throws for one whose content still can't be reached. One with broken
    /// content stays in `unreadable`, and no other reader understands it either.
    private func readAgain() throws {
        guard isReadable else { throw Failure.folderUnreadable }
        for name in unreadable.sorted() {
            let data: Data
            do { data = try Data(contentsOf: folder.appendingPathComponent(name)) } catch CocoaError.fileReadNoSuchFile {
                unreadable.remove(name)
                continue
            } catch { throw Failure.unreadable(name) }
            guard let t = try? JSONDecoder().decode(Todo.self, from: data), Self.isWhole(t, name) else { continue }
            unreadable.remove(name)
            todos[t.id] = t
            index(t)
        }
    }

    private static func fileName(_ id: TodoID) -> String { "\(id).json" }

    // MARK: Reading

    /// The to-dos of these places, in the places' order. A to-do several of them mention comes once.
    public func todos(in places: [TodoPlace]) -> [Todo] {
        var seen = Set<TodoID>()
        return places.flatMap { place in
            mentioned(in: place.recording).filter { $0.mention(in: place) != nil }
                .sorted { position($0, place) < position($1, place) }
        }.filter { seen.insert($0.id).inserted }
    }

    /// Everything a recording mentions: its conversations' to-dos in order, then those only its own summary lists.
    public func todos(ofRecording id: UInt32) -> [Todo] {
        let places = mentioned(in: id).flatMap { $0.mentions.filter { $0.place.recording == id } }
        let conversations = Dictionary(places.filter { $0.place.conversation != nil }.map { ($0.place, $0.at) },
                                       uniquingKeysWith: { a, _ in a })
        return todos(in: conversations.sorted { ($0.value, $0.key.rawValue) < ($1.value, $1.key.rawValue) }.map(\.key) + [.recording(id)])
    }

    func mentioned(in recording: UInt32) -> [Todo] {
        // `todos` is read even when the recording has none, so that a view notices its first one
        let all = todos
        return (byRecording[recording] ?? []).compactMap { all[$0] }
    }

    private func position(_ t: Todo, _ place: TodoPlace) -> (Int, String) { (t.mention(in: place)?.position ?? 0, t.id.rawValue) }

    /// The to-dos to offer a summary of `source`, as `TodoMatching.candidates` picks them.
    ///
    /// Every to-do that reaches a model passes through here. A to-do that any private conversation lists stays away from a
    /// model outside the device. It also stays out of the summary of every other conversation, on any model, because the
    /// summary can repeat it and the user can make that conversation public later. Only a private conversation (`isPrivate`)
    /// that is the only private part of its recording gets its own.
    public func candidates(for source: TodoMatching.Source, isPrivate: Bool, gate: ModelGate) -> [Todo] {
        let found = TodoMatching.candidates(for: source, in: todos.values)
        return withoutPrivate(found, of: isPrivate && !gate.sendsTextOffDevice ? source.place : nil)
    }

    /// `todos(in:)` without those that a reader behind `gate` may not see
    public func todos(in places: [TodoPlace], gate: ModelGate) -> [Todo] { admitted(todos(in: places), gate) }

    private func admitted(_ records: [Todo], _ gate: ModelGate) -> [Todo] {
        gate.sendsTextOffDevice ? withoutPrivate(records) : records
    }

    /// `seen`: labels that the reader already goes by. A to-do that is private by those is left out too.
    /// `own`: a private conversation that may read its own to-dos while its recording has no other private part.
    func withoutPrivate(_ records: [Todo], of own: TodoPlace? = nil, seen: @escaping (UInt32) -> ConversationFile? = { _ in nil }) -> [Todo] {
        var labels = Labels(library: folder.deletingLastPathComponent(), seen: seen)
        return records.filter { !labels.isPrivate($0, apartFrom: own) }
    }

    /// `todos(ofRecording:)` without those that a reader behind `gate` may not see
    public func todos(ofRecording id: UInt32, gate: ModelGate) -> [Todo] { admitted(todos(ofRecording: id), gate) }

    /// A conversation's summary as a model may read it.
    ///
    /// It gets the lines of the records that no private conversation lists, also for a local model, because what the model
    /// writes from it counts as public. On the device, a private conversation's summary also gets its own if no other
    /// part of its recording is private, because the user can make it public while others stay private. The lines that the
    /// summary saved don't count. Nobody can tell where their words came from, so a to-do without a record is left out.
    public func summary(_ s: ConversationSummary, of ref: ConversationRef, gate: ModelGate) -> ConversationSummary {
        let place = TodoPlace.conversation(ref)
        var labels = Labels(library: folder.deletingLastPathComponent())
        let readsOwn = !gate.sendsTextOffDevice && labels.isPrivate(place)
        var s = s
        s.list(withoutPrivate(todos(in: [place]), of: readsOwn ? place : nil))
        return s
    }

    /// Reads the labels of the conversations that to-dos point at, each recording once. Nobody can tell what the conversations
    /// of a recording were once its transcript is gone, so they count as private.
    struct Labels {
        let library: URL
        /// Labels to go by as well as the ones on disk
        let seen: (UInt32) -> ConversationFile?
        private var files: [UInt32: [ConversationFile]] = [:]

        init(library: URL, seen: @escaping (UInt32) -> ConversationFile? = { _ in nil }) {
            self.library = library
            self.seen = seen
        }

        mutating func isPrivate(_ t: Todo, apartFrom own: TodoPlace? = nil) -> Bool {
            if comesFromPrivate(t, apartFrom: own) { return true }
            // The app may have changed the record and then the labels since `t` was read: it wrote a new summary, or it deleted a
            // returned recording. It saves the record first, so the one on disk knows. One that is gone counts as private, and so do words it no longer has.
            let url = library.appendingPathComponent("\(TodoStore.folderName)/\(TodoStore.fileName(t.id))")
            guard let d = try? Data(contentsOf: url), let saved = try? JSONDecoder().decode(Todo.self, from: d),
                  (saved.text, saved.mine, saved.owner, saved.due) == (t.text, t.mine, t.owner, t.due) else { return true }
            return comesFromPrivate(saved, apartFrom: own)
        }

        private mutating func comesFromPrivate(_ t: Todo, apartFrom own: TodoPlace?) -> Bool {
            t.fromPrivate == true || t.wordPlaces.contains { isPrivateSource($0, of: t) && !isOnly(own, at: $0) }
        }

        /// Whether `t` can have its words from this place only if `own` said them or they are public. The times of the words can't
        /// tell that when the recording has another private part: a new transcript moves words and cuts them differently.
        private mutating func isOnly(_ own: TodoPlace?, at place: TodoPlace) -> Bool {
            guard let own, let uid = own.conversation?.uid, place == own || place == .recording(own.recording) else { return false }
            return known(own.recording).allSatisfy { $0.isOnlyPrivate(uid: uid) }
        }

        /// Whether the words that `t` has from this place were private there. A recording that may return counts only once it
        /// was transcribed again.
        mutating func isPrivateSource(_ place: TodoPlace, of t: Todo) -> Bool {
            (t.knownPlaces.contains(place) || isHere(place.recording)) && isPrivate(place)
        }

        /// It was transcribed again. The app cuts and labels it also when the transcript couldn't be saved. The times
        /// that a deleted copy leaves behind are no cut.
        private func isHere(_ recording: UInt32) -> Bool {
            let folder = library.appendingPathComponent("\(recording)")
            if FileManager.default.fileExists(atPath: folder.appendingPathComponent("transcript.json").path) { return true }
            let labels = folder.appendingPathComponent("segments.json")
            guard FileManager.default.fileExists(atPath: labels.path) else { return false }
            return ConversationFile.read(labels)?.hasCut ?? true
        }

        mutating func isPrivate(_ place: TodoPlace) -> Bool {
            known(place.recording).contains { Self.isPrivate(place, in: $0) }
        }

        private mutating func known(_ id: UInt32) -> [ConversationFile] {
            if files[id] == nil {
                let folder = library.appendingPathComponent("\(id)")
                let labels = ConversationFile.load(folder.appendingPathComponent("segments.json"))
                // Looked at after the labels: the app may delete the recording meanwhile, and it deletes the labels last
                let hasTranscript = FileManager.default.fileExists(atPath: folder.appendingPathComponent("transcript.json").path)
                // What a deletion or an upload before the first transcript leaves behind names no conversation
                let known = labels.flatMap { $0.hasCut || $0.holdsPrivate ? $0 : nil }
                files[id] = [known ?? (hasTranscript ? nil : .damaged(.broken)), seen(id)].compactMap { $0 }
            }
            return files[id] ?? []
        }

        private static func isPrivate(_ place: TodoPlace, in file: ConversationFile) -> Bool {
            guard file.holdsPrivate else { return false }
            guard let c = place.conversation.flatMap({ ref in file.segments.first { $0.uid == ref.uid } }) else { return true }
            // Without a summary since the last cut, its to-dos come from an earlier one that may have covered a private part
            return c.isPrivate || c.kind == nil
        }
    }

    // MARK: Changing

    /// A new summary listed these to-dos.
    public func reconcile(_ reports: [TodoReport], from source: TodoMatching.Source, now: Date = Date()) throws {
        var source = source, labels = Labels(library: folder.deletingLastPathComponent())
        source.sharedWithPrivate = Set(TodoMatching.inReach(of: reports, from: source, todos: todos).filter { t in
            t.wordPlaces.contains { $0.recording != source.place.recording && labels.isPrivateSource($0, of: t) }
        }.map(\.id))
        try apply(TodoMatching.reconcile(reports, from: source, todos: todos, now: now, newID: idGenerator()))
    }

    public func setStatus(_ id: TodoID, _ status: TodoStatus, at: Date = Date(), by: String) throws {
        guard var t = todos[id] else { throw Failure.unknown(id) }
        t.setStatus(status, at: at, by: by)
        if t != todos[id] { try apply(TodoChange(saved: [t])) }
    }

    public func dropLostConversations(of recording: UInt32, in file: ConversationFile) throws {
        try apply(TodoMatching.dropLostConversations(of: recording, in: file, todos: mentioned(in: recording)))
    }

    /// The user is about to delete a recording. Nobody can read its labels afterwards, so its to-dos remember now whether it
    /// said them in private. Must run before any of its files goes, because a reader may look in between. When it throws, the
    /// recording must stay: a private to-do that nobody could read or save would turn public. Nothing else stops a deletion,
    /// which may be how the user frees a full disk.
    public func willDelete(_ recording: UInt32) throws {
        try readAgain()
        try? finishDeletions()
        var labels = Labels(library: folder.deletingLastPathComponent()), newlyPrivate = TodoChange(), others = TodoChange()
        for var t in todos.values {
            let places = t.wordPlaces.filter { $0.recording == recording }
            guard !places.isEmpty else { continue }
            let wasPrivate = t.fromPrivate == true
            if places.contains(where: { labels.isPrivateSource($0, of: t) }) { t.fromPrivate = true }
            t.deleting = Set(t.deleting ?? []).union([recording]).sorted()
            if t == todos[t.id] { continue }
            if t.fromPrivate == true, !wasPrivate { newlyPrivate.saved.append(t) } else { others.saved.append(t) }
        }
        try apply(newlyPrivate)
        try? apply(others)
    }

    /// Does what is left of the deletions that stopped after the files were gone. `willDelete` has judged their labels, and
    /// what stays of a recording can't tell its public to-dos from the private ones.
    public func finishDeletions() throws {
        for recording in Set(todos.values.flatMap { $0.deleting ?? [] }).sorted() where isGone(recording) {
            try forget(recording, canReturn: true)
        }
    }

    /// Whether `ConversationFile.removeRecording` got to its end
    private func isGone(_ recording: UInt32) -> Bool {
        let folder = folder.deletingLastPathComponent().appendingPathComponent("\(recording)")
        let names: [String]
        do { names = try FileManager.default.contentsOfDirectory(atPath: folder.path) } catch CocoaError.fileReadNoSuchFile { return true } catch {
            return false
        }
        guard names.allSatisfy({ $0 == "segments.json" || $0 == "note.json" || $0.hasPrefix(".") }) else { return false }
        return ConversationFile.load(folder.appendingPathComponent("segments.json"))?.segments.isEmpty ?? true
    }

    /// The user deleted a recording, after `willDelete`. `canReturn`: it is still on the recorder.
    public func forget(_ recording: UInt32, canReturn: Bool = false) throws {
        try apply(TodoMatching.forget(recording, canReturn: canReturn, todos: todos.values))
    }

    func apply(_ change: TodoChange) throws {
        guard change != TodoChange() else { return }
        guard isReadable else { throw Failure.folderUnreadable }
        for t in change.saved where unreadable.contains(Self.fileName(t.id)) { throw Failure.unreadable(Self.fileName(t.id)) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let old = (change.saved.map(\.id) + change.removed).compactMap { todos[$0] }, new = change.saved.filter { todos[$0.id] != nil }
        if !old.isEmpty { willChange(Set((old + new).flatMap(\.mentions).map(\.place.recording))) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        for t in change.saved {
            try encoder.encode(t).write(to: folder.appendingPathComponent(Self.fileName(t.id)), options: .atomic)
            unindex(t.id)
            todos[t.id] = t
            index(t)
        }
        for id in change.removed where todos[id] != nil {
            do { try FileManager.default.removeItem(at: folder.appendingPathComponent(Self.fileName(id))) } catch CocoaError.fileNoSuchFile {}
            unindex(id)
            todos[id] = nil
        }
    }

    /// Ids that neither a record, an unreadable file nor an earlier call has taken
    func idGenerator() -> () -> TodoID {
        var taken = Set(todos.keys.map(Self.fileName)).union(unreadable)
        let randomID = randomID
        return {
            while true {
                let id = randomID()
                if taken.insert(Self.fileName(id)).inserted { return id }
            }
        }
    }

    private func index(_ t: Todo) {
        for m in t.mentions {
            byRecording[m.place.recording, default: []].insert(t.id)
            foundWithoutRecord[m.place.recording] = nil
        }
    }

    private func unindex(_ id: TodoID) {
        for m in todos[id]?.mentions ?? [] {
            byRecording[m.place.recording]?.remove(id)
            foundWithoutRecord[m.place.recording] = nil
        }
    }
}
