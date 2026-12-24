// SPDX-License-Identifier: Apache-2.0

import Foundation

/// The recordings and days whose old to-dos and ticks haven't become records yet
enum TodoGaps {
    /// The library, the to-dos folder or the state of the migration can't be read
    case everything
    /// Folders such as `2001` or `days/2026-12-01`
    case folders(Set<String>)

    func contains(_ folder: String) -> Bool {
        switch self {
        case .everything: true
        case let .folders(f): f.contains(folder)
        }
    }
}

/// A to-do as a list shows it: its record, or the copy a summary kept while the record is missing.
public struct ListedTodo: Identifiable, Hashable, Sendable {
    public let id: String
    /// What a tick changes. Nil while nobody knows whether the to-do is done, so that it can't be ticked.
    public let record: Todo?
    public let text: String
    public let owner: String?
    public let mine: Bool?
    /// Where it was said
    public let places: [TodoPlace]

    public init(_ t: Todo, isPaused: Bool = false) {
        id = t.id.rawValue
        record = isPaused ? nil : t
        text = t.text.value
        owner = t.owner
        mine = t.mine
        places = t.mentions.map(\.place)
    }

    init(kept text: String, mine: Bool?, in place: TodoPlace, position: Int) {
        id = "\(place.rawValue)/\(position)"
        record = nil
        self.text = text
        owner = nil
        self.mine = mine
        places = [place]
    }

    /// The text with the owner, when the text doesn't name them
    public var line: String { Todo.line(text, owner: owner) }
    /// The owner, unless the text already names them
    public var unnamedOwner: String? { Todo.unnamedOwner(owner, in: text) }
    public var isDone: Bool { record.map { $0.status != .open } ?? false }
}

public extension [ListedTodo] {
    /// Nil when somebody would have to guess, because a to-do has no record
    var doneCount: Int? { allSatisfy { $0.record != nil } ? filter(\.isDone).count : nil }
}

public extension [Conversation] {
    /// Where the to-dos of these conversations of a recording are, or those of the one with this `uid`. With conversation
    /// summaries each conversation has its own, else the whole recording has them. While a conversation has no summary yet,
    /// both count: without a diary only a private conversation that was summarised anyway has one, and the to-dos of the
    /// others belong to the recording. A short private one never gets a summary, and its to-dos stay with the recording too.
    /// A private one keeps its own list also when no conversation has a summary, because a new one may never come.
    func todoPlaces(of recording: UInt32, only uid: Int? = nil) -> [TodoPlace] {
        func places(_ uids: [Int]) -> [TodoPlace] { uids.map { .conversation(ConversationRef(recording: recording, uid: $0)) } }
        guard contains(where: { $0.summary != nil }) else {
            return places(filter { $0.isPrivate && (uid == nil || $0.uid == uid) }.map(\.uid)) + [.recording(recording)]
        }
        // A day may still name a conversation that a new cut removed
        return places(uid.map { [$0] } ?? map(\.uid))
            + (contains { (uid == nil || $0.uid == uid) && ($0.kind == nil || $0.isPrivate && $0.summary == nil) } ? [.recording(recording)] : [])
    }
}

/// Every list of to-dos on a screen comes from here.
///
/// `kept` returns what the summaries of a recording hold. It is only asked for a recording whose records may be missing.
public extension TodoStore {
    typealias KeptTodos = (conversations: [Conversation], actionItems: [String])
    typealias Kept = (_ recording: UInt32) -> KeptTodos

    /// The to-dos of a recording: the records, then those without one
    func listed(ofRecording id: UInt32, kept: Kept) -> [ListedTodo] {
        todos(ofRecording: id).map { ListedTodo($0) } + withoutRecord(id, kept)
    }

    /// How many of a recording's to-dos aren't done. One without a record counts too. The library's filter asks this
    /// of every recording, so it doesn't put the list in order.
    func openCount(ofRecording id: UInt32, kept: Kept) -> Int {
        mentioned(in: id).filter { $0.status == .open }.count + withoutRecord(id, kept).count
    }

    /// The to-dos of these places, the wearer's own first, at most `cap` of them. With `day`, the list of that day, which
    /// can't be ticked while the day's old ticks aren't in the records.
    func listed(in places: [TodoPlace], day: String? = nil, cap: Int? = nil, kept: Kept) -> [ListedTodo] {
        let isPaused = day.map { gaps.contains("days/\($0)") } ?? false
        var all = todos(in: places).map { ListedTodo($0, isPaused: isPaused) }, seen = Set<UInt32>()
        for id in places.map(\.recording) where seen.insert(id).inserted {
            all += withoutRecord(id, kept).filter { places.contains($0.places[0]) }
        }
        let ordered = all.filter { $0.mine == true } + all.filter { $0.mine != true }
        return cap.map { Array(ordered.prefix($0)) } ?? ordered
    }

    /// What the summaries of a recording list and no record covers
    private func withoutRecord(_ id: UInt32, _ kept: Kept) -> [ListedTodo] {
        let isWaiting = gaps.contains(String(id))
        guard isWaiting || !unreadable.isEmpty else { return [] }
        let kept = kept(id)
        if let last = foundWithoutRecord[id], last.isWaiting == isWaiting, last.kept == kept { return last.rows }
        let records = todos(ofRecording: id)
        func rows(_ list: [(text: String, mine: Bool?)], in place: TodoPlace, reworded: Bool) -> [ListedTodo] {
            // A similar to-do of another conversation doesn't cover this one
            let records = place.conversation == nil ? records : records.filter { $0.mention(in: place) != nil }
            let covered = TodoMigration.sources(of: list.map { ($0.text, $0.mine, records) }, reworded: reworded)
            return list.indices.filter { covered[$0] == nil }
                .map { ListedTodo(kept: list[$0].text, mine: list[$0].mine, in: place, position: $0) }
        }
        var out: [ListedTodo] = []
        for c in kept.conversations {
            guard let s = c.summary else { continue }
            // Once a recording has its records, a later conversation may have reworded one since this summary kept its copy
            out += rows(s.todosWithMine, in: .conversation(ConversationRef(recording: id, uid: c.uid)), reworded: !isWaiting)
        }
        // The recording's own list repeats those of its conversations
        let own = kept.actionItems.filter { text in !out.contains { TextSimilarity.similar($0.text, text) } }
        out += rows(own.map { ($0, nil) }, in: .recording(id), reworded: true)
        foundWithoutRecord[id] = (kept, isWaiting, out)
        return out
    }
}
