// SPDX-License-Identifier: Apache-2.0

import Foundation

/// Turns the to-dos of old summaries into records, once, and carries over the ticks of the old `todos.json` files.
///
/// The old files stay where they are, and nothing reads them afterwards. `todos/migration.json` says that it is done, and
/// lists the recordings with a file that couldn't be read and the days that need one of them. Those have no records yet,
/// and only they are tried again at the next launch.
public enum TodoMigration {
    /// `todos.json` in a recording's or a day's folder: the ticked to-dos, by their text
    struct OldTicks: Decodable {
        var done: [String]
        static let fileName = "todos.json"
    }

    /// The ticks of one file, and when it was last written
    struct Ticks {
        var texts: Set<String>
        var at: Date
    }

    struct Recording {
        var id: UInt32
        var start: Date
        var conversations: [Conversation]
        /// The to-dos of the recording's own summary. With conversation summaries these are the model's copies of theirs.
        var actionItems: [String]
        var ticks: Ticks?
    }

    struct Day {
        /// From the library when there is no `day.json`: the iPhone also ticks to-dos of a day without a diary.
        var conversations: [DayConversation]
        /// The to-dos of the diary, which are the model's copies of the conversations' ones
        var todos: [DiaryItem]
        var ticks: Ticks
    }

    /// A pure decision. Running it twice adds nothing, and never ticks a to-do again that the user reopened.
    static func records(recordings: [Recording], days: [Day], known: [TodoID: Todo], by device: String,
                        newID: () -> TodoID) -> TodoChange {
        var all = known, byRecording: [UInt32: [TodoID]] = [:]
        // In the order they were said, so that a second run finds the same sources as the first
        func said(_ t: Todo) -> (Date, Int, String) {
            t.mentions.map { ($0.at, $0.position, t.id.rawValue) }.min { $0 < $1 } ?? (.distantFuture, 0, t.id.rawValue)
        }
        for t in known.values.sorted(by: { said($0) < said($1) }) {
            for r in Set(t.mentions.map(\.place.recording)) { byRecording[r, default: []].append(t.id) }
        }
        // The text is by this device when only a tick or the diary says it. Then no summary's to-do has these words, and
        // they may come from any of `recordings`.
        func add(_ text: String, mine: Bool? = nil, at mention: TodoMention, by author: String = Todo.summary, from recordings: [UInt32] = []) -> Todo {
            var t = Todo(id: newID(), TodoReport(text: text, mine: mine), at: mention)
            t.text.by = author
            for r in recordings { t.remember(r) }
            byRecording[mention.place.recording, default: []].append(t.id)
            all[t.id] = t
            return t
        }
        func todos(of recording: UInt32) -> [Todo] { (byRecording[recording] ?? []).compactMap { all[$0] } }
        // The to-dos that took a tick of the current file
        var ticked = Set<TodoID>()
        func tick(_ id: TodoID, _ ticks: Ticks) {
            ticked.insert(id)
            guard var t = all[id], t.history.count == 1 else { return }
            t.setStatus(.done, at: max(ticks.at, t.history[0].at), by: device)
            all[id] = t
        }
        // Ticks whose text no list has any more: of a reworded to-do, or else of one of their own
        func tick(_ texts: Set<String>, _ ticks: Ticks, among list: [Todo], at place: TodoPlace, _ at: Date, position: Int, from recordings: [UInt32] = []) {
            let texts = texts.sorted()
            for (i, source) in sources(of: texts.map { ($0, nil, list) }, reworded: true, lost: ticked).enumerated() {
                tick((source ?? add(texts[i], at: TodoMention(place: place, at: at, position: position + i), by: device, from: recordings)).id, ticks)
            }
        }

        for r in recordings {
            ticked = []
            for c in r.conversations {
                let place = TodoPlace.conversation(ConversationRef(recording: r.id, uid: c.uid)), items = c.summary?.todosWithMine ?? []
                let list = todos(of: r.id), here = list.filter { $0.mention(in: place) != nil }
                let known = here + list.filter { $0.mention(in: place) == nil }
                for (i, source) in sources(of: items.map { ($0.text, $0.mine, known) }, reworded: false).enumerated() {
                    let mention = TodoMention(place: place, at: c.wallStart, position: i)
                    var t = source ?? add(items[i].text, mine: items[i].mine, at: mention)
                    if t.mention(in: place) == nil {
                        t.add(mention)
                        all[t.id] = t
                    }
                    if let ticks = r.ticks, ticks.texts.contains(items[i].text) { tick(t.id, ticks) }
                }
            }
            let list = todos(of: r.id)
            for (i, source) in sources(of: r.actionItems.map { ($0, nil, list) }, reworded: true).enumerated() {
                let t = source ?? add(r.actionItems[i], at: TodoMention(place: .recording(r.id), at: r.start, position: i))
                if let ticks = r.ticks, ticks.texts.contains(r.actionItems[i]) { tick(t.id, ticks) }
            }
            if let ticks = r.ticks {
                let lost = ticks.texts.subtracting(r.actionItems + r.conversations.flatMap { $0.summary?.todos ?? [] })
                tick(lost, ticks, among: todos(of: r.id), at: .recording(r.id), r.start, position: r.actionItems.count)
            }
        }
        for d in days {
            ticked = []
            let ofDayRecordings = d.conversations.map(\.ref.recording)
            func listed(in refs: [ConversationRef]) -> [Todo] {
                var seen = Set<TodoID>()
                return refs.flatMap { ref in
                    todos(of: ref.recording).filter { $0.mention(in: .conversation(ref)) ?? $0.mention(in: .recording(ref.recording)) != nil }
                }.filter { seen.insert($0.id).inserted }
            }
            // A diary item names the conversations it was copied from. Without a source there it is a to-do of its own.
            let items = d.todos.filter { d.ticks.texts.contains($0.text) }
            for (item, source) in zip(items, sources(of: items.map { ($0.text, nil, listed(in: $0.refs)) }, reworded: true)) {
                guard let c = d.conversations.first(where: { item.refs.contains($0.ref) }) ?? d.conversations.first else { continue }
                let mention = TodoMention(place: .conversation(c.ref), at: c.wallStart, position: listed(in: item.refs).count)
                let t = source ?? add(item.text, mine: item.mine, at: mention, by: device,
                                      from: item.refs.isEmpty ? ofDayRecordings : item.refs.map(\.recording))
                tick(t.id, d.ticks)
            }
            // Any other text was ticked in the list of the day's conversations, where the same words of two were one row
            let others = d.ticks.texts.subtracting(items.map(\.text)), ofDay = listed(in: d.conversations.map(\.ref))
            for t in ofDay where others.contains(t.text.value) || others.contains(t.line) { tick(t.id, d.ticks) }
            if let c = d.conversations.first {
                tick(others.subtracting(ofDay.flatMap { [$0.text.value, $0.line] }), d.ticks, among: ofDay,
                     at: .conversation(c.ref), c.wallStart, position: ofDay.count, from: ofDayRecordings)
            }
        }
        return TodoChange(saved: all.values.filter { $0 != known[$0.id] })
    }

