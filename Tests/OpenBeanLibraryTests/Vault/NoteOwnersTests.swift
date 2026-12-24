// SPDX-License-Identifier: Apache-2.0

import Foundation
import Testing
@testable import OpenBeanLibrary

/// What OpenBean knows about a transcript in the user's folder, whatever happened to its name, its id and its text
struct NoteOwnersTests {
    typealias Fixture = VaultFixture

    let fixture: VaultFixture
    init() throws { fixture = try VaultFixture() }

    static let first = Fixture.recording, second: UInt32 = 1_797_590_000
    static let path = Fixture.transcriptPath, renamed = path.replacing("Stadtwerke offer", with: "New"), copy = "OpenBean/Archive/Copy.md"

    private func transcript(_ title: String = "Stadtwerke offer", of recording: UInt32 = first) -> VaultNote {
        var note = Fixture.transcript(title, id: "\(recording)#0", text: "[10:15:02] Priya: Hello \(recording)")
        note.quotes = [VaultQuote(recording: recording, times: [2...5], deletions: 0)]
        return note
    }

    /// Looks at both recordings.
    private func privacy(hidden: Set<UInt32>) -> VaultPrivacy {
        var privacy = VaultPrivacy(.init())
        for id in [Self.first, Self.second] { _ = privacy.look(at: id, Fixture.file(hidden.contains(id) ? .private : .personal), lines: [], dictated: []) }
        return privacy
    }

    @discardableResult
    private func sync(_ notes: [VaultNote] = [], hidden: Set<UInt32> = [], _ reached: @escaping (VaultWriter.Moment, String) throws -> Void = { _, _ in }) throws -> VaultReport {
        var writer = try fixture.writer(reached)
        return try writer.sync(notes, under: privacy(hidden: hidden), during: VaultGate().pass())
    }

    /// The visible files with words from a recording
    private func files(with recording: UInt32 = first, in folder: URL? = nil) -> Set<String> {
        Set(Fixture.files(folder ?? fixture.vault).filter { $0.key.hasSuffix(".md") && !$0.key.contains("/.") && $0.value.contains("Hello \(recording)") }.keys)
    }

    /// What the user can do to the text of a transcript
    enum Edit: CaseIterable {
        case otherID, conversationID, secondID, noID, noProperties, noPropertiesAndNewText, onlyText

        func callAsFunction(_ text: String) -> String {
            let id = "\(first)#0/transcript", body = text.components(separatedBy: "---\n").last!
            switch self {
            case .otherID: return text.replacing(id, with: "old")
            case .conversationID: return text.replacing(id, with: "\(first)#0")
            case .secondID: return text.replacing(id, with: "\(second)#0/transcript")
            case .noID: return text.replacing("openbean_id: \"\(id)\"\n", with: "color: red\n")
            case .noProperties: return body
            case .noPropertiesAndNewText: return body.replacing("Priya", with: "Priya K.")
            case .onlyText: return "Hello \(first)\n"
            }
        }
    }

    @Test(arguments: NoteDestination.Kind.allCases)
    func `the note of a conversation without a summary passes for no transcript`(_ kind: NoteDestination.Kind) throws {
        let id = "\(Self.second)#0"
        let note = VaultNote(id: id, folder: "OpenBean/Work", name: "Call") { links in
            .init(NoteContent(properties: [NoteProperty("openbean_id", .text(id))], sections: [
                .init(key: "links", body: "[Open in OpenBean](openbean://open/\(Self.second))"),
                .init(key: "transcript", heading: "Transcript", body: links.link(to: "\(id)/transcript", label: "Full transcript")?.description ?? ""),
            ]))
        }
        var writer = try fixture.writer(kind: kind)
        _ = try writer.sync([note, transcript(), transcript("Other", of: Self.second)], under: privacy(hidden: []), during: VaultGate().pass())
        let text = try #require(fixture.read("OpenBean/Work/Call.md"))
        #expect(text.contains("Full transcript"))
        try fixture.write(text.replacing(id, with: "old"), to: "OpenBean/Mine.md")
        let report = try writer.sync([], under: privacy(hidden: [Self.first]), during: VaultGate().pass())
        #expect(report.stillPrivate.isEmpty && report.removed == [Self.path])
        // A heading can have words of a transcript as well.
        try fixture.write(text.replacing(id, with: "old").replacing("## Transcript", with: "## [10:15:02] Priya: Hello"), to: "OpenBean/Mine.md")
        #expect(try Set(writer.sync([], under: privacy(hidden: [Self.first]), during: VaultGate().pass()).stillPrivate.keys) == ["OpenBean/Mine.md"])
    }

    // MARK: At its place and elsewhere

