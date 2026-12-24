// SPDX-License-Identifier: Apache-2.0

import Foundation

/// Saves independent versions and keeps the original files that editors may still have open.
struct ReplacedFiles: Sendable {
    static let days = 30
    let folder: URL
    private let vault: VaultFolder?
    private let recoveryDirectory: @Sendable (URL, URL) throws -> URL?
    private var records: URL { folder.deletingLastPathComponent().appendingPathComponent(".held-displacements") }
    private var local: URL { folder.deletingLastPathComponent().appendingPathComponent(".held-files") }

    private struct External: Codable {
        let bookmark: Data
        let volume: String?
        let device: dev_t
        let directory: String

        func matches(_ url: URL, _ info: stat) throws -> Bool {
            if let volume { return try ReplacedFiles.volume(url) == volume }
            return info.st_dev == device
        }
    }

    private struct Displacement: Codable {
        let external: External?
        let identity: String
        let path: String
        var since: Date
        var digest: String
        /// The file's own date when OpenBean last looked. It can lie in the future.
        var modified: Date

        /// The same bytes under another date are a new save too.
        func differs(from read: Snapshot) -> Bool { read.digest != digest || read.modified != modified }

        func save(at record: URL) throws { try JSONEncoder().encode(self).write(to: record, options: .atomic) }
    }

    private struct Snapshot {
        let bytes: Data, digest: String, stamp: VaultFolder.FileStamp, modified: Date

        static func read(_ file: URL, on device: dev_t, volume: String?, identity: String? = nil) throws -> Self? {
            func stamp(_ info: stat) -> VaultFolder.FileStamp? {
                guard info.st_dev == device, info.st_mode & S_IFMT == S_IFREG else { return nil }
                return VaultFolder.FileStamp(info, file: VaultFolder.identity(info, volume: volume))
            }
            guard let listed = try ReplacedFiles.info(file), listed.st_dev == device, listed.st_mode & S_IFMT == S_IFREG else { return nil }
            if let identity, VaultFolder.identity(listed, volume: volume) != identity { return nil }
            guard let expected = stamp(listed) else { throw POSIXError(.EAGAIN) }
            let fd = open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
            guard fd >= 0 else { throw ReplacedFiles.diskError() }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
            defer { try? handle.close() }
            var info = stat()
            guard fstat(fd, &info) == 0 else { throw ReplacedFiles.diskError() }
            guard stamp(info) == expected else { throw POSIXError(.EAGAIN) }
            let bytes = try handle.readToEnd() ?? Data()
            guard fstat(fd, &info) == 0 else { throw ReplacedFiles.diskError() }
            guard stamp(info) == expected, try ReplacedFiles.info(file).flatMap(stamp) == expected else { throw POSIXError(.EAGAIN) }
            let modified = Date(timeIntervalSince1970: Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1_000_000_000)
            return Self(bytes: bytes, digest: VaultFolder.digest(bytes), stamp: expected, modified: modified)
        }
    }

    private enum Location { case here(URL, dev_t), gone, unavailable }

    /// `state` is what OpenBean remembers about one destination.
    init(state: URL, vault: VaultFolder? = nil,
         recoveryDirectory: @escaping @Sendable (URL, URL) throws -> URL? = { try Self.externalDirectory(for: $0, store: $1) }) {
        folder = state.appendingPathComponent("replaced")
        self.vault = vault
        self.recoveryDirectory = recoveryDirectory
    }

