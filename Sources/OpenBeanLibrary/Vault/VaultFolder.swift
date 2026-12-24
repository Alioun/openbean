// SPDX-License-Identifier: Apache-2.0

import CryptoKit
import Foundation

/// The user's folder on disk. Every path starts at that folder and is in Unicode NFC. Nothing here creates the folder itself.
struct VaultFolder: Sendable {
    let root: URL

    init(_ root: URL) { self.root = root.resolvingSymlinksInPath() }

    func url(_ path: String) -> URL {
        path.split(separator: "/").reduce(root) { $0.appendingPathComponent(String($1), isDirectory: false) }
    }

    static func digest(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

    // MARK: Checks

    /// Throws unless OpenBean can write to the folder without risk. Changes nothing.
    func check(kind: NoteDestination.Kind) throws {
        guard !root.pathComponents.contains(where: { $0 == ".Trash" || $0 == ".Trashes" }) else { throw VaultProblem.missing }
        guard try isFolder("") else { throw VaultProblem.missing }
        guard access(root.path, R_OK | X_OK) == 0, (try? FileManager.default.contentsOfDirectory(atPath: root.path)) != nil else {
            throw VaultProblem.unreadable
        }
        if kind == .obsidian, try !isFolder(".obsidian") { throw VaultProblem.notAVault }
        try checkWritable("")
        if try isFolder(NoteNames.root) {
            try checkWritable(NoteNames.root)
            for name in try contents(of: NoteNames.root) where !name.lowercased().hasSuffix(".md") {
                let path = "\(NoteNames.root)/\(name)"
                if try info(path).map({ $0.st_mode & S_IFMT == S_IFDIR }) == true { try checkWritable(path) }
            }
        }
        let volume = try? URL(fileURLWithPath: root.path).resourceValues(forKeys: [.volumeSupportsSwapRenamingKey, .volumeSupportsExclusiveRenamingKey])
        guard volume?.volumeSupportsSwapRenaming == true, volume?.volumeSupportsExclusiveRenaming == true else { throw VaultProblem.unsafeDisk }
    }

    private func checkWritable(_ path: String) throws {
        guard access(url(path).path, W_OK | X_OK) == 0 else { throw VaultProblem.readOnly(path) }
    }

    /// False when nothing is there. Throws when it is a file or not on this device.
    private func isFolder(_ path: String) throws -> Bool {
        guard let info = try info(path) else { return false }
        guard info.st_mode & S_IFMT == S_IFDIR else {
            if path.isEmpty { return false }
            throw VaultProblem.blocked(path)
        }
        return true
    }

    /// Nil when nothing is there. Throws when iCloud has only a placeholder.
    private func info(_ path: String) throws -> stat? {
        let url = url(path)
        var info = stat()
        if stat(url.path, &info) == 0 {
            // Reading such a file or folder would wait for the network.
            guard info.st_flags & UInt32(SF_DATALESS) == 0 else { throw notDownloaded(path) }
            return info
        }
        guard errno == ENOENT || errno == ENOTDIR else { throw VaultProblem.unreadable }
        let placeholder = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).icloud")
        if stat(placeholder.path, &info) == 0 { throw notDownloaded(path) }
        return nil
    }

    /// Asks iCloud for the file, so that a later try finds it.
    private func notDownloaded(_ path: String) -> VaultProblem {
        try? FileManager.default.startDownloadingUbiquitousItem(at: url(path))
        return .notDownloaded(path)
    }

    // MARK: Reading

    func exists(_ path: String) throws -> Bool { try info(path) != nil }

    /// Nil when the file doesn't exist
    func read(_ path: String) throws -> Data? {
        guard try exists(path) else { return nil }
        return try coordinate(reading: url(path)) { try Data(contentsOf: $0) }
    }

    /// The same inside `coordinate(writing:)`, which waits forever when the same file is coordinated a second time.
    func readUncoordinated(_ path: String) throws -> Data? {
        try exists(path) ? Data(contentsOf: url(path)) : nil
    }

    func digest(_ path: String) throws -> String? { try readUncoordinated(path).map(Self.digest) }

