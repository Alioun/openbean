// SPDX-License-Identifier: Apache-2.0

import Foundation

/// One to-do as a summary reports it.
public struct TodoReport: Hashable, Sendable {
    /// The open to-do the summary says was mentioned again
    public var id: TodoID?
    public var text: String
    public var mine: Bool?
    public var owner: String?
    public var due: CalendarDay?

    public init(id: TodoID? = nil, text: String, mine: Bool? = nil, owner: String? = nil, due: CalendarDay? = nil) {
        self.id = id
        self.text = text
        self.mine = mine
        self.owner = owner
        self.due = due
    }
}

/// The records a decision writes and removes.
public struct TodoChange: Equatable, Sendable {
    public var saved: [Todo] = []
    public var removed: [TodoID] = []

    public init(saved: [Todo] = [], removed: [TodoID] = []) {
        self.saved = saved
        self.removed = removed
    }
}

/// Decides which record a reported to-do belongs to. Nothing here reads or writes files.
public enum TodoMatching {
    /// An open to-do is matched for this long after its last mention. Later it stays open, and a new mention starts a new record.
    private static let window: TimeInterval = 14 * 86_400

    /// The place whose summary is being written, and when it was recorded.
    public struct Source: Sendable {
        public var place: TodoPlace
        public var at: Date
        /// The `uid`s the recording's conversations have now. A to-do of a conversation that is gone may turn up in this one.
        public var conversations: Set<Int>

        public init(place: TodoPlace, at: Date, conversations: Set<Int>) {
            self.place = place
            self.at = at
            self.conversations = conversations
        }

        /// The to-do comes from an earlier summary of the same words
        func owns(_ todo: Todo) -> Bool {
            todo.mentions.contains { m in
                if m.place == place { return true }
                guard m.place.recording == place.recording else { return false }
                switch (place, m.place) {
                case (.recording, _), (_, .recording): return true
                case let (_, .conversation(ref)): return !conversations.contains(ref.uid)
                }
            }
        }
    }

    /// The to-dos a summary may point to: its own earlier ones with any status, then the open ones other places mentioned
    /// lately. Each group starts with the newest, so a caller short of room drops from the end.
    ///
    /// Every to-do that reaches a model passes through here. The rule that keeps private to-dos away from cloud models
    /// (rule 4 of the note sync spec) belongs in this function.
    public static func candidates(for source: Source, in todos: some Sequence<Todo>) -> [Todo] {
        var own: [Todo] = [], recent: [(todo: Todo, last: Date)] = []
        for t in todos {
            if source.owns(t) {
                own.append(t)
            } else if t.status == .open,
                      let last = t.mentions.map(\.at).filter({ $0 <= source.at && $0 >= source.at - window }).max() {
                recent.append((t, last))
            }
        }
        own.sort { a, b in
            let x = a.mention(in: source.place)?.position ?? .max, y = b.mention(in: source.place)?.position ?? .max
            return (x, a.id.rawValue) < (y, b.id.rawValue)
        }
        recent.sort { ($0.last, $0.todo.id.rawValue) > ($1.last, $1.todo.id.rawValue) }
        return own + recent.map(\.todo)
    }

