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
    private(set) var isReadable = true
    /// Set by `TodoMigration.run`
    var gaps = TodoGaps.folders([])

    @ObservationIgnored private let folder: URL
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
            if let t, !t.history.isEmpty, Self.fileName(t.id) == name {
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
    /// Every to-do that reaches a model passes through here. The rule that keeps private to-dos away from cloud models
    /// (rule 4 of the note sync spec) belongs in this function.
    public func candidates(for source: TodoMatching.Source) -> [Todo] {
        TodoMatching.candidates(for: source, in: todos.values)
    }

    // MARK: Changing

    /// A new summary listed these to-dos.
    public func reconcile(_ reports: [TodoReport], from source: TodoMatching.Source, now: Date = Date()) throws {
        try apply(TodoMatching.reconcile(reports, from: source, todos: todos, now: now, newID: idGenerator()))
    }

    public func setStatus(_ id: TodoID, _ status: TodoStatus, at: Date = Date(), by: String) throws {
        guard var t = todos[id] else { throw Failure.unknown(id) }
        t.setStatus(status, at: at, by: by)
        if t != todos[id] { try apply(TodoChange(saved: [t])) }
    }

    public func dropLostConversations(of recording: UInt32, conversations: Set<Int>) throws {
        try apply(TodoMatching.dropLostConversations(of: recording, conversations: conversations, todos: mentioned(in: recording)))
    }

    public func forget(_ recording: UInt32) throws {
        try apply(TodoMatching.forget(recording, todos: mentioned(in: recording)))
    }

    func apply(_ change: TodoChange) throws {
        guard change != TodoChange() else { return }
        guard isReadable else { throw Failure.folderUnreadable }
        for t in change.saved where unreadable.contains(Self.fileName(t.id)) { throw Failure.unreadable(Self.fileName(t.id)) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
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
        return {
            while true {
                let id = TodoID.random()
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
