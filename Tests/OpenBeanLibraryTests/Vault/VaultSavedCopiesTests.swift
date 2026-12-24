// SPDX-License-Identifier: Apache-2.0

import Foundation
import Testing
@testable import OpenBeanLibrary

/// The copies OpenBean saves outside the vault, and the copies the user keeps in a folder that is off, retired or picked.
struct VaultSavedCopiesTests {
    typealias F = VaultFixture

    @Test func aWaitingRenameDoesNotRecreateAnExpiredCopy() throws {
        try Self.checkWaitingRename(retryOn: [29, 31, 62])
    }

    @Test func aWaitingRenameRecognizesTheFileThatItsRetrySaved() throws {
        let f = try F(), next = F.note("New")
        let index = ".index.md"
        try f.sync([F.note()])
        let original = try #require(f.read())
        let first = original + "\nFirst save\n"
        let pending = try f.sync([next]) { moment, _ in
            if moment == .checked { try f.edit(F.path) { _ in first } }
            if moment == .exchanged {
                try f.write("Index", to: index)
                try f.evict(index)
            }
        }
        #expect(pending.unfinished[F.id] == F.path)
        let second = original + "\nSecond save\n"
        try f.write(second, to: next.path)
        #expect(try f.sync([next]).unfinished[F.id] == F.path)
        #expect(f.kept.contains(second))
        let stripped = "The editor removed the properties."
        try f.edit(next.path) { _ in stripped }
        try f.evict(index, back: true)
        try f.sync([next])
        #expect(f.read() == stripped)
        #expect(f.read(next.path) == nil)
        #expect(f.kept.contains(stripped))
    }

    static func checkWaitingRename(retryOn days: [Int], editOn changedDays: Set<Int> = []) throws {
        let f = try F(), next = F.note("New")
        let start = Date(timeIntervalSince1970: 1_798_500_000)
        let day: TimeInterval = 86_400
        let store = ReplacedFiles(state: f.state)
        try f.sync([F.note()])
        let original = try #require(f.read())
        let edit = original + "\nFirst editor save\n"
        var writer = try f.writer { moment, _ in
            if moment == .checked { try f.edit(F.path) { _ in edit } }
            if moment == .exchanged {
                try f.write("Index", to: ".index.md")
                try f.evict(".index.md")
            }
        }
        writer.clock = { start }
        _ = try writer.sync([next], under: F.privacy(), during: VaultGate().pass())
        #expect(f.kept == [edit])
        var current = edit, saves = [edit: 0]
        for age in days {
            let now = start.addingTimeInterval(Double(age) * day)
            store.purge(at: now)
            if changedDays.contains(age) {
                current = original + "\nEditor save on day \(age)\n"
                try f.edit(next.path) { _ in current }
                saves[current] = age
            }
            var retry = try f.writer()
            retry.clock = { now }
            _ = try retry.sync([next], under: F.privacy(), during: VaultGate().pass())
            #expect(f.read(next.path) == current)
            #expect(f.kept == saves.filter { age - $0.value <= 30 }.keys.sorted(), "Retry on day \(age)")
        }
    }

    @Test func anInterruptedRenameRenewsTheFirstCopyOfItsEdit() throws {
        let f = try F(), next = F.note("New")
        let start = Date(timeIntervalSince1970: 1_798_500_000)
        let day: TimeInterval = 86_400
        let store = ReplacedFiles(state: f.state)
        try f.sync([F.note()])
        let edit = try #require(f.read()) + "\nAnother editor save\n"
        try store.keepCopy(Data(edit.utf8), from: F.path, at: start.addingTimeInterval(-29 * day))
        try f.sync([next]) { moment, _ in
            if moment == .checked { try f.edit(F.path) { _ in edit } }
            if moment == .exchanged { throw F.Stop() }
        }
        try f.write("Index", to: ".index.md")
        try f.evict(".index.md")
        var retry = try f.writer()
        retry.clock = { start }
        _ = try retry.sync([next], under: F.privacy(), during: VaultGate().pass())
        store.purge(at: start.addingTimeInterval(2 * day))
        #expect(f.kept == [edit])
        store.purge(at: start.addingTimeInterval(31 * day))
        #expect(f.kept.isEmpty)
    }

