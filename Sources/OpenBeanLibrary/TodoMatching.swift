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
        /// The `uid`s the recording's conversations have now, also private ones that the transcript has lost. A to-do of a conversation
        /// that is gone may turn up in this one.
        public var conversations: Set<Int>
        /// The summary knows private words
        var isPrivate = false
        /// The private conversations of the recording whose words the summary doesn't know, also those the transcript has lost
        var unseen: Set<Int> = []
        /// Those of the to-dos in `inReach` that a private conversation of another recording lists. `TodoStore` knows them.
        var sharedWithPrivate: Set<TodoID> = []
        /// The times whose words it knows. Nil means every time of the recording, or that nobody can tell.
        var words: [ClosedRange<Double>]?
        /// The conversations whose words it lacks and whose to-dos no summary of their own lists. A short one never gets a summary.
        var owed: [Conversation] = []
        /// The summary of a recording doesn't know everything that was said there
        var isPartial: Bool?
        /// The transcript all these times are from
        var transcript: String?

        /// The summary of a conversation. `file`: the recording's conversations now. The user may have changed the label since the
        /// summary began, so only the conversation in there counts. `isWritten`: false when the conversation got no summary,
        /// because it is too short for one.
        public init(_ started: Conversation, of recording: UInt32, in file: ConversationFile, isWritten: Bool = true) {
            let c = file.segments.first { $0.uid == started.uid } ?? started
            self.init(place: .conversation(ConversationRef(recording: recording, uid: c.uid)), at: c.wallStart,
                      conversations: Set((file.segments + file.unheard).map(\.uid)))
            isPrivate = c.isPrivate
            unseen = Set((file.segments.filter(\.isPrivate) + file.unheard).map(\.uid)).subtracting([c.uid])
            (words, transcript) = ([c.span], file.timesID)
            owed = file.privateWithoutSummary(now: c.uid, isWritten)
        }

        /// The summary of a recording.
        ///
        /// - `leftOut`: the times it is known to lack. They count also when the user has made them public since.
        /// - `mayLack`: the times whose words its writer, an agent, may not have got.
        /// - `knowsRest`: its writer got the words of all other times. An agent may not have read everything.
        public init(recording: UInt32, at: Date, in file: ConversationFile?, leftOut: [ClosedRange<Double>]?,
                    mayLack: [ClosedRange<Double>]? = nil, knowsRest: Bool) {
            let live = file?.segments ?? []
            self.init(place: .recording(recording), at: at, conversations: Set((live + (file?.unheard ?? [])).map(\.uid)))
            isPrivate = file?.isFreeOfPrivate(leavingOut: leftOut) == false
            guard let file, leftOut != nil || !knowsRest else { return }
            func isMissing(_ c: Conversation) -> Bool { c.sharesTime(with: leftOut) || c.sharesTime(with: mayLack) || c.isPrivate && !knowsRest }
            transcript = file.timesID
            unseen = Set((live.filter { $0.isPrivate && isMissing($0) } + file.unheard).map(\.uid))
            if leftOut?.isEmpty == false || !file.unheard.isEmpty || live.contains(where: isMissing) { isPartial = true }
            if let leftOut, !live.isEmpty { words = live.flatMap { ConversationMatching.uncovered($0.span, by: leftOut) } }
            owed = live.filter { $0.summary == nil && isMissing($0) } + file.unheardWithoutSummary
        }

        /// The summary may lack the to-do only because it doesn't know the words it came from. Another conversation that lists it
        /// may have it from those words too, as long as its summary is older than the cut.
        fileprivate func mayLack(_ t: Todo) -> Bool {
            t.mentions.contains { $0.place.recording == place.recording && $0.mayComeFrom(owed.map(\.span), in: transcript) }
        }

        /// The to-do without this place's mention. A missing conversation the mention may come from has to list the to-do itself, and
        /// then takes over the mention's times. Nil when one doesn't, because the to-do would lose its last trace of those words.
        fileprivate func handingOver(_ mention: TodoMention, of t: Todo) -> Todo? {
            var t = t
            t.removeMentions { $0 == mention.place }
            for c in owed where mention.mayComeFrom([c.span], in: transcript) {
                let place = TodoPlace.conversation(ConversationRef(recording: place.recording, uid: c.uid))
                guard var heir = t.mention(in: place), heir.mayComeFrom([c.span], in: transcript) else { return nil }
                heir.takeWords(of: mention)
                t.add(heir)
            }
            return t
        }

        /// The summary doesn't know all the words of the to-do, so it can add to it but not change it
        fileprivate func knowsOnlyPart(of t: Todo) -> Bool { mayLack(t) || sharesAcrossPrivacy(t) }

        /// Both private words and others ask for it, and the summary knows only one side. Neither side changes what the other one said.
        fileprivate func sharesAcrossPrivacy(_ t: Todo) -> Bool { isFromUnseen(t) || isPrivate && !t.mentions.allSatisfy(isAlone) }

        /// Nobody else asks for it there. A summary of the recording that left something out speaks for the others.
        private func isAlone(_ m: TodoMention) -> Bool { owns(m) && (place.conversation == nil || m.isPartial != true) }

        /// A private conversation whose words the summary doesn't know lists it too
        private func isFromUnseen(_ t: Todo) -> Bool {
            sharedWithPrivate.contains(t.id) || t.mentions.contains { m in m.place.recording == place.recording && m.place.conversation.map { unseen.contains($0.uid) } ?? false }
        }

        public init(place: TodoPlace, at: Date, conversations: Set<Int>) {
            self.place = place
            self.at = at
            self.conversations = conversations
        }

        /// The to-do comes from an earlier summary of the same words
        func owns(_ todo: Todo) -> Bool {
            todo.mentions.contains(where: owns)
        }

        private func owns(_ m: TodoMention) -> Bool {
            if m.place == place { return true }
            guard m.place.recording == place.recording else { return false }
            switch (place, m.place) {
            // One that is known to be about other words says nothing about these.
            case (.recording, _), (_, .recording): return words.map { m.mayComeFrom($0, in: transcript) } ?? true
            case let (_, .conversation(ref)): return !conversations.contains(ref.uid)
            }
        }

        /// Its entry for a to-do it reports. One it reports again may still come from the words of an earlier summary of the recording.
        fileprivate func mention(at position: Int, of todo: Todo? = nil) -> TodoMention {
            var m = TodoMention(place: place, at: at, position: position)
            (m.words, m.isPartial, m.transcript) = (words, isPartial, transcript)
            for before in todo?.mentions.filter(owns) ?? [] { m.takeWords(of: before) }
            return m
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

    /// The to-dos that these reports can change
    static func inReach(of reports: [TodoReport], from source: Source, todos: [TodoID: Todo]) -> [Todo] {
        reports.compactMap { $0.id.flatMap { todos[$0] } } + candidates(for: source, in: todos.values, later: window).filter { t in
            source.owns(t) || reports.contains { TextSimilarity.isSame(t.text.value, $0.text) }
        }
    }

    /// Turns a summary's to-dos into records.
    ///
    /// - A report belongs to the record whose id it returns. Otherwise it belongs to a record from an earlier summary of the
    ///   same place with the same or similar text, or to one mentioned elsewhere with the same text. Otherwise it is new.
    /// - Recordings arrive in any order, so a mention elsewhere may also be later than this one.
    /// - A to-do that a private conversation lists or may have said is no match for a similar text in a summary that doesn't
    ///   know those words. One the user touched still is unless that conversation lists it, because its text stays.
    /// - One that such a conversation lists is no match for the same text with another day either, unless the user set the day.
    ///   The same goes for a private conversation's summary and a to-do that another place lists, also when it returns the id.
    /// - Two people's to-dos stay two. Only an id from the same place outweighs that, because then the summary corrected it. When
    ///   the to-do is shared across privacy, the correction becomes a to-do of its own.
    /// - A new summary rewords only a to-do that began in this place and that nobody has touched. When it may lack some of
    ///   the to-do's words, it only adds an owner or a day where there is none.
    /// - An earlier to-do of this place that the summary no longer reports loses its mention here, and goes away when no
    ///   other place mentions it. One that is ticked, edited or in a task app stays, after the reported ones. So does one
    ///   that the summary may lack, unless the conversation with the missing words lists the to-do itself.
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
        func isSame(_ t: Todo, _ r: TodoReport) -> Bool { TextSimilarity.isSame(t.text.value, r.text) }
        func fits(_ t: Todo, _ r: TodoReport) -> Bool { !areDifferentPeople((t.mine, t.owner), (r.mine, r.owner)) }
        func agrees(_ t: Todo, _ r: TodoReport) -> Bool { t.mine == nil || r.mine == nil || t.mine == r.mine }
        /// The summary leaves the day and the person of a to-do across privacy as they are
        func keeps(_ t: Todo, _ r: TodoReport) -> Bool {
            !source.sharesAcrossPrivacy(t) || agrees(t, r) && (t.due.by != Todo.summary || t.due.value == nil || r.due == nil || t.due.value == r.due)
        }
        func isNamed(_ t: Todo, by r: TodoReport) -> Bool {
            guard source.owns(t) else { return fits(t, r) && keeps(t, r) }
            // The summary corrects its own to-do. It can't correct one across privacy, so the corrected one becomes a new one.
            return !source.sharesAcrossPrivacy(t) || isSame(t, r) && fits(t, r) && keeps(t, r)
        }
        match { r in r.id.flatMap { todos[$0] }.flatMap { isNamed($0, by: r) ? $0 : nil } }
        match { r in free(own) { isSame($0, r) && fits($0, r) && keeps($0, r) } }
        let rewordable = own.filter { !source.sharesAcrossPrivacy($0) && ($0.isTouched || !source.mayLack($0)) }
        match { r in free(rewordable) { TextSimilarity.similar($0.text.value, r.text) && fits($0, r) } }
        match { r in free(elsewhere) { isSame($0, r) && fits($0, r) && keeps($0, r) && agrees($0, r) } }

        var change = TodoChange()
        for (i, r) in reports.enumerated() {
            if var t = found[i] {
                let isElsewhere = !source.owns(t), before = t.mention(in: source.place)
                update(&t, from: r, source: source, now: now)
                t.add(source.mention(at: i, of: t))
                // What the new summary doesn't say comes from this place's earlier one
                if before != nil, (t.text.value, t.owner, t.due.value) != (r.text, r.owner, r.due) { t.remember(source.place.recording) }
                if isElsewhere, case let .said(place) = t.origin, let began = t.mention(in: place), source.at < began.at {
                    t.origin = .said(source.place)
                }
                if t != todos[t.id] { change.saved.append(t) }
            } else {
                change.saved.append(Todo(id: newID(), r, at: source.mention(at: i)))
            }
        }
        var kept = reports.count
        for old in own where !used.contains(old.id) {
            guard var mention = old.mention(in: source.place) else { continue }
            if !old.isTouched, let t = source.handingOver(mention, of: old) {
                if t.mentions.isEmpty { change.removed.append(t.id) } else { change.saved.append(t) }
            } else {
                var t = old
                (mention.at, mention.position) = (source.at, kept)
                t.add(mention)
                t.remember(source.place.recording)
                kept += 1
                if t != old { change.saved.append(t) }
            }
        }
        return change
    }

    private static func update(_ t: inout Todo, from r: TodoReport, source: Source, now: Date) {
        if source.knowsOnlyPart(of: t) {
            if t.mine != true, t.owner == nil { (t.mine, t.owner) = (r.mine ?? t.mine, r.owner) }
            if t.due.by == Todo.summary, t.due.value == nil, r.due != nil { t.due = Stamped(r.due, at: now, by: Todo.summary) }
            return
        }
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

    /// After a new cut some conversations of a recording are gone, and their words are in other ones. Once the public ones have
    /// their summaries, a to-do that only the lost conversations list has no words behind it any more. It goes away unless the
    /// user touched it, or it may come from private words without a summary. Those may never get one.
    static func dropLostConversations(of recording: UInt32, in file: ConversationFile, todos: some Sequence<Todo>) -> TodoChange {
        var change = TodoChange()
        guard !file.segments.isEmpty, file.segments.allSatisfy({ $0.isPrivate || $0.kind != nil }) else { return change }
        let live = Set(file.segments.map(\.uid)), owed = file.privateWithoutSummary().map(\.span)
        for old in todos {
            let lost = Set(old.mentions.filter { m in
                m.place.recording == recording && m.place.conversation.map { !live.contains($0.uid) } ?? false && !m.mayComeFrom(owed, in: file.timesID)
            }.map(\.place))
            if lost.isEmpty { continue }
            var t = old
            t.removeMentions(where: lost.contains)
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
