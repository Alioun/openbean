// SPDX-License-Identifier: Apache-2.0

import Foundation

/// Where a to-do is listed: in one conversation, or in a recording whose summary covers it as a whole.
public enum TodoPlace: RawRepresentable, Hashable, Sendable, Codable {
    case conversation(ConversationRef)
    case recording(UInt32)

    /// `<recording>#<uid>` or `<recording>`
    public init?(rawValue: String) {
        if let ref = ConversationRef(rawValue) {
            self = .conversation(ref)
        } else if let id = UInt32(rawValue) {
            self = .recording(id)
        } else {
            return nil
        }
    }

    public var rawValue: String {
        switch self {
        case let .conversation(ref): return ref.description
        case let .recording(id): return String(id)
        }
    }

    public var recording: UInt32 {
        switch self {
        case let .conversation(ref): return ref.recording
        case let .recording(id): return id
        }
    }

    public var conversation: ConversationRef? {
        if case let .conversation(ref) = self { return ref }
        return nil
    }
}

/// Where a to-do began: something said, or an app the user typed it into.
public enum TodoOrigin: RawRepresentable, Hashable, Sendable, Codable {
    case said(TodoPlace)
    case app(String)

    public init?(rawValue: String) {
        guard !rawValue.isEmpty else { return nil }
        self = TodoPlace(rawValue: rawValue).map(Self.said) ?? .app(rawValue)
    }

    public var rawValue: String {
        switch self {
        case let .said(place): return place.rawValue
        case let .app(name): return name
        }
    }
}

/// One place that lists a to-do. A second mention of an open to-do adds one of these instead of a new record.
public struct TodoMention: Codable, Sendable, Hashable {
    public var place: TodoPlace
    /// When the conversation or recording began
    public var at: Date
    /// The to-do's position in that place's list
    public var position: Int
    /// The times, in seconds from the start of the recording, whose words the summaries that listed it here knew. Nil means
    /// that it may come from any time.
    var words: [ClosedRange<Double>]?
    /// The latest of these summaries, one of the whole recording, didn't know everything. `words` can't tell, because it keeps what the
    /// earlier ones knew.
    var isPartial: Bool?
    /// The transcript that `words` are times of (`ConversationFile.timesID`). Nil when it isn't known or they come from several.
    var transcript: String?

    public init(place: TodoPlace, at: Date, position: Int) {
        self.place = place
        self.at = at
        self.position = position
    }

    /// Whether it may come from words at one of these times. Another transcript than the one now can have moved them.
    func mayComeFrom(_ times: [ClosedRange<Double>], in now: String?) -> Bool {
        guard let words else { return !times.isEmpty }
        let times = transcript != nil && transcript == now ? times : times.map(ConversationMatching.withDrift)
        return words.contains { w in
            times.contains { ConversationMatching.shareTime(w.lowerBound, w.upperBound, $0.lowerBound, $0.upperBound) }
        }
    }

    /// The to-do may come from the words of another mention too
    mutating func takeWords(of other: TodoMention) {
        if other.transcript != transcript { transcript = nil }
        words = other.words.flatMap { old in words.map { old + $0.flatMap { ConversationMatching.uncovered($0, by: old) } } }
    }
}

/// A to-do's copy in a task app, as OpenBean last wrote it there.
public struct TodoAppCopy: Codable, Sendable, Hashable {
    public var item: String
    public var list: String?
    public var text: String
    public var status: TodoStatus
    public var due: CalendarDay?
}

/// The one record a to-do has for its whole life. Every list, note and task app shows a copy of it.
public struct Todo: Codable, Sendable, Hashable, Identifiable {
    /// The `by` of a value that came from a summary, not from the user
    public static let summary = "summary"