    /// Turns a summary's to-dos into records.
    ///
    /// - A report belongs to the record whose id it returns. Otherwise it belongs to a record from an earlier summary of the
    ///   same place with the same or similar text, or to a recent open one elsewhere with the same text. Otherwise it is new.
    /// - A new summary rewords only a to-do that began in this place and that nobody has touched.
    /// - An earlier to-do of this place that the summary no longer reports loses its mention here, and goes away when no
    ///   other place mentions it. One that is ticked, edited or in a task app stays, after the reported ones.
    public static func reconcile(_ reports: [TodoReport], from source: Source, todos: [TodoID: Todo], now: Date,
                                 newID: () -> TodoID) -> TodoChange {
        let candidates = candidates(for: source, in: todos.values)
        let own = candidates.filter(source.owns), elsewhere = candidates.filter { !source.owns($0) }
        var found: [Int: Todo] = [:], used = Set<TodoID>()
        func match(_ pick: (TodoReport) -> Todo?) {
            for (i, r) in reports.enumerated() where found[i] == nil {
                guard let t = pick(r), used.insert(t.id).inserted else { continue }
                found[i] = t
            }
        }
        func free(_ list: [Todo], _ same: (Todo) -> Bool) -> Todo? { list.first { !used.contains($0.id) && same($0) } }
        func isSame(_ t: Todo, _ r: TodoReport) -> Bool { TextSimilarity.normalized(t.text.value) == TextSimilarity.normalized(r.text) }
        match { r in r.id.flatMap { todos[$0] } }
        match { r in free(own) { isSame($0, r) } }
        match { r in free(own) { TextSimilarity.similar($0.text.value, r.text) } }
        match { r in free(elsewhere) { isSame($0, r) } }

        var change = TodoChange()
        for (i, r) in reports.enumerated() {
            let mention = TodoMention(place: source.place, at: source.at, position: i)
            if var t = found[i] {
                update(&t, from: r, source: source, now: now)
                t.add(mention)
                if t != todos[t.id] { change.saved.append(t) }
            } else {
                change.saved.append(Todo(id: newID(), r, at: mention))
            }
        }
        var kept = reports.count
        for old in own where !used.contains(old.id) && old.mention(in: source.place) != nil {
            var t = old
            if t.isTouched {
                t.add(TodoMention(place: source.place, at: source.at, position: kept))
                kept += 1
                if t != old { change.saved.append(t) }
            } else {
                t.removeMentions { $0 == source.place }
                if t.mentions.isEmpty { change.removed.append(t.id) } else { change.saved.append(t) }
            }
        }
        return change
    }

    private static func update(_ t: inout Todo, from r: TodoReport, source: Source, now: Date) {
        let began = t.origin == .said(source.place)
        if began, !t.isTouched {
            if t.text.value != r.text { t.text = Stamped(r.text, at: now, by: Todo.summary) }
            t.mine = r.mine
            t.owner = r.owner
        } else {
            t.mine = t.mine ?? r.mine
            t.owner = t.owner ?? r.owner
        }
        // The day said last counts, unless the user set one
        let isLatest = t.mentions.allSatisfy { $0.place == source.place || $0.at <= source.at }
        if t.due.by == Todo.summary, isLatest, r.due != t.due.value, r.due != nil || began {
            t.due = Stamped(r.due, at: now, by: Todo.summary)
        }
    }

    /// After a new cut some conversations of a recording are gone, and their words are in other ones. Once those have their
    /// summaries, a to-do that only the lost conversations list has no words behind it any more. It goes away unless the
    /// user touched it.
    static func dropLostConversations(of recording: UInt32, conversations: Set<Int>, todos: some Sequence<Todo>) -> TodoChange {
        var change = TodoChange()
        for old in todos {
            func isLost(_ p: TodoPlace) -> Bool {
                p.recording == recording && p.conversation.map { !conversations.contains($0.uid) } ?? false
            }
            guard old.mentions.contains(where: { isLost($0.place) }) else { continue }
            var t = old
            t.removeMentions(where: isLost)
            if !t.mentions.isEmpty { change.saved.append(t) } else if !old.isTouched { change.removed.append(old.id) }
        }
        return change
    }

    /// The user deleted a recording: its to-dos go with it, except those another recording mentions or a task app holds.
    static func forget(_ recording: UInt32, todos: some Sequence<Todo>) -> TodoChange {
        var change = TodoChange()
        for old in todos where old.mentions.contains(where: { $0.place.recording == recording }) {
            var t = old
            t.removeMentions { $0.recording == recording }
            if t.mentions.isEmpty, (t.apps ?? [:]).isEmpty { change.removed.append(t.id) } else { change.saved.append(t) }
        }
        return change
    }
}