    /// The records the items of one list belong to. No two items share a record. The same text comes first. A merged list
    /// or a diary may have reworded a conversation's to-do, so `reworded` then looks for the closest similar one. An item
    /// has no source when two different to-dos are equally close, or when another item is closer to its record.
    ///
    /// With `ticked`, the items are ticks no list has any more, and those records already took another tick. A recording's
    /// own list may have reworded them too.
    static func sources(of items: [(text: String, mine: Bool?, among: [Todo])], reworded: Bool, lost ticked: Set<TodoID>? = nil) -> [Todo?] {
        var found = [Todo?](repeating: nil, count: items.count), claimed = ticked ?? []
        func claim(_ i: Int, _ records: [Todo]) {
            found[i] = records.first { !claimed.contains($0.id) }
            if let t = found[i] { claimed.insert(t.id) }
        }
        func fitting(_ i: Int) -> [Todo] {
            items[i].among.filter { items[i].mine == nil || $0.mine == nil || items[i].mine == $0.mine }
        }
        for (i, item) in items.enumerated() {
            claim(i, fitting(i).filter { item.text.hasPrefix($0.text.value) && ($0.text.value == item.text || $0.line == item.text) })
        }
        guard reworded else { return found }
        var closest: [(item: Int, closeness: Int, records: [Todo])] = []
        for i in items.indices where found[i] == nil {
            let similar = fitting(i).filter { t in t.text.by == Todo.summary && (ticked != nil || t.mentions.contains { $0.place.conversation != nil }) }
                .compactMap { t in TextSimilarity.closeness(t.text.value, items[i].text).map { (record: t, closeness: $0) } }
            guard let best = similar.map(\.closeness).max() else { continue }
            let records = similar.filter { $0.closeness == best }.map(\.record)
            // The same words for the wearer and for another person are two different to-dos
            guard Set(records.map { TextSimilarity.normalized($0.text.value) }).count == 1, Set(records.compactMap(\.mine)).count < 2 else { continue }
            closest.append((i, best, records))
        }
        for c in closest.sorted(by: { ($1.closeness, $0.item) < ($0.closeness, $1.item) }) { claim(c.item, c.records) }
        return found
    }

    // MARK: Files

    /// What `todos/migration.json` holds
    struct State: Codable {
        /// Folders that wait for a file that couldn't be read, such as `2001` or `days/2026-12-01`
        var unread: [String]
    }

