// SPDX-License-Identifier: Apache-2.0

import Foundation
@testable import OpenBeanLibrary

/// A vault and the state OpenBean keeps about it, both in a temporary folder
final class VaultFixture {
    struct Stop: Error {}

    static let path = "OpenBean/Work/2026-12-18 1015 Stadtwerke offer.md"
    static let transcriptPath = "OpenBean/Transcripts/2026-12-18 1015 Stadtwerke offer (transcript).md"
    static let recording: UInt32 = 1_797_586_500
    static let id = "\(recording)#0"
    static let day = "day:2026-12-18"
    static let dayPath = "OpenBean/Diary/2026-12-18.md"

    /// When a test's simulated days begin. It lies after every file the test creates,
    /// because macOS moves a file's creation date back with an earlier modification date.
    static var retentionStart: Date {
        Date(timeIntervalSince1970: Date.now.timeIntervalSince1970.rounded(.up) + 86_400)
    }

    let home: URL
    let vault: URL
    var state: URL { home.appendingPathComponent("state") }

    init(kind: NoteDestination.Kind = .obsidian) throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent("openbean-vault-\(UUID().uuidString)").resolvingSymlinksInPath()
        vault = home.appendingPathComponent("My vault")
        try FileManager.default.createDirectory(at: vault, withIntermediateDirectories: true)
        if kind == .obsidian { try FileManager.default.createDirectory(at: vault.appendingPathComponent(".obsidian"), withIntermediateDirectories: false) }
    }

    deinit {
        _ = Self.run("/bin/chmod", ["-R", "u+rwx", home.path])
        try? FileManager.default.removeItem(at: home)
    }

    private static func run(_ tool: String, _ arguments: [String]) -> Int32 {
        guard let p = try? Process.run(URL(fileURLWithPath: tool), arguments: arguments) else { return -1 }
        p.waitUntilExit()
        return p.terminationStatus
    }

    // MARK: Notes

    static func note(_ title: String = "Stadtwerke offer", folder: String = "Work", id: String = id,
                     summary: String = "Priya wants the offer before Christmas.") -> VaultNote {
        VaultNote(id: id, folder: "OpenBean/\(folder)", name: "2026-12-18 1015 \(title)") { links in
            let transcript = links.link(to: id + "/transcript", label: "Full transcript")
            return .init(NoteContent(
                properties: [NoteProperty("title", .text(title)), NoteProperty("openbean_id", .text(id)), NoteProperty("tags", .list(["recording", folder.lowercased()]))],
                sections: [
                    .init(key: "links", body: "[Open in OpenBean](openbean://open/1797586500) · \(links.link(to: "day:2026-12-18", byPath: true)?.description ?? "no diary")"),
                    .init(key: "summary", heading: "Summary", body: summary),
                    .init(key: "my_todos", heading: "My to-dos", body: TodoLine(text: "Send Priya the offer", id: NoteFixture.offer).description, holdsTodos: true),
                    .init(key: "transcript", heading: "Transcript", body: transcript?.description ?? "OpenBean keeps the transcript to itself."),
                ]))
        }
    }

    static func transcript(_ title: String = "Stadtwerke offer", id: String = id, text: String = "[10:15:02] Priya: Hello") -> VaultNote {
        VaultNote(id: id + "/transcript", folder: "OpenBean/Transcripts", name: "2026-12-18 1015 \(title) (transcript)", quotes: quotes) { links in
            .init(NoteContent(properties: [NoteProperty("openbean_id", .text(id + "/transcript"))], sections: [
                .init(key: "links", body: links.link(to: id, label: "Back to the conversation")?.description ?? ""),
                .init(key: "transcript", body: text),
            ]))
        }
    }

    static func diary(highlights: String = "Priya called.", marked: String? = "Hello") -> VaultNote {
        VaultNote(id: day, folder: "OpenBean/Diary", name: "2026-12-18", quotes: marked == nil ? [] : quotes) { _ in
            .init(NoteContent(properties: [NoteProperty("openbean_id", .text(day))], sections: [
                .init(key: "highlights", heading: "Highlights", body: highlights),
                .init(key: "marks", heading: "Marked", body: marked ?? ""),
            ]))
        }
    }

    // MARK: Private speech

    /// What the transcript and the diary repeat
    static let quotes = [VaultQuote(recording: recording, times: [2...5], deletions: 0)]

    /// Tells about the first minute of the recording, which is private or not
    static func privacy(isPrivate: Bool = false, _ deleted: DeletedPrivateTimes = .init()) -> VaultPrivacy {
        var privacy = VaultPrivacy(deleted)
        _ = privacy.look(at: recording, file(isPrivate ? .private : .personal), lines: [], dictated: [])
        return privacy
    }

    /// A recording's conversations, an hour apart from noon on December 14, by their labels
    static func file(_ labels: ConversationLabel...) -> ConversationFile {
        let lines = labels.indices.map { ConversationFile.Line(start: Double($0) * 3600, end: Double($0) * 3600 + 60, text: "Line \($0)") }
        var file = ConversationFile.build(lines, recordingStart: try! Date("2026-12-14T12:00:00Z", strategy: .iso8601), wallApprox: false)
        for (uid, label) in labels.enumerated() { _ = file.setLabel(uid, label, by: "mac") }
        return file
    }

    // MARK: Runs

    /// A writer that starts from what is on disk, as after a launch
    func writer(kind: NoteDestination.Kind = .obsidian, _ reached: @escaping (VaultWriter.Moment, String) throws -> Void = { _, _ in }) throws -> VaultWriter {
        var writer = try VaultWriter(root: vault, kind: kind, state: state)
        writer.reached = reached
        return writer
    }

    @discardableResult
    func sync(_ notes: [VaultNote], isPrivate: Bool = false, detaching: [String] = [], kind: NoteDestination.Kind = .obsidian,
              during pass: VaultPass = VaultGate().pass(), _ reached: @escaping (VaultWriter.Moment, String) throws -> Void = { _, _ in }) throws -> VaultReport {
        var writer = try writer(kind: kind, reached)
        return try writer.sync(notes, detaching: detaching, under: Self.privacy(isPrivate: isPrivate), during: pass)
    }

    // MARK: Files

    func read(_ path: String = path) -> String? { try? String(contentsOf: vault.appendingPathComponent(path), encoding: .utf8) }

    /// Saves like an editor that replaces the file.
    func write(_ text: String, to path: String = path) throws {
        let url = vault.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    /// Saves like an editor that keeps the file and changes the text in it.
    func edit(_ path: String, _ change: (String) -> String) throws {
        let url = vault.appendingPathComponent(path)
        try Data(change(String(contentsOf: url, encoding: .utf8)).utf8).write(to: url)
    }

    static func save(_ text: String, through editor: FileHandle) throws {
        try editor.truncate(atOffset: 0)
        try editor.seek(toOffset: 0)
        try editor.write(contentsOf: Data(text.utf8))
    }

    func move(_ path: String, to new: String) throws {
        let url = vault.appendingPathComponent(new)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: vault.appendingPathComponent(path), to: url)
    }

    /// Leaves only iCloud's placeholder of a file on the device, or gets the file back.
    func evict(_ path: String, back isBack: Bool = false) throws { try Self.evict(vault.appendingPathComponent(path), back: isBack) }

    static func evict(_ file: URL, back isBack: Bool = false) throws {
        let placeholder = file.deletingLastPathComponent().appendingPathComponent(".\(file.lastPathComponent).icloud")
        try FileManager.default.moveItem(at: isBack ? placeholder : file, to: isBack ? file : placeholder)
    }

    /// Every file under a folder, hidden ones too, with its text
    static func files(_ folder: URL) -> [String: String] {
        var all: [String: String] = [:]
        for path in (try? FileManager.default.subpathsOfDirectory(atPath: folder.path)) ?? [] {
            if let text = try? String(contentsOf: folder.appendingPathComponent(path), encoding: .utf8) { all[path] = text }
        }
        return all
    }

    var files: [String: String] { Self.files(vault) }
    /// What OpenBean replaced or removed, without the times
    var kept: [String] { Self.files(state.appendingPathComponent("replaced")).values.sorted() }
    var hidden: [String] { files.keys.filter { $0.contains("/.openbean-") } }

    /// Every file and folder with its inode and modification date
    static func stamps(_ folder: URL) -> [String: [Int]] {
        var all: [String: [Int]] = [:]
        for path in (try? FileManager.default.subpathsOfDirectory(atPath: folder.path)) ?? [] {
            var info = stat()
            guard lstat(folder.appendingPathComponent(path).path, &info) == 0 else { continue }
            all[path] = [Int(info.st_ino), info.st_mtimespec.tv_sec, info.st_mtimespec.tv_nsec, info.st_ctimespec.tv_sec, info.st_ctimespec.tv_nsec]
        }
        return all
    }
}
