// SPDX-License-Identifier: Apache-2.0

import Foundation

/// Files OpenBean replaced or removed in a destination. It keeps them outside the user's folder for 30 days, each in a folder
/// with the time in its name and the path the file had.
struct ReplacedFiles: Sendable {
    static let days = 30
    let folder: URL

    /// Moves a file here. Whoever still has it open goes on writing to the kept file.
    func keep(_ file: URL, from path: String, at now: Date) throws {
        try FileManager.default.moveItem(at: file, to: try place(for: path, at: now))
    }

    func keepCopy(_ data: Data, from path: String, at now: Date) throws {
        try data.write(to: try place(for: path, at: now), options: .withoutOverwriting)
    }

    func purge(at now: Date) {
        let last = Self.name(now.addingTimeInterval(-Double(Self.days) * 86_400))
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
            where name.count == last.count + 5 && name.first?.isNumber == true && name.prefix(last.count) < last {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
    }

    private func place(for path: String, at now: Date) throws -> URL {
        let tail = String((0..<4).map { _ in "abcdefghijklmnopqrstuvwxyz0123456789".randomElement()! })
        let url = folder.appendingPathComponent("\(Self.name(now))-\(tail)").appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        return url
    }

    /// Such as `2026-12-24 101500` in UTC, which sorts by time
    private static func name(_ date: Date) -> String {
        let c = Calendar(identifier: .iso8601).dateComponents(in: TimeZone(identifier: "UTC")!, from: date)
        return String(format: "%04d-%02d-%02d %02d%02d%02d", c.year!, c.month!, c.day!, c.hour!, c.minute!, c.second!)
    }
}
