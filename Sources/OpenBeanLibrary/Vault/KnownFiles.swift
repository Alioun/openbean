// SPDX-License-Identifier: Apache-2.0

import Foundation

/// The paths and moves of files in one destination.
struct KnownFiles: Codable, Equatable, Sendable {
    /// The file at each place when OpenBean last listed the folder (`VaultFolder.FileStamp.file`)
    private(set) var files: [String: String] = [:]
    /// Identities seen at unread paths, used only to carry earlier evidence through replacements.
    var unreadAt: [String: String]?
    /// The last places of files that are gone. Such a file can come back under any name until another one is at its place, or it is one that
    /// only iCloud has now.
    private(set) var missing: [String: Set<String>] = [:]
    /// The new places of files, by the key of the old one. The records don't all know yet.
    private(set) var moves: [String: Set<String>] = [:]
    /// Counts the listings, so that a record can tell what came before what.
    private(set) var listing = 0
    /// Where an observation identified a file as an original of this destination, by identity.
    var originals: [String: String] = [:]
    /// Notes another destination knows that a file without an id here could be.
    var externalIDs: Set<String> = []

    var identities: Set<String> { Set(files.values).union(missing.keys) }
    var evidenceIdentities: Set<String> { identities.union((unreadAt ?? [:]).values) }

    func lastAt(_ disk: VaultPaths) -> [String: String] {
        Dictionary((unreadAt ?? [:]).map { (disk.key($0.key), $0.value) } + files.map { (disk.key($0.key), $0.value) } + missing.flatMap { file, paths in
            paths.map { (disk.key($0), file) }
        }, uniquingKeysWith: { first, _ in first })
    }

    static func saved(in state: URL) throws -> Data? {
        do { return try Data(contentsOf: state.appendingPathComponent("known-files.json")) }
        catch CocoaError.fileReadNoSuchFile { return nil }
    }

    /// Takes in a new list of the folder's files. `placed` has the files that OpenBean itself wrote or moved since the last one.
    func listed(_ found: [String: VaultFolder.FileStamp?], placed: [(path: String, file: String)], on disk: VaultPaths,
                consumePlacements: Bool = false) -> KnownFiles {
        let now = found.compactMapValues { $0 }.mapValues(\.file).merging(files.filter { found[$0.key] == .some(nil) }) { new, _ in new }
        guard now != files || consumePlacements else { return self }
        // Hard links give a file more than one place.
        func places(_ files: [String: String]) -> [String: Set<String>] { Dictionary(files.map { ($1, [$0]) }, uniquingKeysWith: { $0.union($1) }) }
        let after = places(now)
        var before = places(files).merging(missing) { $0.union($1) }
        for (path, file) in placed { before[file] = [path] }

        var next = self
        next.listing += 1
        next.files = now
        // OpenBean and other apps replace a file whenever they save it, and then another one is at its place.
        next.missing = before.filter { file, old in after[file] == nil && (!Self.isCertain(found) || old.contains { now[$0] == nil }) }
        for (file, new) in after {
            let old = before[file] ?? []
            // What a place has gained goes for the file's other places too, as when the user saves a note anew and links to the new file.
            for path in old.union(new) {
                let others = new.filter { !disk.same($0, path) && !(old.contains($0) && old.contains(path)) }
                if !others.isEmpty { next.moves[disk.key(path), default: []].formUnion(others) }
            }
        }
        next.originals = originals.filter { after[$0.key] != nil || next.missing[$0.key] != nil }
        return next
    }

    /// Whether the list tells which file is where
    static func isCertain(_ found: [String: VaultFolder.FileStamp?]) -> Bool { found.values.allSatisfy { $0 != nil } }

    mutating func finishMoves() { moves = [:] }
}
