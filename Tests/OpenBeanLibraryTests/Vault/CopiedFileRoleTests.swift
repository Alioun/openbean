// SPDX-License-Identifier: Apache-2.0

import Foundation
import Testing
@testable import OpenBeanLibrary

struct CopiedFileRoleTests {
    typealias F = VaultFixture

    enum Before: CaseIterable {
        case empty, original, edited, undone, copy, numberedReplacement, removed, unread, unreadBackup

        var protects: Bool { self == .copy || self == .numberedReplacement || self == .unreadBackup }
        var hadOriginal: Bool { self == .original || self == .edited || self == .undone || self == .removed }
        var isUnread: Bool { self == .unread || self == .unreadBackup }
    }

    enum Bytes: CaseIterable { case first, second, firstRecorded, secondRecorded, removed, edited, unmarked }

    @Test(arguments: Before.allCases, Before.allCases)
    func theSameBytesAndSourceRoleDecideEveryPick(_ first: Before, _ second: Before) async throws {
        let a = try F(), b = try F(), settled = try F(), note = F.transcript()
        let library = settled.home.appendingPathComponent("Library"), sync = VaultSync(library: library)
        let sources = [
            try await prepare(first, in: a, using: sync, version: "A"),
            try await prepare(second, in: b, using: sync, version: "B"),
        ]
        let roles = [first, second]
        let written = try F()
        try written.sync([note])
        let removed = try #require(written.read(note.path))
        let numbered = note.path.replacing(".md", with: " 2.md")
        for bytes in Bytes.allCases {
            let text = switch bytes {
            case .first: sources[0].text
            case .second: sources[1].text
            case .firstRecorded: sources[0].recorded
            case .secondRecorded: sources[1].recorded
            case .removed: removed
            case .edited: "<!-- openbean:transcript -->\n[10:15:02] Priya: A correction\n<!-- /openbean -->\n"
            case .unmarked: "My list\n"
            }
            let existing = roles.indices.filter { roles[$0] != .empty }
            let matching = existing.filter { !roles[$0].isUnread && sources[$0].text == text }
            let selected = matching.isEmpty ? existing : matching
            let hasBackup = selected.contains { roles[$0].protects }
            let originals = selected.filter { roles[$0].hadOriginal }
            let adopted = !hasBackup && originals.contains { sources[$0].recorded == text || sources[$0].text == text }
            let unchangedOriginal = adopted && originals.contains { sources[$0].recorded == text }
            let mayRepeatSpeech = text.contains("openbean:transcript") || !existing.isEmpty
            // The writer can keep an unknown file at the planned name by its ID or the name of a withdrawn note.
            let keepsPlannedName = adopted || !hasBackup && (text.contains("openbean_id:") || roles.contains(.removed))
            for (hiding, reversed) in [(false, false), (true, false), (false, true), (true, true)] {
                let picked = try F(), order = (reversed ? Array(sources.reversed()) : sources).map(\.destination)
                let clone = try cloneLibrary(library, in: picked, ordering: order)
                try picked.write(text, to: note.path)
                let picker = VaultSync(library: clone)
                let destination = try await picker.connect(picked.vault, kind: .obsidian, names: NoteNames(), since: .distantPast,
                                                           others: order)
                let context = "\(first), \(second), \(bytes), hiding \(hiding), reverse sources \(reversed)"
                let paths = try await picker.paths(of: destination.id)
                #expect(paths[note.id] == (adopted ? note.path : nil), Comment(rawValue: context))
                let report = try await picker.sync(destination, during: picker.pass(), under: F.privacy(isPrivate: hiding)) {
                    hiding ? [] : [note]
                }.report
                if hiding {
                    #expect(report.removed == (unchangedOriginal ? [note.path] : []), Comment(rawValue: context))
                    #expect(picked.read(note.path) == (unchangedOriginal ? nil : text), Comment(rawValue: context))
                    #expect((report.stillPrivate[note.path] != nil) == (mayRepeatSpeech && !unchangedOriginal), Comment(rawValue: context))
                } else {
                    #expect(picked.read(note.path) == (unchangedOriginal ? removed : text), Comment(rawValue: context))
                    #expect((picked.read(numbered) != nil) == !keepsPlannedName, Comment(rawValue: context))
                    #expect(report.stillPrivate.isEmpty, Comment(rawValue: context))
                }
            }
        }
    }

    private func cloneLibrary(_ library: URL, in folder: F, ordering sources: [NoteDestination]) throws -> URL {
        let files = FileManager.default, clone = folder.home.appendingPathComponent("Library")
        try files.copyItem(at: library, to: clone)
        let states = VaultSync.states(in: clone)
        for (index, source) in sources.enumerated() {
            try files.moveItem(at: states.appendingPathComponent(source.id), to: states.appendingPathComponent("source-\(index)"))
        }
        return clone
    }