    /// The names in a folder, without hidden ones. A placeholder of iCloud counts under the file's own name.
    func contents(of path: String) throws -> [String] {
        guard try exists(path) else { return [] }
        return try FileManager.default.contentsOfDirectory(atPath: url(path).path).compactMap { name in
            if name.hasPrefix("."), name.hasSuffix(".icloud") { return String(name.dropFirst().dropLast(7)) }
            return name.hasPrefix(".") ? nil : name
        }.map(\.precomposedStringWithCanonicalMapping)
    }

    /// The Markdown files in a folder and the folders in it. Skips hidden folders.
    func notes(in path: String = "") throws -> [String] {
        try contents(of: path).flatMap { name -> [String] in
            let item = path.isEmpty ? name : "\(path)/\(name)"
            if name.lowercased().hasSuffix(".md") { return [item] }
            var info = stat()
            guard lstat(url(item).path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return [] }
            return try notes(in: item)
        }
    }

    // MARK: Writing

    /// Creates a folder inside the user's folder, one level at a time, so that a missing vault never comes into being here.
    func createFolder(_ path: String) throws {
        var made = ""
        for part in path.split(separator: "/") {
            made += made.isEmpty ? String(part) : "/\(part)"
            if try isFolder(made) { continue }
            try FileManager.default.createDirectory(at: url(made), withIntermediateDirectories: false)
        }
    }

    /// The file next to a note that holds the new text before the swap and the old text after it. Obsidian doesn't show hidden files.
    static func temporary(for path: String, id: String) -> String {
        let folder = path.split(separator: "/").dropLast().joined(separator: "/")
        return "\(folder)/.openbean-\(digest(Data(id.utf8)).prefix(12)).md"
    }

    /// The files with such a name in OpenBean's folders
    func temporaries() throws -> [String] {
        guard try exists(NoteNames.root) else { return [] }
        let folders = try contents(of: NoteNames.root).map { "\(NoteNames.root)/\($0)" }.filter { !$0.lowercased().hasSuffix(".md") }
        return ([NoteNames.root] + folders).flatMap { folder in
            ((try? FileManager.default.contentsOfDirectory(atPath: url(folder).path)) ?? [])
                .filter { $0.hasPrefix(".openbean-") && $0.hasSuffix(".md") }.map { "\(folder)/\($0)" }
        }
    }

    /// Writes a new file with the look of `model`: its tags, comments, creation date and permissions.
    func create(_ path: String, _ data: Data, like model: String?) throws {
        let new = url(path)
        try data.write(to: new, options: .withoutOverwriting)
        if let old = model.map(url), let kept = try? FileManager.default.attributesOfItem(atPath: old.path) {
            copyfile(old.path, new.path, nil, copyfile_flags_t(COPYFILE_XATTR | COPYFILE_ACL))
            try? FileManager.default.setAttributes(kept.filter { [.creationDate, .posixPermissions].contains($0.key) }, ofItemAtPath: new.path)
        }
        let file = try FileHandle(forWritingTo: new)
        defer { try? file.close() }
        try file.synchronize()
    }

    /// Exchanges two files in one step.
    func swap(_ a: String, _ b: String) throws { try rename(a, b, RENAME_SWAP) }

    /// Moves a file in one step. Returns false when something is already there.
    func move(_ from: String, to: String) throws -> Bool {
        do { try rename(from, to, RENAME_EXCL) } catch let error as POSIXError where error.code == .EEXIST { return false }
        return true
    }

    private func rename(_ from: String, _ to: String, _ flag: Int32) throws {
        guard renamex_np(url(from).path, url(to).path, UInt32(flag)) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }

    func remove(_ path: String) throws { try FileManager.default.removeItem(at: url(path)) }

    // MARK: Coordination

    private func coordinate<T>(reading url: URL, _ body: (URL) throws -> T) throws -> T {
        var error: NSError?, result: Result<T, Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &error) { url in result = Result { try body(url) } }
        guard let result else { throw error ?? CocoaError(.fileReadUnknown) }
        return try result.get()
    }

    /// Lets iCloud and other apps finish with the file first.
    func coordinate<T>(writing path: String, _ options: NSFileCoordinator.WritingOptions, _ body: () throws -> T) throws -> T {
        var error: NSError?, result: Result<T, Error>?
        NSFileCoordinator().coordinate(writingItemAt: url(path), options: options, error: &error) { _ in result = Result { try body() } }
        guard let result else { throw error ?? CocoaError(.fileWriteUnknown) }
        return try result.get()
    }
}
