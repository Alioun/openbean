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

    /// The wearer's to-do and Alex's are two, however alike their words are. Someone the summary couldn't name may be anyone.
    public func isAnotherPersons(than other: TodoReport) -> Bool { TodoMatching.areDifferentPeople((mine, owner), (other.mine, other.owner)) }
}

/// The records a decision writes and removes.
struct TodoChange: Equatable {
    var saved: [Todo] = []
    var removed: [TodoID] = []
}

/// Decides which record a reported to-do belongs to. Nothing here reads or writes files.
public enum TodoMatching {
    /// An open to-do is matched for this long after its last mention. Later it stays open, and a new mention starts a new record.
    private static let window: TimeInterval = 14 * 86_400

    static func areDifferentPeople(_ a: (mine: Bool?, owner: String?), _ b: (mine: Bool?, owner: String?)) -> Bool {
        func name(_ owner: String?) -> String? { owner.map(TextSimilarity.normalized).flatMap { $0.isEmpty ? nil : $0 } }
        switch (a.mine == true, b.mine == true) {
        case (true, true): return false
        case (true, false): return name(b.owner) != nil
        case (false, true): return name(a.owner) != nil
        case (false, false): return name(a.owner).flatMap { x in name(b.owner).map { $0 != x } } ?? false
        }
    }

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

    /// The to-dos a summary may point to: its own earlier ones with any status, then the ones other places mentioned in the
    /// two weeks before it, and up to `later` seconds after it. Those are open, or come from the same recording, whose words
    /// were all said before anything was ticked. Each group starts with the newest, so a caller short of room drops from the end.
    static func candidates(for source: Source, in todos: some Sequence<Todo>, later: TimeInterval = 0) -> [Todo] {
        var own: [Todo] = [], near: [(todo: Todo, distance: TimeInterval)] = []
        for t in todos {
            if source.owns(t) {
                own.append(t)
            } else if t.status == .open || t.mentions.contains(where: { $0.place.recording == source.place.recording }),
                      let distance = t.mentions.map(\.at).filter({ $0 >= source.at - window && $0 <= source.at + later })
                        .map({ abs($0.timeIntervalSince(source.at)) }).min() {
                near.append((t, distance))
            }
        }
        own.sort { a, b in
            let x = a.mention(in: source.place)?.position ?? .max, y = b.mention(in: source.place)?.position ?? .max
            return (x, a.id.rawValue) < (y, b.id.rawValue)
        }
        near.sort { ($0.distance, $0.todo.id.rawValue) < ($1.distance, $1.todo.id.rawValue) }
        return own + near.map(\.todo)
    }

    /// Turns a summary's to-dos into records.
    ///
    /// - A report belongs to the record whose id it returns. Otherwise it belongs to a record from an earlier summary of the
    ///   same place with the same or similar text, or to one mentioned elsewhere with the same text. Otherwise it is new.
    /// - Recordings arrive in any order, so a mention elsewhere may also be later than this one.
    /// - Two people's to-dos stay two. Only an id from the same place outweighs that, because then the summary corrected it.
    /// - A new summary rewords only a to-do that began in this place and that nobody has touched.
    /// - An earlier to-do of this place that the summary no longer reports loses its mention here, and goes away when no
    ///   other place mentions it. One that is ticked, edited or in a task app stays, after the reported ones.
    static func reconcile(_ reports: [TodoReport], from source: Source, todos: [TodoID: Todo], now: Date,
                          newID: () -> TodoID) -> TodoChange {
        let candidates = candidates(for: source, in: todos.values, later: window)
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
        func fits(_ t: Todo, _ r: TodoReport) -> Bool { !areDifferentPeople((t.mine, t.owner), (r.mine, r.owner)) }
        match { r in r.id.flatMap { todos[$0] }.flatMap { source.owns($0) || fits($0, r) ? $0 : nil } }
        match { r in free(own) { isSame($0, r) && fits($0, r) } }
        match { r in free(own) { TextSimilarity.similar($0.text.value, r.text) && fits($0, r) } }
        match { r in free(elsewhere) { isSame($0, r) && fits($0, r) && ($0.mine == nil || r.mine == nil || $0.mine == r.mine) } }

        var change = TodoChange()
        for (i, r) in reports.enumerated() {
            let mention = TodoMention(place: source.place, at: source.at, position: i)
            if var t = found[i] {
                let isElsewhere = !source.owns(t), isRepeated = t.mention(in: source.place) != nil
                update(&t, from: r, source: source, now: now)
                t.add(mention)
                // What the new summary doesn't say comes from this place's earlier one
                if isRepeated, (t.text.value, t.owner, t.due.value) != (r.text, r.owner, r.due) { t.remember(source.place.recording) }
                if isElsewhere, case let .said(place) = t.origin, let began = t.mention(in: place), source.at < began.at {
                    t.origin = .said(source.place)
                }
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
                t.remember(source.place.recording)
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
        } else if t.mine != true, t.owner == nil {
            t.mine = r.mine ?? t.mine
            t.owner = r.owner
        }
        // The day said last counts, unless the user set one
        let isLatest = t.due.value == nil || t.mentions.allSatisfy { $0.place == source.place || $0.at <= source.at }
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
    ///
    /// When the recording can come back from the recorder, a to-do that stays remembers that recording.
    static func forget(_ recording: UInt32, canReturn: Bool = false, todos: some Sequence<Todo>) -> TodoChange {
        var change = TodoChange()
        for old in todos where old.wordPlaces.contains(where: { $0.recording == recording }) {
            var t = old
            t.removeMentions { $0.recording == recording }
            t.formerly?.removeAll { $0 == recording }
            t.deleting?.removeAll { $0 == recording }
            if t.deleting?.isEmpty == true { t.deleting = nil }
            let returning = (t.mayReturn ?? []).filter { $0 != recording } + (canReturn ? [recording] : [])
            t.mayReturn = returning.isEmpty ? nil : returning.sorted()
            if t.mentions.isEmpty, (t.apps ?? [:]).isEmpty { change.removed.append(t.id) } else { change.saved.append(t) }
        }
        return change
    }
}