    private func prepare(_ before: Before, in folder: F, using sync: VaultSync, version: String, removedNote: VaultNote? = nil) async throws
        -> (destination: NoteDestination, text: String, recorded: String) {
        let destination = try await sync.connect(folder.vault, kind: .obsidian, names: NoteNames(), since: .distantPast)
        let note = removedNote ?? (before == .removed ? F.transcript() : F.transcript(text: "[10:15:02] Priya: Version \(version)"))
        func run(_ hiding: Bool) async throws -> VaultReport {
            try await sync.sync(destination, during: sync.pass(), under: F.privacy(isPrivate: hiding)) { hiding ? [] : [note] }.report
        }
        if before == .empty {
            let text = "A new list from \(version)\n"
            return (destination, text, text)
        }
        _ = try await run(false)
        let text = try #require(folder.read(note.path))
        switch before {
        case .edited, .undone:
            let edit = text + "\nMy edit\n"
            try folder.edit(note.path) { _ in edit }
            _ = try await run(false)
            if before == .undone { try folder.edit(note.path) { _ in text } }
            return (destination, edit, text)
        case .copy, .numberedReplacement, .unreadBackup:
            let saved = "OpenBean/Archive/Copy.md"
            try folder.write(text, to: saved)
            _ = try await run(true)
            try folder.move(saved, to: note.path)
            _ = try await run(before != .numberedReplacement)
            if before == .unreadBackup {
                try folder.write(text, to: note.path)
                try await scanUnread()
            }
        case .removed:
            _ = try await run(true)
        case .unread:
            try await scanUnread()
        case .empty, .original: break
        }
        return (destination, text, text)

        func scanUnread() async throws {
            let file = folder.vault.appendingPathComponent(note.path)
            try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
            _ = try await run(true)
            try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        }
    }

    @Test(arguments: [false, true])
    func aProtectedSourceWinsATieOnTheSameBytes(numberedReplacement: Bool) async throws {
        let first = try F(), second = try F(), picked = try F(), note = F.transcript()
        let sync = VaultSync(library: picked.home.appendingPathComponent("Library"))
        let backup = try await prepare(numberedReplacement ? .numberedReplacement : .copy, in: first, using: sync, version: "same")
        let original = try await prepare(.original, in: second, using: sync, version: "same")
        #expect(backup.text == original.text)
        try picked.write(original.text, to: note.path)
        let destination = try await sync.connect(picked.vault, kind: .obsidian, names: NoteNames(), since: .distantPast,
                                                 others: [backup.destination, original.destination])
        let report = try await sync.sync(destination, during: sync.pass(), under: F.privacy(isPrivate: true)) { [] }.report
        #expect(report.removed.isEmpty)
        #expect(report.stillPrivate == [note.path: [note.id]])
        #expect(picked.read(note.path) == original.text)
    }

    @Test func anUnreadProtectedSourceOutranksAnInheritedRemovalInAnEmptyFolder() async throws {
        let source = try F(), empty = try F(), copy = try F(), note = F.transcript()
        let sync = VaultSync(library: source.home.appendingPathComponent("Library"))
        let backup = try await prepare(.unreadBackup, in: source, using: sync, version: "same")
        let unused = try await prepare(.empty, in: empty, using: sync, version: "other")
        try copy.write(backup.text, to: note.path)
        let picked = try await sync.connect(copy.vault, kind: .obsidian, names: NoteNames(), since: .distantPast,
                                            others: [backup.destination, unused.destination])
        let report = try await sync.sync(picked, during: sync.pass(), under: F.privacy(isPrivate: true)) { [] }.report
        #expect(report.removed.isEmpty)
        #expect(report.stillPrivate == [note.path: [note.id]])
        #expect(copy.files == [note.path: backup.text])
    }