    public struct Result: Equatable, Sendable {
        public var todos: Int
        public var unread: [String]
    }

    /// Returns nil when there was nothing left to do. Tells the store which records are missing, also when it throws.
    public static func run(library url: URL, store: TodoStore, boundary: DayBoundary, by device: String) throws -> Result? {
        let stateURL = url.appendingPathComponent(TodoStore.folderName).appendingPathComponent("migration.json")
        store.gaps = .everything
        guard store.isReadable else { throw TodoStore.Failure.folderUnreadable }
        if FileManager.default.fileExists(atPath: stateURL.path) {
            let state = try JSONDecoder().decode(State.self, from: Data(contentsOf: stateURL))
            store.gaps = .folders(Set(state.unread))
            if state.unread.isEmpty { return nil }
        }
        var unread: [String] = []
        let library = RecordingLibrary(folder: url)
        let index = library.exists ? try library.recordings() : []
        let recordings = index.compactMap { r -> Recording? in
            let name = String(r.id), folder = url.appendingPathComponent(name)
            guard store.gaps.contains(name) else { return nil }
            let ticks = oldTicks(folder), summary = library.summary(r.id)
            let segments = folder.appendingPathComponent("segments.json")
            let conversations = ConversationFile.read(segments)
            if ticks.isUnreadable || summary.isUnreadable || (conversations == nil && FileManager.default.fileExists(atPath: segments.path)) {
                unread.append(name)
                return nil
            }
            return Recording(id: r.id, start: r.start, conversations: conversations?.segments ?? [],
                             actionItems: summary.value?.actionItems ?? [], ticks: ticks.value)
        }
        let waiting = index.filter { unread.contains(String($0.id)) }
        let daysURL = url.appendingPathComponent("days")
        let names = FileManager.default.fileExists(atPath: daysURL.path) ? try FileManager.default.contentsOfDirectory(atPath: daysURL.path) : []
        let days = names.sorted().compactMap { day -> Day? in
            let name = "days/\(day)", folder = daysURL.appendingPathComponent(day)
            guard store.gaps.contains(name), let date = CalendarDay(day)?.midnight() else { return nil }
            switch oldTicks(folder) {
            case .missing: return nil
            case .unreadable: unread.append(name); return nil
            case let .ok(ticks):
                let file = library.day(day)
                // A tick whose sources aren't all known could lose a private one
                if file?.isDamaged ?? FileManager.default.fileExists(atPath: DayFile.url(library: url, date: day).path) {
                    unread.append(name)
                    return nil
                }
                var conversations = file?.conversations ?? []
                let hours = boundary.interval(of: date)
                let needsWaiting = conversations.isEmpty
                    ? waiting.contains { $0.start < hours.end && ($0.end ?? $0.start + $0.duration) >= hours.start }
                    : waiting.contains { r in conversations.contains { $0.ref.recording == r.id } }
                if needsWaiting { unread.append(name); return nil }
                if conversations.isEmpty {
                    // A recording can begin the day before
                    conversations = index.filter { $0.start < hours.end && $0.start >= hours.start - 86_400 }.flatMap { r in
                        (ConversationFile.read(url.appendingPathComponent("\(r.id)/segments.json"))?.segments ?? [])
                            .filter { boundary.contains($0.wallStart, inDay: date) }
                            .map { DayConversation(ref: .init(recording: r.id, uid: $0.uid), wallStart: $0.wallStart, wallEnd: $0.wallEnd) }
                    }.sorted { $0.wallStart < $1.wallStart }
                }
                return Day(conversations: conversations, todos: file?.diary?.todos ?? [], ticks: ticks)
            }
        }
        let change = records(recordings: recordings, days: days, known: store.todos, by: device, newID: store.idGenerator())
        try store.apply(change)
        try FileManager.default.createDirectory(at: stateURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(State(unread: unread)).write(to: stateURL, options: .atomic)
        store.gaps = .folders(Set(unread))
        return Result(todos: change.saved.count, unread: unread)
    }

    private static func oldTicks(_ folder: URL) -> RecordingLibrary.Load<Ticks> {
        let file = folder.appendingPathComponent(OldTicks.fileName)
        guard FileManager.default.fileExists(atPath: file.path) else { return .missing }
        guard let data = try? Data(contentsOf: file), let old = try? JSONDecoder().decode(OldTicks.self, from: data) else { return .unreadable }
        let at = (try? FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate]) as? Date
        return .ok(Ticks(texts: Set(old.done), at: at ?? Date()))
    }
}

private extension RecordingLibrary.Load {
    var isUnreadable: Bool { if case .unreadable = self { return true } else { return false } }
}
