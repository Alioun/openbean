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
    /// The title of a Markdown link as it stands in the text, with its quotes
    public var title: String?

    public init(style: Style, target: String, fragment: String? = nil, label: String? = nil, title: String? = nil) {
        self.style = style
        self.target = target
        self.fragment = fragment
        self.label = label
        self.title = title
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
            return "[\(label)](\(Self.encoded(target))\(fragment.map { "#" + Self.encoded($0) } ?? "")\(title.map { " " + $0 } ?? ""))"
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
        + #"|\[((?:\\.|[^\[\]\\\n])*)\]\([ \t]*(?:<((?:\\.|[^<>\\\n])*)>|((?:\\\S|[^()\s<\\]|\((?:\\\S|[^()\s\\])*\))*))"#
        + #"(?:[ \t]+("(?:\\.|[^"\\\n])*"|'(?:\\.|[^'\\\n])*'|\((?:\\.|[^()\\\n])*\)))?[ \t]*\)"#)
    private static let scheme = NotePattern(#"^(?:[A-Za-z][A-Za-z0-9+.\-]*:|//)"#)

    static func all(in s: String) -> [(range: Range<String.Index>, link: NoteLink)] {
        guard s.contains("[[") || s.contains("](") else { return [] }
        return pattern.groups(in: s).compactMap { g in
            guard let whole = g[0] else { return nil }
            func text(_ i: Int) -> String? { g[i].map { String(s[$0]) } }
            if let target = text(1) {
                let label = text(3)
                // In a table the bar before the label is escaped.
                let name = label != nil && target.hasSuffix("\\") ? String(target.dropLast()) : target
                guard !name.isEmpty else { return nil }
                return (whole, NoteLink(style: .wikilink, target: name, fragment: text(2), label: label))
            }
            guard let (target, fragment) = path(text(5) ?? text(6) ?? "") else { return nil }
            return (whole, NoteLink(style: .markdown, target: target, fragment: fragment, label: unescaped(text(4) ?? "", "[]\\"), title: text(7)))
        }
    }

    /// Takes the backslash away from in front of these characters.
    private static func unescaped(_ s: String, _ marks: String) -> String {
        var out = "", isEscaped = false
        for c in s {
            if c == "\\", !isEscaped { isEscaped = true; continue }
            if isEscaped, !marks.contains(c) { out.append("\\") }
            out.append(c)
            isEscaped = false
        }
        return isEscaped ? out + "\\" : out
    }

    /// The file and heading a Markdown link names. Nil for a web address and for a place in the same note.
    private static func path(_ destination: String, resolvingReferences: Bool = false,
                             includingLocalFiles: Bool = false) -> (target: String, fragment: String?)? {
        var destination = resolvingReferences ? resolvingCharacterReferences(destination)
            : unescaped(destination, ##"!"#$%&'()*+,-./:;<=>?@[\]^_`{|}~"##)
        if includingLocalFiles, let local = localFile.groups(in: destination).first?[0] {
            destination = String(destination[local.upperBound...])
        }
        guard scheme.groups(in: destination).isEmpty else { return nil }
        let parts = destination.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).map(decodePercentEscapes)
        guard let target = parts.first, !target.isEmpty else { return nil }
        return (target, parts.count > 1 ? parts[1] : nil)
    }

    private static let localFile = NotePattern(#"(?i)^file://(?:localhost)?(?=/)"#)

    // Each match has the escaped bytes of one UTF-8 scalar. The decoder leaves invalid scalars and stray escapes as written.
    private static let escapedScalar = NotePattern(
        #"(?i)%[0-7][0-9a-f]|%[cd][0-9a-f]%[89ab][0-9a-f]|%e[0-9a-f](?:%[89ab][0-9a-f]){2}|%f[0-4](?:%[89ab][0-9a-f]){3}"#)

    private static func decodePercentEscapes(_ text: Substring) -> String {
        if let decoded = text.removingPercentEncoding { return decoded }
        let source = String(text)
        var result = "", start = source.startIndex
        for match in escapedScalar.groups(in: source) {
            guard let whole = match[0], let scalar = source[whole].removingPercentEncoding else { continue }
            result += source[start..<whole.lowerBound] + scalar
            start = whole.upperBound
        }
        return result + source[start...]
    }

    private static let destination = NotePattern(
        #"\[\[([^\[\]|#\n]+)|\][(:][ \t]*(?:\r?\n)?[ \t>]*(?:<((?:\\.|[^<>\\\n])*)>|(?=(\S+)))"#
        + #"|(?<!\\)(?:\\\\)*<((?i:file://(?:localhost)?/)[^\s<>]*)>"#)
    private static let characterReference = NotePattern(#"\\[!-/:-@\[-\x60{-~]|&(amp|apos|gt|lt|quot|#[0-9]{1,7}|#[xX][0-9a-fA-F]{1,6});"#)
    private static let namedCharacters = ["amp": "&", "apos": "'", "gt": ">", "lt": "<", "quot": "\""]

    private static func resolvingCharacterReferences(_ destination: String) -> String {
        var result = "", start = destination.startIndex
        for match in characterReference.groups(in: destination) {
            guard let whole = match[0] else { continue }
            result += destination[start..<whole.lowerBound]
            start = whole.upperBound
            guard let value = match[1] else {
                result += destination[whole].dropFirst()
                continue
            }
            let name = destination[value]
            if let character = namedCharacters[String(name)] {
                result += character
            } else {
                let hex = name.dropFirst().first?.lowercased() == "x"
                let number = UInt32(name.dropFirst(hex ? 2 : 1), radix: hex ? 16 : 10)
                result += number.flatMap { $0 == 0 ? nil : Unicode.Scalar($0) }.map(String.init) ?? "\u{FFFD}"
            }
        }
        return result + destination[start...]
    }

    /// Everything that links in the text may lead to, also from `[1]: <OpenBean/Work/Offer.md>` for `[the call][1]`. It goes by what stands
    /// before a destination and not by the label, which can hold brackets, images and line breaks. So it finds more than `all`.
    static func destinations(in s: String) -> [NoteLink] {
        guard s.contains("[[") || s.contains("](") || s.contains("]:") || s.contains("<") else { return [] }
        return destination.groups(in: s).flatMap { g -> [NoteLink] in
            if let name = g[1].map({ s[$0] }) {
                // In a table the bar before the label is escaped.
                return [NoteLink(style: .wikilink, target: String(name.hasSuffix("\\") ? name.dropLast() : name))]
            }
            guard let raw = (g[2].map { s[$0] } ?? g[3].map { untilClosed(s[$0]) } ?? g[4].map { s[$0] }).map(String.init) else { return [] }
            let interpretations = raw.contains("&") ? [false, true] : [false]
            return interpretations.compactMap { path(raw, resolvingReferences: $0, includingLocalFiles: true) }
                .map { NoteLink(style: .markdown, target: $0.target, fragment: $0.fragment) }
        }
    }

    /// A destination without `<` and `>` ends at the bracket that closes the link.
    private static func untilClosed(_ s: Substring) -> Substring {
        var depth = 0, isEscaped = false
        for i in s.indices {
            switch s[i] {
            case _ where isEscaped: isEscaped = false
            case "\\": isEscaped = true
            case "(": depth += 1
            case ")" where depth == 0: return s[..<i]
            case ")": depth -= 1
            default: break
            }
        }
        return s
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
            out += "[[@\(id)\(link.fragment.map { "#" + $0 } ?? "")\(label.map { "|" + $0 } ?? "")\(link.title.map { " " + $0 } ?? "")]]"
            last = range.upperBound
        }
        return (out + s[last...]).precomposedStringWithCanonicalMapping
    }
}
