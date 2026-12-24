// SPDX-License-Identifier: Apache-2.0

import Foundation
@testable import OpenBeanLibrary

/// A vault and the state OpenBean keeps about it, both in a temporary folder
final class VaultFixture {
    struct Stop: Error {}

    static let path = "OpenBean/Work/2026-12-18 1015 Stadtwerke offer.md"
    static let transcriptPath = "OpenBean/Transcripts/2026-12-18 1015 Stadtwerke offer (transcript).md"
    static let id = "1797586500#0"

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
        VaultNote(id: id + "/transcript", folder: "OpenBean/Transcripts", name: "2026-12-18 1015 \(title) (transcript)") { links in
            .init(NoteContent(properties: [NoteProperty("openbean_id", .text(id + "/transcript"))], sections: [
                .init(key: "links", body: links.link(to: id, label: "Back to the conversation")?.description ?? ""),
                .init(key: "transcript", body: text),
            ]))
        }
    }

    // MARK: Runs

    /// A writer that starts from what is on disk, as after a launch
    func writer(kind: NoteDestination.Kind = .obsidian, _ reached: @escaping (VaultWriter.Moment, String) throws -> Void = { _, _ in }) throws -> VaultWriter {
        var writer = try VaultWriter(root: vault, kind: kind, state: state)
        writer.reached = reached
        return writer
    }

    @discardableResult
    func sync(_ notes: [VaultNote], removing: [String] = [], detaching: [String] = [], kind: NoteDestination.Kind = .obsidian,
              _ reached: @escaping (VaultWriter.Moment, String) throws -> Void = { _, _ in }) throws -> VaultReport {
        var writer = try writer(kind: kind, reached)
        return try writer.sync(notes, removing: removing, detaching: detaching)
    }

    // MARK: Files

    func read(_ path: String = path) -> String? { try? String(contentsOf: vault.appendingPathComponent(path), encoding: .utf8) }

    /// Saves like an editor that replaces the file.
    func write(_ text: String, to path: String = path) throws {
        let url = vault.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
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
