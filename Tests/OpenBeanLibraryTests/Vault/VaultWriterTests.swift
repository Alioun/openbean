// SPDX-License-Identifier: Apache-2.0

import Foundation
import Testing
@testable import OpenBeanLibrary

struct VaultWriterTests {
    typealias Fixture = VaultFixture
    typealias Moment = VaultWriter.Moment

    let fixture: VaultFixture
    init() throws { fixture = try VaultFixture() }

    // MARK: Writing

    @Test func `a conversation and its transcript link to each other`() throws {
        let report = try fixture.sync([Fixture.note(), Fixture.transcript()])
        #expect(Set(report.written) == [Fixture.path, Fixture.transcriptPath])
        #expect(fixture.read() == """
        ---
        title: Stadtwerke offer
        openbean_id: "1797586500#0"
        tags:
          - recording
          - work
        ---

        <!-- openbean:links -->
        [Open in OpenBean](openbean://open/1797586500) · no diary
        <!-- /openbean -->

        <!-- openbean:summary -->
        ## Summary

        Priya wants the offer before Christmas.
        <!-- /openbean -->

        <!-- openbean:my_todos -->
        ## My to-dos

        - [ ] Send Priya the offer ^ob-7k3f9a
        <!-- /openbean -->

        <!-- openbean:transcript -->
        ## Transcript

        [[2026-12-18 1015 Stadtwerke offer (transcript)|Full transcript]]
        <!-- /openbean -->

        """)
        #expect(fixture.read(Fixture.transcriptPath)?.contains("[[2026-12-18 1015 Stadtwerke offer|Back to the conversation]]") == true)
        #expect(fixture.hidden.isEmpty)
    }

    @Test func `a plain folder gets relative links`() throws {
        let plain = try VaultFixture(kind: .markdown)
        try plain.sync([Fixture.note(), Fixture.transcript()], kind: .markdown)
        #expect(plain.read()?.contains("[Full transcript](../Transcripts/2026-12-18%201015%20Stadtwerke%20offer%20%28transcript%29.md)") == true)
    }

    @Test func `a second run changes no file and no date, in the vault or the library`() throws {
        let notes = [Fixture.note(), Fixture.transcript(), Fixture.note("Tür", folder: "Personal", id: "1797590000#0")]
        try fixture.sync(notes)
        let before = VaultFixture.stamps(fixture.home)
        #expect(try fixture.sync(notes) == VaultReport())
        #expect(VaultFixture.stamps(fixture.home) == before)
    }

    @Test func `an update keeps the old file outside the vault for 30 days`() throws {
        try fixture.sync([Fixture.note()])
        let old = try #require(fixture.read())
        let created = try FileManager.default.attributesOfItem(atPath: fixture.vault.appendingPathComponent(Fixture.path).path)[.creationDate] as? Date
        #expect(try fixture.sync([Fixture.note(summary: "New")]).written == [Fixture.path])
        #expect(fixture.read()?.contains("New") == true)
        #expect(fixture.kept == [old])
        #expect(try FileManager.default.attributesOfItem(atPath: fixture.vault.appendingPathComponent(Fixture.path).path)[.creationDate] as? Date == created)

        ReplacedFiles(state: fixture.state).purge(at: Date().addingTimeInterval(29 * 86_400))
        #expect(fixture.kept == [old])
        ReplacedFiles(state: fixture.state).purge(at: Date().addingTimeInterval(31 * 86_400))
        #expect(fixture.kept == [])
    }

    @Test func `the user's own template arranges a new note`() throws {
        let note = VaultNote(id: "1#0", folder: "OpenBean/Work", name: "Mine") { _ in
            let summary = NoteContent.Section(key: "summary", body: "Short")
            return .init(NoteContent(properties: [NoteProperty("openbean_id", .text("1#0"))], sections: [summary]), arranged: NoteArrangement("# Mine\n\n\(summary)\n\nMy checklist\n"))
        }
        try fixture.sync([note])
        let text = try #require(fixture.read("OpenBean/Work/Mine.md"))
        #expect(text.contains("openbean_id: \"1#0\"") && text.contains("# Mine") && text.hasSuffix("My checklist\n"))
        #expect(try fixture.sync([note]) == VaultReport())
    }

    // MARK: Folders OpenBean can't use

    @Test(arguments: ["missing", "file", "trash", "no vault", "read only", "read only inside", "in the cloud", "part in the cloud", "note in the cloud", "blocked"])
    func `a folder that can't be used gives an error and no writes`(_ what: String) throws {
        let files = FileManager.default, root = fixture.vault
        if what.contains("inside") || what.contains("part") || what.contains("note") { try fixture.sync([Fixture.note()]) }
        var target = root
        let expected: VaultProblem
        switch what {
        case "missing":
            try files.removeItem(at: root)
            expected = .missing
        case "file":
            try files.removeItem(at: root)
            try Data("x".utf8).write(to: root)
            expected = .missing
        case "trash":
            target = fixture.home.appendingPathComponent(".Trash/My vault")
            try files.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: false)
            try files.moveItem(at: root, to: target)
            expected = .missing
        case "no vault":
            try files.removeItem(at: root.appendingPathComponent(".obsidian"))
            expected = .notAVault
        case "read only":
            try files.setAttributes([.posixPermissions: 0o555], ofItemAtPath: root.path)
            expected = .readOnly("")
        case "read only inside":
            try files.setAttributes([.posixPermissions: 0o555], ofItemAtPath: root.appendingPathComponent("OpenBean/Work").path)
            expected = .readOnly("OpenBean/Work")
        case "in the cloud":
            try files.removeItem(at: root)
            try Data().write(to: fixture.home.appendingPathComponent(".My vault.icloud"))
            expected = .notDownloaded("")
        case "part in the cloud":
            try files.removeItem(at: root.appendingPathComponent("OpenBean/Work"))
            try Data().write(to: root.appendingPathComponent("OpenBean/.Work.icloud"))
            expected = .notDownloaded("OpenBean/Work")
        case "note in the cloud":
            try files.moveItem(at: root.appendingPathComponent(Fixture.path),
                               to: root.appendingPathComponent("OpenBean/Work/.2026-12-18 1015 Stadtwerke offer.md.icloud"))
            expected = .notDownloaded(Fixture.path)
        default:
            try Data("mine".utf8).write(to: root.appendingPathComponent("OpenBean"))
            expected = .blocked("OpenBean")
        }
        let before = VaultFixture.stamps(fixture.home)
        var writer = try VaultWriter(root: target, kind: .obsidian, state: fixture.home.appendingPathComponent(files.fileExists(atPath: fixture.state.path) ? "state" : "other state"))
        #expect(throws: expected) { try writer.sync([Fixture.note(summary: "New"), Fixture.transcript()], under: Fixture.privacy(), during: VaultGate().pass()) }
        let after = VaultFixture.stamps(fixture.home).filter { !$0.key.hasPrefix("other state") }
        #expect(after == before)
    }

    enum Change: CaseIterable { case write, move, remove }

    @Test(arguments: Change.allCases)
    func `a step that the folder left in the middle is finished when it is back`(_ change: Change) throws {
        try fixture.sync([Fixture.note(), Fixture.transcript()])
        let away = fixture.home.appendingPathComponent("Away"), old = try #require(fixture.read(Fixture.transcriptPath))
        func run(_ reached: @escaping (Moment, String) throws -> Void = { _, _ in }) throws -> VaultReport {
            switch change {
            case .write: try fixture.sync([Fixture.transcript(text: "New")], reached)
            case .move: try fixture.sync([Fixture.note(), Fixture.transcript("Offer 2027")], reached)
            case .remove: try fixture.sync([], isPrivate: true, reached)
            }
        }
        #expect(throws: VaultProblem.missing) {
            _ = try run { [vault = fixture.vault] moment, _ in if moment == .exchanged { try FileManager.default.moveItem(at: vault, to: away) } }
        }
        try FileManager.default.moveItem(at: away, to: fixture.vault)
        _ = try run()
        #expect(fixture.hidden.isEmpty)
        let transcripts = fixture.files.filter { $0.key.hasPrefix("OpenBean/Transcripts/") }
        switch change {
        case .write: #expect(transcripts.values.contains { $0.contains("New") } && transcripts.count == 1 && fixture.kept == [old])
        case .move: #expect(transcripts == ["OpenBean/Transcripts/2026-12-18 1015 Offer 2027 (transcript).md": old])
        case .remove: #expect(transcripts.isEmpty && fixture.kept == [old])
        }
    }

    @Test func `a vault that goes away during the run doesn't come back as an empty folder`() throws {
        let vault = fixture.vault
        #expect(throws: VaultProblem.missing) {
            try fixture.sync([Fixture.note(), Fixture.transcript()]) { moment, _ in
                if moment == .read, FileManager.default.fileExists(atPath: vault.path) { try FileManager.default.removeItem(at: vault) }
            }
        }
        #expect(!FileManager.default.fileExists(atPath: vault.path))
    }

    @Test(arguments: ["OpenBean", "OpenBean/Work"])
    func `a linked folder inside the user's folder gets no notes`(_ path: String) throws {
        let elsewhere = fixture.home.appendingPathComponent("Elsewhere"), link = fixture.vault.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: false)
        try FileManager.default.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: elsewhere)
        #expect(throws: VaultProblem.blocked(path)) { try fixture.sync([Fixture.transcript(), Fixture.note()]) }
        #expect(VaultFixture.files(elsewhere).isEmpty && !fixture.files.keys.contains { $0.hasSuffix(".md") })
    }

    @Test func `the user's folder and its settings may be links`() throws {
        let real = fixture.home.appendingPathComponent("Real"), settings = fixture.vault.appendingPathComponent(".obsidian")
        try FileManager.default.moveItem(at: settings, to: fixture.home.appendingPathComponent("Settings"))
        try FileManager.default.createSymbolicLink(at: settings, withDestinationURL: fixture.home.appendingPathComponent("Settings"))
        try FileManager.default.moveItem(at: fixture.vault, to: real)
        try FileManager.default.createSymbolicLink(at: fixture.vault, withDestinationURL: real)
        #expect(try fixture.sync([Fixture.note()]).written == [Fixture.path])
        #expect(FileManager.default.fileExists(atPath: real.appendingPathComponent(Fixture.path).path))
    }

    @Test func `a note that the user replaced by a link is theirs`() throws {
        try fixture.sync([Fixture.note(), Fixture.transcript()])
        var real: [URL] = []
        for path in [Fixture.path, Fixture.transcriptPath] {
            let place = fixture.vault.appendingPathComponent(path)
            real.append(fixture.home.appendingPathComponent(place.lastPathComponent))
            try FileManager.default.moveItem(at: place, to: real.last!)
            try FileManager.default.createSymbolicLink(at: place, withDestinationURL: real.last!)
        }
        let before = VaultFixture.stamps(fixture.vault), texts = try real.map { try String(contentsOf: $0, encoding: .utf8) }
        let report = try fixture.sync([Fixture.note("New title", summary: "New")], isPrivate: true)
        #expect(report.edited == [Fixture.path: [Fixture.id]] && report.stillPrivate == [Fixture.transcriptPath: [Fixture.id + "/transcript"]])
        #expect(VaultFixture.stamps(fixture.vault) == before)
        #expect(try real.map { try String(contentsOf: $0, encoding: .utf8) } == texts)
    }

    // MARK: The user's text

    @Test func `a note the user changed is left alone and reported`() throws {
        try fixture.sync([Fixture.note()])
        let mine = try #require(fixture.read()) + "My line\n"
        try fixture.write(mine)
        let report = try fixture.sync([Fixture.note("New title", summary: "New")])
        #expect(report.edited == [Fixture.path: [Fixture.id]] && report.written.isEmpty)
        #expect(fixture.read() == mine)
        #expect(fixture.files.keys.filter { $0.hasSuffix(".md") }.count == 1)
    }

    @Test(arguments: [Moment.read, .prepared, .recorded, .checked, .exchanged, .kept])
    func `a save by the user during the write is never lost`(_ moment: Moment) throws {
        try fixture.sync([Fixture.note()])
        let old = try #require(fixture.read()), mine = old + "My line\n"
        var hasSaved = false
        let report = try fixture.sync([Fixture.note(summary: "New")]) { now, _ in
            guard now == moment, !hasSaved else { return }
            hasSaved = true
            try fixture.write(mine)
        }
        #expect(hasSaved)
        #expect(fixture.read() == mine)
        #expect(report.failed.isEmpty)
        #expect(fixture.hidden.isEmpty)
        let next = try fixture.sync([Fixture.note(summary: "New")])
        #expect(next.edited == [Fixture.path: [Fixture.id]])
        #expect(fixture.read() == mine)
    }

    @Test(arguments: [Moment.read, .prepared, .recorded, .checked])
    func `a file that appears at the place of a new note stays`(_ moment: Moment) throws {
        let other = "OpenBean/Work/2026-12-18 1015 Stadtwerke offer 2.md"
        let report = try fixture.sync([Fixture.transcript(), Fixture.note()]) { now, path in
            if now == moment, path == Fixture.path { try fixture.write("Mine") }
        }
        #expect(fixture.read() == "Mine")
        #expect(fixture.hidden.isEmpty)
        // The new note has another name, and the links to it know.
        #expect(Set(report.written) == [other, Fixture.transcriptPath])
        #expect(fixture.read(Fixture.transcriptPath)?.contains("[[2026-12-18 1015 Stadtwerke offer 2|") == true)
        #expect(try fixture.sync([Fixture.transcript(), Fixture.note()]) == VaultReport())
    }

    @Test func `a note that finds no name is unfinished`() throws {
        let report = try fixture.sync([Fixture.note()]) { now, path in if now == .read { try fixture.write("Mine", to: path) } }
        #expect(report.written.isEmpty && report.failed.isEmpty)
        #expect(Array(report.unfinished.keys) == [Fixture.id])
        #expect(fixture.hidden.isEmpty)
    }

    @Test(arguments: Moment.allCases)
    func `a run that stops loses nothing and the next one finishes`(_ moment: Moment) throws {
        for (first, second) in [(nil, "New"), ("Old", "New")] as [(String?, String)] {
            for isSaving in [false, true] {
                let fixture = try VaultFixture()
                if let first { try fixture.sync([Fixture.note(summary: first)]) }
                let old = fixture.read(), mine = (old ?? "") + "My line\n"
                try fixture.sync([Fixture.note(summary: second)]) { now, _ in
                    guard now == moment else { return }
                    if isSaving { try fixture.write(mine) }
                    throw Fixture.Stop()
                }
                let texts = Set(fixture.files.values).union(fixture.kept)
                if let old, !isSaving { #expect(texts.contains(old)) }
                if isSaving, moment != .kept || first != nil { #expect(texts.contains(mine)) }

                let report = try fixture.sync([Fixture.note(summary: second)])
                #expect(fixture.hidden.isEmpty && report.failed.isEmpty)
                if isSaving, moment != .kept || first != nil {
                    #expect(fixture.read() == mine)
                } else {
                    #expect(fixture.read()?.contains(second) == true)
                    if let old { #expect(fixture.kept.contains(old)) }
                }
                let before = VaultFixture.stamps(fixture.home)
                try fixture.sync([Fixture.note(summary: second)])
                #expect(VaultFixture.stamps(fixture.home) == before)
            }
        }
    }

    @Test(arguments: Moment.allCases)
    func `nothing appears after something in the run became private`(_ moment: Moment) throws {
        try fixture.sync([Fixture.note()])
        let old = try #require(fixture.read()), gate = VaultGate()
        #expect(throws: VaultPass.Withdrawn.self) {
            try fixture.sync([Fixture.note(summary: "Secret"), Fixture.transcript(text: "Secret")], during: gate.pass()) { now, _ in
                if now == moment { gate.withdraw() }
            }
        }
        // The note took its place before the change, or never.
        #expect(try #require(fixture.read()).contains("Secret") == [.exchanged, .kept].contains(moment))
        #expect(fixture.read(Fixture.transcriptPath) == nil && fixture.hidden.isEmpty)
        try fixture.sync([Fixture.note()], isPrivate: true, during: gate.pass())
        #expect(fixture.read() == old && !fixture.files.values.contains { $0.contains("Secret") })
    }

    @Test(arguments: [Moment.recorded, .checked])
    func `a note keeps its name when something in the run became private`(_ moment: Moment) throws {
        try fixture.sync([Fixture.note()])
        let gate = VaultGate()
        #expect(throws: VaultPass.Withdrawn.self) {
            try fixture.sync([Fixture.note("Secret")], during: gate.pass()) { now, _ in if now == moment { gate.withdraw() } }
        }
        #expect(!fixture.files.keys.contains { $0.contains("Secret") })
        #expect(try fixture.sync([Fixture.note()], during: gate.pass()) == VaultReport())
    }

    @Test func `hidden files of the user and of another Mac stay`() throws {
        try fixture.write("Mine", to: "OpenBean/Work/.openbean-mine.md")
        try fixture.write("Mine too", to: "OpenBean/Work/.openbean-0123456789ab.md")
        // Another Mac writes the same note into the same vault, and stops halfway.
        var other = try VaultWriter(root: fixture.vault, kind: .obsidian, state: fixture.home.appendingPathComponent("other"))
        other.reached = { moment, _ in if moment == .recorded { throw Fixture.Stop() } }
        _ = try other.sync([Fixture.note(summary: "Theirs")], under: Fixture.privacy(), during: VaultGate().pass())
        let theirs = Set(fixture.hidden)
        #expect(theirs.count == 3)
        #expect(try fixture.sync([Fixture.note()]).written == [Fixture.path])
        #expect(Set(fixture.hidden) == theirs)
        other.reached = { _, _ in }
        _ = try other.sync([], under: Fixture.privacy(), during: VaultGate().pass())
        #expect(fixture.hidden.count == 2)
    }

    @Test(arguments: [false, true])
    func anEvictedLeftoverRemovalStopsOnlyItsLibrary(own: Bool) throws {
        try fixture.sync([Fixture.transcript()])
        let path = Fixture.transcriptPath, original = try #require(fixture.read(path))
        let owner = own ? fixture.state : fixture.home.appendingPathComponent("other")
        let writer = try VaultWriter(root: fixture.vault, kind: .obsidian, state: owner)
        let hidden = writer.temporary(for: path, id: Fixture.id + "/transcript/removal")
        try FileManager.default.removeItem(at: fixture.vault.appendingPathComponent(path))
        try fixture.write(original, to: hidden)
        try fixture.evict(hidden)
        let before = Fixture.files(fixture.home)
        if own {
            #expect(throws: VaultProblem.notDownloaded(hidden)) { try fixture.sync([Fixture.note()], isPrivate: true) }
            #expect(Fixture.files(fixture.home) == before)
            try fixture.evict(hidden, back: true)
            let store = fixture.state.appendingPathComponent("replaced")
            try Data().write(to: store)
            #expect(try fixture.sync([], isPrivate: true).failed[hidden] != nil)
            #expect(try fixture.writer().known[Fixture.id + "/transcript"] == path)
            #expect(fixture.read(hidden) == original)
            try FileManager.default.removeItem(at: store)
        }
        #expect(try fixture.sync([Fixture.note()], isPrivate: true).written == [Fixture.path])
        if own {
            #expect(fixture.hidden.isEmpty && fixture.kept.contains(original))
            #expect(try fixture.writer().known[Fixture.id + "/transcript"] == nil)
        } else {
            try fixture.evict(hidden, back: true)
            #expect(fixture.read(hidden) == original && fixture.kept.isEmpty)
        }
    }

    @Test func `two saves during the exchange keep the later one in place and the earlier one in the store`() throws {
        try fixture.sync([Fixture.note()])
        let temporary = try fixture.writer().temporary(for: Fixture.path, id: Fixture.id)
        // The first save displaced by the exchange, the second one already back in the note
        try fixture.sync([Fixture.note(summary: "New")]) { now, _ in
            guard now == .exchanged else { return }
            try fixture.write("First save", to: temporary)
            try fixture.write("Second save")
        }
        #expect(fixture.read() == "Second save")
        #expect(fixture.kept.contains("First save"))
        #expect(fixture.hidden.isEmpty)
    }

    @Test func `a note the user deleted isn't written again and links to it are gone`() throws {
        try fixture.sync([Fixture.note(), Fixture.transcript()])
        try FileManager.default.removeItem(at: fixture.vault.appendingPathComponent(Fixture.transcriptPath))
        try fixture.sync([Fixture.note(), Fixture.transcript(text: "New")])
        #expect(fixture.read(Fixture.transcriptPath) == nil)
        #expect(fixture.read()?.contains("OpenBean keeps the transcript to itself.") == true)
    }

    @Test func `a note from another library with the same id is left alone`() throws {
        try fixture.sync([Fixture.note()])
        let theirs = try #require(fixture.read())
        try FileManager.default.removeItem(at: fixture.state)
        let report = try fixture.sync([Fixture.note(summary: "New")])
        #expect(report.edited == [Fixture.path: [Fixture.id]] && report.written.isEmpty)
        #expect(fixture.files.filter { $0.key.hasSuffix(".md") } == [Fixture.path: theirs])
    }

    @Test func `a note whose record can't be read is left alone`() throws {
        try fixture.sync([Fixture.note()])
        let record = fixture.state.appendingPathComponent("notes/1797586500%230.json")
        try Data("broken".utf8).write(to: record)
        let before = VaultFixture.stamps(fixture.vault)
        #expect(try fixture.sync([Fixture.note(summary: "New")]).edited == [Fixture.path: [Fixture.id]])
        #expect(VaultFixture.stamps(fixture.vault) == before)
    }

    @Test func `a transcript whose record can't be read is reported when it becomes private`() throws {
        try fixture.sync([Fixture.note(), Fixture.transcript()])
        try Data("broken".utf8).write(to: fixture.state.appendingPathComponent("notes/1797586500%230%2Ftranscript.json"))
        #expect(try Set(fixture.writer().known.keys) == [Fixture.id, Fixture.id + "/transcript"])
        let text = fixture.read(Fixture.transcriptPath)
        let report = try fixture.sync([Fixture.note()], isPrivate: true)
        #expect(report.stillPrivate == [Fixture.transcriptPath: [Fixture.id + "/transcript"]] && report.removed.isEmpty)
        #expect(fixture.read(Fixture.transcriptPath) == text)
    }

    @Test(arguments: [false, true])
    func `a diary note whose record can't be read is reported when something in it may be private`(isPrivate: Bool) throws {
        try fixture.sync([Fixture.diary()])
        try Data("broken".utf8).write(to: fixture.state.appendingPathComponent("notes/day%3A2026-12-18.json"))
        let before = VaultFixture.stamps(fixture.vault)
        let report = try fixture.sync([], isPrivate: isPrivate)
        #expect(report.edited == (isPrivate ? [Fixture.dayPath: [Fixture.day]] : [:]) && report.stillPrivate.isEmpty)
        #expect(VaultFixture.stamps(fixture.vault) == before)
    }

    // MARK: Names

    @Test func `names stay apart, also across folders and by case`() throws {
        try fixture.write("Mine", to: "OpenBean/Personal/2026-12-18 1015 OFFER.md")
        try fixture.sync([Fixture.note("Offer"), Fixture.note("offer", id: "2#0")])
        #expect(Set(fixture.files.keys.filter { $0.hasSuffix(".md") }) == [
            "OpenBean/Personal/2026-12-18 1015 OFFER.md", "OpenBean/Work/2026-12-18 1015 Offer 2.md", "OpenBean/Work/2026-12-18 1015 offer 3.md",
        ])
    }

    @Test func `a folder with the name of a note leaves the note another name`() throws {
        for path in [Fixture.path, "OpenBean/Work/2026-12-18 1015 Offer 2027.md"] {
            try FileManager.default.createDirectory(at: fixture.vault.appendingPathComponent(path), withIntermediateDirectories: true)
        }
        try fixture.sync([Fixture.transcript(), Fixture.note()])
        #expect(fixture.read(Fixture.path.replacing(".md", with: " 2.md"))?.contains("title: Stadtwerke offer") == true)
        #expect(fixture.read(Fixture.transcriptPath)?.contains("[[2026-12-18 1015 Stadtwerke offer 2|") == true)
        let report = try fixture.sync([Fixture.transcript(), Fixture.note("Offer 2027")])
        #expect(report.unfinished.isEmpty && report.failed.isEmpty)
        #expect(fixture.read("OpenBean/Work/2026-12-18 1015 Offer 2027 2.md")?.contains("title: Offer 2027") == true)
        #expect(try fixture.sync([Fixture.transcript(), Fixture.note("Offer 2027")]) == VaultReport())
    }

    /// The user deleted the note and gave its whole name to a folder.
    @Test(arguments: [false, true]) func `a folder in the place of a note doesn't stop the runs`(isPrivate: Bool) throws {
        try fixture.sync([Fixture.note(), Fixture.transcript()])
        for path in [Fixture.path, Fixture.transcriptPath] {
            let url = fixture.vault.appendingPathComponent(path)
            try FileManager.default.removeItem(at: url)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        }
        let notes = isPrivate ? [Fixture.note("Offer 2027")] : [Fixture.note("Offer 2027"), Fixture.transcript("Offer 2027")]
        for _ in 1...2 { #expect(try fixture.sync(notes, isPrivate: isPrivate) == VaultReport()) }
        #expect(fixture.files.keys.filter { $0.hasSuffix(".md") }.isEmpty)
        for path in [Fixture.path, Fixture.transcriptPath] { try FileManager.default.removeItem(at: fixture.vault.appendingPathComponent(path)) }
        #expect(try fixture.sync(notes, isPrivate: isPrivate) == VaultReport())
    }

    @Test func `a new title and label move the note, and links follow`() throws {
        try fixture.sync([Fixture.note(), Fixture.transcript()])
        try fixture.sync([Fixture.note("Offer 2027", folder: "Personal"), Fixture.transcript("Offer 2027")])
        #expect(Set(fixture.files.keys.filter { $0.hasSuffix(".md") }) == [
            "OpenBean/Personal/2026-12-18 1015 Offer 2027.md", "OpenBean/Transcripts/2026-12-18 1015 Offer 2027 (transcript).md",
        ])
        #expect(fixture.read("OpenBean/Personal/2026-12-18 1015 Offer 2027.md")?.contains("[[2026-12-18 1015 Offer 2027 (transcript)|") == true)
        #expect(try fixture.sync([Fixture.note("Offer 2027", folder: "Personal"), Fixture.transcript("Offer 2027")]) == VaultReport())
    }

    @Test(arguments: ["[[2026-12-18 1015 Stadtwerke offer|the call]]", "[the call](<OpenBean/Work/2026-12-18 1015 Stadtwerke offer.md>)",
                      "![[OpenBean/Work/2026-12-18 1015 Stadtwerke offer#Summary]]",
                      #"[the call](OpenBean/Work/2026-12-18%201015%20Stadtwerke%20offer.md "Friday")"#,
                      "[the call](<OpenBean/Work/2026-12-18 1015 Stadtwerke offer.md> 'Friday')",
                      "[the call][call].\n\n[call]: <OpenBean/Work/2026-12-18 1015 Stadtwerke offer.md>",
                      "[call]\n\n  [call]:\n  /OpenBean/Work/2026-12-18%201015%20Stadtwerke%20offer.md 'Friday'",
                      "[call]\n\n[call]: OpenBean/Work/2026\\-12\\-18%201015%20Stadtwerke%20offer\\.md",
                      #"[the call](<OpenBean/Work/2026\-12\-18 1015 Stadtwerke offer.md>)"#,
                      "[Call [notes]](<OpenBean/Work/2026-12-18 1015 Stadtwerke offer.md>)",
                      "[![Cover](cover.png)](OpenBean/Work/2026-12-18%201015%20Stadtwerke%20offer.md)",
                      "[the\ncall](\n<OpenBean/Work/2026-12-18 1015 Stadtwerke offer.md>)",
                      "[[2026-12-18 1015 Stadtwerke offer|the [first] call]]"])
    func `a note the user links to keeps its name and gets the new title inside`(_ link: String) throws {
        try fixture.sync([Fixture.note()])
        try fixture.write("See \(link)", to: "Journal/Friday.md")
        try fixture.sync([Fixture.note("Offer 2027")])
        #expect(fixture.read()?.contains("title: Offer 2027") == true)
        let before = VaultFixture.stamps(fixture.home)
        try fixture.sync([Fixture.note("Offer 2027")])
        #expect(VaultFixture.stamps(fixture.home) == before)
    }

    @Test(arguments: ["file://", "file://localhost", "file://other", "https://example.org"])
    func onlyLocalFileAutolinksProtectARename(_ scheme: String) throws {
        try fixture.sync([Fixture.note()])
        let root = fixture.vault.resolvingSymlinksInPath().path
        let path = (root + "/" + Fixture.path).replacing(" ", with: "%20")
        try fixture.write("See <\(scheme)\(path)>", to: "Index.md")
        try fixture.sync([Fixture.note("Offer 2027")])
        #expect((fixture.read()?.contains("title: Offer 2027") == true) == ["file://", "file://localhost"].contains(scheme))
    }

    @Test(arguments: [NoteDestination.Kind.obsidian, .markdown], [
        "[Call [notes]](2026-12-18%201015%20Stadtwerke%20offer.md)", "[the call](./2026-12-18%201015%20Stadtwerke%20offer.md#Summary)",
        "[the call](<../Work/2026-12-18 1015 Stadtwerke offer.md> 'Friday')", "[call]: ../../OpenBean/Work/2026-12-18%201015%20STADTWERKE%20offer.md",
        "[the call](<../../../My vault/OpenBean/Work/2026-12-18 1015 Stadtwerke offer.md>)",
        "[[../Work/2026-12-18 1015 Stadtwerke offer|the call]]", "![[./2026-12-18 1015 Stadtwerke offer#Summary]]",
    ])
    func `a note keeps its place when the user links to it from its own folder`(_ kind: NoteDestination.Kind, _ link: String) throws {
        let fixture = try VaultFixture(kind: kind)
        try fixture.sync([Fixture.note()], kind: kind)
        try fixture.write(link, to: "OpenBean/Work/Journal.md")
        try fixture.sync([Fixture.note(folder: "Personal")], kind: kind)
        #expect(fixture.read()?.contains("- personal") == true)
        #expect(try fixture.sync([Fixture.note(folder: "Personal")], kind: kind) == VaultReport())
    }

    /// A link may leave out `.md`, so a second one at the end would belong to the title in one app and not in another.
    @Test func `the title of a file doesn't become a second extension`() throws {
        try fixture.sync([Fixture.note("Review README.md")])
        let path = "OpenBean/Work/2026-12-18 1015 Review README-md.md"
        #expect(fixture.read(path) != nil)
        try fixture.write("[[2026-12-18 1015 Review README-md]]", to: "Journal.md")
        try fixture.sync([Fixture.note("Another title")])
        #expect(fixture.read(path) != nil)
    }

    @Test(arguments: ["[[2026-12-18 1015 Stadtwerke offer]]", "[the call](../../2026-12-18%201015%20Stadtwerke%20offer.md)", "[mine](Other.md)", "[[../Personal/Mine]]"])
    func `a note moves when no link breaks by it`(_ link: String) throws {
        try fixture.sync([Fixture.note()])
        try fixture.write(link, to: "OpenBean/Work/Journal.md")
        try fixture.sync([Fixture.note(folder: "Personal")])
        #expect(fixture.read() == nil && fixture.read(Fixture.path.replacing("Work", with: "Personal")) != nil)
    }

    @Test(arguments: [Moment.recorded, .checked])
    func `a note the user saves just before its rename keeps its place`(_ moment: Moment) throws {
        try fixture.sync([Fixture.note()])
        let mine = try #require(fixture.read()) + "My line\n"
        let report = try fixture.sync([Fixture.note("Offer 2027")]) { now, path in if now == moment, path == Fixture.path { try fixture.write(mine) } }
        #expect(fixture.files.filter { $0.key.hasSuffix(".md") } == [Fixture.path: mine])
        #expect(report.edited == [Fixture.path: [Fixture.id]])
    }

    @Test func `a save that moved along never replaces a newer one`() throws {
        try fixture.sync([Fixture.note()])
        let report = try fixture.sync([Fixture.note("Offer 2027")]) { now, _ in
            if now == .checked { try fixture.write("First save") }
            if now == .exchanged { try fixture.write("Second save") }
        }
        #expect(fixture.files.filter { $0.key.hasSuffix(".md") } == [Fixture.path: "Second save", "OpenBean/Work/2026-12-18 1015 Offer 2027.md": "First save"])
        // The note is what moved.
        #expect(report.edited == ["OpenBean/Work/2026-12-18 1015 Offer 2027.md": [Fixture.id]])
    }

    @Test(arguments: [Moment.recorded, .exchanged], [false, true])
    func `a rename that stops is finished or taken back`(_ moment: Moment, isSaving: Bool) throws {
        try fixture.sync([Fixture.note()])
        let old = try #require(fixture.read()), new = "OpenBean/Work/2026-12-18 1015 Offer 2027.md"
        try fixture.sync([Fixture.note("Offer 2027")]) { now, _ in
            guard now == moment else { return }
            if isSaving { try fixture.write(old + "My line\n", to: moment == .exchanged ? new : Fixture.path) }
            throw Fixture.Stop()
        }
        try fixture.sync([Fixture.note("Offer 2027")])
        if isSaving {
            #expect(fixture.files.values.contains(old + "My line\n"))
        } else {
            #expect(fixture.read(new)?.contains("title: Offer 2027") == true)
        }
        #expect(fixture.files.keys.filter { $0.hasSuffix(".md") }.count == 1)
    }

    @Test func `a rename that stops after a last save puts the user's file back`() throws {
        try fixture.sync([Fixture.note()])
        let mine = try #require(fixture.read()) + "My line\n"
        try fixture.sync([Fixture.note("Offer 2027")]) { now, _ in
            if now == .checked { try fixture.write(mine) }
            if now == .exchanged { throw Fixture.Stop() }
        }
        let report = try fixture.sync([Fixture.note("Offer 2027")])
        #expect(fixture.files.filter { $0.key.hasSuffix(".md") } == [Fixture.path: mine])
        #expect(report.edited == [Fixture.path: [Fixture.id]])
    }

    /// Without properties nobody can tell the user's save of the note from a new file of theirs. Both stay where they are.
    @Test(arguments: [Moment.recorded, .checked])
    func `a file without properties at the new name stays there after a rename that stopped`(_ moment: Moment) throws {
        let new = "OpenBean/Work/2026-12-18 1015 Offer 2027.md"
        var isStopped = false
        try fixture.sync([Fixture.note()])
        try fixture.sync([Fixture.note("Offer 2027")]) { now, _ in
            if moment == .checked, now == .checked { try fixture.write("Mine") }
            // After this nothing goes on.
            isStopped = isStopped || now == (moment == .checked ? .exchanged : moment)
            if isStopped { throw Fixture.Stop() }
        }
        if moment == .recorded {
            try FileManager.default.removeItem(at: fixture.vault.appendingPathComponent(Fixture.path))
            try fixture.write("Mine", to: new)
        }
        // The note counts as deleted by the user.
        for _ in 0..<2 { #expect(try fixture.sync([Fixture.note("Offer 2027")]) == VaultReport()) }
        #expect(fixture.files.filter { $0.key.hasSuffix(".md") } == [new: "Mine"])
    }

    @Test(arguments: [false, true])
    func `the same text at the new name is still the user's file`(isStopping: Bool) throws {
        try fixture.sync([Fixture.note()])
        let old = try #require(fixture.read()), new = "OpenBean/Work/2026-12-18 1015 Offer 2027.md"
        try fixture.sync([Fixture.note("Offer 2027")]) { now, _ in
            guard now == .checked, fixture.read(new) == nil else { return }
            try fixture.write(old, to: new)
            if isStopping { throw Fixture.Stop() }
        }
        try fixture.sync([Fixture.note("Offer 2027")])
        #expect(fixture.read(new) == old && fixture.read() == nil)
        #expect(fixture.read("OpenBean/Work/2026-12-18 1015 Offer 2027 2.md")?.contains("title: Offer 2027") == true)
    }

    @Test(arguments: [false, true])
    func `a rename that failed is finished in the next round or stays a failure`(isDiskFull: Bool) throws {
        try fixture.sync([Fixture.note()])
        let new = "OpenBean/Work/2026-12-18 1015 Offer 2027.md", other = "OpenBean/Work/2026-12-18 1015 Other.md"
        let records = fixture.state.appendingPathComponent("notes")
        func setWritable(_ isWritable: Bool) throws {
            try FileManager.default.setAttributes([.posixPermissions: isWritable ? 0o755 : 0o555], ofItemAtPath: records.path)
        }
        let report = try fixture.sync([Fixture.note("Offer 2027"), Fixture.note("Other", id: "2#0")]) { now, path in
            if now == .exchanged, path == Fixture.path {
                if isDiskFull { try setWritable(false) }
                throw Fixture.Stop()
            }
            // Somebody takes the other note's name, which makes another round necessary.
            if now == .read, path == other, fixture.read(other) == nil { try fixture.write("Mine", to: other) }
        }
        #expect((report.failed[Fixture.path] != nil) == isDiskFull)
        if isDiskFull {
            try setWritable(true)
            try fixture.sync([Fixture.note("Offer 2027")])
        }
        #expect(fixture.read(new)?.contains("title: Offer 2027") == true && fixture.read() == nil)
    }

    @Test(arguments: [".icloud", "..icloud", "...icloud", "....icloud"]) func `a file with nothing before its ending is no placeholder`(name: String) throws {
        for folder in ["", "OpenBean/", "OpenBean/Work/"] { try fixture.write("", to: folder + name) }
        #expect(try fixture.sync([Fixture.note()]).written == [Fixture.path])
    }

    @Test func `a note that only iCloud has gets no double`() throws {
        try fixture.write("", to: "OpenBean/Work/.2026-12-18 1015 Stadtwerke offer.md.icloud")
        #expect(throws: VaultProblem.notDownloaded(Fixture.path)) { try fixture.sync([Fixture.note("Another", id: "2#0"), Fixture.note()]) }
        #expect(fixture.files.keys.filter { $0.hasSuffix(".md") }.isEmpty)
    }

    @Test(arguments: [false, true])
    func `a note that another Mac wrote under the next free name gets no double`(isInTheCloud: Bool) throws {
        let theirs = "OpenBean/Work/2026-12-18 1015 Stadtwerke offer 2.md"
        try fixture.write("Mine")
        var other = try VaultWriter(root: fixture.vault, kind: .obsidian, state: fixture.home.appendingPathComponent("other"))
        #expect(try other.sync([Fixture.note()], under: Fixture.privacy(), during: VaultGate().pass()).written == [theirs])
        if isInTheCloud { try fixture.evict(theirs) }
        let before = VaultFixture.stamps(fixture.vault)
        if isInTheCloud {
            #expect(throws: VaultProblem.notDownloaded(theirs)) { try fixture.sync([Fixture.note(), Fixture.transcript()]) }
        } else {
            #expect(try fixture.sync([Fixture.note()]).edited == [theirs: [Fixture.id]])
        }
        #expect(VaultFixture.stamps(fixture.vault) == before)
    }

    // MARK: Removing

    @Test func `a withdrawn run removes nothing either`() throws {
        try fixture.sync([Fixture.transcript()])
        let gate = VaultGate(), before = fixture.files
        #expect(throws: VaultPass.Withdrawn.self) {
            try fixture.sync([], isPrivate: true, during: gate.pass()) { now, _ in if now == .recorded { gate.withdraw() } }
        }
        #expect(fixture.files == before)
        #expect(try fixture.sync([], isPrivate: true).removed == [Fixture.transcriptPath])
    }

    @Test func `a racing save waits to return when notes turn off during removal`() throws {
        try fixture.sync([Fixture.transcript()])
        let gate = VaultGate()
        var whenTurnedOff: [String: String] = [:]
        #expect(throws: VaultPass.Withdrawn.self) {
            try fixture.sync([], isPrivate: true, during: gate.pass()) { moment, _ in
                if moment == .checked { try fixture.write("Mine", to: Fixture.transcriptPath) }
                if moment == .exchanged {
                    whenTurnedOff = fixture.files
                    gate.withdraw()
                }
            }
        }
        #expect(fixture.files == whenTurnedOff)
        #expect(fixture.read(Fixture.transcriptPath) == nil)
        let report = try fixture.sync([], isPrivate: true, during: gate.pass())
        #expect(fixture.read(Fixture.transcriptPath) == "Mine")
        #expect(report.stillPrivate == [Fixture.transcriptPath: [Fixture.id + "/transcript"]])
    }

    @Test func `a transcript that became private goes to the store`() throws {
        try fixture.sync([Fixture.note(), Fixture.transcript()])
        let text = try #require(fixture.read(Fixture.transcriptPath))
        let report = try fixture.sync([Fixture.note()], isPrivate: true)
        #expect(report.removed == [Fixture.transcriptPath])
        #expect(fixture.read(Fixture.transcriptPath) == nil && fixture.kept.contains(text))
        #expect(fixture.read()?.contains("OpenBean keeps the transcript to itself.") == true)
        #expect(fixture.hidden.isEmpty)
    }

    /// How a file with a transcript can be there that isn't the one OpenBean wrote last
    enum Other: CaseIterable { case older, duplicate, changedDuplicate, moved, returnedElsewhere }

    @Test(arguments: Other.allCases)
    func `any other file with a transcript is reported when something in the recording is private`(_ why: Other) throws {
        try fixture.sync([Fixture.transcript()])
        let old = try #require(fixture.read(Fixture.transcriptPath)), other = "OpenBean/Archive/Copy.md"
        var path = other
        switch why {
        case .older:
            try fixture.sync([Fixture.transcript(text: "Newer")])
            path = Fixture.transcriptPath
            try fixture.write(old, to: path)
        case .duplicate: try fixture.write(old, to: other)
        case .changedDuplicate: try fixture.write(old + "Mine", to: other)
        case .moved:
            try FileManager.default.removeItem(at: fixture.vault.appendingPathComponent(Fixture.transcriptPath))
            try fixture.write(old, to: other)
        case .returnedElsewhere:
            try fixture.sync([], isPrivate: true)
            try fixture.write(old, to: other)
        }
        let before = VaultFixture.stamps(fixture.vault)[path]
        #expect(try fixture.sync([], isPrivate: true).stillPrivate == [path: [Fixture.id + "/transcript"]])
        #expect(VaultFixture.stamps(fixture.vault)[path] == before)
        // Only what OpenBean wrote is gone.
        #expect(VaultFixture.files(fixture.vault).filter { $0.value.contains("Hello") }.keys.sorted() == [path])
        #expect(try fixture.sync([]) == VaultReport())
        // A run that doesn't look at the recording says nothing about it.
        var writer = try fixture.writer()
        #expect(try writer.sync([], under: VaultPrivacy(.init()), during: VaultGate().pass()) == VaultReport())
    }

    @Test(arguments: [false, true])
    func `a changed transcript may repeat what is private elsewhere in its recording, unless its text is still OpenBean's`(isTextChanged: Bool) throws {
        try fixture.sync([Fixture.transcript()])
        let old = try #require(fixture.read(Fixture.transcriptPath))
        try fixture.write(isTextChanged ? old.replacing("Hello", with: "Goodbye") : "---\ncolor: red\n" + old.dropFirst(4) + "\n## Mine\n\nMore\n", to: Fixture.transcriptPath)
        var privacy = VaultPrivacy(.init()), writer = try fixture.writer()
        _ = privacy.look(at: Fixture.recording, Fixture.file(.personal, .private), lines: [], dictated: [])
        let report = try writer.sync([Fixture.transcript()], under: privacy, during: VaultGate().pass())
        let left: [String: Set<String>] = [Fixture.transcriptPath: [Fixture.id + "/transcript"]]
        #expect(report.stillPrivate == (isTextChanged ? left : [:]) && report.edited == (isTextChanged ? [:] : left))
    }

    @Test func `a file that nobody can read doesn't stop the run, and a later one looks at it`() throws {
        try fixture.sync([Fixture.transcript()])
        let copy = "OpenBean/Copy.md"
        try fixture.write(try #require(fixture.read(Fixture.transcriptPath)), to: copy)
        func setReadable(_ isReadable: Bool) throws {
            try FileManager.default.setAttributes([.posixPermissions: isReadable ? 0o644 : 0], ofItemAtPath: fixture.vault.appendingPathComponent(copy).path)
        }
        try setReadable(false)
        let report = try fixture.sync([Fixture.note()], isPrivate: true)
        #expect(report.written == [Fixture.path] && report.removed == [Fixture.transcriptPath])
        #expect(report.failed.keys.sorted() == [copy] && report.stillPrivate.isEmpty)
        try setReadable(true)
        #expect(try fixture.sync([], isPrivate: true).stillPrivate == [copy: [Fixture.id + "/transcript"]])
    }

    @Test func `a transcript the user changed stays and is reported`() throws {
        try fixture.sync([Fixture.note(), Fixture.transcript()])
        try fixture.write("Mine", to: Fixture.transcriptPath)
        let report = try fixture.sync([Fixture.note()], isPrivate: true)
        #expect(report.stillPrivate == [Fixture.transcriptPath: [Fixture.id + "/transcript"]])
        #expect(fixture.read(Fixture.transcriptPath) == "Mine")
        // The transcript is still there, so the note goes on linking to it.
        #expect(report.written.isEmpty && fixture.read()?.contains("(transcript)|Full transcript]]") == true)
    }

    @Test(arguments: [Moment.read, .recorded, .checked, .exchanged, .kept], [false, true])
    func `a removal that stops loses nothing`(_ moment: Moment, isSaving: Bool) throws {
        try fixture.sync([Fixture.transcript()])
        let old = try #require(fixture.read(Fixture.transcriptPath))
        try fixture.sync([], isPrivate: true) { now, _ in
            if isSaving, now == ([.exchanged, .kept].contains(moment) ? .checked : moment) {
                try fixture.write("Mine", to: Fixture.transcriptPath)
            }
            guard now == moment else { return }
            throw Fixture.Stop()
        }
        let report = try fixture.sync([], isPrivate: true)
        #expect(fixture.read(Fixture.transcriptPath) == (isSaving ? "Mine" : nil))
        #expect(report.stillPrivate == (isSaving ? [Fixture.transcriptPath: [Fixture.id + "/transcript"]] : [:]))
        if !isSaving { #expect(fixture.kept == [old]) }
        #expect(fixture.hidden.isEmpty)
    }

    @Test func `a transcript that OpenBean removed comes back when its conversation is public again`() throws {
        try fixture.sync([Fixture.note(), Fixture.transcript()])
        let old = try #require(fixture.read(Fixture.transcriptPath))
        try fixture.sync([Fixture.note()], isPrivate: true)
        #expect(try fixture.writer().known.keys.sorted() == [Fixture.id])
        #expect(try fixture.sync([Fixture.note(), Fixture.transcript()]).written.contains(Fixture.transcriptPath))
        #expect(fixture.read(Fixture.transcriptPath) == old)
        #expect(try fixture.sync([], isPrivate: true).removed == [Fixture.transcriptPath])
        #expect(fixture.read(Fixture.transcriptPath) == nil)
    }

    @Test(arguments: [false, true])
    func `a removed transcript that an editor or a backup brings back doesn't go unnoticed`(isChanged: Bool) throws {
        try fixture.sync([Fixture.transcript()])
        let old = try #require(fixture.read(Fixture.transcriptPath)), text = isChanged ? old + "Mine" : old
        try fixture.sync([], isPrivate: true)
        try fixture.write(text, to: Fixture.transcriptPath)
        // This run is about something else.
        var writer = try fixture.writer()
        let report = try writer.sync([], under: VaultPrivacy(DeletedPrivateTimes()), during: VaultGate().pass())
        #expect(report.removed == (isChanged ? [] : [Fixture.transcriptPath]))
        #expect(report.stillPrivate == (isChanged ? [Fixture.transcriptPath: [Fixture.id + "/transcript"]] : [:]))
        #expect(fixture.read(Fixture.transcriptPath) == (isChanged ? text : nil))
    }

    @Test func `a transcript the user deleted before OpenBean could stays deleted`() throws {
        try fixture.sync([Fixture.transcript()])
        try fixture.sync([], isPrivate: true) { now, _ in if now == .recorded { throw Fixture.Stop() } }
        try FileManager.default.removeItem(at: fixture.vault.appendingPathComponent(Fixture.transcriptPath))
        try fixture.sync([], isPrivate: true)
        try fixture.sync([Fixture.transcript()])
        #expect(fixture.read(Fixture.transcriptPath) == nil)
    }

    @Test func `a removed transcript leaves the vault although the store for it is full`() throws {
        try fixture.sync([Fixture.note(), Fixture.transcript()])
        let old = try #require(fixture.read(Fixture.transcriptPath)), store = fixture.state.appendingPathComponent("replaced")
        func setWritable(_ isWritable: Bool) throws {
            try FileManager.default.setAttributes([.posixPermissions: isWritable ? 0o755 : 0o555], ofItemAtPath: store.path)
        }
        try fixture.sync([Fixture.note(summary: "New")])
        try setWritable(false)
        #expect(try fixture.sync([], isPrivate: true).failed.keys.sorted() == [Fixture.transcriptPath])
        #expect(fixture.read(Fixture.transcriptPath) == nil)
        try setWritable(true)
        try fixture.sync([], isPrivate: true)
        #expect(fixture.hidden.isEmpty && fixture.kept.contains(old))
        #expect(try fixture.sync([Fixture.transcript()]).written == [Fixture.transcriptPath])
    }

    @Test(arguments: [Moment.checked, .exchanged, .kept])
    func originalTranscriptSavedDuringRemovalIsRetried(_ moment: Moment) throws {
        try fixture.sync([Fixture.transcript()])
        let path = Fixture.transcriptPath, id = Fixture.id + "/transcript"
        let original = try #require(fixture.read(path))
        var recreations = 0
        let report = try fixture.sync([], isPrivate: true) { now, _ in
            guard now == moment else { return }
            recreations += 1
            if moment == .checked {
                try fixture.write("A second file", to: fixture.writer().temporary(for: path, id: id + "/removal"))
            } else {
                try fixture.write(original, to: path)
            }
        }
        #expect(recreations == 3)
        #expect(fixture.read(path) == original)
        #expect(report.removed.isEmpty)
        #expect(report.unfinished == [id: path])
        #expect(report.stillPrivate == [path: [id]])
        #expect(try fixture.sync([], isPrivate: true).removed == [path])
        #expect(fixture.read(path) == nil)
    }

    @Test(arguments: [Moment.recorded, .checked, .exchanged])
    func `a transcript the user saves during its removal stays and is reported`(_ moment: Moment) throws {
        try fixture.sync([Fixture.transcript()])
        let report = try fixture.sync([], isPrivate: true) { now, _ in
            if now == moment { try fixture.write("Mine", to: Fixture.transcriptPath) }
        }
        #expect(report.stillPrivate == [Fixture.transcriptPath: [Fixture.id + "/transcript"]])
        #expect(report.removed.isEmpty && fixture.read(Fixture.transcriptPath) == "Mine" && fixture.hidden.isEmpty)
    }

    @Test func `two transcript saves during removal survive a full store and restart`() throws {
        try fixture.sync([Fixture.note(), Fixture.transcript()])
        let store = fixture.state.appendingPathComponent("replaced")
        func setWritable(_ isWritable: Bool) throws {
            try FileManager.default.setAttributes([.posixPermissions: isWritable ? 0o755 : 0o555], ofItemAtPath: store.path)
        }
        try fixture.sync([Fixture.note(summary: "New")])
        try fixture.sync([], isPrivate: true) { now, _ in
            if now == .checked { try fixture.write("First save", to: Fixture.transcriptPath) }
            if now == .exchanged {
                try fixture.write("Second save", to: Fixture.transcriptPath)
                try setWritable(false)
            }
        }
        #expect(fixture.read(Fixture.transcriptPath) == "Second save")
        try setWritable(true)
        let report = try fixture.sync([], isPrivate: true)
        #expect(fixture.read(Fixture.transcriptPath) == "Second save" && fixture.kept.contains("First save") && fixture.hidden.isEmpty)
        #expect(report.stillPrivate == [Fixture.transcriptPath: [Fixture.id + "/transcript"]])
    }

    @Test(arguments: [false, true])
    func `a diary loses its marked moments when one became private`(isEdited: Bool) throws {
        try fixture.sync([Fixture.diary()])
        let old = try #require(fixture.read(Fixture.dayPath))
        if isEdited { try fixture.write(old + "Mine\n", to: Fixture.dayPath) }
        let report = try fixture.sync([], isPrivate: true)
        let text = try #require(fixture.read(Fixture.dayPath))
        #expect(text.contains("Priya called.") && text.contains("Hello") == isEdited)
        #expect(report.edited == (isEdited ? [Fixture.dayPath: [Fixture.day]] : [:]))
        #expect(try fixture.writer().quotes == [Fixture.day: isEdited ? Fixture.quotes : []])
        #expect(fixture.kept == (isEdited ? [] : [old]))
    }

    @Test(arguments: [Moment.recorded, .checked, .exchanged, .kept], [false, true])
    func `OpenBean knows what a note repeats, wherever a run stops`(_ moment: Moment, isSaving: Bool) throws {
        try fixture.sync([Fixture.diary()])
        let old = try #require(fixture.read(Fixture.dayPath))
        try fixture.sync([Fixture.diary(highlights: "New", marked: nil)]) { now, _ in
            guard now == moment else { return }
            if isSaving { try fixture.write(old + "Mine\n", to: Fixture.dayPath) }
            throw Fixture.Stop()
        }
        let report = try fixture.sync([], isPrivate: true)
        #expect(fixture.read(Fixture.dayPath)?.contains("Hello") == isSaving)
        #expect(report.edited == (isSaving ? [Fixture.dayPath: [Fixture.day]] : [:]))
    }

    @Test func `a transcript waits while nobody can tell about its recording`() throws {
        try fixture.sync([Fixture.transcript()])
        let before = VaultFixture.stamps(fixture.vault)
        var privacy = VaultPrivacy(DeletedPrivateTimes()), writer = try fixture.writer()
        #expect(try writer.sync([], under: privacy, during: VaultGate().pass()) == VaultReport())
        let canTell = privacy.look(at: Fixture.recording, Fixture.file(.personal), lines: [], dictated: nil)
        #expect(!canTell)
        #expect(try writer.sync([], under: privacy, during: VaultGate().pass()) == VaultReport())
        #expect(VaultFixture.stamps(fixture.vault) == before)
        // Its private time is known, although nobody can tell about voice typing.
        let canTellNow = privacy.look(at: Fixture.recording, Fixture.file(.private), lines: [], dictated: nil)
        #expect(!canTellNow)
        #expect(try writer.sync([], under: privacy, during: VaultGate().pass()).removed == [Fixture.transcriptPath])
    }

    @Test func `a warning lasts for one run`() throws {
        try fixture.sync([Fixture.note(), Fixture.transcript()])
        var writer = try fixture.writer()
        for path in [Fixture.path, Fixture.transcriptPath] { try fixture.write("Mine", to: path) }
        let report = try writer.sync([Fixture.note()], under: Fixture.privacy(isPrivate: true), during: VaultGate().pass())
        #expect(report.edited.count == 1 && report.stillPrivate.count == 1)
        #expect(try writer.sync([], under: Fixture.privacy(), during: VaultGate().pass()) == VaultReport())
    }

    @Test func `the note of a deleted recording stays without its link to the app`() throws {
        try fixture.sync([Fixture.note(), Fixture.transcript()])
        try fixture.sync([], detaching: [Fixture.id])
        let text = try #require(fixture.read())
        #expect(!text.contains("openbean://") && text.contains("no diary") && text.contains("Priya wants the offer"))
        #expect(text.contains("[[2026-12-18 1015 Stadtwerke offer (transcript)|Full transcript]]"))
        #expect(try fixture.sync([], detaching: [Fixture.id]) == VaultReport())
    }

    /// The recording became private and went before this folder heard of either.
    @Test(arguments: [false, true]) func `the note of a deleted private recording loses its link to the transcript`(wasRenamed: Bool) throws {
        try fixture.sync([Fixture.note(), Fixture.transcript()])
        if wasRenamed { try fixture.sync([Fixture.note("New"), Fixture.transcript("New")]) }
        let path = wasRenamed ? Fixture.path.replacing("Stadtwerke offer", with: "New") : Fixture.path
        let report = try fixture.sync([], isPrivate: true, detaching: [Fixture.id])
        #expect(report.removed.count == 1)
        let text = try #require(fixture.read(path))
        #expect(!text.contains("transcript") && text.contains("Priya wants the offer"), "\(text)")
        #expect(try fixture.sync([], isPrivate: true, detaching: [Fixture.id]) == VaultReport())
    }

    /// The transcript that the user changed stays, and so does the link to it.
    @Test func `the note of a deleted private recording keeps its link to a transcript that stays`() throws {
        try fixture.sync([Fixture.note(), Fixture.transcript()])
        try fixture.write("Mine", to: Fixture.transcriptPath)
        try fixture.sync([], isPrivate: true, detaching: [Fixture.id])
        #expect(fixture.read()?.contains("|Full transcript]]") == true)
    }

    /// The transcript goes in a run about other recordings, and the note comes later.
    @Test func `the note of a deleted private recording loses its link to a transcript that an earlier run removed`() throws {
        try fixture.sync([Fixture.note(), Fixture.transcript()])
        #expect(try fixture.sync([], isPrivate: true).removed == [Fixture.transcriptPath])
        try fixture.sync([], isPrivate: true, detaching: [Fixture.id])
        #expect(fixture.read()?.contains("transcript") == false)
    }

    /// An editor saves the transcript while OpenBean takes it away, so it comes back.
    @Test func `the note of a deleted private recording keeps its link to a transcript that an editor saves meanwhile`() throws {
        try fixture.sync([Fixture.note(), Fixture.transcript()])
        let fixture = fixture
        try fixture.sync([], isPrivate: true, detaching: [Fixture.id]) { moment, path in
            if moment == .checked, path == Fixture.transcriptPath { try fixture.write("Mine", to: path) }
        }
        #expect(fixture.read(Fixture.transcriptPath) == "Mine")
        #expect(fixture.read()?.contains("|Full transcript]]") == true)
    }

    /// The save comes before the removal, and the app stops right after the file is hidden.
    @Test(arguments: [false, true]) func `a link stays until the removal of its transcript is settled`(isSaved: Bool) throws {
        try fixture.sync([Fixture.note(), Fixture.transcript()])
        let fixture = fixture
        try fixture.sync([], isPrivate: true, detaching: [Fixture.id]) { moment, path in
            guard path == Fixture.transcriptPath else { return }
            if moment == .checked, isSaved { try fixture.write("Mine", to: path) }
            if moment == .exchanged || moment == .kept { throw Fixture.Stop() }
        }
        #expect(fixture.read()?.contains("|Full transcript]]") == isSaved)
        #expect(fixture.read()?.contains("openbean://open/") == false)
        try fixture.sync([], isPrivate: true, detaching: [Fixture.id])
        #expect(fixture.read(Fixture.transcriptPath) == (isSaved ? "Mine" : nil))
        #expect(fixture.read()?.contains("|Full transcript]]") == isSaved)
    }

    @Test func `the transcript of a deleted recording keeps the links in its text`() throws {
        let text = "[10:15:02] Priya: See [[Garden]] and [my notes](Roses.md)."
        try fixture.sync([Fixture.note(), Fixture.transcript(text: text)])
        try fixture.sync([], detaching: [Fixture.id, Fixture.id + "/transcript"])
        #expect(fixture.read(Fixture.transcriptPath)?.contains(text) == true)
    }
}

extension VaultWriterTests {
    @Test func marksOnlyThenBare() throws {
        let path = Fixture.transcriptPath, copy = "OpenBean/Archive/Copy.md"
        try fixture.sync([Fixture.transcript()])
        let body = try #require(fixture.read(path)).components(separatedBy: "---\n").dropFirst(2).joined(separator: "---\n")
        try fixture.write(body.replacing("Priya", with: "Priya K."), to: copy)
        let first = try fixture.sync([], isPrivate: true)
        #expect(first.stillPrivate[copy] != nil)
        try fixture.write("Priya K.: Hello", to: copy)
        let second = try fixture.sync([], isPrivate: true)
        #expect(second.stillPrivate[copy] != nil)
        // OpenBean knows the copy's new file now. After that nothing is written.
        let before = Fixture.stamps(fixture.state)
        #expect(try fixture.sync([], isPrivate: true).stillPrivate[copy] != nil)
        #expect(Fixture.stamps(fixture.state) == before)
        try FileManager.default.removeItem(at: fixture.vault.appendingPathComponent(copy))
        #expect(try fixture.sync([], isPrivate: true).stillPrivate.isEmpty)
        // It can be a backup of the copy.
        try fixture.write("Priya K.: Hello", to: copy)
        #expect(try fixture.sync([], isPrivate: true).stillPrivate[copy] != nil)
    }

    @Test func caseOnly() throws {
        let path = Fixture.transcriptPath
        guard !VaultFolder(fixture.vault, .obsidian).paths.caseSensitive else { return }
        try fixture.sync([Fixture.transcript()])
        let other = path.replacing("Stadtwerke", with: "STADTWERKE")
        try FileManager.default.moveItem(at: fixture.vault.appendingPathComponent(path), to: fixture.vault.appendingPathComponent(other))
        try fixture.write("Priya: Hello", to: other)
        #expect(fixture.read(path) == "Priya: Hello")
        let report = try fixture.sync([], isPrivate: true)
        #expect(report.stillPrivate[other] != nil)
    }

    @Test func otherMacAtNewName() throws {
        let path = Fixture.transcriptPath
        try fixture.sync([Fixture.transcript()])
        try fixture.sync([], isPrivate: true)
        var second = try VaultWriter(root: fixture.vault, kind: .obsidian, state: fixture.home.appendingPathComponent("second"))
        _ = try second.sync([Fixture.transcript("New")], under: Fixture.privacy(), during: VaultGate().pass())
        try fixture.sync([Fixture.transcript("New")])
        try fixture.write("Priya: Hello", to: path)
        let result = try fixture.sync([], isPrivate: true)
        #expect(result.stillPrivate[path] != nil)
    }

    @Test func unrelatedEviction() throws {
        try fixture.sync([Fixture.note()])
        try fixture.write("Groceries", to: "Groceries.md")
        try fixture.evict("Groceries.md")
        let waiting = try fixture.sync([Fixture.note("New")])
        #expect(waiting.unfinished[Fixture.id] == Fixture.path)
        try fixture.evict("Groceries.md", back: true)
        try fixture.sync([Fixture.note("New")])
        #expect(fixture.read(Fixture.path.replacing("Stadtwerke offer", with: "New")) != nil)
    }

    @Test func hiddenCopy() throws {
        try fixture.sync([Fixture.transcript()])
        let hidden = "OpenBean/.copy.md"
        try fixture.write(try #require(fixture.read(Fixture.transcriptPath)), to: hidden)
        let result = try fixture.sync([], isPrivate: true)
        #expect(result.stillPrivate[hidden] != nil)
    }

    @Test func giveBackAfterDeleted() throws {
        try fixture.sync([Fixture.note()])
        try fixture.sync([Fixture.note(summary: "Changed")]) { m, p in
            if m == .checked { try fixture.write("my edit", to: p) }
            if m == .exchanged { try FileManager.default.removeItem(at: fixture.vault.appendingPathComponent(p)) }
        }
        #expect(fixture.kept.contains("my edit"))
        #expect(fixture.read() == nil)
    }

    @Test func deletedWhileStopped() throws {
        try fixture.sync([Fixture.note()])
        try fixture.sync([Fixture.note(summary: "Changed")]) { m, p in
            if m == .checked { try fixture.write("my edit", to: p) }
            if m == .exchanged { throw Fixture.Stop() }
        }
        #expect(fixture.read()?.contains("Changed") == true)
        try FileManager.default.removeItem(at: fixture.vault.appendingPathComponent(Fixture.path))
        try fixture.sync([Fixture.note(summary: "Changed")])
        #expect(fixture.kept.contains("my edit"))
        #expect(fixture.read() == nil)
    }

    @Test func similarlyNamedUserLink() throws {
        try fixture.sync([Fixture.note()])
        try fixture.write("old project", to: "Archive/" + Fixture.path)
        try fixture.write("[old](<Archive/" + Fixture.path + ">)", to: "index.md")
        try fixture.sync([Fixture.note("New")])
        #expect(fixture.read(Fixture.path.replacing("Stadtwerke offer", with: "New")) != nil)
    }
}
