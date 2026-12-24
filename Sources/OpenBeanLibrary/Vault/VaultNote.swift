// SPDX-License-Identifier: Apache-2.0

import Foundation

/// A note the library wants in a destination
public struct VaultNote: Sendable {
    public struct Text: Sendable {
        public var content: NoteContent
        /// What a new file holds, when the user's own template arranges it
        public var arranged: NoteArrangement?

        public init(_ content: NoteContent, arranged: NoteArrangement? = nil) {
            self.content = content
            self.arranged = arranged
        }
    }

    /// The note's `openbean_id`
    public var id: String
    /// From the user's folder, such as `OpenBean/Work`
    public var folder: String
    /// Without `.md`, also when the title ends with it, because a link may leave that out. The writer adds a number when the name is taken.
    public var name: String
    /// False when a note that exists stays where it is
    public var canMove: Bool
    /// For a note that says nothing new. One that is there is written, but none is created.
    public var updatesOnly = false
    /// The speech in `text`
    public var quotes: [VaultQuote]
    /// Called once the place of every note is known
    public var text: @Sendable (NoteLinks) -> Text

    public init(id: String, folder: String, name: String, canMove: Bool = true, updatesOnly: Bool = false, quotes: [VaultQuote] = [],
                text: @escaping @Sendable (NoteLinks) -> Text) {
        self.id = id
        self.folder = folder
        self.name = name.precomposedStringWithCanonicalMapping.replacing(#/\.(?=[mM][dD]$)/#, with: "-")
        self.canMove = canMove
        self.updatesOnly = updatesOnly
        self.quotes = quotes
        self.text = text
    }

    /// Where the note belongs, unless the name is taken
    var path: String { "\(folder)/\(name).md" }

    /// An exact path or a collision suffix assigned for this same wanted path.
    func isAt(_ path: String, wantedPath: String, on disk: VaultPaths) -> Bool {
        disk.same(path, self.path) || (disk.same(wantedPath, self.path) && disk.isNumbered(path, for: self.path))
    }
}

/// Links from one note to OpenBean's other notes
public struct NoteLinks: Sendable {
    public let style: NoteLink.Style
    /// The note the links are in
    public let source: String
    /// The notes that exist or are about to, by id
    let paths: [String: String]

    init(style: NoteLink.Style, source: String, paths: [String: String]) {
        self.style = style
        self.source = source
        self.paths = paths
    }

    /// Nil when OpenBean has no such note. `byPath` makes a wikilink name the whole path, for a note whose name the user's
    /// own notes may have too.
    public func link(to id: String, label: String? = nil, byPath: Bool = false) -> NoteLink? {
        guard let path = paths[id] else { return nil }
        if byPath, style == .wikilink { return NoteLink(style: style, target: NoteLink.withoutExtension(path), label: label) }
        return NoteLink(style, from: source, to: path, label: label)
    }
}

/// Tells which note a link means.
struct NoteFinder: Sendable {
    private let disk: VaultPaths
    /// By path without `.md`
    private var paths: [String: String] = [:]
    /// By file name alone
    private var names: [String: String] = [:]

    init(_ records: some Collection<VaultRecord>, planned: [String: String], disk: VaultPaths) {
        self.disk = disk
        let records = records.sorted { $0.id < $1.id }
        // The places notes have now come last and win.
        for r in records { for path in r.oldPaths { add(path, r.id) } }
        for r in records { if let path = r.removed?.path { add(path, r.id) } }
        for r in records { if let path = r.state?.path { add(path, r.id) } }
        for (id, path) in planned { add(path, id) }
    }

    private mutating func add(_ path: String, _ id: String) {
        let path = disk.key(NoteLink.withoutExtension(path))
        paths[path] = id
        names[NoteLink.stem(path)] = id
    }

    /// A bare name of a diary note stays unknown, because the user's daily note may have the same one.
    func resolver(from source: String) -> NoteLink.Resolver {
        { link in
            let target = disk.key(NoteLink.withoutExtension(link.target))
            switch link.style {
            case .markdown: return paths[Self.path(target, from: disk.key(source))]
            case .wikilink:
                if let id = paths[target] { return id }
                guard !target.contains("/"), let id = names[target], !id.hasPrefix(VaultID.dayPrefix) else { return nil }
                return id
            }
        }
    }

    /// Resolves dot components in a link, starting in the source folder for a relative link.
    static func path(_ target: String, from source: String) -> String {
        let absolute = target.hasPrefix("/")
        var parts = absolute ? [] : Array(source.split(separator: "/").dropLast())
        for part in target.split(separator: "/") {
            switch part {
            case ".": continue
            case "..": if !parts.isEmpty { parts.removeLast() }
            default: parts.append(part)
            }
        }
        return (absolute || source.hasPrefix("/") ? "/" : "") + parts.joined(separator: "/")
    }
}

/// The `openbean_id` of each kind of note
public enum VaultID {
    static let dayPrefix = "day:"
    /// Stands for the diary of a day that nobody knows, which may repeat something from this recording
    static func someDiary(with recording: UInt32) -> String { "\(someDiaryPrefix)\(recording)" }
    private static let someDiaryPrefix = "some-diary:"
    /// The recording that such a warning is about. Nil for any other id.
    static func recordingInSomeDiary(_ id: String) -> UInt32? { id.hasPrefix(someDiaryPrefix) ? UInt32(id.dropFirst(someDiaryPrefix.count)) : nil }
    public static let openTodos = "open-todos"
    public static func conversation(_ ref: ConversationRef) -> String { ref.description }
    public static func transcript(_ ref: ConversationRef) -> String { "\(ref)/transcript" }
    /// Nil when the id is another kind of note's
    public static func conversation(ofTranscript id: String) -> ConversationRef? {
        id.hasSuffix("/transcript") ? ConversationRef(String(id.dropLast("/transcript".count))) : nil
    }
    static func isTranscript(_ id: String) -> Bool { conversation(ofTranscript: id) != nil }
    static func isConversation(_ id: String) -> Bool { recording(of: id) != nil && !isTranscript(id) }
    /// Whether OpenBean gives such an id to a note, in any library
    static func isNote(_ id: String) -> Bool { recording(of: id) != nil || day(ofDiary: id) != nil || id == openTodos }
    /// The recording that a conversation's note or transcript is from. Nil for the other notes.
    public static func recording(of id: String) -> UInt32? {
        (conversation(ofTranscript: id) ?? ConversationRef(id))?.recording
    }
    /// `day` is a key such as `2026-12-18`.
    public static func day(_ day: String) -> String { dayPrefix + day }
    /// Nil when the id is another kind of note's
    public static func day(ofDiary id: String) -> String? { id.hasPrefix(dayPrefix) ? String(id.dropFirst(dayPrefix.count)) : nil }
}
