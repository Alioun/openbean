// SPDX-License-Identifier: Apache-2.0

import Foundation
import os

/// Resolves local links off the writer's thread. A scan can take longer than half a second as long as it keeps progressing.
struct VaultLinkLookup {
    private static let slots = DispatchSemaphore(value: 4)
    private static let queue = DispatchQueue(label: "dev.openbean.vault.links", qos: .userInitiated, attributes: .concurrent)
    private static let busy = OSAllocatedUnfairLock<[String: DispatchGroup]>(initialState: [:])
    private static let stall = DispatchTimeInterval.milliseconds(500)

    private struct Stalled: Error {}

    struct Progress: Sendable {
        private struct State {
            var deadline = DispatchTime.now() + stall
            var cancelled = false
        }

        private let state = OSAllocatedUnfairLock(initialState: State())

        func advance() throws {
            try state.withLock {
                guard !$0.cancelled else { throw Stalled() }
                $0.deadline = .now() + stall
            }
        }

        func deadline() throws -> DispatchTime {
            try state.withLock {
                guard !$0.cancelled, DispatchTime.now() < $0.deadline else {
                    $0.cancelled = true
                    throw Stalled()
                }
                return $0.deadline
            }
        }

        /// Only a lookup actually touching a volume holds its place. Waiters leave when their own scan stalls.
        func onVolume<T>(_ volume: String, _ read: () throws -> T) throws -> T {
            while true {
                let deadline = try deadline()
                let own = DispatchGroup()
                let earlier = busy.withLock { active -> DispatchGroup? in
                    if let earlier = active[volume] { return earlier }
                    own.enter()
                    active[volume] = own
                    return nil
                }
                if let earlier {
                    guard earlier.wait(timeout: deadline) == .success else { throw Stalled() }
                    continue
                }
                defer {
                    busy.withLock { $0[volume] = nil }
                    own.leave()
                }
                let value = try read()
                try advance()
                return value
            }
        }
    }

    static func follows(_ targets: Set<String>, to path: String, on paths: VaultPaths) -> Bool? {
        guard !targets.isEmpty else { return false }
        return whileProgressing { progress in
            var resolver = Self(progress: progress)
            let expected = try paths.key(NoteLink.withoutExtension(resolver.resolve(path).path))
            for target in targets {
                if try paths.key(NoteLink.withoutExtension(resolver.resolve(target).path)) == expected { return true }
                try progress.advance()
            }
            return false
        }
    }

    /// Whether one of these links leads to a file or folder from its old place and not from its new one. Nil when a volume doesn't answer.
    static func breaks(_ links: [(old: String, new: String)], on paths: VaultPaths) -> Bool? {
        guard !links.isEmpty else { return false }
        return whileProgressing { progress in
            var resolver = Self(progress: progress)
            for link in links {
                let target = try resolver.resolve(link.old).path
                if try paths.key(target) != paths.key(resolver.resolve(link.new).path), try resolver.exists(target) { return true }
                try progress.advance()
            }
            return false
        }
    }

