// SPDX-License-Identifier: Apache-2.0

import CryptoKit
import Foundation

struct VaultPaths: Sendable {
    let caseSensitive: Bool

    func key(_ path: String) -> String {
        let name = caseSensitive ? path : path.folding(options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX"))
        return name.precomposedStringWithCanonicalMapping
    }

    func same(_ a: String, _ b: String) -> Bool { key(a) == key(b) }

    func isNumbered(_ path: String, for wanted: String) -> Bool {
        guard path.lowercased().hasSuffix(".md") else { return false }
        let actual = NoteLink.withoutExtension(key(path))
        let prefix = NoteLink.withoutExtension(key(wanted)) + " "
        guard actual.hasPrefix(prefix) else { return false }
        let suffix = actual.dropFirst(prefix.count)
        return Int(suffix).map { $0 >= 2 && String($0) == suffix } ?? false
    }

    /// What a wikilink to the note says. Case doesn't count on most disks.
    static func noteName(_ path: String) -> String { VaultPaths(caseSensitive: false).key(NoteLink.stem(path)) }
}

/// The user's folder on disk. Every path starts at that folder and is in Unicode NFC. Nothing here creates the folder itself.
///
/// The folder may be reached through a symbolic link. Inside `OpenBean/` a link would lead the notes somewhere else, so there
/// a linked folder is a problem, and a linked file is a file of the user's.
struct VaultFolder: Sendable {
    let root: URL
    let kind: NoteDestination.Kind
    let paths: VaultPaths
    private let volumeID: String?
    private let place: Place?
    /// The folders of the user's other destinations. OpenBean writes nothing into one that lies in its own folder here.
    var others: Set<Place> = []

    struct Place: Hashable, Sendable {
        let device: dev_t, file: ino_t

        init(_ info: stat) { (device, file) = (info.st_dev, info.st_ino) }

        init?(_ path: String) {
            var info = stat()
            guard stat(path, &info) == 0 else { return nil }
            self.init(info)
        }
    }