    @Test func undoInACopiedFolderDoesNotTurnANumberedBackupIntoTheNote() async throws {
        let source = try F(), copy = try F(), note = F.transcript()
        let numbered = note.path.replacing(".md", with: " 2.md")
        let sync = VaultSync(library: source.home.appendingPathComponent("Library"))
        let first = try await sync.connect(source.vault, kind: .obsidian, names: NoteNames(), since: .distantPast)
        func run(_ destination: NoteDestination, hiding: Bool) async throws -> VaultReport {
            try await sync.sync(destination, during: sync.pass(), under: F.privacy(isPrivate: hiding)) { hiding ? [] : [note] }.report
        }
        _ = try await run(first, hiding: false)
        let text = try #require(source.read(note.path))
        #expect(try await run(first, hiding: true).removed == [note.path])
        try source.write(text, to: numbered)
        #expect(try await run(first, hiding: true).stillPrivate == [numbered: [note.id]])
        try source.move(numbered, to: note.path)
        try source.edit(note.path) { $0 + "\nMy edit\n" }
        _ = try await run(first, hiding: true)
        try source.edit(note.path) { _ in text }
        try copy.write(text, to: note.path)
        let picked = try await sync.connect(copy.vault, kind: .obsidian, names: NoteNames(), since: .distantPast, others: [first])

        let report = try await run(picked, hiding: true)
        #expect(report.removed.isEmpty)
        #expect(report.stillPrivate == [note.path: [note.id]])
        #expect(copy.files == [note.path: text])
    }

    enum NumberedCopy: CaseIterable { case listed, listingChanged, restoredBackup, editedBackup }

    @Test(arguments: [false, true], NumberedCopy.allCases)
    func anOriginalListedAtANumberedPathOutranksAnUnlistedRemoval(complete: Bool, origin: NumberedCopy) async throws {
        let removal = try F(), source = try F(), copy = try F(), note = F.transcript()
        let sync = VaultSync(library: removal.home.appendingPathComponent("Library"))
        let first = try await sync.connect(source.vault, kind: .obsidian, names: NoteNames(), since: .distantPast)
        try source.write("My own file", to: note.path)
        let numbered = note.path.replacing(".md", with: " 2.md")
        #expect(try await sync.sync(first, during: sync.pass(), under: F.privacy()) { [note] }.report.written == [numbered])
        let text = try #require(source.read(numbered))
        if origin == .listingChanged {
            try source.edit(numbered) { $0 + "\nA source edit\n" }
            _ = try await sync.sync(first, during: sync.pass(), under: F.privacy()) { [note] }
        }
        let removed = try await prepare(.removed, in: removal, using: sync, version: "unused")
        #expect(text == removed.text)
        let pickedText = origin == .editedBackup ? text + "\nUser text\n" : text
        let comesFromBackup = origin == .restoredBackup || origin == .editedBackup
        if !comesFromBackup {
            try copy.write(pickedText, to: numbered)
        } else {
            try removal.write(pickedText, to: numbered)
            let file = copy.vault.appendingPathComponent(numbered)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: removal.vault.appendingPathComponent(numbered), to: file)
        }
        if complete { try copy.write("My own file", to: note.path) }
        let picked = try await sync.connect(copy.vault, kind: .obsidian, names: NoteNames(), since: .distantPast,
                                            others: [removed.destination, first])
        let matchesListing = origin == .listed || origin == .restoredBackup
        #expect(try await sync.paths(of: picked.id)[note.id] == (matchesListing ? numbered : nil))
        let report = try await sync.sync(picked, during: sync.pass(), under: F.privacy(isPrivate: true)) { [] }.report
        if !matchesListing {
            #expect(report.removed.isEmpty)
            #expect(report.stillPrivate[numbered] == [note.id])
            #expect(copy.read(numbered) == pickedText)
        } else {
            #expect(report.removed == [numbered])
            #expect(report.stillPrivate[numbered] == nil)
            #expect(copy.read(numbered) == nil)
            let store = VaultSync.states(in: removal.home.appendingPathComponent("Library"))
                .appendingPathComponent(picked.id).appendingPathComponent("replaced")
            #expect(F.files(store).values.contains(pickedText))
        }
        if comesFromBackup { #expect(removal.read(numbered) == pickedText) }
    }

