// SPDX-License-Identifier: Apache-2.0

import Foundation

/// What OpenBean knows about one note file: its state after the last write, and the write under way
struct VaultRecord: Codable, Equatable, Sendable {
    struct State: Codable, Equatable, Sendable {
        var record: NoteSyncRecord
        /// SHA-256 of the whole file. Until OpenBean reads changes back, a file with other bytes is the user's.
        var digest: String

        var path: String { record.path }
    }

    /// Stored before the file changes, so that the next run can tell how far a run that stopped got.
    enum Step: Codable, Equatable, Sendable {
        /// The new text stands in the temporary file when this is stored.
        case write(State)
        case move(to: String)
        case remove
    }

    let id: String
    /// Nil until the first write is done
    var state: State?
    var step: Step?
    /// Where the note was before OpenBean renamed it. Links to these places still mean this note.
    var oldPaths: [String] = []
    /// A new path OpenBean decided against because the user's own notes link to the old one
    var declinedPath: String?
}

/// The records of one destination, one file each, in the library
struct VaultRecords: Sendable {
    private let folder: URL
    private(set) var all: [String: VaultRecord] = [:]
    /// Notes whose record can't be read. Nobody knows what is in their files, so OpenBean leaves them alone.
    private(set) var unreadable: Set<String> = []

    init(folder: URL) throws {
        self.folder = folder
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for name in try FileManager.default.contentsOfDirectory(atPath: folder.path) where name.hasSuffix(".json") {
            guard let id = String(name.dropLast(5)).removingPercentEncoding else { continue }
            if let record = try? JSONDecoder().decode(VaultRecord.self, from: Data(contentsOf: folder.appendingPathComponent(name))), record.id == id {
                all[id] = record
            } else {
                unreadable.insert(id)
            }
        }
    }

    subscript(id: String) -> VaultRecord? { all[id] }

    mutating func store(_ record: VaultRecord) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        try encoder.encode(record).write(to: file(record.id), options: .atomic)
        all[record.id] = record
    }

    mutating func remove(_ id: String) throws {
        try FileManager.default.removeItem(at: file(id))
        all[id] = nil
    }

    private func file(_ id: String) -> URL {
        let safe = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-")
        return folder.appendingPathComponent(id.addingPercentEncoding(withAllowedCharacters: safe)! + ".json")
    }
}