    @Test func aFileThatAnEditorStillHasOpenIsNoSavedCopy() throws {
        let f = try F(), store = ReplacedFiles(state: f.state)
        try f.write("Written by OpenBean")
        let editor = try FileHandle(forUpdating: f.vault.appendingPathComponent(F.path))
        defer { try? editor.close() }
        func save(_ text: String) throws {
            try editor.truncate(atOffset: 0)
            try editor.write(contentsOf: Data(text.utf8))
        }
        try store.keep(f.vault.appendingPathComponent(F.path), from: F.path, at: .now)
        try save("First save")
        try store.keepCopy(Data("First save".utf8), from: F.path, at: .now)
        try save("Second save")
        store.purge(at: .now)
        #expect(f.kept == ["First save", "Second save", "Written by OpenBean"])
        store.purge(at: .now.addingTimeInterval(31 * 86_400))
        #expect(f.kept.isEmpty)
    }

    @Test func aHardLinkKeepsLaterSavesOutsideRecovery() throws {
        let f = try F(), store = ReplacedFiles(state: f.state), copy = "OpenBean/Second name.md"
        let original = f.vault.appendingPathComponent(F.path)
        try f.write("First user save")
        try FileManager.default.linkItem(at: original, to: f.vault.appendingPathComponent(copy))
        let editor = try FileHandle(forWritingTo: original)
        defer { try? editor.close() }
        try store.keep(original, from: F.path, at: .now)
        try F.save("Late user save", through: editor)
        #expect(f.kept == ["First user save"])
        #expect(f.files == [copy: "Late user save"])
    }

    @Test func recoveryKeepsLaterSavesWhenTheOtherHardLinkDisappearsDuringTheMove() throws {
        let f = try F(), store = ReplacedFiles(state: f.state)
        let original = f.vault.appendingPathComponent(F.path)
        let link = f.vault.appendingPathComponent("OpenBean/Second name.md")
        try f.write("First user save")
        try FileManager.default.linkItem(at: original, to: link)
        let editor = try FileHandle(forWritingTo: original)
        defer { try? editor.close() }
        try store.keep(original, from: F.path, at: .now, beforeMove: { try FileManager.default.removeItem(at: link) })
        try F.save("Late user save", through: editor)
        store.purge(at: .now)
        #expect(f.kept == ["First user save", "Late user save"])
        #expect(f.files.isEmpty)
    }

    /// The user takes the properties and markers out of a transcript and copies the folder.
    @Test(arguments: [false, true])
    func aCopiedFolderKeepsATranscriptTheUserRewrote(atomic: Bool) async throws {
        let f = try F(), copy = try F(), note = F.transcript()
        let sync = VaultSync(library: f.home.appendingPathComponent("Library"))
        let source = try await sync.connect(f.vault, kind: .obsidian, names: NoteNames(), since: .distantPast)
        _ = try await sync.sync(source, during: sync.pass(), under: F.privacy()) { [note] }
        let text = try #require(f.read(note.path)).split(separator: "\n")
            .filter { !$0.hasPrefix("<!--") && !$0.hasPrefix("openbean_id:") && $0 != "---" }.joined(separator: "\n")
        if atomic { try f.write(text, to: note.path) } else { try f.edit(note.path) { _ in text } }
        _ = try await sync.sync(source, during: sync.pass(), under: F.privacy()) { [note] }
        #expect(f.files == [note.path: text])
        try FileManager.default.copyItem(at: f.vault.appendingPathComponent("OpenBean"), to: copy.vault.appendingPathComponent("OpenBean"))
        let picked = try await sync.connect(copy.vault, kind: .obsidian, names: NoteNames(), since: .distantPast, others: [source])
        _ = try await sync.sync(picked, during: sync.pass(), under: F.privacy()) { [note] }
        #expect(copy.files == [note.path: text])
    }

