// SPDX-License-Identifier: Apache-2.0

import Foundation

/// The id a to-do keeps for its whole life, written as `ob-` and six lowercase letters or digits.
/// In Markdown it ends the to-do's line as the block id `^ob-7k3f9a`.
public struct TodoID: Hashable, Sendable, Codable, CustomStringConvertible {
    public let rawValue: String

    public init?(_ s: String) {
        let body = s.dropFirst(3)
        guard s.hasPrefix("ob-"), body.utf8.count == 6, body.utf8.allSatisfy(Self.alphabet.contains) else { return nil }
        rawValue = s
    }

    /// Six characters, so two devices that create ids offline are unlikely to meet. Callers still check for a taken id.
    public static func random(using rng: inout some RandomNumberGenerator) -> TodoID {
        let body = (0..<6).map { _ in Self.alphabet.randomElement(using: &rng)! }
        return TodoID("ob-" + String(decoding: body, as: UTF8.self))!
    }

    public static func random() -> TodoID {
        var rng = SystemRandomNumberGenerator()
        return random(using: &rng)
    }

    public var description: String { rawValue }

    private static let alphabet = Array("abcdefghijklmnopqrstuvwxyz0123456789".utf8)

    public init(from decoder: Decoder) throws {
        let s = try decoder.singleValueContainer().decode(String.self)
        guard let id = TodoID(s) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "bad to-do id"))
        }
        self = id
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(rawValue)
    }
}

public enum TodoStatus: String, Codable, Sendable, Hashable {
    case open, done, cancelled
}

/// A calendar day without a time zone, `yyyy-MM-dd`, as Markdown and task apps write a due date.
public struct CalendarDay: Hashable, Sendable, Codable, Comparable, CustomStringConvertible {
    public let year, month, day: Int

    /// Accepts only days that exist: `2026-02-30` is nil.
    public init?(_ s: String) {
        let p = s.split(separator: "-", omittingEmptySubsequences: false)
        guard p.map(\.count) == [4, 2, 2], s.utf8.allSatisfy({ $0 == 45 || (48...57).contains($0) }),
              let y = Int(p[0]), let m = Int(p[1]), let d = Int(p[2]) else { return nil }
        let wanted = DateComponents(calendar: Self.gregorian, year: y, month: m, day: d)
        guard y > 0, wanted.isValidDate else { return nil }
        year = y
        month = m
        day = d
    }

    public var description: String { String(format: "%04d-%02d-%02d", year, month, day) }
    public static func < (a: Self, b: Self) -> Bool { (a.year, a.month, a.day) < (b.year, b.month, b.day) }

    private static let gregorian = Calendar(identifier: .gregorian)

    public init(from decoder: Decoder) throws {
        let s = try decoder.singleValueContainer().decode(String.self)
        guard let d = CalendarDay(s) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "bad day"))
        }
        self = d
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(description)
    }
}

/// A value that can change in more than one place: when it changed, and which device or app changed it.
public struct Stamped<Value> {
    public var value: Value
    public var at: Date
    /// A device id, `vault`, or a task app's name
    public var by: String

    public init(_ value: Value, at: Date, by: String) {
        self.value = value
        self.at = at
        self.by = by
    }

    /// The later change wins. At the same instant the greater `by` wins, so every device picks the same one.
    public func merged(with other: Self) -> Self {
        (other.at, other.by) > (at, by) ? other : self
    }
}

extension Stamped: Sendable where Value: Sendable {}
extension Stamped: Equatable where Value: Equatable {}
extension Stamped: Hashable where Value: Hashable {}
extension Stamped: Codable where Value: Codable {}
