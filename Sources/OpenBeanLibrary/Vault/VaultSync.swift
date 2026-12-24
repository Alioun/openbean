// SPDX-License-Identifier: Apache-2.0

import Foundation

/// Does all work in the users' folders on a thread of its own. A slow disk or iCloud keeps only this waiting.
public actor VaultSync {
    private let queue = DispatchSerialQueue(label: "dev.openbean.vault", qos: .utility)
    public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    private let library: URL
    private var writers: [String: VaultWriter] = [:]

    /// `library` is the folder with OpenBean's recordings.
    public init(library: URL) { self.library = library }

    /// The library's folder with everything OpenBean remembers about destinations
    static func states(in library: URL) -> URL { library.appendingPathComponent("vaults") }

    /// Sets up a folder the user picked. Throws a `VaultProblem` when OpenBean can't write there, and changes nothing in it.
    ///
    /// A folder that OpenBean wrote to before keeps its records, so that picking it again doesn't write every note twice.
    public func connect(_ folder: URL, kind: NoteDestination.Kind, names: NoteNames, since: Date,
                        others: [NoteDestination] = []) throws -> NoteDestination {
        let vault = VaultFolder(folder)
        try vault.check(kind: kind)
        let inUse = others.filter(\.isOn)
        for var other in inUse {
            if let root = try? Self.resolve(&other), VaultFolder(root).root == vault.root { throw VaultProblem.alreadyUsed }
        }
        let id = earlierID(in: vault, except: Set(inUse.map(\.id))) ?? String(UUID().uuidString.lowercased().prefix(8))
        return NoteDestination(id: id, kind: kind, bookmark: try folder.bookmarkData(), path: vault.root.path, names: names, since: since)
    }

    /// Turns a destination on again after the user turned it off.
    public func reconnect(_ destination: NoteDestination, since: Date, others: [NoteDestination] = []) throws -> NoteDestination {
        var found = destination
        return try connect(Self.resolve(&found), kind: found.kind, names: found.names, since: since, others: others)
    }

    /// The ids of the notes OpenBean wrote to this destination. Looks into the library only, so it also works without the folder.
    public func ids(of destination: String) throws -> Set<String> {
        if let writer = writers[destination] { return writer.ids }
        return try Set(VaultRecords(folder: Self.states(in: library).appendingPathComponent(destination).appendingPathComponent("notes")).all.keys)
    }

    private func earlierID(in vault: VaultFolder, except inUse: Set<String>) -> String? {
        let states = Self.states(in: library)
        return ((try? FileManager.default.contentsOfDirectory(atPath: states.path)) ?? []).sorted().first { id in
            guard !id.hasPrefix("."), !inUse.contains(id), let records = try? VaultRecords(folder: states.appendingPathComponent(id).appendingPathComponent("notes")) else { return false }
            return records.all.values.contains { record in
                guard let path = record.state?.path, let data = try? vault.readUncoordinated(path) else { return false }
                return NoteDocument(utf8: data)?.property("openbean_id") == .text(record.id)
            }
        }
    }

    /// Writes the notes, all in one run. `removing` and `detaching` get the ids of the notes OpenBean wrote here before.
    /// Returns the destination too, whose folder may have moved.
    public func sync(_ destination: NoteDestination, removing: @Sendable (Set<String>) -> [String] = { _ in [] },
                     detaching: @Sendable (Set<String>) -> [String] = { _ in [] },
                     notes: @Sendable () -> [VaultNote]) throws -> (report: VaultReport, destination: NoteDestination) {
        var found = destination
        let root = try Self.resolve(&found)
        let isScoped = root.startAccessingSecurityScopedResource()
        defer { if isScoped { root.stopAccessingSecurityScopedResource() } }
        let folder = VaultFolder(root)
        try folder.check(kind: destination.kind)
        var writer: VaultWriter
        if let known = writers[destination.id], known.folder.root == folder.root, known.kind == destination.kind {
            writer = known
        } else {
            writer = try VaultWriter(root: root, kind: destination.kind, state: Self.states(in: library).appendingPathComponent(destination.id))
        }
        // The writer's memory may be ahead of its files after an error, so only a run that went through keeps it.
        writers[destination.id] = nil
        let ids = writer.ids, report = try writer.sync(notes(), removing: removing(ids), detaching: detaching(ids))
        writers[destination.id] = writer
        return (report, found)
    }

    /// Finds the folder, also after the user moved or renamed it. Never asks the user and never mounts a disk.
    private static func resolve(_ destination: inout NoteDestination) throws -> URL {
        #if os(macOS)
        let options: URL.BookmarkResolutionOptions = [.withoutUI, .withoutMounting]
        #else
        let options: URL.BookmarkResolutionOptions = .withoutUI
        #endif
        var isStale = false
        guard let url = try? URL(resolvingBookmarkData: destination.bookmark, options: options, bookmarkDataIsStale: &isStale) else {
            // An old folder that iCloud removed from the device leaves a placeholder.
            try VaultFolder(URL(fileURLWithPath: destination.path)).check(kind: destination.kind)
            throw VaultProblem.missing
        }
        if isStale, let new = try? url.bookmarkData() { destination.bookmark = new }
        destination.path = VaultFolder(url).root.path
        return url
    }
}
