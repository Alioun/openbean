// SPDX-License-Identifier: Apache-2.0

import Foundation

public enum ConversationLabel: String, Codable, CaseIterable, Sendable, Hashable {
    case personal, work, `private`
}

/// Who set a label. Later cases outrank earlier ones.
public enum LabelSource: Sendable, Hashable {
    case summarizer
    /// A routing rule, by its name
    case rule(String)
    case manual
    /// `segments.json` holds a label nobody can read. It counts as private until the user sets one.
    case unreadable
}

/// A conversation's label with where it came from
public struct AppliedLabel: Sendable, Hashable {
    public var value: ConversationLabel
    public var source: LabelSource
    public var at: Date
    /// The device, `vault` or `recorder` for a manual label
    public var by: String

    public init(_ value: ConversationLabel, source: LabelSource, at: Date, by: String) {
        self.value = value
        self.source = source
        self.at = at
        self.by = by
    }

    public static let unreadable = AppliedLabel(.private, source: .unreadable, at: .distantPast, by: "")

    /// The label that holds once `new` arrives. The latest manual one wins, then rules, then the summarizer.
    public static func resolve(_ current: AppliedLabel?, _ new: AppliedLabel) -> AppliedLabel {
        guard let current else { return new }
        return (new.rank, new.at, new.by) >= (current.rank, current.at, current.by) ? new : current
    }

    private var rank: Int {
        switch source {
        case .summarizer: return 0
        case .rule: return 1
        case .manual, .unreadable: return 2
        }
    }
}

extension AppliedLabel: Codable {
    enum Keys: String, CodingKey { case value, source, rule, at, by }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        value = try c.decode(ConversationLabel.self, forKey: .value)
        switch try c.decode(String.self, forKey: .source) {
        case "summarizer": source = .summarizer
        case "rule": source = .rule(try c.decode(String.self, forKey: .rule))
        case "manual": source = .manual
        case "unreadable": source = .unreadable
        case let other: throw DecodingError.dataCorruptedError(forKey: .source, in: c, debugDescription: "unknown source \(other)")
        }
        at = ISODate.decode(c, .at) ?? .distantPast
        by = (try? c.decodeIfPresent(String.self, forKey: .by)) ?? ""
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        try c.encode(value, forKey: .value)
        switch source {
        case .summarizer: try c.encode("summarizer", forKey: .source)
        case let .rule(name):
            try c.encode("rule", forKey: .source)
            try c.encode(name, forKey: .rule)
        case .manual: try c.encode("manual", forKey: .source)
        case .unreadable: try c.encode("unreadable", forKey: .source)
        }
        try c.encode(ISODate.string(at), forKey: .at)
        try c.encode(by, forKey: .by)
    }
}

/// Decides which conversations a reader may see. Everything that builds a model request from conversations, or answers an
/// MCP client, asks here.
public struct ModelGate: Sendable, Hashable {
    /// `LLMBackend.sendsTextOffDevice`. A server on the user's own network counts as on the device.
    public let sendsTextOffDevice: Bool

    public init(sendsTextOffDevice: Bool) { self.sendsTextOffDevice = sendsTextOffDevice }

    /// An MCP client passes what it reads to its own model.
    public static let mcpClient = ModelGate(sendsTextOffDevice: true)

    public func admits(isPrivate: Bool) -> Bool { !sendsTextOffDevice || !isPrivate }
    public func admits(_ c: Conversation) -> Bool { admits(isPrivate: c.isPrivate) }

    /// The transcript lines to leave out. `file` is nil when the recording was never cut into conversations.
    public func withheld(_ lines: [ConversationFile.Line], file: ConversationFile?) -> Set<Int> {
        sendsTextOffDevice ? file?.privateLines(in: lines) ?? [] : []
    }

    /// The times of the private conversations that a text written from `file` through this gate holds nothing of. Nil when
    /// there are none, or when nobody can tell.
    public func leftOut(of file: ConversationFile?) -> [ClosedRange<Double>]? {
        guard let file, file.damage == nil else { return nil }
        let spans = (file.segments.filter { !admits($0) } + file.unheard).map(\.span)
        return spans.isEmpty ? nil : spans
    }

    /// A private conversation can't go to this model, and the user hasn't allowed it.
    public struct Refusal: Error, Equatable {
        public init() {}
    }
}