    /// The user moves their copy into a folder that is off, to where OpenBean's own transcript was.
    @Test(arguments: [false, true])
    func aCopyMovedIntoAFolderThatIsOffStaysTheUsers(isOn: Bool) async throws {
        let f = try F(), off = try F(), note = F.transcript(), copy = "OpenBean/Archive/Mine.md"
        let sync = VaultSync(library: f.home.appendingPathComponent("Library"))
        let first = try await sync.connect(f.vault, kind: .obsidian, names: NoteNames(), since: .distantPast)
        let second = try await sync.connect(off.vault, kind: .obsidian, names: NoteNames(), since: .distantPast, others: [first])
        for destination in [first, second] { _ = try await sync.sync(destination, during: sync.pass(), under: F.privacy()) { [note] } }
        let text = try #require(f.read(note.path)), active = isOn ? [first, second] : [first]
        try f.write(text, to: copy)
        let removal = try await sync.sync(first, during: sync.pass(), under: F.privacy(isPrivate: true), activeDestinations: active) { [] }.report
        #expect(removal.removed == [note.path] && f.read(copy) == text)
        try FileManager.default.removeItem(at: off.vault.appendingPathComponent(note.path))
        try FileManager.default.moveItem(at: f.vault.appendingPathComponent(copy), to: off.vault.appendingPathComponent(note.path))
        try f.write("Groceries", to: copy)
        _ = try await sync.sync(first, during: sync.pass(), under: F.privacy(isPrivate: true), activeDestinations: active) { [] }
        let again = try await sync.reconnect(second, since: .distantPast)
        let report = try await sync.sync(again, during: sync.pass(), under: F.privacy(isPrivate: true)) { [] }.report
        #expect(report.removed.isEmpty && report.stillPrivate[note.path] == [note.id])
        #expect(off.read(note.path) == text)
    }

    /// One folder has the user's old copy at the transcript's place, and another has the transcript itself.
    @Test func anOldCopyInOneFolderDoesNotHideTheTranscriptOfAnother() async throws {
        let f = try F(), other = try F(), copied = try F(), note = F.transcript(), copy = "OpenBean/Archive/Mine.md"
        let sync = VaultSync(library: f.home.appendingPathComponent("Library"))
        let first = try await sync.connect(f.vault, kind: .obsidian, names: NoteNames(), since: .distantPast)
        _ = try await sync.sync(first, during: sync.pass(), under: F.privacy()) { [note] }
        let old = try #require(f.read(note.path))
        try f.write(old, to: copy)
        _ = try await sync.sync(first, during: sync.pass(), under: F.privacy(isPrivate: true)) { [] }
        try f.move(copy, to: note.path)
        _ = try await sync.sync(first, during: sync.pass(), under: F.privacy(isPrivate: true)) { [] }
        #expect(f.read(note.path) == old)

        let new = F.transcript(text: "[10:15:02] Priya: A public sentence")
        let second = try await sync.connect(other.vault, kind: .obsidian, names: NoteNames(), since: .distantPast)
        _ = try await sync.sync(second, during: sync.pass(), under: F.privacy()) { [new] }
        try FileManager.default.copyItem(at: other.vault.appendingPathComponent("OpenBean"), to: copied.vault.appendingPathComponent("OpenBean"))
        let before = copied.files
        let third = try await sync.connect(copied.vault, kind: .obsidian, names: NoteNames(), since: .distantPast, others: [second])
        let report = try await sync.sync(third, during: sync.pass(), under: F.privacy()) { [new] }.report
        #expect(report.written.isEmpty && copied.files == before)
    }

    @Test func savedCopiesGoAfter30DaysWithoutTheirFolder() async throws {
        let f = try F(), note = F.transcript()
        let sync = VaultSync(library: f.home.appendingPathComponent("Library"))
        let destination = try await sync.connect(f.vault, kind: .obsidian, names: NoteNames(), since: .distantPast)
        _ = try await sync.sync(destination, during: sync.pass(), under: F.privacy()) { [note] }
        _ = try await sync.sync(destination, during: sync.pass(), under: F.privacy(isPrivate: true)) { [] }
        let store = f.home.appendingPathComponent("Library/vaults/\(destination.id)/replaced")
        #expect(!F.files(store).isEmpty)
        try FileManager.default.removeItem(at: f.vault)
        await sync.purgeReplacedFiles(at: .now.addingTimeInterval(29 * 86_400))
        #expect(!F.files(store).isEmpty)
        await sync.purgeReplacedFiles(at: .now.addingTimeInterval(31 * 86_400))
        #expect(F.files(store).isEmpty)
    }
}
