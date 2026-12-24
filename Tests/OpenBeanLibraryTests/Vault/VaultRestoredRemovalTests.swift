// SPDX-License-Identifier: Apache-2.0

import Foundation
import os
import Testing
@testable import OpenBeanLibrary

struct VaultRestoredRemovalTests {
    private typealias F = VaultFixture
    private let unknown = VaultPrivacy(.init())
    private let id = F.id + "/transcript"

    @Test(arguments: [false, true])
    func repeatedRestorationStaysPrivate(atAnotherName: Bool) throws {
        let f = try F()
        try f.sync([F.transcript()])
        let original = try #require(f.read(F.transcriptPath))
        try f.sync([], isPrivate: true)
        try f.write(original + "\nMy edit\n", to: F.transcriptPath)
        let pass = VaultGate().pass()
        var writer = try f.writer()
        #expect(try writer.sync([F.note()], under: unknown, during: pass).stillPrivate[F.transcriptPath] == [id])
        try FileManager.default.removeItem(at: f.vault.appendingPathComponent(F.transcriptPath))
        #expect(try writer.sync([F.note()], under: unknown, during: pass).stillPrivate.isEmpty)

        let returned = atAnotherName ? "OpenBean/Transcripts/Backup.md" : F.transcriptPath
        try f.write(original, to: returned)
        writer = try f.writer()
        let report = try writer.sync([F.note()], under: unknown, during: pass)
        #expect(f.read(returned) == nil || report.stillPrivate[returned] == [id])
        try f.sync([F.transcript()])
        // The user deleted the note after they had restored it. A file under another name is their own copy.
        #expect((f.read(F.transcriptPath) != nil) == !atAnotherName)
        #expect(try writer.sync([], under: F.privacy(), during: pass).stillPrivate.isEmpty)
    }

