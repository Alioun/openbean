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

        var later = try fixture.writer()
        later.clock = { Date().addingTimeInterval(29 * 86_400) }
        _ = try later.sync([])
        #expect(fixture.kept == [old])
        later.clock = { Date().addingTimeInterval(31 * 86_400) }
        _ = try later.sync([])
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
        #expect(throws: expected) { try writer.sync([Fixture.note(summary: "New"), Fixture.transcript()]) }
        let after = VaultFixture.stamps(fixture.home).filter { !$0.key.hasPrefix("other state") }
        #expect(after == before)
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

    // MARK: The user's text

    @Test func `a note the user changed is left alone and reported`() throws {
        try fixture.sync([Fixture.note()])
        let mine = try #require(fixture.read()) + "My line\n"
        try fixture.write(mine)
        let report = try fixture.sync([Fixture.note("New title", summary: "New")])
        #expect(report.edited == [Fixture.id: Fixture.path] && report.written.isEmpty)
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
        #expect(next.edited == [Fixture.id: Fixture.path])
        #expect(fixture.read() == mine)
    }

    @Test(arguments: [Moment.read, .prepared, .recorded, .checked])
    func `a file that appears at the place of a new note stays`(_ moment: Moment) throws {
        try fixture.sync([Fixture.note()]) { now, _ in if now == moment { try fixture.write("Mine") } }
        #expect(fixture.read() == "Mine")
        #expect(fixture.hidden.isEmpty)
        try fixture.sync([Fixture.note()])
        #expect(fixture.read() == "Mine")
        #expect(fixture.read("OpenBean/Work/2026-12-18 1015 Stadtwerke offer 2.md") != nil)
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

    @Test func `two saves during the exchange keep the later one in place and the earlier one in the store`() throws {
        try fixture.sync([Fixture.note()])
        let temporary = VaultFolder.temporary(for: Fixture.path, id: Fixture.id)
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
        #expect(report.edited == [Fixture.id: Fixture.path] && report.written.isEmpty)
        #expect(fixture.files.filter { $0.key.hasSuffix(".md") } == [Fixture.path: theirs])
    }

    @Test func `a note whose record can't be read is left alone`() throws {
        try fixture.sync([Fixture.note()])
        let record = fixture.state.appendingPathComponent("notes/1797586500%230.json")
        try Data("broken".utf8).write(to: record)
        let before = VaultFixture.stamps(fixture.vault)
        try fixture.sync([Fixture.note(summary: "New")])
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
                      "![[OpenBean/Work/2026-12-18 1015 Stadtwerke offer#Summary]]"])
    func `a note the user links to keeps its name and gets the new title inside`(_ link: String) throws {
        try fixture.sync([Fixture.note()])
        try fixture.write("See \(link)", to: "Journal/Friday.md")
        try fixture.sync([Fixture.note("Offer 2027")])
        #expect(fixture.read()?.contains("title: Offer 2027") == true)
        let before = VaultFixture.stamps(fixture.home)
        try fixture.sync([Fixture.note("Offer 2027")])
        #expect(VaultFixture.stamps(fixture.home) == before)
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

    // MARK: Removing

    @Test func `a transcript that became private goes to the store`() throws {
        try fixture.sync([Fixture.note(), Fixture.transcript()])
        let text = try #require(fixture.read(Fixture.transcriptPath))
        let report = try fixture.sync([Fixture.note()], removing: [Fixture.id + "/transcript"])
        #expect(report.removed == [Fixture.transcriptPath])
        #expect(fixture.read(Fixture.transcriptPath) == nil && fixture.kept.contains(text))
        #expect(fixture.read()?.contains("OpenBean keeps the transcript to itself.") == true)
        #expect(fixture.hidden.isEmpty)
    }

    @Test func `a transcript the user changed stays and is reported`() throws {
        try fixture.sync([Fixture.note(), Fixture.transcript()])
        try fixture.write("Mine", to: Fixture.transcriptPath)
        let report = try fixture.sync([Fixture.note()], removing: [Fixture.id + "/transcript"])
        #expect(report.stillPrivate == [Fixture.id + "/transcript": Fixture.transcriptPath])
        #expect(fixture.read(Fixture.transcriptPath) == "Mine")
    }

    @Test(arguments: [Moment.recorded, .exchanged, .kept], [false, true])
    func `a removal that stops loses nothing`(_ moment: Moment, isSaving: Bool) throws {
        try fixture.sync([Fixture.transcript()])
        let old = try #require(fixture.read(Fixture.transcriptPath))
        try fixture.sync([], removing: [Fixture.id + "/transcript"]) { now, _ in
            guard now == moment else { return }
            if isSaving { try fixture.write("Mine", to: Fixture.transcriptPath) }
            throw Fixture.Stop()
        }
        try fixture.sync([], removing: [Fixture.id + "/transcript"])
        #expect(fixture.read(Fixture.transcriptPath) == (isSaving ? "Mine" : nil))
        if !isSaving { #expect(fixture.kept == [old]) }
        #expect(fixture.hidden.isEmpty)
    }

    @Test(arguments: [Moment.recorded, .exchanged])
    func `a transcript the user saves during its removal stays and is reported`(_ moment: Moment) throws {
        try fixture.sync([Fixture.transcript()])
        let report = try fixture.sync([], removing: [Fixture.id + "/transcript"]) { now, _ in
            if now == moment { try fixture.write("Mine", to: Fixture.transcriptPath) }
        }
        #expect(report.stillPrivate == [Fixture.id + "/transcript": Fixture.transcriptPath])
        #expect(report.removed.isEmpty && fixture.read(Fixture.transcriptPath) == "Mine" && fixture.hidden.isEmpty)
    }

    @Test func `the note of a deleted recording stays without its link to the app`() throws {
        try fixture.sync([Fixture.note(), Fixture.transcript()])
        try fixture.sync([], detaching: [Fixture.id])
        let text = try #require(fixture.read())
        #expect(!text.contains("openbean://") && text.contains("no diary") && text.contains("Priya wants the offer"))
        #expect(text.contains("[[2026-12-18 1015 Stadtwerke offer (transcript)|Full transcript]]"))
        #expect(try fixture.sync([], detaching: [Fixture.id]) == VaultReport())
    }
}