    @Test(arguments: Edit.allCases)
    func `a transcript stays known whatever the user does to its text`(_ edit: Edit) throws {
        try sync([transcript(), transcript("Other", of: Self.second)])
        let text = edit(try #require(fixture.read(Self.path)))
        try fixture.write(text, to: Self.path)
        #expect(try sync([transcript()]).stillPrivate.isEmpty)
        for _ in 0..<2 { #expect(try Set(sync(hidden: [Self.first]).stillPrivate.keys) == [Self.path]) }
        #expect(fixture.read(Self.path) == text)
        #expect(try sync([transcript()]).stillPrivate.isEmpty)
    }

    @Test(arguments: Edit.allCases, [false, true])
    func `a copy of a transcript stays known whatever the user does to its text`(_ edit: Edit, isSeen: Bool) throws {
        // Without an earlier run nothing tells where such a text comes from.
        if edit == .onlyText, !isSeen { return }
        try sync([transcript(), transcript("Other", of: Self.second)])
        let old = try #require(fixture.read(Self.path)), text = edit(old)
        try fixture.write(old, to: Self.copy)
        if isSeen { #expect(try sync([transcript()]) == VaultReport()) }
        try fixture.write(text, to: Self.copy)
        let report = try sync(hidden: [Self.first])
        #expect(report.removed == [Self.path] && Set(report.stillPrivate.keys) == [Self.copy])
        #expect(fixture.read(Self.copy) == text)
        #expect(try sync().stillPrivate.isEmpty)
    }

    /// When the user moves a file whose text tells nothing anymore
    enum Move: CaseIterable { case betweenRuns, whilePrivate, twice, duringARun }

    @Test(arguments: [path, copy], Move.allCases)
    func `a file stays known when the user moves it`(_ place: String, _ move: Move) throws {
        try sync([transcript(), transcript("Other", of: Self.second)])
        let old = try #require(fixture.read(Self.path)), new = "OpenBean/Sorted/Mine.md", other = "OpenBean/Mine.md"
        try fixture.write(old, to: place)
        try sync([transcript()])
        try fixture.write(Edit.onlyText(old), to: place)
        try sync([transcript()])
        if move != .betweenRuns { #expect(try Set(sync(hidden: [Self.first]).stillPrivate.keys) == [place]) }
        switch move {
        case .betweenRuns, .whilePrivate: try fixture.move(place, to: new)
        case .twice:
            try fixture.move(place, to: other)
            #expect(try Set(sync(hidden: [Self.first]).stillPrivate.keys) == [other])
            try fixture.move(other, to: new)
        case .duringARun:
            var isMoved = false
            try sync([transcript("Third", of: Self.second)], hidden: [Self.first]) { [fixture] _, _ in
                guard !isMoved else { return }
                isMoved = true
                try fixture.move(place, to: new)
            }
            #expect(isMoved)
        }
        for _ in 0..<2 { #expect(try Set(sync(hidden: [Self.first]).stillPrivate.keys) == [new]) }
        #expect(try sync(hidden: [Self.second]).stillPrivate.isEmpty)
        #expect(fixture.read(new) == Edit.onlyText(old))
    }

    /// No id and no text of the file tells which transcript it was.
    @Test func `a file that can be any transcript stays one when the user moves it`() throws {
        try sync([transcript(), transcript("Other", of: Self.second)])
        let old = try #require(fixture.read(Self.path)), new = "OpenBean/Sorted/Mine.md"
        try fixture.write(Edit.noPropertiesAndNewText(old), to: Self.copy)
        #expect(try Set(sync(hidden: [Self.first]).stillPrivate.keys) == [Self.copy])
        try fixture.write("Hello\n", to: Self.copy)
        #expect(try Set(sync(hidden: [Self.first]).stillPrivate.keys) == [Self.copy])
        try fixture.move(Self.copy, to: new)
        for _ in 0..<2 { #expect(try Set(sync(hidden: [Self.first]).stillPrivate.keys) == [new]) }
        try FileManager.default.removeItem(at: fixture.vault.appendingPathComponent(new))
        #expect(try sync(hidden: [Self.first]).stillPrivate.isEmpty)
    }

    /// Every step of a run can be the last before the app quits.
    @Test(arguments: 0...4)
    func `files that move one after the other each keep what OpenBean knows about them`(_ steps: Int) throws {
        try sync([transcript(), transcript("Other", of: Self.second)])
        let other = Self.path.replacing("Stadtwerke offer", with: "Other"), new = "OpenBean/Mine.md"
        try fixture.write("Hello \(Self.first)\n", to: Self.path)
        try fixture.write("Hello \(Self.second)\n", to: other)
        try sync([transcript(), transcript("Other", of: Self.second)])
        try fixture.move(other, to: new)
        try fixture.move(Self.path, to: other)
        if steps > 0 {
            var records = try VaultRecords(folder: fixture.state.appendingPathComponent("notes")), left = steps
            let folder = VaultFolder(fixture.vault, .obsidian)
            try? records.follow(folder.stamps(in: NoteNames.root), on: folder.paths) {
                left -= 1
                if left == 0 { throw Fixture.Stop() }
                try $0()
            }
        }
        for _ in 0..<2 { #expect(try Set(sync(hidden: [Self.first]).stillPrivate.keys) == [other]) }
        try sync()
        for _ in 0..<2 {
            let warned = try Set(sync(hidden: [Self.second]).stillPrivate.keys)
            #expect(warned == [other, new])
        }
    }

    /// OpenBean renamed another transcript the same way before.
    @Test func `a file stays known when the user moves it like OpenBean moved a note`() throws {
        try sync([transcript()])
        try sync([transcript("New"), transcript("Other", of: Self.second)])
        #expect(fixture.read(Self.path) == nil)
        try fixture.write(try #require(fixture.read(Self.path.replacing("Stadtwerke offer", with: "Other"))), to: Self.path)
        try sync(hidden: [Self.second])
        try fixture.write("Hello\n", to: Self.path)
        #expect(try Set(sync(hidden: [Self.second]).stillPrivate.keys) == [Self.path])
        try FileManager.default.removeItem(at: fixture.vault.appendingPathComponent(Self.renamed))
        try fixture.move(Self.path, to: Self.renamed)
        for _ in 0..<2 { #expect(try Set(sync(hidden: [Self.second]).stillPrivate.keys) == [Self.renamed]) }
    }

    @Test(arguments: [false, true], [false, true])
    func `a file stays known when the user moves it while the destination is off`(isAmbiguous: Bool, wasGone: Bool) async throws {
        let sync = VaultSync(library: fixture.home.appendingPathComponent("library"))
        let destination = try await sync.connect(fixture.vault, kind: .obsidian, names: NoteNames(), since: .distantPast)
        func run(_ destination: NoteDestination, _ notes: [VaultNote] = []) async throws -> Set<String> {
            Set(try await sync.sync(destination, during: sync.pass(), under: privacy(hidden: notes.isEmpty ? [Self.first] : [])) { notes }.report.stillPrivate.keys)
        }
        _ = try await run(destination, [transcript(), transcript("Other", of: Self.second)])
        let old = try #require(fixture.read(Self.path)), new = "OpenBean/Sorted/Mine.md"
        try fixture.write(isAmbiguous ? Edit.noPropertiesAndNewText(old) : old.replacing("Priya", with: "Priya K."), to: Self.copy)
        #expect(try await run(destination) == [Self.copy])
        try fixture.write("Hello\n", to: Self.copy)
        #expect(try await run(destination) == [Self.copy])
        let aside = "OpenBean/Copy.bak"
        try fixture.move(Self.copy, to: wasGone ? aside : new)
        if wasGone { #expect(try await run(destination).isEmpty) }
        let again = try await sync.reconnect(destination, since: .distantPast)
        if wasGone {
            #expect(try await run(again).isEmpty)
            try fixture.move(aside, to: new)
        }
        for _ in 0..<2 { #expect(try await run(again) == [new]) }
    }

    /// The run stops right after OpenBean wrote or renamed the note, before it lists the folder again.
    @Test(arguments: [false, true])
    func `a file stays known when the user moves it right after OpenBean put it there`(isRename: Bool) throws {
        if isRename { try sync([transcript()]) }
        let gate = VaultGate(), new = "OpenBean/Mine.md", note = transcript("New"), report = privacy(hidden: [])
        var writer = try fixture.writer { [fixture] moment, _ in
            if isRename ? fixture.read(Self.renamed) != nil : moment == .kept || moment == .exchanged { gate.withdraw() }
        }
        _ = try? writer.sync([note, transcript("Other", of: Self.second)], under: report, during: gate.pass())
        #expect(fixture.read(Self.renamed) != nil)
        try fixture.edit(Self.renamed) { _ in "Hello\n" }
        try fixture.move(Self.renamed, to: new)
        for _ in 0..<2 { #expect(try Set(sync(hidden: [Self.first]).stillPrivate.keys) == [new]) }
        #expect(try sync(hidden: [Self.second]).stillPrivate.isEmpty)
    }

    /// The next run doesn't know yet whether the file got there, and iCloud can have taken it from the device since.
    @Test(arguments: [false, true], [false, true])
    func `a file stays known when the app quits right after OpenBean put it there`(isReplaced: Bool, isEvicted: Bool) throws {
        var note = Fixture.transcript(id: "\(Self.first)#0", text: "[10:15:02] Priya: Hello before")
        note.quotes = transcript().quotes
        try sync([transcript("Other", of: Self.second)] + (isReplaced ? [note] : []))
        let gate = VaultGate(), new = "OpenBean/Mine.md"
        var writer = try fixture.writer { moment, _ in
            guard moment == .exchanged else { return }
            gate.withdraw()
            throw Fixture.Stop()
        }
        _ = try? writer.sync([transcript()], under: privacy(hidden: []), during: gate.pass())
        #expect(try #require(fixture.read(Self.path)).contains("Hello \(Self.first)"))
        try fixture.edit(Self.path) { _ in "Hello\n" }
        try fixture.move(Self.path, to: new)
        if isEvicted {
            try fixture.evict(new)
            for n in 0..<2 {
                try fixture.write("Mine", to: "OpenBean/Another \(n).md")
                _ = try? sync()
            }
            try fixture.evict(new, back: true)
        }
        for _ in 0..<2 { #expect(try Set(sync(hidden: [Self.first]).stillPrivate.keys) == [new]) }
        #expect(try sync(hidden: [Self.second]).stillPrivate.isEmpty)
    }

    /// Nobody can tell which file only iCloud has.
    @Test(arguments: [false, true])
    func `a file stays known when the user moves it and iCloud takes it from the device`(isTurnedOnAgain: Bool) async throws {
        let sync = VaultSync(library: fixture.home.appendingPathComponent("library")), new = "OpenBean/Sorted/Mine.md"
        var destination = try await sync.connect(fixture.vault, kind: .obsidian, names: NoteNames(), since: .distantPast)
        func run(_ notes: [VaultNote] = []) async throws -> Set<String> {
            Set(try await sync.sync(destination, during: sync.pass(), under: privacy(hidden: notes.isEmpty ? [Self.first] : [])) { notes }.report.stillPrivate.keys)
        }
        _ = try await run([transcript(), transcript("Other", of: Self.second)])
        try fixture.write(Edit.noPropertiesAndNewText(try #require(fixture.read(Self.path))), to: Self.copy)
        #expect(try await run() == [Self.copy])
        try fixture.write("Hello\n", to: Self.copy)
        #expect(try await run() == [Self.copy])
        try fixture.move(Self.copy, to: new)
        try fixture.evict(new)
        for n in 0..<2 {
            try fixture.write("Mine", to: "OpenBean/Another \(n).md")
            if isTurnedOnAgain {
                await #expect(throws: VaultProblem.self) { try await sync.reconnect(destination, since: .distantPast) }
            } else {
                _ = try? await run()
            }
        }
        try fixture.evict(new, back: true)
        if isTurnedOnAgain { destination = try await sync.reconnect(destination, since: .distantPast) }
        for _ in 0..<2 { #expect(try await run() == [new]) }
    }

    @Test(arguments: [path, copy], [false, true])
    func `every place of a file stays known when the user links it to more than one`(_ place: String, isMoved: Bool) throws {
        try sync([transcript(), transcript("Other", of: Self.second)])
        // OpenBean sees the copy before the user changes its text.
        if place != Self.path { try fixture.write(try #require(fixture.read(Self.path)), to: place) }
        try sync()
        try fixture.write("Hello\n", to: place)
        #expect(try Set(sync(hidden: [Self.first]).stillPrivate.keys) == [place])
        let new = isMoved ? "OpenBean/Mine.md" : place, links = ["OpenBean/Aside.md", "OpenBean/Zoo.md"]
        if isMoved { try fixture.move(place, to: new) }
        for link in links {
            try FileManager.default.linkItem(at: fixture.vault.appendingPathComponent(new), to: fixture.vault.appendingPathComponent(link))
        }
        for _ in 0..<2 { #expect(try Set(sync(hidden: [Self.first]).stillPrivate.keys).isSuperset(of: links + [new])) }
        #expect(try sync(hidden: [Self.second]).stillPrivate.isEmpty)
        // The link stays known when the first place is gone, and when the user moves it.
        try FileManager.default.removeItem(at: fixture.vault.appendingPathComponent(new))
        try fixture.move(links[0], to: "OpenBean/Later.md")
        #expect(try Set(sync(hidden: [Self.first]).stillPrivate.keys).isSuperset(of: ["OpenBean/Later.md", links[1]]))
    }

    @Test func `a file stays known when the user moves it to a name that it had before`() throws {
        try sync([transcript(), transcript("Other", of: Self.second)])
        let link = "OpenBean/Also.md"
        try FileManager.default.linkItem(at: fixture.vault.appendingPathComponent(Self.path), to: fixture.vault.appendingPathComponent(link))
        try sync()
        try FileManager.default.removeItem(at: fixture.vault.appendingPathComponent(link))
        try sync()
        try fixture.edit(Self.path) { _ in "Hello\n" }
        try fixture.move(Self.path, to: link)
        for _ in 0..<2 { #expect(try Set(sync(hidden: [Self.first]).stillPrivate.keys) == [link]) }
        #expect(try sync(hidden: [Self.second]).stillPrivate.isEmpty)
    }

    /// The new name can also be one where OpenBean saw another file before.
    @Test(arguments: [path, copy], [false, true])
    func `a file stays known when the user moves it during a run and iCloud takes it from the device`(_ place: String, isKnownName: Bool) throws {
        let new = "OpenBean/Mine.md", notes = [transcript(), transcript("Other", of: Self.second)]
        try sync(notes)
        if place != Self.path { try fixture.write(try #require(fixture.read(Self.path)), to: place) }
        if isKnownName { try fixture.write("Mine", to: new) }
        try sync()
        try fixture.edit(place) { _ in "Hello\n" }
        try sync()
        let fixture = fixture
        _ = try? sync([Fixture.note()]) { moment, path in
            guard moment == .exchanged, path == Fixture.path else { return }
            if isKnownName { try FileManager.default.removeItem(at: fixture.vault.appendingPathComponent(new)) }
            try fixture.move(place, to: new)
            try fixture.evict(new)
        }
        _ = try? sync()
        try fixture.evict(new, back: true)
        for _ in 0..<2 { #expect(try Set(sync(hidden: [Self.first]).stillPrivate.keys) == [new]) }
        #expect(try sync(hidden: [Self.second]).stillPrivate.isEmpty)
    }

    @Test(arguments: [path, copy], [false, true])
    func `a file stays known when it comes back under another name`(_ place: String, isAmbiguous: Bool) throws {
        let new = "OpenBean/Restored.md", aside = "OpenBean/Copy.bak"
        try sync([transcript()])
        if place != Self.path { try fixture.write(try #require(fixture.read(Self.path)), to: place) }
        try fixture.edit(place) { Edit.noProperties($0) }
        if isAmbiguous { try FileManager.default.removeItem(at: fixture.state) }
        try sync()
        try fixture.edit(place) { _ in "Hello\n" }
        #expect(try sync(hidden: [Self.first]).stillPrivate.keys.contains(place))
        try fixture.move(place, to: aside)
        func places() throws -> Set<String> { try Set(sync(hidden: [Self.first]).stillPrivate.keys).subtracting(place == Self.path ? [] : [Self.path]) }
        for _ in 0..<2 { #expect(try places().isEmpty) }
        try fixture.move(aside, to: new)
        for _ in 0..<2 { #expect(try places() == [new]) }
    }

    /// When it had left before the removal, only what was known about it tells that it is a copy.
    @Test(arguments: [false, true])
    func `a copy from before the removal stays the user's when it comes back under the note's name in another folder`(hasLeft: Bool) throws {
        try sync([transcript()])
        let text = try #require(fixture.read(Self.path)), aside = "OpenBean/Copy.bak"
        try fixture.write(hasLeft ? Edit.noPropertiesAndNewText(text) : text, to: Self.copy)
        if hasLeft {
            #expect(try sync().edited.isEmpty)
            try fixture.move(Self.copy, to: aside)
            try sync()
        }
        try sync(hidden: [Self.first])
        #expect(fixture.read(Self.path) == nil)
        if !hasLeft { try fixture.move(Self.copy, to: aside) }
        try sync(hidden: [Self.first])
        let place = "OpenBean/Personal/\(Self.path.split(separator: "/").last!)"
        try fixture.move(aside, to: place)
        try fixture.edit(place) { _ in text }
        var note = Fixture.transcript("Stadtwerke offer", id: "\(Self.first)#0", text: "[10:15:02] Priya: More")
        note.quotes = transcript().quotes
        try sync([note])
        #expect(fixture.read(place) == text)
    }

    @Test func `a removed file keeps its text when the user changes it under another name`() throws {
        try sync([transcript()])
        let link = "OpenBean/Also.md", text = try #require(fixture.read(Self.path))
        try FileManager.default.linkItem(at: fixture.vault.appendingPathComponent(Self.path), to: fixture.vault.appendingPathComponent(link))
        try sync(hidden: [Self.first])
        #expect(fixture.read(Self.path) == nil)
        try fixture.edit(link) { _ in "Hello\n" }
        #expect(fixture.kept == [text])
    }

    @Test func `a kept file doesn't change with the user's when they save it under another name at that moment`() throws {
        let folder = fixture.state.appendingPathComponent("replaced"), path = "OpenBean/Note.md", link = "OpenBean/Also.md"
        try fixture.write("First\n", to: path)
        try FileManager.default.linkItem(at: fixture.vault.appendingPathComponent(path), to: fixture.vault.appendingPathComponent(link))
        try ReplacedFiles(state: fixture.state).keep(fixture.vault.appendingPathComponent(path), from: path, at: .now,
                                                   beforeMove: { try fixture.edit(link) { _ in "Second\n" } })
        try fixture.edit(link) { _ in "Third\n" }
        #expect(Fixture.files(folder).values.sorted() == ["First\n", "Second\n"])
        #expect(fixture.read(path) == nil && fixture.read(link) == "Third\n")
    }

    @Test func `a file stays at its place while no copy of it can be kept`() throws {
        let folder = fixture.state.appendingPathComponent("replaced"), path = "OpenBean/Note.md", link = "OpenBean/Also.md"
        let store = ReplacedFiles(state: fixture.state), file = fixture.vault.appendingPathComponent(path)
        func allow(_ mode: Int) throws { try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: folder.path) }
        try fixture.write("First\n", to: path)
        try FileManager.default.linkItem(at: file, to: fixture.vault.appendingPathComponent(link))
        #expect(throws: (any Error).self) {
            try store.keep(file, from: path, at: .now, beforeMove: {
                try fixture.edit(link) { _ in "Second\n" }
                try allow(0o555)
            })
        }
        try allow(0o755)
        #expect(fixture.read(path) == "Second\n")
        try store.keep(file, from: path, at: .now)
        try fixture.edit(link) { _ in "Third\n" }
        #expect(Set(Fixture.files(folder).values) == ["First\n", "Second\n"])
        #expect(fixture.read(path) == nil)
    }

    @Test func `a hidden file with another name goes once its own bytes are kept`() throws {
        let link = "OpenBean/Also.md", files = FileManager.default, text = "From a backup\n"
        let hidden = try fixture.writer().temporary(for: Self.path, id: transcript().id)
        try fixture.write(text, to: hidden)
        try files.linkItem(at: fixture.vault.appendingPathComponent(hidden), to: fixture.vault.appendingPathComponent(link))
        func allow(_ mode: Int) throws { try files.setAttributes([.posixPermissions: mode], ofItemAtPath: fixture.vault.appendingPathComponent(link).path) }
        try allow(0)
        _ = try? sync([transcript()])
        try allow(0o644)
        try sync([transcript()])
        try fixture.edit(link) { _ in "Hello\n" }
        #expect(fixture.kept == [text])
        #expect(fixture.hidden.isEmpty)
    }

    @Test func `a file stays known when the user moves it right after they picked a copy of the folder`() async throws {
        let sync = VaultSync(library: fixture.home.appendingPathComponent("library")), folder = fixture.home.appendingPathComponent("Copy")
        let first = try await sync.connect(fixture.vault, kind: .obsidian, names: NoteNames(), since: .distantPast)
        _ = try await sync.sync(first, during: sync.pass(), under: privacy(hidden: [])) { [transcript()] }
        try fixture.write(Edit.noPropertiesAndNewText(try #require(fixture.read(Self.path))), to: Self.copy)
        try FileManager.default.copyItem(at: fixture.vault, to: folder)
        let second = try await sync.connect(folder, kind: .obsidian, names: NoteNames(), since: .distantPast)
        let place = folder.appendingPathComponent(Self.copy), handle = try FileHandle(forWritingTo: place)
        try handle.truncate(atOffset: 0)
        try handle.write(contentsOf: Data("Hello\n".utf8))
        try handle.close()
        try FileManager.default.moveItem(at: place, to: folder.appendingPathComponent("OpenBean/Mine.md"))
        let report = try await sync.sync(second, during: sync.pass(), under: privacy(hidden: [Self.first])) { [] }.report
        #expect(Set(report.stillPrivate.keys) == ["OpenBean/Mine.md"])
    }

    @Test func `a run stops when OpenBean can't read what it knows about the files`() throws {
        try sync([transcript()])
        try fixture.write("Hello\n", to: Self.path)
        try sync(hidden: [Self.first])
        try fixture.move(Self.path, to: "OpenBean/Mine.md")
        let file = fixture.state.appendingPathComponent("known-files.json"), saved = try Data(contentsOf: file)
        try Data("{".utf8).write(to: file)
        #expect(throws: DecodingError.self) { try sync(hidden: [Self.first]) }
        try saved.write(to: file)
        #expect(try Set(sync(hidden: [Self.first]).stillPrivate.keys) == ["OpenBean/Mine.md"])
    }

    /// The transcript has its link already.
    @Test func `words that come with another transcript's link are not a transcript's own`() throws {
        try sync([Fixture.note(), transcript(), transcript("Other", of: Self.second)])
        let old = try #require(fixture.read(Self.path)), link = try #require(old.split(separator: "\n").first { $0.contains("Back to the conversation") })
        try fixture.write(old.replacing(link, with: "[Back](../Work/Offer.md)"), to: Self.path)
        #expect(try sync(hidden: [Self.second]).stillPrivate.isEmpty)
        try fixture.write(old.replacing(link, with: "[Back](../Work/Offer.md \"[10:12:34] Secret\")"), to: Self.path)
        #expect(try Set(sync(hidden: [Self.second]).stillPrivate.keys) == [Self.path])
    }

    @Test(arguments: [false, true])
    func `a transcript that the user put over another one is reported`(isEdited: Bool) throws {
        try sync([transcript(), transcript("Other", of: Self.second)])
        let text = try #require(fixture.read(Self.path)) + (isEdited ? "Mine\n" : ""), place = Self.path.replacing("Stadtwerke offer", with: "Other")
        try fixture.write(text, to: place)
        let report = try sync(hidden: [Self.first])
        #expect(report.removed == [Self.path] && Set(report.stillPrivate.keys) == [place])
        #expect(fixture.read(place) == text)
        #expect(try sync(hidden: [Self.second]).stillPrivate.isEmpty)
    }

    @Test func aCopyKeepsSpeechPreviouslyIdentifiedOnlyByItsID() throws {
        let first = transcript(), second = transcript("Other", of: Self.second)
        try sync([first, second])
        let text = "---\nopenbean_id: \(second.id)\n---\n\n[10:15:02] Priya: Hello \(Self.second)\n"
        try fixture.write(text, to: Self.copy)
        try sync()
        let edited = text.replacing(second.id, with: first.id)
        try fixture.write(edited, to: Self.copy)
        let report = try sync(hidden: [Self.second])
        #expect(report.stillPrivate[Self.copy]?.contains(second.id) == true)
        #expect(fixture.read(Self.copy) == edited)
    }

    @Test func aMovedOriginalKeepsItsSpeechAfterTheIDChanges() throws {
        let first = transcript(), second = transcript("Other", of: Self.second)
        try sync([first, second])
        try sync(hidden: [Self.first])
        try fixture.move(second.path, to: first.path)
        try sync(hidden: [Self.first])

        let edited = "---\nopenbean_id: \(first.id)\n---\n\n[10:15:02] Priya: Hello \(Self.second)\n"
        try fixture.write(edited, to: first.path)
        let report = try sync([first], hidden: [Self.second])
        #expect(report.stillPrivate[first.path]?.contains(second.id) == true)
        #expect(fixture.read(first.path) == edited)
        #expect(fixture.read(first.path.replacing(".md", with: " 2.md"))?.contains("Hello \(Self.first)") == true)
    }

    /// The conversation's note was still there when OpenBean wrote it into a folder that had it before.
    @Test func `the link to the conversation is a transcript's own, also when OpenBean's text has none`() throws {
        try sync([transcript(), transcript("Other", of: Self.second)])
        let old = try #require(fixture.read(Self.path)).replacing("<!-- openbean:transcript -->", with: """
            <!-- openbean:links -->
            [Back to the conversation](../Work/Offer.md)
            <!-- /openbean -->

            <!-- openbean:transcript -->
            """).replacing("Priya", with: "Speaker 1")
        try fixture.write(old, to: Self.copy)
        #expect(try sync(hidden: [Self.second]).stillPrivate.isEmpty)
        #expect(try Set(sync(hidden: [Self.first]).stillPrivate.keys) == [Self.copy])
        // The sign that ends the link's place is no quote.
        try fixture.write(old.replacing("../Work/Offer.md", with: "<../Work/Stadtwerke offer.md>"), to: "OpenBean/Archive/Link.md")
        #expect(try sync(hidden: [Self.second]).stillPrivate.isEmpty)
        // Another transcript's words beside the link, above it or in it aren't its own.
        let link = "[Back to the conversation](../Work/Offer.md)", speech = "[10:15:02] Priya: Hello"
        for (n, words) in ["\(link)\n\(speech)", "## \(speech)\n\(link)", "## Hello\n\(link)", "[\(speech)](../Work/Offer.md)",
                          "[> Hello](../Work/Offer.md)", "[**10:15** · Call](../Work/Offer.md)",
                          NoteLink(style: .markdown, target: "../Work/Offer.md", label: speech).description, "[\\*\\*10:15\\*\\* · Call](../Work/Offer.md)",
                          "[Back](<../Work/Stadtwerke offer.md> \"\(speech)\")"].enumerated() {
            // A place that was listed once stays listed, so each text has its own.
            let place = "OpenBean/Archive/\(n).md"
            try fixture.write(old.replacing(link, with: words), to: place)
            #expect(try sync(hidden: [Self.second]).stillPrivate[place] != nil, "\(words)")
        }
        // The rest of somebody else's transcript still counts.
        try fixture.write(old + "\n<!-- openbean:transcript -->\n[10:15:02] Priya: Hello\n<!-- /openbean -->\n", to: Self.copy)
        #expect(try sync(hidden: [Self.second]).stillPrivate[Self.copy] != nil)
    }

    // MARK: Two notes with one name

    /// How a note lost its name
    enum Loss: CaseIterable { case deleted, renamed, removed }

    @Test(arguments: Loss.allCases)
    func `a name that a note had goes to no other note`(_ loss: Loss) throws {
        try sync([transcript()])
        switch loss {
        case .deleted: try FileManager.default.removeItem(at: fixture.vault.appendingPathComponent(Self.path))
        case .renamed: try sync([transcript("New")])
        case .removed: try sync(hidden: [Self.first])
        }
        #expect(try sync([transcript(of: Self.second)]).written == [Self.path.replacing(".md", with: " 2.md")])
        // The note itself may have it again.
        if loss == .renamed { try sync([transcript()]) }
        if loss == .removed { #expect(try sync([transcript()]).written == [Self.path]) }
        #expect((fixture.read(Self.path) == nil) == (loss == .deleted))
    }

    @Test(arguments: [first, second])
    func `a transcript with unrecognized text can repeat both the declared and former owner`(hidden: UInt32) throws {
        // Which of two records came first was once left to chance.
        for _ in 0..<12 {
            let test = try Self()
            try test.sync([test.transcript(of: Self.second)])
            try FileManager.default.removeItem(at: test.fixture.vault.appendingPathComponent(Self.path))
            // The first writer doesn't know the new text. The new ID alone doesn't rule out an edit of the earlier file.
            var other = try VaultWriter(root: test.fixture.vault, kind: .obsidian, state: test.fixture.home.appendingPathComponent("other-library/state"))
            _ = try other.sync([test.transcript()], under: test.privacy(hidden: []), during: VaultGate().pass())
            #expect(try test.sync([test.transcript()]).written.isEmpty)
            let id = VaultID.transcript(.init(recording: hidden, uid: 0))
            #expect(try test.sync(hidden: [hidden]).stillPrivate[Self.path]?.contains(id) == true)
            try test.fixture.write(try #require(test.fixture.read(Self.path)).replacing("Priya", with: "Priya K."), to: Self.path)
            #expect(try test.sync(hidden: [hidden]).stillPrivate[Self.path]?.contains(id) == true)
        }
    }

    // MARK: Saves while OpenBean renames

    @Test(arguments: [VaultWriter.Moment.recorded, .checked, .exchanged], [path, renamed])
    func `a save without properties during a rename keeps its place and stays known`(_ moment: VaultWriter.Moment, place: String) throws {
        for (isStopping, edit) in [(false, Edit.noPropertiesAndNewText), (true, .noPropertiesAndNewText), (false, .onlyText), (true, .onlyText)] {
            // Another text under a name that no note has yet is the user's own.
            if place == Self.renamed, moment != .exchanged, !isStopping, edit == .onlyText { continue }
            let test = try Self()
            try test.sync([test.transcript()])
            let text = edit(try #require(test.fixture.read(Self.path)))
            var isStopped = false
            try test.sync([test.transcript("New")]) { now, _ in
                if now == moment, !isStopped { try test.fixture.write(text, to: place) }
                isStopped = isStopped || isStopping && now == moment
                // After this nothing goes on.
                if isStopped { throw Fixture.Stop() }
            }
            let report = try test.sync(hidden: [Self.first]), left = test.files()
            #expect(!left.isEmpty && Set(report.stillPrivate.keys) == left, "stopping \(isStopping) \(edit)")
            #expect(left.allSatisfy { test.fixture.read($0) == text })
        }
    }

    /// The user's text went along to the new name before the app stopped. Nothing in it says what it was.
    @Test(arguments: [Edit.noPropertiesAndNewText, .onlyText])
    func `a save without properties that went along with a rename that stopped stays known`(_ edit: Edit) throws {
        try sync([transcript()])
        let text = edit(try #require(fixture.read(Self.path)))
        var isStopped = false
        try sync([transcript("New")]) { [fixture] now, _ in
            if now == .checked { try fixture.write(text, to: Self.path) }
            isStopped = isStopped || now == .exchanged
            if isStopped { throw Fixture.Stop() }
        }
        try sync([transcript("New")])
        #expect(files() == [Self.renamed] && fixture.read(Self.renamed) == text)
        #expect(try Set(sync(hidden: [Self.first]).stillPrivate.keys) == [Self.renamed])
    }

    @Test func `the user's file goes back to its name when it moved along with a rename`() throws {
        try fixture.sync([Fixture.note()])
        let report = try fixture.sync([Fixture.note("New")]) { [fixture] now, _ in if now == .checked { try fixture.write("Mine") } }
        #expect(fixture.files.filter { $0.key.hasSuffix(".md") } == [Fixture.path: "Mine"] && Array(report.edited.keys) == [Fixture.path])
    }

    @Test(arguments: [true, false])
    func `a changed note stays at its new name after a stop when the user linked to it there`(isLinked: Bool) throws {
        try fixture.sync([Fixture.note()])
        var isStopped = false
        try sync([Fixture.note("New")]) { now, _ in
            isStopped = isStopped || now == .exchanged
            if isStopped { throw Fixture.Stop() }
        }
        let new = try #require(fixture.files.keys.first { $0.hasSuffix("New.md") }), text = try #require(fixture.read(new)) + "Mine\n"
        try fixture.write(text, to: new)
        if isLinked { try fixture.write("[call](<\(new)>)", to: "Mine.md") }
        for _ in 0..<2 { #expect(try Array(sync([Fixture.note("New")]).edited.keys) == [isLinked ? new : Fixture.path]) }
        #expect(fixture.read(isLinked ? new : Fixture.path) == text)
    }

    // MARK: After a removal

    @Test(arguments: Edit.allCases, [path, copy])
    func `a removed transcript that comes back changed is reported, also by a run about something else`(_ edit: Edit, place: String) throws {
        if edit == .onlyText || edit == .noPropertiesAndNewText, place == Self.copy { return }
        try sync([transcript(), transcript("Other", of: Self.second)])
        let text = edit(try #require(fixture.read(Self.path)))
        try sync(hidden: [Self.first])
        try fixture.write(text, to: place)
        var writer = try fixture.writer()
        let nothing = VaultPrivacy(.init())
        #expect(try Set(writer.sync([], under: nothing, during: VaultGate().pass()).stillPrivate.keys) == [place])
        #expect(try Set(writer.sync([], under: nothing, during: VaultGate().pass()).stillPrivate.keys) == [place])
        #expect(try Set(sync(hidden: [Self.first]).stillPrivate.keys) == [place])
        #expect(fixture.read(place) == text)
    }

    static let elsewhere = path.replacing("Transcripts", with: "Personal")

    @Test(arguments: [path, elsewhere])
    func `a removed transcript that comes back untouched goes again`(at place: String) throws {
        try sync([transcript(), transcript("Other", of: Self.second)])
        let text = try #require(fixture.read(Self.path))
        try sync(hidden: [Self.first])
        try fixture.write(text, to: place)
        let report = try sync(hidden: [Self.first])
        #expect(report.removed == [place] && report.stillPrivate.isEmpty && report.unfinished.isEmpty && files().isEmpty)
        #expect(try sync(hidden: [Self.first]).stillPrivate.isEmpty)
        try sync([transcript()])
        #expect(files() == [Self.path] && fixture.read(Self.path) == text)
    }

    @Test(arguments: Edit.allCases, [path, elsewhere])
    func `a removed transcript that comes back changed is the user's to delete`(_ edit: Edit, place: String) throws {
        // Nothing tells where such a text comes from in a folder that never had the note.
        if edit == .onlyText, place == Self.elsewhere { return }
        try sync([transcript(), transcript("Other", of: Self.second)])
        let text = edit(try #require(fixture.read(Self.path)))
        try sync(hidden: [Self.first])
        try fixture.write(text, to: place)
        for _ in 0..<2 { #expect(try Set(sync(hidden: [Self.first]).stillPrivate.keys) == [place]) }
        #expect(fixture.read(place) == text)
        try FileManager.default.removeItem(at: fixture.vault.appendingPathComponent(place))
        try sync(hidden: [Self.first])
        for _ in 0..<2 { try sync([transcript()]) }
        #expect(files().isEmpty)
    }

    @Test(arguments: Edit.allCases.filter { $0 != .onlyText }, [false, true])
    func `a transcript with the user's edits that comes back in another folder gets no second one`(_ edit: Edit, isDeleted: Bool) throws {
        try sync([transcript()])
        let text = edit(try #require(fixture.read(Self.path)))
        try sync(hidden: [Self.first])
        try fixture.write(text, to: Self.elsewhere)
        try sync([transcript()])
        #expect(files() == [Self.elsewhere])
        if isDeleted { try FileManager.default.removeItem(at: fixture.vault.appendingPathComponent(Self.elsewhere)) }
        for _ in 0..<2 { try sync([transcript()]) }
        #expect(files() == (isDeleted ? [] : [Self.elsewhere]))
    }

    @Test(arguments: Edit.allCases, [path, elsewhere])
    func `a removed transcript that comes back changed is OpenBean's again when the user takes the change back`(_ edit: Edit, place: String) throws {
        if edit == .onlyText, place == Self.elsewhere { return }
        try sync([transcript(), transcript("Other", of: Self.second)])
        let text = try #require(fixture.read(Self.path))
        try sync(hidden: [Self.first])
        try fixture.write(edit(text), to: place)
        #expect(try Set(sync(hidden: [Self.first]).stillPrivate.keys) == [place])
        try fixture.write(text, to: place)
        try sync(hidden: [Self.first])
        #expect(files().isEmpty)
        try sync([transcript()])
        #expect(files() == [Self.path])
    }

    @Test(arguments: [path, elsewhere])
    func `another transcript under a removed one's name and id doesn't take its place`(_ place: String) throws {
        let notes = [transcript(), transcript("Other", of: Self.second)]
        try sync(notes)
        let other = try #require(files(with: Self.second).first.flatMap(fixture.read))
        try sync(hidden: [Self.first])
        try fixture.write(other.replacing("\(Self.second)#0/transcript", with: "\(Self.first)#0/transcript"), to: place)
        for _ in 0..<2 { try sync(notes) }
        #expect(files().count == 1 && !files().contains(place))
        try FileManager.default.removeItem(at: fixture.vault.appendingPathComponent(place))
        try sync(notes)
        #expect(files().count == 1)
    }

    @Test(arguments: [path, elsewhere], [false, true])
    func `another transcript under a removed one's name and id doesn't take its place in a copy of the folder`(_ place: String, isSeen: Bool) async throws {
        let sync = VaultSync(library: fixture.home.appendingPathComponent("library")), notes = [transcript(), transcript("Other", of: Self.second)]
        let first = try await sync.connect(fixture.vault, kind: .obsidian, names: NoteNames(), since: .distantPast)
        _ = try await sync.sync(first, during: sync.pass(), under: privacy(hidden: [])) { notes }
        let other = try #require(files(with: Self.second).first.flatMap(fixture.read))
        _ = try await sync.sync(first, during: sync.pass(), under: privacy(hidden: [Self.first])) { [] }
        try fixture.write(other.replacing("\(Self.second)#0/transcript", with: "\(Self.first)#0/transcript"), to: place)
        let folder = fixture.home.appendingPathComponent("Copy")
        try FileManager.default.copyItem(at: fixture.vault, to: folder)
        let second = try await sync.connect(folder, kind: .obsidian, names: NoteNames(), since: .distantPast)
        if isSeen { _ = try await sync.sync(second, during: sync.pass(), under: privacy(hidden: [Self.first])) { [] } }
        for _ in 0..<2 { _ = try await sync.sync(second, during: sync.pass(), under: privacy(hidden: [])) { notes } }
        let own = files(in: folder).subtracting([place])
        #expect(own.count == 1)
        try FileManager.default.removeItem(at: folder.appendingPathComponent(place))
        _ = try await sync.sync(second, during: sync.pass(), under: privacy(hidden: [])) { notes }
        #expect(files(in: folder) == own)
    }

    @Test(arguments: Edit.allCases.filter { $0 != .onlyText }, [false, true])
    func `a removed transcript that comes back changed gets no second one in a copy of the folder`(_ edit: Edit, isSeen: Bool) async throws {
        let sync = VaultSync(library: fixture.home.appendingPathComponent("library")), notes = [transcript(), transcript("Other", of: Self.second)]
        let first = try await sync.connect(fixture.vault, kind: .obsidian, names: NoteNames(), since: .distantPast)
        _ = try await sync.sync(first, during: sync.pass(), under: privacy(hidden: [])) { notes }
        let text = edit(try #require(fixture.read(Self.path)))
        _ = try await sync.sync(first, during: sync.pass(), under: privacy(hidden: [Self.first])) { [] }
        try fixture.write(text, to: Self.elsewhere)
        if isSeen { _ = try await sync.sync(first, during: sync.pass(), under: privacy(hidden: [Self.first])) { [] } }
        let folder = fixture.home.appendingPathComponent("Copy")
        try FileManager.default.copyItem(at: fixture.vault, to: folder)
        let second = try await sync.connect(folder, kind: .obsidian, names: NoteNames(), since: .distantPast)
        let report = try await sync.sync(second, during: sync.pass(), under: privacy(hidden: [Self.first])) { [] }.report
        #expect(Set(report.stillPrivate.keys) == [Self.elsewhere])
        for _ in 0..<2 { _ = try await sync.sync(second, during: sync.pass(), under: privacy(hidden: [])) { notes } }
        #expect(files(in: folder) == [Self.elsewhere])
    }

    @Test func aDiaryCopyStaysKnownWhenTwoTranscriptsComeBack() throws {
        let first = transcript()
        let next = Fixture.transcript("Second meeting", id: "\(Self.first)#1", text: "[10:15:02] Priya: second meeting")
        var diary = Fixture.diary(marked: "[10:15:02] Priya: Hello \(Self.first)")
        diary.quotes = [VaultQuote(recording: Self.second, times: [2...5], deletions: 0)]
        try sync([first, next, diary])
        let old = try #require(fixture.read(diary.path))
        #expect(Set(try sync(hidden: [Self.first]).removed) == [first.path, next.path])

        let copy = old.replacing(diary.id, with: first.id)
        try fixture.write(copy, to: first.path)
        var corrected = Fixture.diary(marked: "[10:15:02] Priya: corrected diary")
        corrected.quotes = diary.quotes
        try sync([corrected], hidden: [Self.first])

        let report = try sync([first, next], hidden: [Self.second])
        #expect(report.edited[first.path]?.contains(diary.id) == true)
        #expect(report.written.contains(next.path))
        #expect(fixture.read(first.path.replacing(".md", with: " 2.md"))?.contains("Hello \(Self.first)") == true)
        #expect(fixture.read(first.path) == copy)
    }

    // MARK: Files that aren't here

    @Test(arguments: ["a copy", "the user's own note", "the hidden file of a stopped run"])
    func `a file that is only in iCloud stops the run before it changes anything`(_ what: String) throws {
        try sync([transcript()])
        var path = Self.copy
        switch what {
        case "a copy": try fixture.write(try #require(fixture.read(Self.path)), to: path)
        case "the user's own note": try fixture.write("Mine", to: path)
        default:
            try sync([transcript(), transcript("Other", of: Self.second)]) { now, _ in if now == .recorded { throw Fixture.Stop() } }
            path = try #require(fixture.hidden.first)
        }
        try fixture.evict(path)
        let before = Fixture.stamps(fixture.home)
        #expect(throws: VaultProblem.notDownloaded(path)) { try sync([Fixture.note()], hidden: [Self.first]) }
        #expect(Fixture.stamps(fixture.home) == before)
        try fixture.evict(path, back: true)
        let report = try sync([Fixture.note()], hidden: [Self.first])
        #expect(report.written == [Fixture.path] && report.removed == [Self.path] && fixture.hidden.isEmpty)
        #expect(Set(report.stillPrivate.keys) == (what == "a copy" ? [path] : []))
    }

    // MARK: Turning the notes on

    /// What the user did to a folder before they turned the notes on there
    enum Return: CaseIterable { case reconnected, picked, moved, copied, copiedAfterRemoval }

    @Test(arguments: Return.allCases, [nil] + Edit.allCases.map(Optional.some))
    func `copies of a transcript stay the user's when they turn the notes on`(_ way: Return, _ edit: Edit?) async throws {
        let sync = VaultSync(library: fixture.home.appendingPathComponent("library")), notes = [transcript(), transcript("Other", of: Self.second)]
        func pick(_ folder: URL) async throws -> NoteDestination {
            try await sync.connect(folder, kind: .obsidian, names: NoteNames(), since: .distantPast)
        }
        func run(_ destination: NoteDestination, _ notes: [VaultNote] = [], hidden: Set<UInt32>) async throws -> VaultReport {
            try await sync.sync(destination, during: sync.pass(), under: privacy(hidden: hidden)) { notes }.report
        }
        let first = try await pick(fixture.vault)
        _ = try await run(first, notes, hidden: [])
        // One copy as it was, one with the user's changes. The names come before and after the note's.
        let old = try #require(fixture.read(Self.path)), changed = "OpenBean/Work/Changed.md", text = edit.map { $0(old) } ?? old + "Mine\n"
        try fixture.write(old, to: Self.copy)
        try fixture.write(old, to: changed)
        _ = try await run(first, hidden: [])
        try fixture.write(text, to: changed)
        if way != .copied { #expect(try await run(first, hidden: [Self.first]).removed == [Self.path]) }

        var folder = fixture.vault
        let again: NoteDestination
        switch way {
        case .reconnected: again = try await sync.reconnect(first, since: .now)
        case .picked: again = try await pick(folder)
        case .moved, .copied, .copiedAfterRemoval:
            folder = fixture.home.appendingPathComponent("Again")
            if way == .moved { try FileManager.default.moveItem(at: fixture.vault, to: folder) } else { try FileManager.default.copyItem(at: fixture.vault, to: folder) }
            again = try await pick(folder)
        }
        let report = try await run(again, hidden: [Self.first])
        #expect(report.removed == (way == .copied ? [Self.path] : []))
        #expect(Set(report.stillPrivate.keys) == [Self.copy, changed] && files(in: folder) == [Self.copy, changed])
        #expect(Fixture.files(folder)[Self.copy] == old && Fixture.files(folder)[changed] == text)
        #expect(try await run(again, hidden: []).stillPrivate.isEmpty)
        for _ in 0..<2 { _ = try await run(again, notes, hidden: []) }
        #expect(Fixture.files(folder)[Self.path] == old)
        #expect(Fixture.files(folder)[Self.copy] == old && Fixture.files(folder)[changed] == text)
    }

    @Test(arguments: Edit.allCases, [path, copy])
    func `a changed transcript in a copy of a folder is known there`(_ edit: Edit, at place: String) async throws {
        // At a place that no note ever had, nothing tells where such a text comes from.
        if edit == .onlyText, place != Self.path { return }
        let sync = VaultSync(library: fixture.home.appendingPathComponent("library")), notes = [transcript(), transcript("Other", of: Self.second)]
        let first = try await sync.connect(fixture.vault, kind: .obsidian, names: NoteNames(), since: .distantPast)
        _ = try await sync.sync(first, during: sync.pass(), under: privacy(hidden: [])) { notes }
        let folder = fixture.home.appendingPathComponent("Copy"), text = edit(try #require(fixture.read(Self.path)))
        try FileManager.default.copyItem(at: fixture.vault, to: folder)
        try FileManager.default.removeItem(at: folder.appendingPathComponent(Self.path))
        try FileManager.default.createDirectory(at: folder.appendingPathComponent(place).deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: folder.appendingPathComponent(place))
        let second = try await sync.connect(folder, kind: .obsidian, names: NoteNames(), since: .distantPast)
        #expect(second.id != first.id)
        let report = try await sync.sync(second, during: sync.pass(), under: privacy(hidden: [Self.first])) { [] }.report
        #expect(Set(report.stillPrivate.keys) == [place] && report.removed.isEmpty)
        #expect(Fixture.files(folder)[place] == text)
    }

    @Test(arguments: [false, true])
    func `a copy that the user made stays theirs in every copy of the folder`(isRenamed: Bool) async throws {
        let sync = VaultSync(library: fixture.home.appendingPathComponent("library"))
        func run(_ destination: NoteDestination, _ notes: [VaultNote], hidden: Set<UInt32> = []) async throws -> VaultReport {
            try await sync.sync(destination, during: sync.pass(), under: privacy(hidden: hidden)) { notes }.report
        }
        _ = try await run(sync.connect(fixture.vault, kind: .obsidian, names: NoteNames(), since: .distantPast), [transcript()])
        let text = try #require(fixture.read(Self.path))
        try fixture.write(text, to: Self.copy)
        try FileManager.default.removeItem(at: fixture.vault.appendingPathComponent(Self.path))
        // OpenBean finds only the user's copy in the first of these folders, and has a record of it before it sees the second.
        let folders = ["One", "Two"].map(fixture.home.appendingPathComponent)
        for folder in folders { try FileManager.default.copyItem(at: fixture.vault, to: folder) }
        _ = try await run(sync.connect(folders[0], kind: .obsidian, names: NoteNames(), since: .distantPast), isRenamed ? [transcript("New")] : [])
        let second = try await sync.connect(folders[1], kind: .obsidian, names: NoteNames(), since: .distantPast)
        let report = try await run(second, [], hidden: [Self.first])
        #expect(report.removed.isEmpty && Set(report.stillPrivate.keys) == [Self.copy])
        #expect(Fixture.files(folders[1])[Self.copy] == text)
    }

    /// The user puts the second transcript's text under the name of the first one, which OpenBean had removed. Later nothing in the folder
    /// shows anymore whose text that is.
    @Test(arguments: [false, true], [false, true])
    func `a file with another transcript's text never becomes the note whose place it has`(hasItsID: Bool, isPicked: Bool) async throws {
        let sync = VaultSync(library: fixture.home.appendingPathComponent("library"))
        func run(_ destination: NoteDestination, _ notes: [VaultNote], hidden: Set<UInt32> = []) async throws -> VaultReport {
            try await sync.sync(destination, during: sync.pass(), under: privacy(hidden: hidden)) { notes }.report
        }
        var second = transcript("Other", of: Self.second)
        var destination = try await sync.connect(fixture.vault, kind: .obsidian, names: NoteNames(), since: .distantPast)
        _ = try await run(destination, [transcript(), second])
        let path = try #require(files(with: Self.second).first)
        #expect(path != Self.path)
        let theirs = try #require(fixture.read(path))
        #expect(try await run(destination, [], hidden: [Self.first]).removed == [Self.path])
        let text = hasItsID ? theirs.replacing("\(Self.second)#0/transcript", with: "\(Self.first)#0/transcript") : theirs
        try fixture.write(text, to: Self.path)
        _ = try await run(destination, [], hidden: [Self.first])
        var folder = fixture.vault
        if isPicked {
            folder = fixture.home.appendingPathComponent("Again")
            try FileManager.default.copyItem(at: fixture.vault, to: folder)
            try FileManager.default.removeItem(at: folder.appendingPathComponent(path))
            destination = try await sync.connect(folder, kind: .obsidian, names: NoteNames(), since: .distantPast)
        } else {
            second = Fixture.transcript("Other", id: "\(Self.second)#0", text: "[10:15:02] Priya: Corrected")
            second.quotes = [VaultQuote(recording: Self.second, times: [2...5], deletions: 0)]
            _ = try await run(destination, [second], hidden: [Self.first])
        }
        for _ in 0..<2 {
            let report = try await run(destination, [transcript()], hidden: [Self.second])
            #expect(report.stillPrivate[Self.path]?.contains("\(Self.second)#0/transcript") == true)
            #expect(Fixture.files(folder)[Self.path] == text)
            #expect(files(with: Self.first, in: folder).count == 1)
        }
    }

    enum OwnCopy: CaseIterable { case whereAnotherFolderHasTheNote, whereAFolderThatIsGoneHadTheNote, restoredUnderANumber, beforeAStoppedRemoval, beforeAStoppedRemovalInAMovedFolder }

    @Test(arguments: OwnCopy.allCases)
    func `a transcript comes back in a copy of a folder, and the user's own copy stays`(_ what: OwnCopy) async throws {
        let library = fixture.home.appendingPathComponent("library"), sync = VaultSync(library: library), numbered = Self.path.replacing(".md", with: " 2.md")
        func pick(_ folder: URL) async throws -> NoteDestination {
            try await sync.connect(folder, kind: .obsidian, names: NoteNames(), since: .distantPast)
        }
        func run(_ destination: NoteDestination, hidden: Set<UInt32>) async throws -> VaultReport {
            try await sync.sync(destination, during: sync.pass(), under: privacy(hidden: hidden)) { [transcript()].filter { _ in hidden.isEmpty } }.report
        }
        let other = try Fixture()
        if what == .whereAnotherFolderHasTheNote || what == .whereAFolderThatIsGoneHadTheNote {
            try other.write("Mine", to: Self.path)
            #expect(try await run(pick(other.vault), hidden: []).written == [numbered])
        }
        let first = try await pick(fixture.vault), isStopped = what == .beforeAStoppedRemoval || what == .beforeAStoppedRemovalInAMovedFolder
        _ = try await run(first, hidden: [])
        let text = try #require(fixture.read(Self.path)), own = isStopped ? Self.copy : numbered
        if what != .restoredUnderANumber { try fixture.write(text, to: own) }
        if isStopped {
            let gate = VaultGate(), quitting = VaultSync(library: library) { now, _ in
                guard now == .exchanged else { return }
                gate.withdraw()
                throw Fixture.Stop()
            }
            _ = try? await quitting.sync(first, during: gate.pass(), under: privacy(hidden: [Self.first])) { [] }
        } else {
            #expect(try await run(first, hidden: [Self.first]).removed == [Self.path])
        }
        if what == .restoredUnderANumber { try fixture.write(text, to: own) }

        let folder = fixture.home.appendingPathComponent("Again")
        if what == .beforeAStoppedRemovalInAMovedFolder { try FileManager.default.moveItem(at: fixture.vault, to: folder) } else {
            try FileManager.default.copyItem(at: fixture.vault, to: folder)
        }
        if what == .whereAFolderThatIsGoneHadTheNote { try FileManager.default.removeItem(at: other.vault) }
        let restarted = VaultSync(library: library)
        let again = try await restarted.connect(folder, kind: .obsidian, names: NoteNames(), since: .distantPast)
        #expect((again.id == first.id) == (what == .beforeAStoppedRemovalInAMovedFolder))
        let report = try await restarted.sync(again, during: restarted.pass(), under: privacy(hidden: [Self.first])) { [] }.report
        #expect(report.removed.isEmpty && Set(report.stillPrivate.keys) == [own])
        #expect(Fixture.files(folder).filter { $0.value.contains("Hello") } == [own: text])
        for _ in 0..<2 { _ = try await restarted.sync(again, during: restarted.pass(), under: privacy(hidden: [])) { [transcript()] } }
        #expect(Fixture.files(folder).filter { $0.value.contains("Hello") } == [own: text, Self.path: text])
    }

    @Test func `a hidden file with a changed transcript doesn't stay in a copy of a folder`() async throws {
        let library = fixture.home.appendingPathComponent("library"), sync = VaultSync(library: library)
        let first = try await sync.connect(fixture.vault, kind: .obsidian, names: NoteNames(), since: .distantPast)
        _ = try await sync.sync(first, during: sync.pass(), under: privacy(hidden: [])) { [transcript()] }
        let text = Edit.otherID(try #require(fixture.read(Self.path))).replacing("Priya", with: "Priya K.")
        // The user saves the note while OpenBean changes it, and the app quits before the text is back at its place.
        let quitting = VaultSync(library: library) { [fixture] now, _ in
            if now == .checked { try fixture.write(text, to: Self.path) }
            if now == .exchanged { throw Fixture.Stop() }
        }
        var note = Fixture.transcript(id: "\(Self.first)#0", text: "[10:15:02] Priya: Hello again \(Self.first)")
        note.quotes = transcript().quotes
        _ = try await quitting.sync(first, during: quitting.pass(), under: privacy(hidden: [])) { [note] }
        let folder = fixture.home.appendingPathComponent("Copy")
        try FileManager.default.copyItem(at: fixture.vault, to: folder)
        try FileManager.default.removeItem(at: folder.appendingPathComponent(Self.path))
        #expect(Fixture.files(folder).values.contains(text))
        let second = try await sync.connect(folder, kind: .markdown, names: NoteNames(), since: .distantPast)
        _ = try await sync.sync(second, during: sync.pass(), under: privacy(hidden: [Self.first])) { [] }
        #expect(!Fixture.files(folder).values.contains { $0.contains("\(Self.first)") })
    }

    @Test func `a text that OpenBean only prepared never passes for the user's`() throws {
        try sync([transcript()])
        var new = Fixture.transcript(id: "\(Self.first)#0", text: "[10:15:02] Priya: Hello \(Self.first) again")
        new.quotes = transcript().quotes
        // The write fails before OpenBean noted it, and the app quits when the same run goes on to remove the note.
        try sync([new], hidden: [Self.first]) { now, _ in if now == .prepared || now == .recorded { throw Fixture.Stop() } }
        #expect(files() == [Self.path])
        try FileManager.default.removeItem(at: fixture.vault.appendingPathComponent(Self.path))
        #expect(try sync([new]).written.isEmpty)
        #expect(files().isEmpty)
    }

    @Test func `a transcript stays known at the place it had before OpenBean removed it and wrote it anew`() throws {
        try sync([transcript()])
        try sync(hidden: [Self.first])
        try sync([transcript("New")])
        #expect(files() == [Self.renamed])
        // Its name isn't free for another one either.
        try sync([transcript(of: Self.second)])
        #expect(files(with: Self.second) == [Self.path.replacing(".md", with: " 2.md")])
        try fixture.write("Hello \(Self.first)\n", to: Self.path)
        #expect(try Set(sync(hidden: [Self.first]).stillPrivate.keys) == [Self.path])
        #expect(files() == [Self.path])
    }

    @Test func `a folder that can't be turned on again changes nothing that OpenBean knows`() async throws {
        let library = fixture.home.appendingPathComponent("library"), sync = VaultSync(library: library)
        let destination = try await sync.connect(fixture.vault, kind: .obsidian, names: NoteNames(), since: .distantPast)
        _ = try await sync.sync(destination, during: sync.pass(), under: privacy(hidden: [])) { [transcript(), transcript("Other", of: Self.second)] }
        let locked = fixture.vault.appendingPathComponent(Self.path.replacing("Stadtwerke offer", with: "Other")).path, before = Fixture.files(library)
        func allow(_ mode: Int) throws { try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: locked) }
        try fixture.move(Self.path, to: Self.copy)
        try allow(0)
        await #expect(throws: VaultProblem.self) { try await VaultSync(library: library).reconnect(destination, since: .distantPast) }
        #expect(Fixture.files(library) == before)
        try allow(0o644)
        try fixture.move(Self.copy, to: Self.path)
        let again = try await VaultSync(library: library).reconnect(destination, since: .distantPast)
        try fixture.write("- Milk\n", to: Self.copy)
        let report = try await sync.sync(again, during: sync.pass(), under: privacy(hidden: [Self.first])) { [] }.report
        #expect(report.removed == [Self.path] && report.stillPrivate.isEmpty)
    }

    /// What happens to a transcript whose record is damaged, after OpenBean saw it once more
    enum Afterwards: CaseIterable { case edited, moved, missing, turnedOnAgain, turnedOnBefore, recordIsBack }

    @Test(arguments: Afterwards.allCases)
    func `a transcript whose record is damaged stays known`(_ what: Afterwards) async throws {
        let library = fixture.home.appendingPathComponent("library"), text = "[10:15:02] Priya: Hello \(Self.first)\n"
        var destination = try await VaultSync(library: library).connect(fixture.vault, kind: .obsidian, names: NoteNames(), since: .distantPast)
        func run(_ notes: [VaultNote] = [], hidden: Set<UInt32> = [Self.first]) async throws -> Set<String> {
            let sync = VaultSync(library: library)
            return Set(try await sync.sync(destination, during: sync.pass(), under: privacy(hidden: hidden)) { notes }.report.stillPrivate.keys)
        }
        _ = try await run([transcript(), transcript("Other", of: Self.second)], hidden: [])
        let record = VaultSync.states(in: library).appendingPathComponent(destination.id)
            .appendingPathComponent("notes/\(Self.first)%230%2Ftranscript.json"), old = try Data(contentsOf: record)
        try Data("broken".utf8).write(to: record)
        if what == .turnedOnBefore { destination = try await VaultSync(library: library).reconnect(destination, since: .distantPast) }
        else { #expect(try await run() == [Self.path]) }
        try fixture.edit(Self.path) { _ in text }
        var place = Self.path
        switch what {
        case .edited, .turnedOnBefore: break
        case .moved:
            place = Self.copy
            try fixture.move(Self.path, to: place)
        case .missing:
            let aside = fixture.home.appendingPathComponent("Aside.md"), file = fixture.vault.appendingPathComponent(Self.path)
            try FileManager.default.moveItem(at: file, to: aside)
            #expect(try await run().isEmpty)
            place = Self.copy
            try FileManager.default.createDirectory(at: fixture.vault.appendingPathComponent(place).deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: aside, to: fixture.vault.appendingPathComponent(place))
        case .turnedOnAgain: destination = try await VaultSync(library: library).reconnect(destination, since: .distantPast)
        case .recordIsBack: try old.write(to: record)
        }
        for _ in 0..<2 { #expect(try await run() == [place]) }
        // It is only this recording's.
        #expect(try await run(hidden: [Self.second]).contains(place) == false)
        #expect(fixture.read(place) == text)
    }

    enum Unknown: CaseIterable { case damagedRecord, otherMac }

    @Test(arguments: Unknown.allCases)
    func `another transcript with the same words doesn't hide one whose text isn't known`(_ unknown: Unknown) throws {
        func same(_ title: String, _ recording: UInt32) -> VaultNote {
            var note = Fixture.transcript(title, id: "\(recording)#0", text: "[10:15:02] Priya: Hello")
            note.quotes = [VaultQuote(recording: recording, times: [2...5], deletions: 0)]
            return note
        }
        try sync([same("Stadtwerke offer", Self.first), same("Other", Self.second)])
        let record = fixture.state.appendingPathComponent("notes/\(Self.first)%230%2Ftranscript.json")
        #expect(FileManager.default.fileExists(atPath: record.path))
        switch unknown {
        case .damagedRecord: try Data("broken".utf8).write(to: record)
        case .otherMac: try FileManager.default.removeItem(at: record)
        }
        #expect(try sync().stillPrivate.isEmpty)
        #expect(try sync(hidden: [Self.first]).stillPrivate.keys.contains(Self.path))
        // Its place tells without the id too.
        try fixture.edit(Self.path) { $0.components(separatedBy: "---\n").last! }
        #expect(try sync(hidden: [Self.first]).stillPrivate.keys.contains(Self.path))
    }
}