    @Test func firstPreparedWriteIsKnownWhenEvicted() async throws {
        let f = try F(), library = f.home.appendingPathComponent("library")
        let sync = VaultSync(library: library) { moment, _ in
            if moment == .prepared { throw F.Stop() }
        }
        let source = try await sync.connect(f.vault, kind: .obsidian, names: NoteNames(), since: .distantPast)
        _ = try await sync.sync(source, during: sync.pass(), under: F.privacy()) { [F.transcript()] }
        let hidden = try #require(f.hidden.first)
        try f.evict(hidden)
        await #expect(throws: VaultProblem.notDownloaded(hidden)) {
            try await sync.sync(source, during: sync.pass(), under: F.privacy(isPrivate: true)) { [] }
        }
        let copy = f.home.appendingPathComponent("Copy")
        try FileManager.default.copyItem(at: f.vault, to: copy)
        await #expect(throws: VaultProblem.notDownloaded(hidden)) {
            try await sync.connect(copy, kind: .obsidian, names: NoteNames(), since: .distantPast, others: [source])
        }
        try f.evict(hidden, back: true)
        _ = try await sync.sync(source, during: sync.pass(), under: F.privacy(isPrivate: true)) { [] }
        #expect(f.hidden.isEmpty)
    }

    @Test(arguments: [false, true])
    func restoredTranscriptUsesTheOldPathBeforeRenaming(edited: Bool) throws {
        let f = try F()
        try f.sync([F.transcript()])
        let original = try #require(f.read(F.transcriptPath))
        try f.sync([], isPrivate: true)
        let restored = edited ? original + "\nThe user's edit\n" : original
        try f.write(restored, to: F.transcriptPath)

        let renamed = F.transcript("New title")
        try f.sync([renamed])
        if edited {
            #expect(f.read(F.transcriptPath) == restored)
            #expect(f.read(renamed.path) == nil)
        } else {
            #expect(f.read(F.transcriptPath) == nil)
            #expect(f.read(renamed.path)?.contains("Priya: Hello") == true)
        }
    }

    /// The user made the copy while the transcript was there, so it isn't the transcript that came back.
    @Test func `a copy from before the removal stays the user's`() throws {
        let f = try F(), copy = F.transcriptPath.replacing("Transcripts/", with: "Personal/")
        try f.sync([F.transcript()])
        let text = try #require(f.read(F.transcriptPath))
        try f.write(text, to: copy)
        try f.sync([])
        try f.sync([], isPrivate: true)
        #expect(f.read(F.transcriptPath) == nil)
        for _ in 0..<2 { try f.sync([F.transcript(text: "Hmm")]) }
        #expect(f.read(copy) == text)
        #expect(Set(F.files(f.vault).filter { $0.value.contains("Hmm") }.keys) != [copy])
    }

    @Test(arguments: [false, true])
    func `a removed transcript with a number in its name comes back in another folder`(isSeenWhilePrivate: Bool) throws {
        let f = try F(), numbered = F.transcriptPath.replacing(".md", with: " 2.md"), returned = numbered.replacing("Transcripts/", with: "Personal/")
        try f.write("Mine\n", to: F.transcriptPath)
        try f.sync([F.transcript()])
        let text = try #require(f.read(numbered))
        try f.sync([], isPrivate: true)
        try FileManager.default.removeItem(at: f.vault.appendingPathComponent(F.transcriptPath))
        try f.write(text, to: returned)
        if isSeenWhilePrivate { try f.sync([], isPrivate: true) }
        for _ in 0..<2 { try f.sync([F.transcript(text: "Hmm")]) }
        #expect(!F.files(f.vault).values.contains { $0.contains("Priya: Hello") })
        #expect(F.files(f.vault).values.count { $0.contains("Hmm") } == 1)
    }

    /// The run stops right after it took the transcript away, before it looks through the folder.
    @Test(arguments: [false, true], [false, true])
    func `a stopped removal knows the copies from before`(isNumbered: Bool, isCopyFromBefore: Bool) throws {
        for isSeenWhilePrivate in [false, true] {
            let f = try F(), gate = VaultGate(), path = isNumbered ? F.transcriptPath.replacing(".md", with: " 2.md") : F.transcriptPath
            if isNumbered { try f.write("Mine\n", to: F.transcriptPath) }
            try f.sync([F.transcript()])
            let text = try #require(f.read(path)), copy = path.replacing("Transcripts/", with: "Personal/")
            if isCopyFromBefore { try f.write(text, to: copy) }
            var writer = try f.writer { moment, _ in if moment == .kept { gate.withdraw() } }
            #expect(throws: VaultPass.Withdrawn.self) { try writer.sync([], under: F.privacy(isPrivate: true), during: gate.pass()) }
            #expect(f.read(path) == nil)
            if !isCopyFromBefore { try f.write(text, to: copy) }
            if isSeenWhilePrivate { try f.sync([], isPrivate: true) }
            for _ in 0..<2 { try f.sync([F.transcript(text: "Hmm")]) }
            #expect(F.files(f.vault).values.contains { $0.contains("Priya: Hello") } == isCopyFromBefore)
            #expect(F.files(f.vault).values.count { $0.contains("Hmm") } == 1)
        }
    }

    @Test(arguments: [VaultWriter.Moment.read, .recorded, .checked], [false, true])
    func `a copy that the user makes during the removal stays theirs`(moment: VaultWriter.Moment, isStopped: Bool) throws {
        let f = try F(), copy = F.transcriptPath.replacing("Transcripts/", with: "Personal/"), gate = VaultGate()
        try f.sync([F.transcript()])
        let text = try #require(f.read(F.transcriptPath))
        _ = try? f.sync([], isPrivate: true, during: gate.pass()) { now, path in
            guard path == F.transcriptPath else { return }
            if now == moment { try f.write(text, to: copy) }
            if isStopped, now == .exchanged {
                gate.withdraw()
                throw F.Stop()
            }
        }
        for _ in 0..<2 { try f.sync([], isPrivate: true) }
        for _ in 0..<2 { try f.sync([F.transcript(text: "Hmm")]) }
        #expect(f.read(copy) == text)
        #expect(F.files(f.vault).values.count { $0.contains("Hmm") } == 1)
    }

    /// A backup brings back the hidden file of a finished removal together with an older record. The next run finishes it once more.
    @Test func `a restored removal knows the copies from before`() throws {
        let f = try F(), copy = F.transcriptPath.replacing("Transcripts/", with: "Personal/"), visible = f.vault.appendingPathComponent(F.transcriptPath)
        try f.sync([F.transcript()])
        let text = try #require(f.read(F.transcriptPath))
        try f.write(text, to: copy)
        try FileManager.default.removeItem(at: visible)
        try f.write(text, to: f.writer().temporary(for: F.transcriptPath, id: id + "/removal"))
        for _ in 0..<2 { try f.sync([], isPrivate: true) }
        for _ in 0..<2 { try f.sync([F.transcript(text: "Hmm")]) }
        #expect(f.read(copy) == text)
        #expect(F.files(f.vault).values.count { $0.contains("Hmm") } == 1)
    }

    /// A backup brings the note back while it is private, and the user copies it before the next run.
    @Test(arguments: [false, true])
    func `a second removal knows the copies too`(comesBackAgain: Bool) throws {
        let f = try F(), copy = F.transcriptPath.replacing("Transcripts/", with: "Personal/")
        try f.sync([F.transcript()])
        let text = try #require(f.read(F.transcriptPath))
        try f.sync([], isPrivate: true)
        for path in [F.transcriptPath, copy] { try f.write(text, to: path) }
        for _ in 0..<2 { try f.sync([], isPrivate: true) }
        if comesBackAgain {
            try f.write(text, to: F.transcriptPath)
            try f.sync([], isPrivate: true)
        }
        #expect(f.read(F.transcriptPath) == nil)
        for _ in 0..<2 { try f.sync([F.transcript(text: "Hmm")]) }
        #expect(f.read(copy) == text)
        #expect(F.files(f.vault).values.count { $0.contains("Hmm") } == 1)
    }

    /// The user takes the properties out of a copy, and puts them back once the conversation is private.
    @Test(arguments: ["Stadtwerke offer", "Other"], [false, true])
    func `a removal knows a copy without its id`(title: String, hasNewText: Bool) throws {
        // Without its name, its id and its text, nothing tells that a file is a copy.
        if title == "Other", hasNewText { return }
        let f = try F(), copy = F.transcriptPath.replacing("Transcripts/", with: "Personal/").replacing("Stadtwerke offer", with: title)
        try f.sync([F.transcript()])
        let text = try #require(f.read(F.transcriptPath)), changed = text.replacing("Hello", with: "Hi")
        #expect(changed != text && copy != F.transcriptPath)
        let body = try #require((hasNewText ? changed : text).components(separatedBy: "---\n").last)
        try f.write(body, to: copy)
        #expect(try f.sync([], isPrivate: true).stillPrivate[copy] != nil)
        try f.write(changed, to: copy)
        for _ in 0..<2 { try f.sync([F.transcript(title, text: "Hmm")]) }
        #expect(f.read(copy) == changed)
        #expect(F.files(f.vault).values.count { $0.contains("Hmm") } == 1)
    }

    /// The user sorts their folders while the conversation is private, with or without a run between.
    @Test(arguments: [false, true], [false, true])
    func `a copy stays the user's when it moves`(isSeen: Bool, isSavedAnew: Bool) throws {
        let f = try F(), copy = F.transcriptPath.replacing("Transcripts/", with: "Personal/"), other = F.transcriptPath.replacing("Transcripts/", with: "Archive/")
        try f.sync([F.transcript()])
        let text = try #require(f.read(F.transcriptPath))
        try f.write(text, to: copy)
        try f.sync([], isPrivate: true)
        if isSavedAnew {
            try FileManager.default.removeItem(at: f.vault.appendingPathComponent(copy))
            try f.write(text, to: copy)
            try f.sync([], isPrivate: true)
        }
        try f.move(copy, to: other)
        if isSeen { try f.sync([], isPrivate: true) }
        for _ in 0..<2 { try f.sync([F.transcript(text: "Hmm")]) }
        #expect(f.read(other) == text)
        #expect(F.files(f.vault).values.count { $0.contains("Hmm") } == 1)
    }

    @Test func `a copy stays the user's when it moves after a run that stopped`() throws {
        let f = try F(), copy = F.transcriptPath.replacing("Transcripts/", with: "Personal/"), other = F.transcriptPath.replacing("Transcripts/", with: "Archive/")
        try f.sync([F.transcript()])
        let text = try #require(f.read(F.transcriptPath)), gate = VaultGate()
        try f.write(text, to: copy)
        #expect(throws: VaultPass.Withdrawn.self) { try f.sync([], isPrivate: true, during: gate.pass()) { moment, _ in if moment == .kept { gate.withdraw() } } }
        try f.move(copy, to: other)
        for _ in 0..<2 { try f.sync([F.transcript(text: "Hmm")]) }
        #expect(f.read(other) == text)
        #expect(F.files(f.vault).values.count { $0.contains("Hmm") } == 1)
    }

    /// An editor can move the old text away and save a new file in its place.
    @Test(arguments: ["Hello", "Hello!"], [false, true])
    func `a protected copy and the backup of it both stay the user's`(_ words: String, isSeen: Bool) throws {
        let f = try F(), copy = F.transcriptPath.replacing("Transcripts/", with: "Personal/"), backup = "OpenBean/Personal/Backup.md"
        try f.sync([F.transcript()])
        let text = try #require(f.read(F.transcriptPath)), new = text.replacing("Hello", with: words)
        try f.write(text, to: copy)
        try f.sync([], isPrivate: true)
        try f.move(copy, to: backup)
        try f.write(new, to: copy)
        if isSeen { try f.sync([], isPrivate: true) }
        for _ in 0..<2 { try f.sync([F.transcript(text: "Hmm")]) }
        #expect(f.read(copy) == new && f.read(backup) == text)
        #expect(F.files(f.vault).values.count { $0.contains("Hmm") } == 1)
    }

    /// The user copies the second note after the run took the first one away.
    @Test func `a removal knows a copy that came during the round`() throws {
        let f = try F(), both = [F.transcript(), F.transcript("Other", id: "\(F.recording)#1")]
        try f.sync(both)
        let notes = [F.transcriptPath, F.transcriptPath.replacing("Stadtwerke offer", with: "Other")], texts = try notes.map { try #require(f.read($0)) }
        func copy(of path: String) -> String { path.replacing("Transcripts/", with: "Personal/") }
        var removed: [String] = []
        try f.sync([], isPrivate: true) { moment, path in
            guard moment == .exchanged, let i = notes.firstIndex(of: path) else { return }
            removed.append(path)
            if removed.count == 1 { try f.write(texts[1 - i], to: copy(of: notes[1 - i])) }
        }
        #expect(Set(removed) == Set(notes))
        let last = copy(of: removed[1]), text = try #require(f.read(last))
        for _ in 0..<2 { try f.sync(both) }
        #expect(f.read(last) == text)
        // The copy has the name now, so the note comes back with a number.
        #expect(f.read(removed[0]) != nil && f.read(removed[1].replacing(".md", with: " 2.md")) != nil)
    }

    @Test func `a copy stays the user's when its name changes its case`() throws {
        let f = try F(), copy = F.transcriptPath.replacing("Transcripts/", with: "Personal/"), other = copy.uppercased().replacing(".MD", with: ".md")
            .replacing("OPENBEAN/PERSONAL", with: "OpenBean/Personal")
        try f.sync([F.transcript()])
        let text = try #require(f.read(F.transcriptPath))
        try f.write(text, to: copy)
        try f.sync([], isPrivate: true)
        let folder = f.vault
        try FileManager.default.moveItem(at: folder.appendingPathComponent(copy), to: folder.appendingPathComponent("moving"))
        try FileManager.default.moveItem(at: folder.appendingPathComponent("moving"), to: folder.appendingPathComponent(other))
        try f.sync([], isPrivate: true)
        for _ in 0..<2 { try f.sync([F.transcript(text: "Hmm")]) }
        #expect(f.read(other) == text)
        #expect(F.files(f.vault).values.count { $0.contains("Hmm") } == 1)
    }

    @Test func `the removed text under a number is a backup of the user's`() throws {
        let f = try F(), backup = F.transcriptPath.replacing(".md", with: " 2.md")
        try f.sync([F.transcript()])
        let text = try #require(f.read(F.transcriptPath))
        try f.sync([], isPrivate: true)
        try FileManager.default.createDirectory(at: f.vault.appendingPathComponent(F.transcriptPath), withIntermediateDirectories: true)
        try f.write(text, to: backup)
        for _ in 0..<2 { try f.sync([F.transcript(text: "Hmm")]) }
        #expect(f.read(backup) == text)
        #expect(F.files(f.vault).values.count { $0.contains("Hmm") } == 1)
    }

    @Test func withdrawnFirstWriteRemembersItsHiddenName() throws {
        let f = try F(), gate = VaultGate()
        var writer = try f.writer { moment, _ in
            if moment == .read { gate.withdraw() }
        }
        #expect(throws: VaultPass.Withdrawn.self) {
            try writer.sync([F.transcript()], under: F.privacy(), during: gate.pass())
        }
        #expect(f.read(F.transcriptPath) == nil)
        let hidden = writer.temporary(for: F.transcriptPath, id: id)
        try f.write("An edit without an ID", to: hidden)
        try f.evict(hidden)
        #expect(throws: VaultProblem.notDownloaded(hidden)) { try f.sync([], isPrivate: true) }
        try f.evict(hidden, back: true)
        try f.sync([F.transcript()])
        #expect(f.read(F.transcriptPath)?.contains("Priya: Hello") == true)
        #expect(f.kept.contains("An edit without an ID"))
    }

    @Test(arguments: [false, true])
    func aFirstPublishNeverDisplacedTheHiddenSaveThatComesBack(deletedBeforeRecovery: Bool) throws {
        let f = try F()
        try f.sync([F.transcript()]) { moment, _ in
            if moment == .exchanged { throw F.Stop() }
        }
        let original = try #require(f.read(F.transcriptPath))
        var writer = try f.writer()
        let hidden = writer.temporary(for: F.transcriptPath, id: id)
        let saved = original + "\nThe user's hidden edit"
        let visible = f.vault.appendingPathComponent(F.transcriptPath)
        if deletedBeforeRecovery { try FileManager.default.removeItem(at: visible) }
        try f.write(saved, to: hidden)
        _ = try writer.sync([F.note()], under: unknown, during: VaultGate().pass())
        #expect(f.read(F.transcriptPath) == (deletedBeforeRecovery ? nil : original))
        #expect(f.kept.contains(saved))

        if !deletedBeforeRecovery { try FileManager.default.removeItem(at: visible) }
        #expect(try f.sync([F.transcript()]).written.isEmpty)
        #expect(f.read(F.transcriptPath) == nil)
    }

    @Test func aWithdrawnPublicRunCannotReleaseWithheldSpeech() throws {
        let f = try F(), gate = VaultGate()
        try f.sync([F.transcript()])
        let original = try #require(f.read(F.transcriptPath))
        try f.sync([], isPrivate: true)
        let pass = gate.pass()
        gate.withdraw()
        #expect(throws: VaultPass.Withdrawn.self) { try f.sync([], during: pass) }

        try f.write(original, to: F.transcriptPath)
        var writer = try f.writer()
        let report = try writer.sync([], under: unknown, during: gate.pass())
        #expect(report.removed == [F.transcriptPath])
        #expect(f.read(F.transcriptPath) == nil)
    }

    @Test func anOldHiddenRemovalDoesNotUndoTheUsersDeletion() throws {
        let f = try F()
        try f.sync([F.transcript()])
        let original = try #require(f.read(F.transcriptPath))
        let removal = try f.writer().temporary(for: F.transcriptPath, id: id + "/removal")
        try f.sync([], isPrivate: true)
        try f.sync([F.transcript()])
        try FileManager.default.removeItem(at: f.vault.appendingPathComponent(F.transcriptPath))

        try f.write(original, to: removal)
        let report = try f.sync([F.transcript()])
        #expect(report.written.isEmpty)
        #expect(f.read(F.transcriptPath) == nil)
        #expect(f.read(removal) == nil)
        #expect(f.kept.contains(original))
    }

    @Test func writingDifferentSpeechDoesNotReleaseTheWithdrawnSpeech() throws {
        let f = try F()
        try f.sync([F.transcript()])
        let original = try #require(f.read(F.transcriptPath))
        var privacy = VaultPrivacy(.init())
        _ = privacy.look(at: F.recording, F.file(.private, .personal), lines: [], dictated: [])
        var writer = try f.writer()
        let pass = VaultGate().pass()
        _ = try writer.sync([], under: privacy, during: pass)
        var publicPart = F.transcript(text: "Different public speech")
        publicPart.quotes = [privacy.quote(F.recording, [3602...3605])]
        _ = try writer.sync([publicPart], under: privacy, during: pass)

        let copy = "OpenBean/Transcripts/Backup.md"
        try f.write(original, to: copy)
        writer = try f.writer()
        let report = try writer.sync([], under: unknown, during: pass)
        #expect(report.stillPrivate == [copy: [id]])
        #expect(f.read(F.transcriptPath)?.contains("Different public speech") == true)
    }

    @Test func anUnidentifiedTranscriptInACopiedFolderKeepsTheWarning() async throws {
        let f = try F(), sync = VaultSync(library: f.home.appendingPathComponent("library"))
        let source = try await sync.connect(f.vault, kind: .obsidian, names: NoteNames(), since: .distantPast)
        _ = try await sync.sync(source, during: sync.pass(), under: F.privacy()) { [F.transcript()] }
        _ = try await sync.sync(source, during: sync.pass(), under: F.privacy(isPrivate: true)) { [] }

        let renamed = "OpenBean/Transcripts/Unidentified.md"
        let text = "<!-- openbean:transcript -->\nPriya: Hello, with a correction.\n<!-- /openbean -->\n"
        try f.write(text, to: renamed)
        let copy = f.home.appendingPathComponent("Copy")
        try FileManager.default.copyItem(at: f.vault, to: copy)
        let picked = try await sync.connect(copy, kind: .obsidian, names: NoteNames(), since: .distantPast, others: [source])
        let report = try await sync.sync(picked, during: sync.pass(), under: unknown) { [] }.report
        #expect(report.stillPrivate[renamed] == [id])
        #expect(try String(contentsOf: copy.appendingPathComponent(renamed), encoding: .utf8) == text)
    }

    @Test(arguments: [true, false])
    func pendingRenameDoesNotKeepAnUnrelatedHiddenFile(writableStore: Bool) throws {
        let f = try F(), index = "index.md"
        let renamed = F.path.replacing("Stadtwerke offer", with: "Other")
        try f.sync([F.note(), F.transcript()])
        let original = try #require(f.read(F.transcriptPath))
        try f.sync([], isPrivate: true)
        try f.write("An unrelated note.", to: index)
        _ = try f.sync([F.note("Other")]) { moment, _ in
            if moment == .exchanged {
                try f.write("My racing save", to: renamed)
                try f.evict(index)
            }
        }
        let hidden = try f.writer().temporary(for: F.transcriptPath, id: id)
        let text = original + "\nMy hidden edit\n"
        try f.write(text, to: hidden)
        if !writableStore {
            try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: f.state.appendingPathComponent("replaced").path)
        }
        let report = try f.sync([], isPrivate: true)
        #expect(report.unfinished[F.id] == F.path)
        #expect(f.read(renamed) == "My racing save")
        if writableStore {
            #expect(f.read(hidden) == nil)
            #expect(f.kept.contains(text))
        } else {
            #expect(report.failed[hidden] != nil)
            #expect(f.read(hidden) == text)
        }
    }

    @Test func manyLocalLinksDoNotStopRename() throws {
        let f = try F(kind: .markdown)
        try f.sync([F.note()], kind: .markdown)
        let links = (0..<25_000).map { "[\($0)](<\(f.home.path)/Other folder/Note \($0).md>)" }
        try f.write(links.joined(separator: "\n"), to: "index.md")
        let start = ContinuousClock.now
        let report = try f.sync([F.note("Other")], kind: .markdown)
        print("25,000 links, rename run \(start.duration(to: .now)), unfinished \(report.unfinished.count)")
        #expect(report.unfinished.isEmpty)
        #expect(f.read(F.path) == nil)
        #expect(f.read(F.path.replacing("Stadtwerke offer", with: "Other")) != nil)
    }

    @Test func aLookupCanKeepMakingProgressPastTheStallLimit() {
        let linked = VaultLinkLookup.whileProgressing { progress in
            for _ in 0..<8 {
                Thread.sleep(forTimeInterval: 0.1)
                try progress.advance()
            }
            return true
        }
        #expect(linked == true)
    }

    @Test func aHungVolumeCannotTakeFurtherLookupSlots() throws {
        let volume = UUID().uuidString
        let entered = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        // A busy computer can stall a lookup before it starts. The shared thread pool can be full for minutes then.
        Thread.detachNewThread {
            let hasStarted = OSAllocatedUnfairLock(initialState: false)
            while !hasStarted.withLock({ $0 }) {
                _ = VaultLinkLookup.whileProgressing { progress in
                    try progress.onVolume(volume) {
                        hasStarted.withLock { $0 = true }
                        entered.signal()
                        _ = release.wait(timeout: .now() + .seconds(400))
                        return true
                    }
                }
            }
        }
        defer { release.signal() }
        try #require(entered.wait(timeout: .now() + .seconds(300)) == .success)
        for _ in 0..<4 {
            #expect(VaultLinkLookup.whileProgressing { progress in try progress.onVolume(volume) { true } } == nil)
        }
        #expect((0..<20).contains { _ in
            VaultLinkLookup.whileProgressing { progress in try progress.onVolume(volume + "-other") { true } } == true
        })
    }
}