    /// A file that is only in iCloud can have a placeholder in its place.
    private func exists(_ path: String) throws -> Bool {
        let url = URL(fileURLWithPath: path), placeholder = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).icloud").path
        return try progress.onVolume(volume(of: path)) {
            for path in [path, placeholder] {
                var info = stat()
                if lstat(path, &info) == 0 { return true }
                guard errno == ENOENT || errno == ENOTDIR else { throw Stalled() }
            }
            return false
        }
    }

    /// Where a symbolic link leads
    struct File: Sendable {
        var path: String
        /// Its key in the user's folder. Nil when it is somewhere else.
        var place: String?
        /// Nil when no file is there
        var data: Data?
    }

    /// Reads the files behind symbolic links in the folder at `root`. Nil when a volume doesn't answer or a file is only in iCloud,
    /// after it asked for all of those.
    static func read(_ links: Set<String>, in root: String, on paths: VaultPaths) -> [String: File]? {
        guard !links.isEmpty else { return [:] }
        return whileProgressing { progress in
            var resolver = Self(progress: progress), files: [String: File] = [:], isComplete = true
            let folder = try paths.key(resolver.resolve(root).path) + "/"
            for link in links {
                let path = try resolver.resolve(root + "/" + link).path, key = paths.key(path)
                do {
                    files[link] = File(path: path, place: key.hasPrefix(folder) ? String(key.dropFirst(folder.count)) : nil, data: try resolver.contents(of: path))
                } catch is NotDownloaded { isComplete = false }
            }
            return isComplete ? files : nil
        } ?? nil
    }

    private struct NotDownloaded: Error {}

    /// Reads a file in parts, because a large one can take longer than a volume may stall.
    private func contents(of path: String) throws -> Data? {
        let volume = volume(of: path), url = URL(fileURLWithPath: path)
        let file = try progress.onVolume(volume) { () -> FileHandle? in
            var info = stat()
            guard stat(path, &info) == 0 else {
                guard errno == ENOENT || errno == ENOTDIR else { throw Stalled() }
                guard stat(url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).icloud").path, &info) == 0 else { return nil }
                try? FileManager.default.startDownloadingUbiquitousItem(at: url)
                throw NotDownloaded()
            }
            guard info.st_flags & UInt32(SF_DATALESS) == 0 else {
                try? FileManager.default.startDownloadingUbiquitousItem(at: url)
                throw NotDownloaded()
            }
            return info.st_mode & S_IFMT == S_IFREG ? try FileHandle(forReadingFrom: url) : nil
        }
        guard let file else { return nil }
        var data = Data()
        while let part = try progress.onVolume(volume, { try file.read(upToCount: 1 << 20) }), !part.isEmpty { data += part }
        return data
    }

    static func whileProgressing<T: Sendable>(_ work: @escaping @Sendable (Progress) throws -> T) -> T? {
        guard slots.wait(timeout: .now() + stall) == .success else { return nil }
        let progress = Progress()
        let result = OSAllocatedUnfairLock<T?>(initialState: nil)
        let lookup = DispatchWorkItem {
            defer { slots.signal() }
            let found = try? work(progress)
            result.withLock { $0 = found }
        }
        queue.async(execute: lookup)
        while let deadline = try? progress.deadline() {
            if lookup.wait(timeout: deadline) == .success { return result.withLock { $0 } }
        }
        return nil
    }

    private struct Path {
        let path: String
        let isDirectory: Bool
    }

    private let progress: Progress
    private let mounts = Self.mountPoints()
    private var directories: [String: Path] = ["": Path(path: "/", isDirectory: true)]

    private init(progress: Progress) { self.progress = progress }

    /// The kernel's cached mount table can be read without contacting the volumes.
    private static func mountPoints() -> [String] {
        let count = getfsstat(nil, 0, MNT_NOWAIT)
        guard count > 0 else { return [] }
        var entries: [statfs] = Array(repeating: .init(), count: Int(count))
        let found = entries.withUnsafeMutableBufferPointer {
            getfsstat($0.baseAddress, Int32($0.count * MemoryLayout<statfs>.stride), MNT_NOWAIT)
        }
        let paths = entries.prefix(max(0, Int(found))).map { entry in
            withUnsafeBytes(of: entry.f_mntonname) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        }
        return paths.filter { $0 != "/" }.map { $0.lowercased() }.sorted { $0.count > $1.count }
    }

    private func volume(of path: String) -> String {
        let key = path.lowercased()
        return mounts.first { key == $0 || key.hasPrefix($0 + "/") } ?? "/"
    }

    private mutating func resolve(_ path: String, asDirectory: Bool = false, redirects: Int = 0) throws -> Path {
        var trimmed = path.drop(while: { $0 == "/" })
        while trimmed.last == "/" { trimmed.removeLast() }
        let key = String(trimmed)
        if let seen = directories[key] { return seen }
        let slash = key.lastIndex(of: "/")
        let name = slash.map { String(key[key.index(after: $0)...]) } ?? key
        let parent = try resolve(slash.map { String(key[..<$0]) } ?? "", asDirectory: true, redirects: redirects)
        let resolved: Path
        switch name {
        case ".": resolved = parent
        case "..":
            let ancestor = parent.path.lastIndex(of: "/").map { String(parent.path[..<$0]) } ?? ""
            resolved = Path(path: ancestor.isEmpty ? "/" : ancestor, isDirectory: true)
        default:
            let candidate = parent.path == "/" ? "/" + name : parent.path + "/" + name
            resolved = try inspect(candidate, in: parent, redirects: redirects)
        }
        if asDirectory { directories[key] = resolved }
        return resolved
    }

    private mutating func inspect(_ path: String, in parent: Path, redirects: Int) throws -> Path {
        guard parent.isDirectory else { return Path(path: path, isDirectory: false) }
        let result = try progress.onVolume(volume(of: path)) { () -> (isDirectory: Bool, destination: String?) in
            var info = stat()
            guard lstat(path, &info) == 0 else {
                if errno == ENOENT || errno == ENOTDIR { return (false, nil) }
                throw Stalled()
            }
            if info.st_mode & S_IFMT == S_IFLNK {
                return (false, try FileManager.default.destinationOfSymbolicLink(atPath: path))
            }
            return (info.st_mode & S_IFMT == S_IFDIR, nil)
        }
        guard let destination = result.destination else { return Path(path: path, isDirectory: result.isDirectory) }
        guard redirects < 32 else { throw Stalled() }
        let target = destination.hasPrefix("/") ? destination : parent.path + "/" + destination
        return try resolve(target, redirects: redirects + 1)
    }
}