    @Test(arguments: Before.allCases)
    func sourceRolesWithAnUnlistedRemovalOfTheSameText(_ before: Before) async throws {
        let source = try F(), removal = try F(), copy = try F(), note = F.transcript()
        let sync = VaultSync(library: removal.home.appendingPathComponent("Library"))
        let prior = try await prepare(before, in: source, using: sync, version: "Listed")
        let quote = before == .removed || before == .empty ? "[10:15:02] Priya: Hello" : "[10:15:02] Priya: Version Listed"
        let other = F.transcript("Other name", text: quote)
        let removed = try await prepare(.removed, in: removal, using: sync, version: "unused", removedNote: other)
        if before != .empty { #expect(prior.recorded == removed.text) }
        try copy.write(removed.text, to: note.path)
        let picked = try await sync.connect(copy.vault, kind: .obsidian, names: NoteNames(), since: .distantPast,
                                            others: [prior.destination, removed.destination])
        // The edited and undone sources last listed the changed bytes. The removal protects the older text.
        let adopted = before == .original || before == .removed
        #expect(try await sync.paths(of: picked.id)[note.id] == (adopted ? note.path : nil))
        let report = try await sync.sync(picked, during: sync.pass(), under: F.privacy(isPrivate: true)) { [] }.report
        #expect(report.removed == (adopted ? [note.path] : []))
        #expect((report.stillPrivate[note.path] != nil) == !adopted)
        #expect(copy.read(note.path) == (adopted ? nil : removed.text))
    }

    @Test(arguments: [false, true])
    func aProtectedOlderFileDoesNotHideTheCopiedOriginal(numberedReplacement: Bool) async throws {
        let source = try F(), newer = try F(), copy = try F(), note = F.transcript()
        let numbered = note.path.replacing(".md", with: " 2.md")
        let archive = "OpenBean/Archive/Backup.md"
        let sync = VaultSync(library: source.home.appendingPathComponent("Library"))
        func pick(_ folder: F, others: [NoteDestination] = []) async throws -> NoteDestination {
            try await sync.connect(folder.vault, kind: .obsidian, names: NoteNames(), since: .distantPast, others: others)
        }
        func run(_ destination: NoteDestination, _ planned: [VaultNote], hiding: Bool = false) async throws -> VaultReport {
            try await sync.sync(destination, during: sync.pass(), under: F.privacy(isPrivate: hiding)) { planned }.report
        }
        let first = try await pick(source)
        _ = try await run(first, [note])
        let old = try #require(source.read(note.path))
        try source.write(old, to: archive)
        #expect(try await run(first, [], hiding: true).removed == [note.path])
        try source.move(archive, to: note.path)
        let replacement = F.transcript(text: "[10:15:02] Priya: A public sentence")
        if numberedReplacement {
            #expect(try await run(first, [replacement]).written == [numbered])
        } else {
            _ = try await run(first, [], hiding: true)
        }

        let second = try await pick(newer, others: [first])
        _ = try await run(second, [replacement])
        let original = try #require(newer.read(note.path))
        try copy.write(original, to: note.path)
        let picked = try await pick(copy, others: [first, second])
        #expect(try await run(picked, [replacement]).written.isEmpty)
        #expect(copy.files == [note.path: original])
    }

    @Test func aNoteMovedIntoAnUnpickedFolderKeepsTheUsersPath() async throws {
        let source = try F(), picked = try F(), note = F.note()
        let sync = VaultSync(library: source.home.appendingPathComponent("Library"))
        let first = try await sync.connect(source.vault, kind: .obsidian, names: NoteNames(), since: .distantPast)
        _ = try await sync.sync(first, during: sync.pass(), under: F.privacy()) { [note] }
        let original = source.vault.appendingPathComponent(note.path), text = try #require(source.read(note.path))
        let path = "OpenBean/Mine/Moved.md", moved = picked.vault.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: moved.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: original, to: moved)

        let second = try await sync.connect(picked.vault, kind: .obsidian, names: NoteNames(), since: .distantPast, others: [first])
        _ = try await sync.sync(second, during: sync.pass(), under: F.privacy()) { [note] }

        #expect(picked.files == [path: text])
    }

    @Test func matchingOriginalsKeepARecordedCollisionInEitherSourceOrder() async throws {
        let a = try F(), b = try F(), note = F.transcript()
        let library = a.home.appendingPathComponent("Library"), sync = VaultSync(library: library)
        let first = try await sync.connect(a.vault, kind: .obsidian, names: NoteNames(), since: .distantPast)
        let second = try await sync.connect(b.vault, kind: .obsidian, names: NoteNames(), since: .distantPast)
        let numbered = VaultNote(id: note.id, folder: note.folder, name: note.name + " 2", quotes: note.quotes, text: note.text)
        try a.write("Occupied", to: note.path)
        _ = try await sync.sync(first, during: sync.pass(), under: F.privacy()) { [note] }
        _ = try await sync.sync(second, during: sync.pass(), under: F.privacy()) { [numbered] }
        let text = try #require(a.read(numbered.path))
        try #require(b.read(numbered.path) == text)

        for order in [[first, second], [second, first]] {
            let picked = try F(), picker = VaultSync(library: try cloneLibrary(library, in: picked, ordering: order))
            try picked.write(text, to: numbered.path)
            let destination = try await picker.connect(picked.vault, kind: .obsidian, names: NoteNames(), since: .distantPast, others: order)
            _ = try await picker.sync(destination, during: picker.pass(), under: F.privacy()) { [note] }
            #expect(picked.files == [numbered.path: text])
        }
    }
}
