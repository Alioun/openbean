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
    /// Without `.md`. The writer adds a number when the name is taken.
    public var name: String
    /// Called once the place of every note is known
    public var text: @Sendable (NoteLinks) -> Text

    public init(id: String, folder: String, name: String, text: @escaping @Sendable (NoteLinks) -> Text) {
        self.id = id
        self.folder = folder
        self.name = name.precomposedStringWithCanonicalMapping
        self.text = text
    }

    /// Whether a file at this path has the wanted name, also with a number after it
    func isAt(_ path: String) -> Bool {
        guard path.hasPrefix(folder + "/"), path.hasSuffix(".md") else { return false }
        let name = path.dropFirst(folder.count + 1).dropLast(3)
        guard name.hasPrefix(self.name) else { return false }
        let rest = name.dropFirst(self.name.count)
        return rest.isEmpty || (rest.first == " " && Int(rest.dropFirst()) != nil)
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
    /// By path without `.md`
    private var paths: [String: String] = [:]
    /// By file name alone
    private var names: [String: String] = [:]

    init(_ records: some Collection<VaultRecord>, planned: [String: String]) {
        // The places notes have now come last and win.
        for r in records.sorted(by: { $0.id < $1.id }) { for path in r.oldPaths { add(path, r.id) } }
        for r in records { if let path = r.state?.path { add(path, r.id) } }
        for (id, path) in planned { add(path, id) }
    }

    private mutating func add(_ path: String, _ id: String) {
        let path = NoteLink.withoutExtension(path)
        paths[path] = id
        names[NoteLink.stem(path)] = id
    }

    /// A bare name of a diary note stays unknown, because the user's daily note may have the same one.
    func resolver(from source: String) -> NoteLink.Resolver {
        { link in
            let target = NoteLink.withoutExtension(link.target.precomposedStringWithCanonicalMapping)
            switch link.style {
            case .markdown: return paths[Self.path(target, from: source)]
            case .wikilink:
                if let id = paths[target] { return id }
                guard !target.contains("/"), let id = names[target], !id.hasPrefix(VaultID.dayPrefix) else { return nil }
                return id
            }
        }
    }

    /// The path a relative link leads to
    static func path(_ target: String, from source: String) -> String {
        var parts = source.split(separator: "/").dropLast().map(String.init)
        for part in target.split(separator: "/") {
            switch part {
            case ".": continue
            case "..": if !parts.isEmpty { parts.removeLast() }
            default: parts.append(String(part))
            }
        }
        return parts.joined(separator: "/")
    }
}

/// The `openbean_id` of each kind of note
public enum VaultID {
    static let dayPrefix = "day:"
    /// Stands for the diary of a day that nobody knows
    static let someDiary = "some-diary"
    public static let openTodos = "open-todos"
    public static func conversation(_ ref: ConversationRef) -> String { ref.description }
    public static func transcript(_ ref: ConversationRef) -> String { "\(ref)/transcript" }
    /// Nil when the id is another kind of note's
    public static func conversation(ofTranscript id: String) -> ConversationRef? {
        id.hasSuffix("/transcript") ? ConversationRef(String(id.dropLast("/transcript".count))) : nil
    }
    /// The recording that a conversation's note or transcript is from. Nil for the other notes.
    public static func recording(of id: String) -> UInt32? {
        (conversation(ofTranscript: id) ?? ConversationRef(id))?.recording
    }
    /// `day` is a key such as `2026-12-18`.
    public static func day(_ day: String) -> String { dayPrefix + day }
}
