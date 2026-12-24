// SPDX-License-Identifier: Apache-2.0

import Foundation
import Testing
@testable import OpenBeanLibrary

struct VaultUnreadableTests {
    private typealias F = VaultFixture

    @Test func anUnreadFileCarriesTheSpeechOfItsPlace() throws {
        try Self.checkUnreadMove(folder: "Archive", strips: true)
    }

    static func checkUnreadMove(folder: String, strips: Bool) throws {
        let f = try F(), note = F.transcript(), list = "OpenBean/Shopping list.md"
        let archive = "OpenBean/\(folder)/Shopping list.md"
        try f.write("Groceries", to: list)
        try f.sync([note])
        let text = try #require(f.read(note.path))
        try f.edit(list) { _ in text + "\nUser edit\n" }
        try FileManager.default.removeItem(at: f.vault.appendingPathComponent(note.path))
        try f.move(list, to: note.path)
        try Self.permissions(0, f.vault.appendingPathComponent(note.path))
        #expect(try f.sync([], isPrivate: true).failed[note.path] != nil)
        try f.move(note.path, to: archive)
        let moved = f.vault.appendingPathComponent(archive)
        #expect(try f.sync([], isPrivate: true).failed[archive] != nil)
        try Self.permissions(0o644, moved)
        let changed = strips ? "Priya: Hello\nUser edit\n" : text + "\nUser edit\n"
        try f.edit(archive) { _ in changed }
        var before: [String: [Int]]?
        for _ in 0..<2 {
            #expect(try f.sync([], isPrivate: true).stillPrivate[archive] == [note.id])
            #expect(f.read(archive) == changed)
            let after = F.stamps(f.home)
            if let before { #expect(after == before) }
            before = after
        }
    }

    @Test func aReadThatIdentifiesTheTextClearsPossibleSpeechFromAnUnreadPlace() throws {
        let f = try F(), note = F.transcript(), summary = F.note()
        let archive = "OpenBean/Archive/Unknown.md"
        try f.sync([note, summary])
        let publicText = try #require(f.read(summary.path))
        try f.edit(note.path) { _ in "Unknown" }
        try Self.permissions(0, f.vault.appendingPathComponent(note.path))
        #expect(try f.sync([], isPrivate: true).failed[note.path] != nil)
        try f.move(note.path, to: archive)
        try Self.permissions(0o644, f.vault.appendingPathComponent(archive))
        try f.edit(archive) { _ in publicText }
        let report = try f.sync([], isPrivate: true)
        #expect(report.stillPrivate[archive] == nil)
        #expect(f.read(archive) == publicText)
    }

    @Test(arguments: [false, true])
    func aPickedFolderKeepsCopiesSettledDuringRemoval(interrupted: Bool) async throws {
        try await Self.checkPickedRemoval(interrupted: interrupted, archive: "Archive")
    }

    @Test func aReconnectedRemovalKeepsWhatThePickerSettled() async throws {
        try await Self.checkPickedRemoval(interrupted: false, archive: "Archive", reconnecting: true)
    }

    static func checkPickedRemoval(interrupted: Bool, archive: String, reconnecting: Bool = false) async throws {
        let f = try F(), picked = try F(), note = F.transcript()
        let library = f.home.appendingPathComponent("Library")
        let copy = "OpenBean/\(archive)/\(f.vault.appendingPathComponent(note.path).lastPathComponent)"
        let first = VaultSync(library: library)
        let source = try await first.connect(f.vault, kind: .markdown, names: NoteNames(), since: .distantPast)
        _ = try await first.sync(source, during: first.pass(), under: F.privacy()) { [note] }
        let sync = VaultSync(library: library) { moment, path in
            guard path == note.path else { return }
            if moment == .checked {
                try f.write(try #require(f.read(note.path)), to: copy)
                try Self.permissions(0, f.vault.appendingPathComponent(copy))
            }
            if interrupted && moment == .exchanged { throw F.Stop() }
        }
        let text = try #require(f.read(note.path)), privateSpeech = F.privacy(isPrivate: true)
        _ = try await sync.sync(source, during: sync.pass(), under: privateSpeech) { [] }
        #expect(f.read(note.path) == nil)
        let copyURL = f.vault.appendingPathComponent(copy)
        try Self.permissions(0o644, copyURL)
        let next = VaultSync(library: library)
        if reconnecting {
            let destination = try await next.reconnect(source, since: .distantPast)
            try Self.permissions(0, copyURL)
            let report = try await next.sync(destination, during: next.pass(), under: privateSpeech) { [] }.report
            #expect(report.failed[copy] != nil)
            #expect(f.hidden.isEmpty)
            try Self.permissions(0o644, copyURL)
            #expect(f.read(copy) == text)
            return
        }
        try FileManager.default.copyItem(at: f.vault.appendingPathComponent("OpenBean"), to: picked.vault.appendingPathComponent("OpenBean"))
        let destination = try await next.connect(picked.vault, kind: .markdown, names: NoteNames(), since: .distantPast, others: [source])
        let report = try await next.sync(destination, during: next.pass(), under: privateSpeech) { [] }.report
        #expect(report.stillPrivate[copy] == [note.id])
        #expect(picked.read(copy) == text)
        let before = [F.stamps(f.home), F.stamps(picked.home)]
        let again = try await next.sync(destination, during: next.pass(), under: privateSpeech) { [] }.report
        #expect(again.stillPrivate == report.stillPrivate)
        #expect([F.stamps(f.home), F.stamps(picked.home)] == before)
    }

    @Test(arguments: [false, true])
    func anUnreadSettledCopyDoesNotBlockTheOriginal(moves: Bool) throws {
        let f = try F(), note = F.transcript(), copy = "OpenBean/Archive/Old.md"
        try f.sync([note])
        try f.write(try #require(f.read(note.path)), to: copy)
        try f.sync([note])
        try Self.permissions(0, f.vault.appendingPathComponent(copy))
        let unread = moves ? "OpenBean/Archive/Moved.md" : copy
        if moves { try f.move(copy, to: unread) }
        let report = try f.sync([], isPrivate: true)
        #expect(report.removed == [note.path])
        #expect(report.failed[unread] != nil)
        try Self.permissions(0o644, f.vault.appendingPathComponent(unread))
        #expect(try f.sync([], isPrivate: true).stillPrivate[unread] == [note.id])
    }

    @Test func pickingAgainKeepsTheRecordOfAMovedUnreadNote() async throws {
        let f = try F(), note = F.note(), moved = "OpenBean/Archive/Moved.md"
        let sync = VaultSync(library: f.home.appendingPathComponent("Library"))
        let source = try await sync.connect(f.vault, kind: .markdown, names: NoteNames(), since: .distantPast)
        _ = try await sync.sync(source, during: sync.pass(), under: F.privacy()) { [note] }
        let original = try #require(f.read(note.path))
        try Self.permissions(0, f.vault.appendingPathComponent(note.path))
        try f.move(note.path, to: moved)
        try f.write("Groceries", to: note.path)
        await #expect(throws: VaultProblem.self) { try await sync.reconnect(source, since: .distantPast) }
        try Self.permissions(0o644, f.vault.appendingPathComponent(moved))
        let destination = try await sync.reconnect(source, since: .distantPast)
        let report = try await sync.sync(destination, during: sync.pass(), under: F.privacy()) { [note] }.report
        #expect(report.written.isEmpty)
        #expect(f.files == [moved: original, note.path: "Groceries"])
    }

    @Test func retriesOfARestoredRemovalLeaveTheDiskAlone() throws {
        let f = try F(), note = F.transcript()
        try f.sync([note])
        let text = try #require(f.read(note.path))
        let hidden = try f.writer().temporary(for: note.path, id: note.id + "/removal")
        let copy = "OpenBean/Archive/\(f.vault.appendingPathComponent(note.path).lastPathComponent)"
        let file = f.vault.appendingPathComponent(copy)
        try f.move(note.path, to: hidden)
        try f.write(text, to: copy)
        try Self.permissions(0, file)
        #expect(try f.sync([], isPrivate: true).failed[copy] != nil)
        let before = F.stamps(f.home)
        for _ in 0..<3 {
            #expect(try f.sync([], isPrivate: true).failed[copy] != nil)
            #expect(F.stamps(f.home) == before)
            #expect(f.kept.isEmpty)
        }
        try Self.permissions(0o644, file)
        #expect(try f.sync([], isPrivate: true).stillPrivate[copy] == [note.id])
        #expect(f.hidden.isEmpty && f.kept.contains(text))
    }

    @Test(arguments: [false, true])
    func aCopiedFolderKeepsPossibleSpeechFromItsLastLook(unread: Bool) async throws {
        let source = try F(), copy = try F(), note = F.transcript()
        let archive = "OpenBean/Archive/Unknown.md", stripped = "[10:15:02] Priya: Hello\nUser edit\n"
        let sync = VaultSync(library: source.home.appendingPathComponent("Library"))
        let first = try await sync.connect(source.vault, kind: .markdown, names: NoteNames(), since: .distantPast)
        _ = try await sync.sync(first, during: sync.pass(), under: F.privacy()) { [note] }
        try source.move(note.path, to: archive)
        let file = source.vault.appendingPathComponent(archive)
        if unread { try Self.permissions(0, file) }
        let privacy = F.privacy(isPrivate: true)
        let looked = try await sync.sync(first, during: sync.pass(), under: privacy) { [] }.report
        #expect((looked.failed[archive] != nil) == unread)
        try Self.permissions(0o644, file)
        try source.edit(archive) { _ in stripped }
        try FileManager.default.copyItem(at: source.vault.appendingPathComponent("OpenBean"), to: copy.vault.appendingPathComponent("OpenBean"))
        let second = try await sync.connect(copy.vault, kind: .markdown, names: NoteNames(), since: .distantPast, others: [first])
        for destination in [first, second] {
            for _ in 0..<2 {
                let report = try await sync.sync(destination, during: sync.pass(), under: privacy) { [] }.report
                #expect(report.stillPrivate[archive] == [note.id])
            }
        }
        #expect(copy.files == [archive: stripped])
    }

    @Test func aPathInAnotherFolderCanWarnButCannotIdentifyAnAnonymousNote() async throws {
        let source = try F(), copy = try F(), note = F.transcript()
        let sync = VaultSync(library: source.home.appendingPathComponent("Library"))
        let first = try await sync.connect(source.vault, kind: .markdown, names: NoteNames(), since: .distantPast)
        _ = try await sync.sync(first, during: sync.pass(), under: F.privacy()) { [note] }
        let text = "[10:15:02] Priya: Hello\nUser edit\n"
        try copy.write(text, to: note.path)
        let second = try await sync.connect(copy.vault, kind: .markdown, names: NoteNames(), since: .distantPast, others: [first])
        #expect(try await sync.paths(of: second.id)[note.id] == nil)
        let report = try await sync.sync(second, during: sync.pass(), under: F.privacy(isPrivate: true)) { [] }.report
        #expect(report.stillPrivate[note.path] == [note.id])
        #expect(copy.read(note.path) == text)
    }

    enum Removal: CaseIterable { case finished, waiting, interrupted, hardLink }

    @Test(arguments: Removal.allCases)
    func protectionInACopiedFolderFollowsTheFile(removal: Removal) async throws {
        let source = try F(), copy = try F(), note = F.transcript()
        let library = source.home.appendingPathComponent("Library")
        let original = source.vault.appendingPathComponent(note.path)
        let archive = "OpenBean/Archive/\(original.lastPathComponent)", archived = source.vault.appendingPathComponent(archive)
        let returned = "OpenBean/Returned/\(original.lastPathComponent)"
        let sync = VaultSync(library: library) { moment, path in
            guard path == note.path else { return }
            if moment == .checked, removal == .waiting || removal == .interrupted,
               source.read(archive) == nil, let text = source.read(note.path) {
                try source.write(text, to: archive)
                try Self.permissions(0, archived)
            }
            if moment == .exchanged, removal == .interrupted, source.read(note.path) == nil { throw F.Stop() }
        }
        let first = try await sync.connect(source.vault, kind: .markdown, names: NoteNames(), since: .distantPast)
        _ = try await sync.sync(first, during: sync.pass(), under: F.privacy()) { [note] }
        let text = try #require(source.read(note.path))
        if removal == .hardLink {
            try FileManager.default.createDirectory(at: archived.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.linkItem(at: original, to: archived)
        } else if removal == .finished {
            try source.write(text, to: archive)
        }
        let privacy = F.privacy(isPrivate: true)
        _ = try await sync.sync(first, during: sync.pass(), under: privacy) { [] }
        try Self.permissions(0o644, archived)
        try FileManager.default.copyItem(at: source.vault.appendingPathComponent("OpenBean"), to: copy.vault.appendingPathComponent("OpenBean"))
        let next = VaultSync(library: library)
        let second = try await next.connect(copy.vault, kind: .markdown, names: NoteNames(), since: .distantPast, others: [first])
        for destination in [first, second] {
            _ = try await next.sync(destination, during: next.pass(), under: privacy) { [] }
        }
        try FileManager.default.removeItem(at: archived)
        try FileManager.default.createDirectory(at: source.vault.appendingPathComponent(returned).deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: copy.vault.appendingPathComponent(archive), to: source.vault.appendingPathComponent(returned))
        for _ in 0..<2 {
            let report = try await next.sync(first, during: next.pass(), under: privacy) { [] }.report
            #expect(report.stillPrivate[returned] == [note.id])
            #expect(source.read(returned) == text)
        }
    }

    @Test func retriesOfAFailedRecordSaveReuseTheRecoveryCopy() throws {
        let f = try F(), note = F.transcript()
        try f.sync([note])
        let text = try #require(f.read(note.path))
        let hidden = try f.writer().temporary(for: note.path, id: note.id + "/removal")
        try f.move(note.path, to: hidden)
        try Self.permissions(0o555, f.state.appendingPathComponent("notes"))
        var before: [String: [Int]]?
        for _ in 0..<4 {
            var writer = try f.writer()
            writer.clock = { Date(timeIntervalSince1970: 1_798_500_000) }
            #expect(try writer.sync([], under: F.privacy(isPrivate: true), during: VaultGate().pass()).failed[note.path] != nil)
            #expect(f.kept == [text])
            let files = F.stamps(f.home)
            if let before { #expect(files == before) }
            before = files
        }
        #expect(f.read(hidden) == text)
    }

    @Test(arguments: ["Transcript.md", F.transcriptPath])
    func recoveryCopiesRenewOnlyTheLatestVersionOfEachPath(path: String) throws {
        let f = try F(), store = ReplacedFiles(state: f.state)
        let first = Data("First".utf8), second = Data("Second".utf8)
        let day: TimeInterval = 86_400, now = Date.now.addingTimeInterval(-90 * 86_400)
        let other = "OpenBean/Archive/Other.md"
        try store.keepCopy(first, from: path, at: now)
        try store.keepCopy(second, from: path, at: now)
        try store.keepCopy(first, from: path, at: now)
        try store.keepCopy(first, from: other, at: now)
        #expect(f.kept == ["First", "First", "First", "Second"])
        try store.keepCopy(first, from: path, at: now.addingTimeInterval(29 * day))
        #expect(f.kept.count == 4)
        store.purge(at: now.addingTimeInterval(31 * day))
        #expect(f.kept == ["First"])
        store.purge(at: now.addingTimeInterval(60 * day))
        #expect(f.kept.isEmpty)
    }

    enum SourceKnowledge: CaseIterable { case readable, unread, finished, waiting, interrupted, none }
    enum BeforePick: CaseIterable { case unchanged, moved, stripped, edited }
    enum AfterPick: CaseIterable { case sourceGone, backAtOldPath, backAtNewPath, movesAgain, stateRemoved }

    struct Pick: Sendable {
        let knowledge: SourceKnowledge
        let before: BeforePick
        let after: AfterPick
    }

    static var picks: [Pick] {
        SourceKnowledge.allCases.flatMap { knowledge in
            BeforePick.allCases.flatMap { before in AfterPick.allCases.map { Pick(knowledge: knowledge, before: before, after: $0) } }
        }
    }

    @Test(arguments: picks)
    func knowledgeFollowsAPickedCopy(_ pick: Pick) async throws {
        let source = try F(), copy = try F(), note = F.transcript(), files = FileManager.default
        let library = source.home.appendingPathComponent("Library"), privacy = F.privacy(isPrivate: true)
        let name = source.vault.appendingPathComponent(note.path).lastPathComponent
        let archive = "OpenBean/Archive/\(name)", archived = source.vault.appendingPathComponent(archive)
        let next = VaultSync(library: library)
        let first = try await next.connect(source.vault, kind: .markdown, names: NoteNames(), since: .distantPast)
        if pick.knowledge == .none {
            try source.write("Groceries", to: archive)
            _ = try await next.sync(first, during: next.pass(), under: privacy) { [] }
        } else {
            _ = try await next.sync(first, during: next.pass(), under: F.privacy()) { [note] }
            let text = try #require(source.read(note.path))
            switch pick.knowledge {
            case .readable, .unread:
                try source.move(note.path, to: archive)
                try source.edit(archive) { $0 + "\nUser edit\n" }
                if pick.knowledge == .unread { try Self.permissions(0, archived) }
                _ = try await next.sync(first, during: next.pass(), under: privacy) { [] }
            case .finished:
                try source.write(text, to: archive)
                _ = try await next.sync(first, during: next.pass(), under: privacy) { [] }
            case .waiting, .interrupted:
                let removing = VaultSync(library: library) { moment, path in
                    guard path == note.path else { return }
                    if moment == .checked, source.read(archive) == nil {
                        try source.write(text, to: archive)
                        try Self.permissions(0, archived)
                    }
                    if moment == .exchanged, pick.knowledge == .interrupted { throw F.Stop() }
                }
                _ = try await removing.sync(first, during: removing.pass(), under: privacy) { [] }
            case .none: break
            }
            try Self.permissions(0o644, archived)
        }
        try files.copyItem(at: source.vault.appendingPathComponent("OpenBean"), to: copy.vault.appendingPathComponent("OpenBean"))
        var path = archive
        switch pick.before {
        case .unchanged: break
        case .moved:
            path = "OpenBean/Work/Renamed.md"
            try copy.move(archive, to: path)
        case .stripped:
            try copy.edit(path) { $0.split(separator: "\n").filter { !$0.hasPrefix("<!--") && !$0.hasPrefix("openbean_id:") && $0 != "---" }.joined(separator: "\n") }
        case .edited:
            try copy.edit(path) { $0 + "\nAnother edit\n" }
        }
        let bytes = try #require(copy.read(path))
        let second = try await next.connect(copy.vault, kind: .markdown, names: NoteNames(), since: .distantPast, others: [first])
        var destination = second, folder = copy
        switch pick.after {
        case .sourceGone:
            try files.removeItem(at: archived)
        case .backAtOldPath, .backAtNewPath:
            // Both destinations settle the removal before the same physical file comes back.
            for destination in [first, second] { _ = try await next.sync(destination, during: next.pass(), under: privacy) { [] } }
            let returned = pick.after == .backAtOldPath ? note.path : "OpenBean/Returned/\(name)"
            let target = source.vault.appendingPathComponent(returned)
            try files.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try files.moveItem(at: copy.vault.appendingPathComponent(path), to: target)
            (destination, folder, path) = (first, source, returned)
        case .movesAgain:
            try copy.move(path, to: "OpenBean/Mine/Moved again.md")
            path = "OpenBean/Mine/Moved again.md"
        case .stateRemoved:
            try files.removeItem(at: VaultSync.states(in: library).appendingPathComponent(first.id))
        }
        for _ in 0..<2 {
            let report = try await next.sync(destination, during: next.pass(), under: privacy) { [] }.report
            #expect(report.stillPrivate[path] == (pick.knowledge == .none ? nil : [note.id]), "\(pick) at \(path)")
            #expect(folder.read(path) == bytes, "\(pick) at \(path)")
        }
    }

    @Test(arguments: [false, true])
    func aFormerShoppingListCanContainPrivateSpeech(atomic: Bool) throws {
        let f = try F(), note = F.transcript(), list = "OpenBean/Shopping list.md"
        try f.write("Groceries", to: list)
        try f.sync([note])
        let text = try #require(f.read(note.path))
        let file = f.vault.appendingPathComponent(list), vault = VaultFolder(f.vault, .obsidian)
        let identity = try #require(try vault.identity(of: list))
        try text.write(to: file, atomically: atomic, encoding: .utf8)
        #expect((try vault.identity(of: list) != identity) == atomic)
        try Self.permissions(0, file)
        let report = try f.sync([], isPrivate: true)
        #expect(report.removed == [note.path])
        #expect(report.failed[list] != nil)
        try Self.permissions(0o644, file)
        #expect(try f.sync([], isPrivate: true).stillPrivate[list] == [note.id])
        #expect(f.read(list) == text)
    }

    @Test func aFormerShoppingListCanBeTheReturnedOriginal() throws {
        let f = try F(), note = F.transcript(), list = "OpenBean/Shopping list.md"
        try f.sync([note])
        let text = try #require(f.read(note.path))
        try f.sync([], isPrivate: true)
        try f.write("Groceries", to: list)
        try f.sync([])
        try text.write(to: f.vault.appendingPathComponent(list), atomically: false, encoding: .utf8)
        try f.move(list, to: note.path)
        let file = f.vault.appendingPathComponent(note.path)
        try Self.permissions(0, file)
        let copy = "OpenBean/Archive/\(file.lastPathComponent)"
        try f.write(text, to: copy)
        let report = try f.sync([], isPrivate: true)
        #expect(report.removed.isEmpty)
        #expect(report.failed[note.path] != nil)
        #expect(f.read(copy) == text)
        try Self.permissions(0o644, file)
        #expect(try f.sync([], isPrivate: true).removed == [note.path])
        #expect(f.read(copy) == text)
    }

    @Test func aFormerShoppingListCanBeTheFirstNote() throws {
        let f = try F(), seed = try F(), note = F.note()
        try seed.sync([note])
        let text = try #require(seed.read(note.path)), file = f.vault.appendingPathComponent(note.path)
        try f.write("Groceries", to: note.path)
        try f.sync([])
        try text.write(to: file, atomically: false, encoding: .utf8)
        try Self.permissions(0, file)
        #expect(try f.sync([note]).written.isEmpty)
        try Self.permissions(0o644, file)
        #expect(try f.sync([note]).written.isEmpty)
        #expect(f.files == [note.path: text])
    }

    @Test func anUnreadRestorationDoesNotBecomeABackup() throws {
        let f = try F(), note = F.transcript(), moved = "OpenBean/Archive/Moved.md"
        try f.sync([note])
        let text = try #require(f.read(note.path))
        try f.move(note.path, to: moved)
        try f.write(text, to: note.path)
        let file = f.vault.appendingPathComponent(note.path)
        try Self.permissions(0, file)
        #expect(try f.sync([], isPrivate: true).failed[note.path] != nil)
        try Self.permissions(0o644, file)
        let report = try f.sync([], isPrivate: true)
        #expect(report.removed == [note.path])
        #expect(report.stillPrivate == [moved: [note.id]])
        #expect(f.files == [moved: text])
    }

    @Test func anUnreadCopyMadeDuringRemovalStaysTheUsers() throws {
        let f = try F(), note = F.transcript()
        try f.sync([note])
        let text = try #require(f.read(note.path))
        let copy = "OpenBean/Archive/\(f.vault.appendingPathComponent(note.path).lastPathComponent)"
        let file = f.vault.appendingPathComponent(copy)
        let waiting = try f.sync([], isPrivate: true) { moment, path in
            guard moment == .checked, path == note.path else { return }
            try f.write(text, to: copy)
            try Self.permissions(0, file)
        }
        #expect(waiting.failed[copy] != nil)
        try Self.permissions(0o644, file)
        let retry = try f.sync([], isPrivate: true)
        #expect(retry.stillPrivate[copy] == [note.id])
        #expect(f.files == [copy: text])
    }

    @Test func pickingLeavesFirstWriteNamesToTheWriter() async throws {
        let f = try F(), copy = try F(), old = F.note("Old title"), new = F.note("New title")
        let sync = VaultSync(library: f.home.appendingPathComponent("Library"))
        let source = try await sync.connect(f.vault, kind: .markdown, names: NoteNames(), since: .distantPast)
        _ = try await sync.sync(source, during: sync.pass(), under: F.privacy()) { [old] }
        let text = try #require(f.read(old.path))
        let archive = "OpenBean/Archive/Copy.md"
        try copy.write(text, to: new.path)
        try copy.write(text + "\nUser edit\n", to: archive)
        let destination = try await sync.connect(copy.vault, kind: .markdown, names: NoteNames(), since: .distantPast, others: [source])
        let report = try await sync.sync(destination, during: sync.pass(), under: F.privacy()) { [new] }.report
        #expect(report.written.isEmpty)
        #expect(copy.files == [new.path: text, archive: text + "\nUser edit\n"])
    }

    enum Earlier: CaseIterable { case unseen, anotherNote, list, transcript, older }
    enum Now: CaseIterable { case same, transcript, editedTranscript, ownText }
    enum Place: CaseIterable { case recorded, wanted, sameNameElsewhere, unrelated }
    enum Meanwhile: CaseIterable { case nothing, makePrivate, dictate, rename, pickAgain, restart }

    struct Scenario: Sendable {
        let earlier: Earlier
        let now: Now
        let place: Place
        let meanwhile: Meanwhile

        init(_ earlier: Earlier, _ now: Now, _ place: Place, _ meanwhile: Meanwhile) {
            (self.earlier, self.now, self.place, self.meanwhile) = (earlier, now, place, meanwhile)
        }
    }

    // Every pair of values across the four columns appears together.
    static let scenarios: [Scenario] = [
        .init(.unseen, .transcript, .recorded, .makePrivate),
        .init(.list, .editedTranscript, .unrelated, .makePrivate),
        .init(.unseen, .same, .wanted, .nothing),
        .init(.unseen, .editedTranscript, .sameNameElsewhere, .dictate),
        .init(.unseen, .ownText, .unrelated, .rename),
        .init(.anotherNote, .same, .recorded, .dictate),
        .init(.anotherNote, .transcript, .wanted, .rename),
        .init(.anotherNote, .ownText, .sameNameElsewhere, .nothing),
        .init(.list, .same, .sameNameElsewhere, .rename),
        .init(.list, .ownText, .recorded, .pickAgain),
        .init(.transcript, .same, .unrelated, .pickAgain),
        .init(.transcript, .transcript, .sameNameElsewhere, .restart),
        .init(.transcript, .editedTranscript, .recorded, .nothing),
        .init(.transcript, .ownText, .wanted, .makePrivate),
        .init(.older, .transcript, .unrelated, .nothing),
        .init(.older, .editedTranscript, .wanted, .pickAgain),
        .init(.anotherNote, .editedTranscript, .unrelated, .restart),
        .init(.list, .transcript, .wanted, .dictate),
        .init(.older, .same, .recorded, .restart),
        .init(.older, .same, .sameNameElsewhere, .makePrivate),
        .init(.older, .ownText, .unrelated, .dictate),
        .init(.unseen, .transcript, .sameNameElsewhere, .pickAgain),
        .init(.unseen, .ownText, .wanted, .restart),
        .init(.transcript, .editedTranscript, .recorded, .rename),
        .init(.anotherNote, .same, .recorded, .makePrivate),
        .init(.anotherNote, .same, .recorded, .pickAgain),
        .init(.list, .same, .recorded, .nothing),
        .init(.list, .same, .recorded, .restart),
        .init(.transcript, .same, .recorded, .dictate),
        .init(.older, .same, .recorded, .rename),
    ]

    @Test(arguments: scenarios)
    func oneUnreadFileAndOneCopy(_ scenario: Scenario) async throws {
        try await check(scenario.earlier, scenario.now, scenario.place, scenario.meanwhile)
    }

    private func check(_ earlier: Earlier, _ now: Now, _ place: Place, _ meanwhile: Meanwhile) async throws {
        let f = try F(), note = F.transcript(), new = F.transcript("New title")
        let location = f.home.appendingPathComponent("Library")
        var sync = VaultSync(library: location)
        let destination = try await sync.connect(f.vault, kind: .markdown, names: NoteNames(), since: .distantPast)
        func run(_ notes: [VaultNote], under privacy: VaultPrivacy = F.privacy()) async throws -> VaultReport {
            try await sync.sync(destination, during: sync.pass(), under: privacy) { notes }.report
        }
        let older = F.transcript(text: "An earlier transcript")
        let other = F.note("Another conversation", id: "987654321#0")
        _ = try await run([older, other])
        let oldBytes = try #require(f.read(note.path)), otherBytes = try #require(f.read(other.path))
        _ = try await run([note])
        let bytes = try #require(f.read(note.path))
        let moved = "OpenBean/Archive/Copy.md"
        let path: String = switch place {
        case .recorded: note.path
        case .wanted: new.path
        case .sameNameElsewhere: "OpenBean/Archive/\(f.vault.appendingPathComponent(note.path).lastPathComponent)"
        case .unrelated: "OpenBean/My file.md"
        }
        let previous: String? = switch earlier {
        case .unseen: nil
        case .anotherNote: otherBytes
        case .list: "Groceries"
        case .transcript: bytes
        case .older: oldBytes
        }
        if place == .recorded, previous == nil { try f.move(note.path, to: moved) }
        else { try f.write(bytes, to: moved) }
        if let previous {
            try f.write(previous, to: path)
            _ = try await run([])
        }
        let current: String = switch now {
        case .same: previous ?? "Groceries"
        case .transcript: bytes
        case .editedTranscript: bytes + "\nUser edit\n"
        case .ownText: "User text"
        }
        let file = f.vault.appendingPathComponent(path)
        if previous != nil { try current.write(to: file, atomically: false, encoding: .utf8) }
        else { try f.write(current, to: path) }
        try Self.permissions(0, file)
        if meanwhile == .restart { sync = VaultSync(library: location) }
        if meanwhile == .pickAgain {
            await #expect(throws: VaultProblem.self) { try await sync.reconnect(destination, since: .distantPast) }
        }
        var privacy = F.privacy(isPrivate: meanwhile == .makePrivate)
        if meanwhile == .dictate {
            _ = privacy.look(at: F.recording, nil, lines: [.init(start: 0, end: 3, text: "dictated")], dictated: [0])
        }
        let hidden = meanwhile == .makePrivate || meanwhile == .dictate
        let notes = hidden ? [] : [meanwhile == .rename ? new : note]
        let waiting = try await run(notes, under: privacy)
        #expect(!waiting.removed.contains(path))
        if place == .recorded { #expect(waiting.written.isEmpty) }
        #expect(f.read(moved) == bytes)
        if hidden { #expect(waiting.failed[path] != nil, "\(earlier) \(now) \(place) \(meanwhile)") }
        try Self.permissions(0o644, file)
        #expect(f.read(path) == current)
        let settled = try await run(notes, under: privacy)
        if current == "User text" || current.contains("User edit") { #expect(f.read(path) == current) }
        if hidden, f.read(path) == current, current == bytes || current == oldBytes || current.contains("User edit") {
            #expect(settled.stillPrivate[path] != nil)
        }
        if hidden && place == .recorded && earlier == .unseen && now == .transcript {
            #expect(settled.removed == [path], "\(earlier) \(now) \(place) \(meanwhile)")
        }
        let files = f.files
        let again = try await run(notes, under: privacy)
        #expect(again.written.isEmpty && again.removed.isEmpty)
        #expect(f.files == files)
    }

    private static func permissions(_ mode: Int, _ file: URL) throws {
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: file.path)
    }

    /// The first look at a returned file can fail, and another file can have had its name before.
    @Test(arguments: [true, false], [true, false])
    func `a transcript that returns after nobody listed it is still known`(readableAtFirst: Bool, takesAnotherFilesPlace: Bool) async throws {
        let f = try VaultFixture(), sync = VaultSync(library: f.state)
        let destination = try await sync.connect(f.vault, kind: .markdown, names: NoteNames(), since: .distantPast)
        let note = VaultFixture.transcript(), returned = "OpenBean/Mine.md", target = f.vault.appendingPathComponent(returned)
        let outside = f.home.appendingPathComponent("Outside.md")
        func run(isPrivate: Bool, _ notes: [VaultNote]) async throws -> VaultReport {
            try await sync.sync(destination, during: sync.pass(), under: VaultFixture.privacy(isPrivate: isPrivate)) { notes }.report
        }
        _ = try await run(isPrivate: false, [note])
        try FileManager.default.moveItem(at: f.vault.appendingPathComponent(note.path), to: outside)
        try f.write("Shopping list", to: note.path)
        if takesAnotherFilesPlace { try f.write("Another list", to: returned) }
        _ = try await run(isPrivate: false, [note])
        try #require(rename(outside.path, target.path) == 0)
        try f.edit(returned) { _ in "[10:15:02] Priya: Hello" }
        if !readableAtFirst { try Self.permissions(0, target) }
        _ = try await run(isPrivate: false, [note])
        try Self.permissions(0o644, target)
        for _ in 0..<2 {
            #expect(try await run(isPrivate: true, []).stillPrivate[returned] == [note.id])
        }
    }
}