    init(_ root: URL, _ kind: NoteDestination.Kind) {
        self.root = root.resolvingSymlinksInPath()
        self.kind = kind
        let volume = try? self.root.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey, .volumeUUIDStringKey])
        paths = VaultPaths(caseSensitive: volume?.volumeSupportsCaseSensitiveNames == true)
        volumeID = volume?.volumeUUIDString
        place = Place(self.root.path)
    }

    func url(_ path: String) -> URL {
        path.split(separator: "/").reduce(root) { $0.appendingPathComponent(String($1), isDirectory: false) }
    }

    func followsLink(from targets: Set<String>, to path: String) -> Bool? {
        VaultLinkLookup.follows(targets, to: path, on: paths)
    }

    func breaks(_ links: [(old: String, new: String)]) -> Bool? { VaultLinkLookup.breaks(links, on: paths) }

    static func digest(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

    // MARK: Checks

    /// Throws unless OpenBean can write to the folder without risk. Changes nothing.
    func check() throws {
        guard !root.pathComponents.contains(where: { $0 == ".Trash" || $0 == ".Trashes" }) else { throw VaultProblem.missing }
        try checkIsThere()
        guard access(root.path, R_OK | X_OK) == 0 else { throw VaultProblem.unreadable("") }
        _ = try names(in: "")
        try checkWritable("")
        if try isFolder(NoteNames.root) {
            try checkWritable(NoteNames.root)
            for name in try contents(of: NoteNames.root) where !name.lowercased().hasSuffix(".md") {
                let path = "\(NoteNames.root)/\(name)"
                let info = try info(path)
                if Self.isFolder(info) { try checkWritable(path) }
                var isDirectory: ObjCBool = false
                if Self.isLink(info), !FileManager.default.fileExists(atPath: url(path).path, isDirectory: &isDirectory) || isDirectory.boolValue {
                    throw VaultProblem.blocked(path)
                }
            }
        }
        let volume = try? URL(fileURLWithPath: root.path).resourceValues(forKeys: [.volumeSupportsSwapRenamingKey, .volumeSupportsExclusiveRenamingKey])
        guard volume?.volumeSupportsSwapRenaming == true, volume?.volumeSupportsExclusiveRenaming == true else { throw VaultProblem.unsafeDisk }
    }

    private func checkWritable(_ path: String) throws {
        guard access(url(path).path, W_OK | X_OK) == 0 else { throw VaultProblem.readOnly(path) }
    }

    /// A disk or a synced folder that is away makes every file in it look deleted.
    private func checkIsThere() throws {
        guard try Self.isFolder(look("")) else { throw VaultProblem.missing }
        if kind == .obsidian, try !Self.isFolder(look(".obsidian")) { throw VaultProblem.notAVault }
    }

    private static func isFolder(_ info: stat?) -> Bool { info.map { $0.st_mode & S_IFMT == S_IFDIR } ?? false }
    private static func isLink(_ info: stat?) -> Bool { info.map { $0.st_mode & S_IFMT == S_IFLNK } ?? false }

    /// False when nothing is there. Throws when it is a file, a link or not on this device.
    private func isFolder(_ path: String) throws -> Bool {
        guard let info = try info(path) else { return false }
        guard Self.isFolder(info) else { throw VaultProblem.blocked(path) }
        return true
    }

    /// Nil when nothing is there although the user's folder is. It may have been away for the first look only.
    private func info(_ path: String) throws -> stat? {
        if let info = try look(path) { return info }
        try checkIsThere()
        return try look(path)
    }

    /// Throws when iCloud has only a placeholder.
    private func look(_ path: String) throws -> stat? {
        // The user can put another folder in this one's place while a run is writing.
        if let now = Place(root.path), now != place { throw others.contains(now) ? VaultProblem.alreadyUsed : .missing }
        let url = url(path), parts = path.split(separator: "/"), isOurs = isOpenBean(path)
        var info = stat()
        if isOurs {
            for n in 1..<parts.count {
                let folder = parts.prefix(n).joined(separator: "/")
                guard lstat(self.url(folder).path, &info) == 0 else { continue }
                if Self.isLink(info) { throw VaultProblem.blocked(folder) }
                if others.contains(Place(info)) { throw VaultProblem.alreadyUsed }
            }
        }
        if (isOurs ? lstat(url.path, &info) : stat(url.path, &info)) == 0 {
            // Reading such a file or folder would wait for the network.
            guard info.st_flags & UInt32(SF_DATALESS) == 0 else { throw notDownloaded(path) }
            if isOurs, others.contains(Place(info)) { throw VaultProblem.alreadyUsed }
            return info
        }
        guard errno == ENOENT || errno == ENOTDIR else { throw VaultProblem.unreadable(path) }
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

    /// Whether something other than a file has the name, such as a folder
    func isBlocked(_ path: String) throws -> Bool { try info(path).map { $0.st_mode & S_IFMT != S_IFREG } ?? false }

    /// Throws when one of these files is only in iCloud, after it asked for all of them, so that the user waits once.
    func requireOnDevice(_ paths: [String]) throws {
        var problem: VaultProblem?
        for path in paths { do { _ = try exists(path) } catch let error as VaultProblem { problem = problem ?? error } }
        if let problem { throw problem }
    }

    /// Which file is there now (`FileStamp.file`)
    func identity(of path: String) throws -> String? { try info(path).map { identity($0, at: path) } }

    private func identity(_ info: stat, at path: String) -> String {
        let volume = info.st_dev == place?.device ? volumeID : (try? url(path).resourceValues(forKeys: [.volumeUUIDStringKey]))?.volumeUUIDString
        return Self.identity(info, volume: volume)
    }

    static func identity(_ info: stat, volume: String?) -> String {
        return "\(volume ?? String(info.st_dev)) \(info.st_ino) \(info.st_birthtimespec.tv_sec).\(info.st_birthtimespec.tv_nsec)"
    }

    private func stamp(_ info: stat, at path: String) -> FileStamp? { FileStamp(info, file: identity(info, at: path)) }

    /// What differs once a file is another one or has other text
    struct FileStamp: Equatable {
        let size: Int64, changed: Int, nanoseconds: Int
        /// Stays the same when the file moves or gets other text in its place. The time tells it from a later file with the same number.
        let file: String

        /// Nil for a file that is only in iCloud
        init?(_ info: stat, file: String) {
            guard info.st_flags & UInt32(SF_DATALESS) == 0 else { return nil }
            (size, changed, nanoseconds) = (Int64(info.st_size), info.st_ctimespec.tv_sec, info.st_ctimespec.tv_nsec)
            self.file = file
        }
    }

    /// The same files as `notes(in:)`. One without a stamp can't be read now. This looks at each file once and reads none.
    func stamps(in path: String) throws -> [String: FileStamp?] {
        var stamps: [String: FileStamp?] = [:]
        for file in try markdown(in: path, seen: { stamps[$0] = .some(stamp($1, at: $0)) }) where !Self.isTemporary(file) && stamps[file] == nil {
            stamps[file] = .some(nil)
        }
        return stamps.filter { !Self.isTemporary($0.key) }
    }

    /// Like `info`, and nil for a folder. One in the place of a note has no text, so the note counts as deleted.
    private func fileInfo(_ path: String) throws -> stat? { try info(path).flatMap { Self.isFolder($0) ? nil : $0 } }

    /// Nil when the file doesn't exist
    func read(_ path: String) throws -> Data? {
        guard let info = try fileInfo(path) else { return nil }
        return try coordinate(reading: url(path)) { try Self.data($0, info) }
    }

    /// The same inside `coordinate(writing:)`, which waits forever when the same file is coordinated a second time.
    func readUncoordinated(_ path: String) throws -> Data? {
        try fileInfo(path).map { try Self.data(url(path), $0) }
    }

    func readWithIdentity(_ path: String) throws -> (bytes: Data, file: String)? {
        guard let info = try fileInfo(path), let before = stamp(info, at: path) else { return nil }
        let bytes = try Self.data(url(path), info)
        guard try fileInfo(path).flatMap({ stamp($0, at: path) }) == before else { throw VaultProblem.unreadable(path) }
        return (bytes, before.file)
    }

    /// The files that symbolic links lead to, wherever they are. Nil when one can't be read right now.
    func readLinked(_ links: Set<String>) -> [String: VaultLinkLookup.File]? {
        VaultLinkLookup.read(links, in: root.path, on: paths)
    }

    /// What a link holds is the path it leads to. No note has such a text, so it never passes for one of OpenBean's.
    private static func data(_ url: URL, _ info: stat) throws -> Data {
        isLink(info) ? Data(try FileManager.default.destinationOfSymbolicLink(atPath: url.path).utf8) : try Data(contentsOf: url)
    }

    /// A listing can race a save or a move. Attach the text only to the file the listing saw.
    func file(_ path: String, matching stamp: FileStamp) throws -> VaultFile? {
        guard let info = try fileInfo(path), self.stamp(info, at: path) == stamp else { return nil }
        let data = try Self.data(url(path), info)
        guard try fileInfo(path).flatMap({ self.stamp($0, at: path) }) == stamp else { return nil }
        return VaultFile(path, data)
    }

    func digest(_ path: String) throws -> String? { try readUncoordinated(path).map(Self.digest) }

    /// The names in a folder, hidden ones too. A placeholder of iCloud counts under the file's own name.
    private func names(in path: String) throws -> [String] {
        guard try exists(path) else { return [] }
        let names: [String]
        do { names = try FileManager.default.contentsOfDirectory(atPath: url(path).path) } catch {
            try checkIsThere()
            throw VaultProblem.unreadable(path)
        }
        return names.map { name in
            let file = name.hasPrefix(".") && name.hasSuffix(".icloud") ? String(name.dropFirst().dropLast(7)) : name
            // A file can also be called `.icloud`. What is left of that leads back to the folder.
            return (["", ".", ".."].contains(file) ? name : file).precomposedStringWithCanonicalMapping
        }
    }

    /// The same without hidden files
    func contents(of path: String) throws -> [String] { try names(in: path).filter { !$0.hasPrefix(".") } }

    private func isOpenBean(_ path: String) -> Bool {
        path.split(separator: "/").first.map { paths.same(String($0), NoteNames.root) } == true
    }

    /// Hidden Markdown can be the user's. Outside OpenBean, skip hidden folders.
    /// `linked` hears of every symbolic link beside them, whatever it leads to.
    func notes(in path: String = "", linked: (String) -> Void = { _ in }) throws -> [String] {
        try markdown(in: path, linked).filter { !Self.isTemporary($0) }
    }

    private func markdown(in path: String, _ linked: (String) -> Void = { _ in }, seen: (String, stat) -> Void = { _, _ in }) throws -> [String] {
        let includeHidden = isOpenBean(path)
        return try names(in: path).flatMap { name -> [String] in
            let item = path.isEmpty ? name : "\(path)/\(name)"
            let isMarkdown = name.lowercased().hasSuffix(".md")
            guard includeHidden || !name.hasPrefix(".") || isMarkdown else { return [] }
            var info = stat()
            if lstat(url(item).path, &info) == 0 {
                if Self.isFolder(info) { return includeHidden || !name.hasPrefix(".") ? try markdown(in: item, linked, seen: seen) : [] }
                if Self.isLink(info) { linked(item) }
                if isMarkdown { seen(item, info) }
                return isMarkdown ? [item] : []
            } else if isMarkdown {
                return [item]
            } else if errno == ENOENT, !includeHidden, name.contains(".") {
                // iCloud's placeholder of an attachment. One of a folder can hide notes, and so can a folder nobody may look into.
                return []
            }
            return try markdown(in: item, linked, seen: seen)
        }
    }

    /// The temporary name has exactly 12 hex digits, regardless of which device wrote it.
    private static func isTemporary(_ path: String) -> Bool {
        let name = path.split(separator: "/").last?.lowercased() ?? "", prefix = ".openbean-"
        return name.hasPrefix(prefix) && name.hasSuffix(".md") && name.count == prefix.count + 12 + 3
            && name.dropFirst(prefix.count).dropLast(3).utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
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

    /// Hidden files that may be a writer's, in OpenBean's folders. See `VaultWriter.temporary`.
    func temporaries() throws -> [String] {
        try markdown(in: NoteNames.root).filter(Self.isTemporary)
    }

    /// Writes a new file with the look of `model`: its tags, comments, creation date and permissions.
    func create(_ path: String, _ data: Data, like model: String?) throws {
        let new = url(path)
        _ = try look(path)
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

    func discardStaged(_ path: String, file: String, digest: String) throws {
        guard let staged = try readWithIdentity(path), staged.file == file, Self.digest(staged.bytes) == digest else { return }
        guard unlink(url(path).path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }

    private func rename(_ from: String, _ to: String, _ flag: Int32) throws {
        // Another active destination may have taken either place since the note was planned.
        for path in [from, to] { _ = try look(path) }
        guard renamex_np(url(from).path, url(to).path, UInt32(flag)) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }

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