    func keep(_ file: URL, from path: String, at now: Date, afterMove: () throws -> Void = {},
              beforeMove: () throws -> Void = {}) throws {
        let files = FileManager.default, id = UUID().uuidString
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let external = try recoveryDirectory(file, folder)
        let directory = external ?? local.appendingPathComponent(id)
        let saved = directory.appendingPathComponent(external == nil ? path : "note.md")
        let record = records.appendingPathComponent(id)
        var journaled = false
        defer { if !journaled { Self.prune(saved, in: directory) } }
        if let vault, let external {
            let root = vault.paths.key(vault.root.path).split(separator: "/")
            guard !vault.paths.key(external.resolvingSymlinksInPath().path).split(separator: "/").starts(with: root) else {
                throw POSIXError(.EXDEV)
            }
        }
        try files.createDirectory(at: saved.deletingLastPathComponent(), withIntermediateDirectories: true)
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        guard let parent = try Self.info(directory) else { throw POSIXError(.ENOENT) }
        let volume = try Self.volume(file), device = parent.st_dev
        guard let first = try Snapshot.read(file, on: device, volume: volume) else { throw POSIXError(.EXDEV) }
        let locator: External? = if external != nil {
            External(bookmark: try directory.bookmarkData(), volume: volume, device: device, directory: VaultFolder.identity(parent, volume: volume))
        } else { nil }
        var displacement = Displacement(external: locator, identity: first.stamp.file, path: path, since: now, digest: first.digest, modified: first.modified)
        try keepCopy(first.bytes, from: path, at: now)
        try files.createDirectory(at: records, withIntermediateDirectories: true)
        try displacement.save(at: record)
        journaled = true
        try beforeMove()
        guard let current = try Self.info(file), VaultFolder.identity(current, volume: volume) == displacement.identity else {
            throw POSIXError(.EAGAIN)
        }
        try Self.rename(file, to: saved)
        try afterMove()
        do {
            guard let latest = try Snapshot.read(saved, on: device, volume: volume, identity: displacement.identity) else {
                throw POSIXError(.EAGAIN)
            }
            if displacement.differs(from: latest) {
                try keepCopy(latest.bytes, from: path, at: now)
                (displacement.digest, displacement.modified) = (latest.digest, latest.modified)
                try displacement.save(at: record)
            }
        } catch {
            if let current = try Self.info(saved), VaultFolder.identity(current, volume: volume) == displacement.identity {
                try Self.rename(saved, to: file)
                try files.removeItem(at: record)
                journaled = false
            }
            throw error
        }
    }

