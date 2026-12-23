// SPDX-License-Identifier: Apache-2.0

import Foundation

/// A link from one note to another. Links to web pages and apps are ordinary text.
public struct NoteLink: Equatable, Sendable, CustomStringConvertible {
    public enum Style: String, Codable, Sendable { case wikilink, markdown }

    public var style: Style
    /// A note name or path for a wikilink, a path relative to the linking note for a Markdown link. Never percent-encoded.
    public var target: String
    /// The part after `#`
    public var fragment: String?
    public var label: String?

    public init(style: Style, target: String, fragment: String? = nil, label: String? = nil) {
        self.style = style
        self.target = target
        self.fragment = fragment
        self.label = label
    }

    /// Both paths start at the same folder. A wikilink names the note without its folder.
    public init(_ style: Style, from source: String, to path: String, label: String? = nil) {
        switch style {
        case .wikilink: self.init(style: style, target: Self.stem(path), label: label)
        case .markdown: self.init(style: style, target: Self.relativePath(from: source, to: path), label: label)
        }
    }

    public var description: String {
        let name = Self.stem(target)
        switch style {
        case .wikilink:
            let label = (self.label ?? name).map { c -> Character in
                switch c {
                case "[": "("
                case "]": ")"
                case "|": "-"
                default: c.isNewline ? " " : c
                }
            }
            return "[[" + target + (fragment.map { "#" + $0 } ?? "")
                + (String(label) == name && fragment == nil ? "" : "|" + String(label)) + "]]"
        case .markdown:
            let label = (self.label ?? name).reduce(into: "") { out, c in
                if "[]\\".contains(c) { out.append("\\") }
                out.append(c.isNewline ? " " : c)
            }
            return "[\(label)](\(Self.encoded(target))\(fragment.map { "#" + Self.encoded($0) } ?? ""))"
        }
    }

    /// The file name without folder and `.md`
    public static func stem(_ path: String) -> String {
        withoutExtension(path.split(separator: "/").last.map(String.init) ?? path)
    }

    static func withoutExtension(_ path: String) -> String {
        path.lowercased().hasSuffix(".md") ? String(path.dropLast(3)) : path
    }

    static func relativePath(from source: String, to path: String) -> String {
        let folders = source.split(separator: "/").dropLast(), goal = path.split(separator: "/")
        let shared = zip(folders, goal.dropLast()).prefix { $0 == $1 }.count
        return (Array(repeating: "..", count: folders.count - shared) + goal.dropFirst(shared).map(String.init))
            .joined(separator: "/")
    }

    private static func encoded(_ s: String) -> String {
        var allowed = CharacterSet(charactersIn: "a"..."z")
        allowed.insert(charactersIn: "A"..."Z")
        allowed.insert(charactersIn: "0"..."9")
        allowed.insert(charactersIn: "-._~/^")
        return s.precomposedStringWithCanonicalMapping.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }

    // MARK: Reading

    private static let pattern = NotePattern(
        #"\[\[([^\[\]|#\n]*)(?:#([^\[\]|\n]*))?(?:\|([^\[\]\n]*))?\]\]"#
        + #"|\[((?:\\.|[^\[\]\\\n])*)\]\((?:<([^<>\n]*)>|((?:[^()\s<]|\([^()\s]*\))*))\)"#)
    private static let scheme = NotePattern(#"^(?:[A-Za-z][A-Za-z0-9+.\-]*:|//)"#)

    static func all(in s: String) -> [(range: Range<String.Index>, link: NoteLink)] {
        guard s.contains("[[") || s.contains("](") else { return [] }
        return pattern.groups(in: s).compactMap { g in
            guard let whole = g[0] else { return nil }
            func text(_ i: Int) -> String? { g[i].map { String(s[$0]) } }
            if let target = text(1) {
                guard !target.isEmpty else { return nil }
                return (whole, NoteLink(style: .wikilink, target: target, fragment: text(2), label: text(3)))
            }
            let destination = text(5) ?? text(6) ?? ""
            guard scheme.groups(in: destination).isEmpty else { return nil }
            let parts = destination.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
                .map { $0.removingPercentEncoding ?? String($0) }
            guard let target = parts.first, !target.isEmpty else { return nil }
            var label = "", escaped = false
            for c in text(4) ?? "" {
                if c == "\\", !escaped { escaped = true; continue }
                if escaped, !"[]\\".contains(c) { label.append("\\") }
                label.append(c)
                escaped = false
            }
            return (whole, NoteLink(style: .markdown, target: target, fragment: parts.count > 1 ? parts[1] : nil, label: label))
        }
    }

    /// Finds the id of the note a link points to, or nil when the caller doesn't know it. A renamed or deleted note should
    /// keep resolving from its old name too, otherwise the links to it read as edited.
    public typealias Resolver = (NoteLink) -> String?

    /// Replaces each link with its target's id, so that both styles and every spelling of the path read the same.
    /// A label stays only when it says something other than the file name, which changes with a rename.
    static func reduce(_ s: String, _ resolve: Resolver) -> String {
        var out = "", last = s.startIndex
        for (range, link) in all(in: s) {
            out += s[last..<range.lowerBound]
            let id = resolve(link) ?? "?" + withoutExtension(link.target)
            let label = link.label.flatMap { $0 == stem(link.target) ? nil : $0 }
            out += "[[@\(id)\(link.fragment.map { "#" + $0 } ?? "")\(label.map { "|" + $0 } ?? "")]]"
            last = range.upperBound
        }
        return (out + s[last...]).precomposedStringWithCanonicalMapping
    }
}
