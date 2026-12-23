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
        /// Midnight. A day may start later than that and end after the next midnight.
        var date: Date
        /// Empty when the day has ticks but no `day.json`: the iPhone also ticks to-dos of a day without a diary.
        var conversations: [DayConversation]
        /// The to-dos of the diary, which are the model's copies of the conversations' ones
        var todos: [DiaryItem]
        var ticks: Ticks
    }

    /// A pure decision. Running it twice adds nothing, and never ticks a to-do again that the user reopened.
    static func records(recordings: [Recording], days: [Day], known: [TodoID: Todo], boundary: DayBoundary, by device: String,
                        newID: () -> TodoID) -> TodoChange {
        var all = known, byRecording: [UInt32: [TodoID]] = [:]
        // In the order they were said, so that a second run finds the same sources as the first
        func said(_ t: Todo) -> (Date, Int, String) {
            t.mentions.map { ($0.at, $0.position, t.id.rawValue) }.min { $0 < $1 } ?? (.distantFuture, 0, t.id.rawValue)
        }
        for t in known.values.sorted(by: { said($0) < said($1) }) {
            for r in Set(t.mentions.map(\.place.recording)) { byRecording[r, default: []].append(t.id) }
        }
        func add(_ text: String, mine: Bool? = nil, at mention: TodoMention) -> Todo {
            let t = Todo(id: newID(), TodoReport(text: text, mine: mine), at: mention)
            byRecording[mention.place.recording, default: []].append(t.id)
            all[t.id] = t
            return t
        }
        func todos(of recording: UInt32) -> [Todo] { (byRecording[recording] ?? []).compactMap { all[$0] } }
        /// The records the items of one list belong to. No two items share a record. The same text comes first. A merged list
        /// or a diary may have reworded a conversation's to-do, so `reworded` then looks for similar ones.
        func sources(of items: [(text: String, mine: Bool?, among: [Todo])], reworded: Bool) -> [Todo?] {
            var found = [Todo?](repeating: nil, count: items.count), claimed = Set<TodoID>()
            func claim(_ matches: (Todo, String) -> Bool) {
                for (i, item) in items.enumerated() where found[i] == nil {
                    found[i] = item.among.first {
                        !claimed.contains($0.id) && matches($0, item.text) && (item.mine == nil || $0.mine == nil || item.mine == $0.mine)
                    }
                    if let t = found[i] { claimed.insert(t.id) }
                }
            }
            claim { $0.text.value == $1 || $0.line == $1 }
            if reworded {
                claim { t, text in t.mentions.contains { $0.place.conversation != nil } && TextSimilarity.similar(t.text.value, text) }
            }
            return found
        }
        func tick(_ id: TodoID, _ ticks: Ticks) {
            guard var t = all[id], t.history.count == 1 else { return }
            t.setStatus(.done, at: max(ticks.at, t.history[0].at), by: device)
            all[id] = t
        }

        for r in recordings {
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
        }
        for d in days {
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
                let t = source ?? add(item.text, mine: item.mine, at: mention)
                tick(t.id, d.ticks)
            }
            // Any other text was ticked in the list of the day's conversations, where the same words of two were one row
            let others = d.ticks.texts.subtracting(items.map(\.text))
            let ofDay = d.conversations.isEmpty
                ? all.values.filter { $0.mentions.contains { $0.place.conversation != nil && boundary.contains($0.at, inDay: d.date) } }
                : listed(in: d.conversations.map(\.ref))
            for t in ofDay where others.contains(t.text.value) || others.contains(t.line) { tick(t.id, d.ticks) }
        }
        return TodoChange(saved: all.values.filter { $0 != known[$0.id] })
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

    /// Returns nil when there was nothing left to do.
    public static func run(library url: URL, store: TodoStore, boundary: DayBoundary, by device: String) throws -> Result? {
        let stateURL = url.appendingPathComponent(TodoStore.folderName).appendingPathComponent("migration.json")
        var only: Set<String>?
        if FileManager.default.fileExists(atPath: stateURL.path) {
            let state = try JSONDecoder().decode(State.self, from: Data(contentsOf: stateURL))
            if state.unread.isEmpty { return nil }
            only = Set(state.unread)
        }
        guard store.isReadable else { throw TodoStore.Failure.folderUnreadable }
        var unread: [String] = []
        let library = RecordingLibrary(folder: url)
        let index = library.exists ? try library.recordings() : []
        let recordings = index.compactMap { r -> Recording? in
            let name = String(r.id), folder = url.appendingPathComponent(name)
            guard only?.contains(name) ?? true else { return nil }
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
            guard only?.contains(name) ?? true, let date = CalendarDay(day)?.midnight() else { return nil }
            switch oldTicks(folder) {
            case .missing: return nil
            case .unreadable: unread.append(name); return nil
            case let .ok(ticks):
                let file = library.day(day)
                if file == nil, FileManager.default.fileExists(atPath: DayFile.url(library: url, date: day).path) {
                    unread.append(name)
                    return nil
                }
                let conversations = file?.conversations ?? [], hours = boundary.interval(of: date)
                let needsWaiting = conversations.isEmpty
                    ? waiting.contains { $0.start < hours.end && ($0.end ?? $0.start + $0.duration) >= hours.start }
                    : waiting.contains { r in conversations.contains { $0.ref.recording == r.id } }
                if needsWaiting { unread.append(name); return nil }
                return Day(date: date, conversations: conversations, todos: file?.diary?.todos ?? [], ticks: ticks)
            }
        }
        let change = records(recordings: recordings, days: days, known: store.todos, boundary: boundary, by: device, newID: store.idGenerator())
        try store.apply(change)
        try FileManager.default.createDirectory(at: stateURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(State(unread: unread)).write(to: stateURL, options: .atomic)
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