    public let id: TodoID
    public var text: Stamped<String>
    public var due: Stamped<CalendarDay?>
    /// Every change of status, oldest first. The first entry is when the to-do came up. Never empty.
    public private(set) var history: [Stamped<TodoStatus>]
    /// The recorder's wearer has to do it. Nil when nobody knows.
    public var mine: Bool?
    /// Who has to do it: a person's id, or a plain name
    public var owner: String?
    public var origin: TodoOrigin
    public var mentions: [TodoMention]
    /// Copies in task apps, by the app's name
    public var apps: [String: TodoAppCopy]?
    /// Recordings that no longer list it, or no longer in these words. Its words may still come from any conversation there.
    public internal(set) var formerly: [UInt32]?
    /// Recordings that said it and whose local copy the user deleted while they were still on the recorder. One says nothing
    /// until it is downloaded again. Then the user may still mark it private.
    public internal(set) var mayReturn: [UInt32]?
    /// Recordings that said it and whose deletion began: `fromPrivate` already covers what they said. Empty again once
    /// the deletion is done.
    public internal(set) var deleting: [UInt32]?
    /// The user deleted a recording that said it in private. The recording may come back from the recorder without its labels.
    public internal(set) var fromPrivate: Bool?

    /// An open to-do, said at `mention`
    public init(id: TodoID, _ report: TodoReport, at mention: TodoMention) {
        self.id = id
        text = Stamped(report.text, at: mention.at, by: Self.summary)
        due = Stamped(report.due, at: mention.at, by: Self.summary)
        history = [Stamped(.open, at: mention.at, by: Self.summary)]
        mine = report.mine
        owner = report.owner
        origin = .said(mention.place)
        mentions = [mention]
    }

    public var status: TodoStatus { history[history.count - 1].value }

    public mutating func setStatus(_ status: TodoStatus, at: Date, by: String) {
        guard status != self.status else { return }
        history.append(Stamped(status, at: at, by: by))
    }

    /// The user or an app changed it, so a new summary may no longer reword or remove it.
    public var isTouched: Bool {
        history.count > 1 || text.by != Self.summary || due.by != Self.summary || !(apps ?? [:]).isEmpty
    }

    /// How lists and notes show it
    public var line: String { Self.line(text.value, owner: owner) }

    /// The text with the owner, when the text doesn't name them
    public static func line(_ text: String, owner: String?) -> String {
        unnamedOwner(owner, in: text).map { "\(text) (\($0))" } ?? text
    }

    /// The owner, unless the text already names them
    static func unnamedOwner(_ owner: String?, in text: String) -> String? {
        guard let owner, !owner.isEmpty, !TextSimilarity.normalized(text).contains(TextSimilarity.normalized(owner)) else { return nil }
        return owner
    }

    /// Everywhere it is or was said
    var places: Set<TodoPlace> {
        var all = Set(mentions.map(\.place))
        if case let .said(place) = origin { all.insert(place) }
        return all
    }

    /// Everywhere its words may come from. What a recording said before can't be told apart by conversation, because a new
    /// cut may have moved it since.
    var wordPlaces: Set<TodoPlace> { knownPlaces.union((mayReturn ?? []).map { .recording($0) }) }

    /// `wordPlaces` without the recordings that may return
    var knownPlaces: Set<TodoPlace> { places.union((formerly ?? []).map { .recording($0) }) }

    mutating func remember(_ recording: UInt32) { formerly = Set(formerly ?? []).union([recording]).sorted() }

    /// Every conversation whose words it may carry. One that a whole recording lists, or a conversation without a summary
    /// since the last cut, may come from any of the recording's `conversations`, or from speech that none of them has now. So the
    /// recording itself is there too.
    public func sources(conversations: (UInt32) -> [Conversation]) -> Set<TodoPlace> {
        wordPlaces.reduce(into: []) { all, place in
            let known = conversations(place.recording)
            if let ref = place.conversation, known.contains(where: { $0.uid == ref.uid && $0.kind != nil }) {
                all.insert(place)
            } else {
                all.insert(.recording(place.recording))
                all.formUnion(known.map { .conversation(ConversationRef(recording: place.recording, uid: $0.uid)) })
            }
        }
    }

    public func mention(in place: TodoPlace) -> TodoMention? { mentions.first { $0.place == place } }

    public mutating func add(_ mention: TodoMention) {
        mentions.removeAll { $0.place == mention.place }
        mentions.append(mention)
        mentions.sort { ($0.at, $0.place.rawValue) < ($1.at, $1.place.rawValue) }
    }

    /// Forgets the places that no longer list it. A to-do that began in one of them now began in its earliest remaining place.
    public mutating func removeMentions(where gone: (TodoPlace) -> Bool) {
        for place in places where gone(place) { remember(place.recording) }
        mentions.removeAll { gone($0.place) }
        if case let .said(place) = origin, gone(place), let first = mentions.first { origin = .said(first.place) }
    }
}