    private static func externalDirectory(for file: URL, store: URL) throws -> URL? {
        guard let source = try info(file), let destination = try info(store) else { throw POSIXError(.ENOENT) }
        guard source.st_dev != destination.st_dev else { return nil }
        return try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: file, create: true)
    }

    private static func rename(_ file: URL, to path: URL) throws {
        guard renamex_np(file.path, path.path, UInt32(RENAME_EXCL)) == 0 else { throw diskError() }
    }

    private static func info(_ file: URL) throws -> stat? {
        var info = stat()
        if lstat(file.path, &info) == 0 { return info }
        if errno == ENOENT || errno == ENOTDIR { return nil }
        throw diskError()
    }

    private static func volume(_ file: URL) throws -> String? {
        try file.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString
    }

    private static func diskError() -> POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }

    private static func unlink(_ file: URL) throws {
        guard Darwin.unlink(file.path) == 0 else { throw diskError() }
    }

    private static func prune(_ file: URL, in directory: URL) {
        var parent = file.deletingLastPathComponent()
        while parent.pathComponents.count >= directory.pathComponents.count, rmdir(parent.path) == 0 {
            parent.deleteLastPathComponent()
        }
    }

    /// Renews the newest version of this path if its bytes are the same.
    func keepCopy(_ data: Data, from path: String, at now: Date) throws {
        try saveVersion(data, from: path, at: now)
    }

    private func saveVersion(_ data: Data, from path: String, at now: Date, restoring identity: String? = nil) throws {
        let files = FileManager.default, key = Self.key(path), date = Self.name(now)
        let names: [String]
        do { names = try files.contentsOfDirectory(atPath: folder.path) }
        catch CocoaError.fileReadNoSuchFile { names = [] }
        let versions = names.filter { Self.isVersion($0) && $0.hasSuffix(key) }.sorted(by: >)
        func holdsBytes(_ version: String) -> Bool { holds(data, version, at: path, besides: identity) }
        let latest = versions.first { name in
            (try? Self.info(folder.appendingPathComponent(name).appendingPathComponent(path))) != nil
        }
        if let latest, holdsBytes(latest) {
            if latest.prefix(date.count) < date {
                let renewed = date + latest.dropFirst(date.count)
                try files.moveItem(at: folder.appendingPathComponent(latest), to: folder.appendingPathComponent(renewed))
            }
            return
        }
        if identity != nil, versions.contains(where: { $0 != latest && $0.prefix(date.count) >= date && holdsBytes($0) }) { return }
        let version = version(for: key, date: date)
        let saved = try place(for: path, in: version)
        do { try data.write(to: saved, options: .atomic) }
        catch {
            try? files.removeItem(at: version)
            throw error
        }
    }

    /// Whether this version has the bytes, in another file than the one with `identity`
    private func holds(_ data: Data, _ version: String, at path: String, besides identity: String?) -> Bool {
        let file = folder.appendingPathComponent(version).appendingPathComponent(path)
        guard let identity else { return (try? Data(contentsOf: file)) == data }
        guard let info = try? Self.info(file),
              let saved = try? Snapshot.read(file, on: info.st_dev, volume: Self.volume(file)),
              saved.stamp.file != identity else { return false }
        return saved.bytes == data
    }

    func purge(at now: Date, beforeRecheck: () throws -> Void = {}) {
        let cutoff = now.addingTimeInterval(-Double(Self.days) * 86_400)
        let files = FileManager.default, last = Self.name(cutoff)
        if let names = try? Self.names(in: records) {
            // Listed once, because a note that changes many times a day has hundreds of versions.
            let versions = Dictionary(grouping: ((try? Self.names(in: folder)) ?? []).filter(Self.isVersion).sorted()) { String($0.suffix(17)) }
            for id in names {
                try? recover(records.appendingPathComponent(id), listed: versions, until: cutoff, at: now, beforeRecheck: beforeRecheck)
            }
            for id in (try? Self.names(in: local)) ?? [] where !names.contains(id) {
                try? recoverOrphan(local.appendingPathComponent(id), at: now)
            }
        }
        for name in (try? Self.names(in: folder)) ?? []
            where Self.isVersion(name) && name.prefix(last.count) < last {
            try? files.removeItem(at: folder.appendingPathComponent(name))
        }
    }

    private static func names(in directory: URL) throws -> Set<String> {
        do { return Set(try FileManager.default.contentsOfDirectory(atPath: directory.path)) }
        catch CocoaError.fileReadNoSuchFile { return [] }
    }

    private func location(of external: External) throws -> Location {
        if let url = VaultSync.resolve(external.bookmark)?.url, let info = try Self.info(url),
           info.st_mode & S_IFMT == S_IFDIR, try external.matches(url, info),
           VaultFolder.identity(info, volume: external.volume) == external.directory { return .here(url, info.st_dev) }
        for mount in FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: [.volumeUUIDStringKey], options: []) ?? [] {
            if let info = try? Self.info(mount), (try? external.matches(mount, info)) == true { return .gone }
        }
        return .unavailable
    }

    private func recover(_ record: URL, listed versions: [String: [String]], until cutoff: Date, at now: Date, beforeRecheck: () throws -> Void) throws {
        var saved = try JSONDecoder().decode(Displacement.self, from: Data(contentsOf: record))
        let files = FileManager.default, localDirectory = local.appendingPathComponent(record.lastPathComponent)
        let directory: URL, device: dev_t, volume: String?
        if let external = saved.external {
            switch try location(of: external) {
            case .unavailable: return
            case .gone: return try files.removeItem(at: record)
            case .here(let url, let disk): (directory, device, volume) = (url, disk, external.volume)
            }
        } else {
            guard let info = try Self.info(localDirectory) else { return try files.removeItem(at: record) }
            (directory, device, volume) = (localDirectory, info.st_dev, try Self.volume(localDirectory))
        }

        let file = directory.appendingPathComponent(saved.external == nil ? saved.path : "note.md")
        let read = try Snapshot.read(file, on: device, volume: volume, identity: saved.external.map { _ in saved.identity })
        func keepNewSave(_ read: Snapshot) throws {
            guard saved.differs(from: read) else { return }
            // A copied library has another file here, and the saved version may be its only text.
            let isCopy = read.stamp.file != saved.identity
            try saveVersion(read.bytes, from: saved.path, at: now, restoring: isCopy ? read.stamp.file : nil)
            (saved.digest, saved.since, saved.modified) = (read.digest, now, read.modified)
            try saved.save(at: record)
        }
        if let read, saved.external == nil || read.stamp.file == saved.identity {
            try keepNewSave(read)
            if saved.since >= cutoff {
                // A restored library can lack this version even when the file on another disk is still the same one.
                let date = Self.name(saved.since)
                // The oldest version since then is nearly always the one, so this reads one file and not all the newer ones.
                let isSaved = versions[Self.key(saved.path), default: []].contains {
                    $0.prefix(date.count) >= date && holds(read.bytes, $0, at: saved.path, besides: read.stamp.file)
                }
                if !isSaved { try saveVersion(read.bytes, from: saved.path, at: saved.since, restoring: read.stamp.file) }
                guard read.stamp.file != saved.identity else { return }
            }
            try beforeRecheck()
            guard try retire(file, matching: read, on: device, volume: volume, orKeep: keepNewSave) else { return }
        }
        guard try Self.info(directory)?.st_dev == device else { return }
        Self.prune(file, in: directory)
        try files.removeItem(at: record)
    }

    private func recoverOrphan(_ directory: URL, at now: Date) throws {
        guard let info = try Self.info(directory), info.st_mode & S_IFMT == S_IFDIR else { return }
        let volume = try Self.volume(directory)
        for path in try FileManager.default.subpathsOfDirectory(atPath: directory.path).sorted(by: >) {
            let file = directory.appendingPathComponent(path)
            if let read = try Snapshot.read(file, on: info.st_dev, volume: volume) {
                try saveVersion(read.bytes, from: path, at: now, restoring: read.stamp.file)
                _ = try retire(file, matching: read, on: info.st_dev, volume: volume) {
                    try saveVersion($0.bytes, from: path, at: now, restoring: $0.stamp.file)
                }
            } else {
                _ = rmdir(file.path)
            }
        }
        _ = rmdir(directory.path)
    }

    /// Deletes the file if it is still what `read` found. A save since then goes to `orKeep`, because the next one can replace it.
    private func retire(_ file: URL, matching read: Snapshot, on device: dev_t, volume: String?,
                        orKeep keep: (Snapshot) throws -> Void) throws -> Bool {
        guard let final = try Snapshot.read(file, on: device, volume: volume, identity: read.stamp.file) else { return false }
        guard final.stamp == read.stamp, final.modified == read.modified, final.digest == read.digest else {
            try keep(final)
            return false
        }
        try Self.unlink(file)
        return true
    }

    private func version(for key: String, date: String) -> URL {
        let tail = String((0..<4).map { _ in "abcdefghijklmnopqrstuvwxyz0123456789".randomElement()! })
        // Copies of one second sort in the order they were made.
        let order = String(format: "%020lld", Int64(Date.now.timeIntervalSince1970 * 1_000_000))
        return folder.appendingPathComponent("\(date)-\(order)-\(tail)\(key)")
    }

    private func place(for path: String, in version: URL) throws -> URL {
        let files = FileManager.default
        if mkdir(version.path, 0o700) != 0 {
            guard errno == ENOENT else { throw Self.diskError() }
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
            guard mkdir(version.path, 0o700) == 0 else { throw Self.diskError() }
        }
        let url = version.appendingPathComponent(path)
        do { try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true) }
        catch {
            try? files.removeItem(at: version)
            throw error
        }
        return url
    }

    /// Whether this is the name of a version: its date, its order, four random characters and the key of its path
    private static func isVersion(_ name: String) -> Bool { name.utf8.count == 60 && name.first?.isNumber == true }

    private static func key(_ path: String) -> String { "-" + VaultFolder.digest(Data(path.utf8)).prefix(16) }

    /// Such as `2026-12-24 101500` in UTC, which sorts by time
    private static func name(_ date: Date) -> String {
        let c = Calendar(identifier: .iso8601).dateComponents(in: TimeZone(identifier: "UTC")!, from: date)
        return String(format: "%04d-%02d-%02d %02d%02d%02d", c.year!, c.month!, c.day!, c.hour!, c.minute!, c.second!)
    }
}
