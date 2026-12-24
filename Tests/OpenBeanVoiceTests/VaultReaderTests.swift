// SPDX-License-Identifier: Apache-2.0

import Foundation
@testable import OpenBeanLibrary
@testable import OpenBeanVoice
import Testing

/// Which notes a run writes, from a made-up library that changes
@MainActor
struct VaultReaderTests {
    private static let monday = VaultLibrary.monday, tuesday = monday.addingTimeInterval(86_400)
    private static let first = UInt32(monday.timeIntervalSince1970), second = UInt32(tuesday.timeIntervalSince1970)

    private let library: VaultLibrary
    private let sync: VaultSync
    private let vault: URL
    private var destination: NoteDestination
    private var boundary: DayBoundary { var c = Calendar(identifier: .gregorian); c.timeZone = library.zone; return DayBoundary(calendar: c) }

    init() async throws {
        library = try VaultLibrary()
        vault = library.vault
        sync = VaultSync(library: library.folder)
        destination = try await sync.connect(vault, kind: .markdown, names: NoteNames(), since: .distantPast)
        library.hiding = { [sync] in
            var backlogs: [String: VaultBacklog] = [:]
            try sync.willHide([$0], in: &backlogs)
        }
    }

    @discardableResult
    private func run(_ backlog: inout VaultBacklog, to picked: NoteDestination? = nil, with writer: VaultSync? = nil,
                     now: Date = Self.tuesday) async throws -> [VaultReport] {
        var destination = picked ?? self.destination
        let sync = writer ?? self.sync
        var coverage = try await readCoverage(of: destination, with: sync)
        backlog.updateCoverage(coverage) { library.recording($0)?.start }
        var reports: [VaultReport] = []
        backlog.begin()
        while let work = backlog.next() {
            let reader = VaultReader(library, coverage: coverage, boundary: boundary, words: VaultWords(), now: now)
            let (outcome, found) = try await reader.write(work, to: destination, with: sync)
            destination = found
            coverage = try await readCoverage(of: destination, with: sync)
            backlog.updateCoverage(coverage) { library.recording($0)?.start }
            backlog.finish(outcome)
            reports.append(outcome.report)
        }
        return reports
    }

    private func readCoverage(of destination: NoteDestination, with sync: VaultSync) async throws -> VaultCoverage {
        VaultCoverage(destination, known: try await sync.quotes(of: destination.id))
    }

    private func write(_ work: VaultBacklog.Work, now: Date = Self.tuesday) async throws -> VaultBacklog.Outcome {
        let coverage = try await readCoverage(of: destination, with: sync)
        let reader = VaultReader(library, coverage: coverage, boundary: boundary, words: VaultWords(), now: now)
        return try await reader.write(work, to: destination, with: sync).outcome
    }

    @discardableResult
    private func run(_ recordings: UInt32..., now: Date = Self.tuesday) async throws -> VaultReport {
        var backlog = VaultBacklog(.init(recordings: Set(recordings)))
        let report = try #require(await run(&backlog, now: now).first)
        #expect(backlog.isEmpty)
        return report
    }

    private static func texts(in folder: URL) -> [String: String] {
        let paths = (try? FileManager.default.subpathsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".md") }) ?? []
        return Dictionary(uniqueKeysWithValues: paths.map { ($0, (try? String(contentsOf: folder.appendingPathComponent($0), encoding: .utf8)) ?? "") })
    }

    /// By path below `OpenBean`
    private var files: [String: String] {
        Self.texts(in: vault.appendingPathComponent("OpenBean"))
    }

    /// The only note whose path starts like this
    private func note(_ start: String) -> String? {
        let found = files.filter { $0.key.hasPrefix(start) }
        return found.count == 1 ? found.first!.value : nil
    }

    @Test func `a recording that can't be read is named while its notes may have to go`() async throws {
        library.record(Self.monday, "Offer")
        library.record(Self.tuesday, "Lunch")
        let file = try #require(library.files[Self.first])
        try await run(Self.first)
        // The user made it private, and the app stopped before it could take the transcript out.
        library.files[Self.first] = .damaged(.unreadable)
        library.files[Self.second] = .damaged(.unreadable)
        let work = VaultBacklog.Work(recordings: [Self.first, Self.second])
        let outcome = try await write(work)
        #expect(outcome.skipped == [Self.first, Self.second])
        // Nothing in the folder repeats the second one.
        #expect(outcome.unchecked == [Self.first])

        library.files[Self.first] = file
        library.label(.private, 0, of: Self.first)
        #expect(try await write(work).unchecked.isEmpty)
        #expect(!Self.texts(in: vault).keys.contains { $0.contains("transcript") })
    }

    @Test(arguments: [true, false]) mutating func `a transcript from another Mac counts, also of a recording from before the user turned it on`(isOld: Bool) async throws {
        library.record(Self.monday, "Offer")
        library.files[Self.first] = .damaged(.unreadable)
        if isOld { destination.since = Self.tuesday }
        let path = vault.appendingPathComponent("OpenBean/Transcripts/Offer (transcript).md")
        try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "---\nopenbean_id: \"\(Self.first)#0/transcript\"\n---\n\n<!-- openbean:transcript -->\nThey said it.\n<!-- /openbean -->\n".write(to: path, atomically: true, encoding: .utf8)
        var work = VaultBacklog.Work(recordings: isOld ? [] : [Self.first])
        work.days = isOld ? ["2026-12-14"] : []
        #expect(try await write(work).unchecked == [Self.first])
        try FileManager.default.removeItem(at: path)
        #expect(try await write(work).unchecked.isEmpty)
    }

    @Test(arguments: [false, true])
    func aClaimThatStopsStillQueuesTheOlderRecording(relaunch: Bool) async throws {
        library.record(Self.monday, "Offer", conversations: 2)
        try await run(Self.first)
        let first = VaultID.transcript(.init(recording: Self.first, uid: 0))
        let second = VaultID.transcript(.init(recording: Self.first, uid: 1))
        let (path, old) = try #require(Self.texts(in: vault).first { NoteDocument($0.value).noteID == first })
        library.label(.private, 0, of: Self.first)
        try await run(Self.first)

        let folder = library.home.appendingPathComponent("Copy")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let picked = try await sync.connect(folder, kind: .markdown, names: NoteNames(), since: Self.tuesday, others: [destination])
        let privacy = VaultPrivacy(try sync.deletedPrivateTimes())
        var backlog = VaultBacklog()
        backlog.open(try await readCoverage(of: picked, with: sync), present: library.recordings.mapValues(\.start), under: privacy)
        try await run(&backlog, to: picked)
        try #require(!backlog.hasWork(about: Self.first))

        let restored = folder.appendingPathComponent(path)
        let edit = old + "\nWords the user saved.\n"
        try FileManager.default.createDirectory(at: restored.deletingLastPathComponent(), withIntermediateDirectories: true)
        try edit.write(to: restored, atomically: true, encoding: .utf8)
        library.record(Self.tuesday, "Lunch")
        backlog.add(.init(recordings: [Self.second]))
        try backlog.save(picked.id, in: library.folder)

        let gate = VaultGate(), canStop = gate.pass()
        let interrupted = VaultSync(library: library.folder) { moment, path in
            if moment == .checked, path.contains("Lunch"), (try? canStop.check()) != nil {
                gate.withdraw()
                try canStop.check()
            }
        }
        backlog.begin()
        let next = backlog.next()
        let work = try #require(next)
        let before = try await readCoverage(of: picked, with: interrupted)
        try #require(!before.covers(recording: Self.first, from: Self.monday))
        let reader = VaultReader(library, coverage: before, boundary: boundary, words: VaultWords())
        await #expect(throws: VaultPass.Withdrawn.self) { try await reader.write(work, to: picked, with: interrupted) }
        let after = try await readCoverage(of: picked, with: interrupted)
        try #require(after.covers(recording: Self.first, from: Self.monday))

        let resumed = relaunch ? VaultSync(library: library.folder) : interrupted
        if relaunch {
            backlog = try #require(VaultBacklog.load(picked.id, in: library.folder))
            backlog.open(try await readCoverage(of: picked, with: resumed), present: library.recordings.mapValues(\.start), under: privacy)
        } else {
            backlog.updateCoverage(after) { library.recording($0)?.start }
        }
        #expect(backlog.hasWork(about: Self.first))
        try await run(&backlog, to: picked, with: resumed)
        #expect(Self.texts(in: folder).values.contains { NoteDocument($0).noteID == second && $0.contains("Offer 2, line 1") })
        #expect(try String(contentsOf: restored, encoding: .utf8) == edit)
        let files = Self.texts(in: folder)
        let idle = try await run(&backlog, to: picked, with: resumed)
        #expect(idle.allSatisfy { $0.written.isEmpty && $0.removed.isEmpty })
        #expect(Self.texts(in: folder) == files)
    }

    private static let unidentified = "<!-- openbean:transcript -->\nThey said it.\n<!-- /openbean -->\n"

    @Test(arguments: [false, true])
    func retriesCheckVoiceTypingInAnUnreadTranscriptFromAnotherMac(isDictation: Bool) async throws {
        library.record(Self.monday, "Offer")
        let path = "OpenBean/Other Mac.md", file = vault.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try ("---\nopenbean_id: \"\(Self.first)#0/transcript\"\n---\n\n" + Self.unidentified)
            .write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
        library.transcribe(Self.first, library.transcripts[Self.first]!.spoken, dictated: [0, 1, 2])
        if isDictation { library.recordings[Self.first] = nil }
        var backlog = VaultBacklog(.init(recordings: [Self.first]))
        let first = try await run(&backlog)
        #expect(first.first?.failed[path] != nil)
        try backlog.save(destination.id, in: library.folder)
        backlog = try #require(VaultBacklog.load(destination.id, in: library.folder))
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        let retry = try await run(&backlog)
        #expect(retry.first?.stillPrivate[path] == ["\(Self.first)#0/transcript"])
        #expect(backlog.stillPrivate[path] == ["\(Self.first)#0/transcript"])
        #expect(backlog.isEmpty)
    }

    @Test func aDeletedRecordingWithPrivateTimesDoesNotStayInTheBacklog() async throws {
        library.record(Self.monday, "Offer")
        try await run(Self.first)
        library.label(.private, 0, of: Self.first)
        try library.delete(Self.first, isOnRecorder: true)
        try #require(library.files[Self.first] != nil)
        #expect(library.transcripts[Self.first] == nil)

        var backlog = VaultBacklog(.init(recordings: [Self.first]))
        let reports = try await run(&backlog)
        #expect(reports.first?.removed.count == 1)
        #expect(backlog.isEmpty)
    }

    @Test(arguments: [false, true]) func `a transcript without properties from another Mac counts for a private recording that never had one here`(isDeleted: Bool) async throws {
        library.record(Self.monday, "Offer")
        library.record(Self.tuesday, "Lunch")
        library.label(.private, 0, of: Self.first)
        try await run(Self.first, Self.second)
        let path = vault.appendingPathComponent("OpenBean/From my other Mac.md")
        try Self.unidentified.write(to: path, atomically: true, encoding: .utf8)
        if isDeleted { try library.delete(Self.first) }
        let paths = try await Array(run(Self.second).stillPrivate)
        #expect(paths.map(\.key) == ["OpenBean/From my other Mac.md"])
        #expect(paths.first?.value.compactMap(VaultID.recording) == [Self.first])
        guard !isDeleted else { return }
        library.label(.personal, 0, of: Self.first)
        #expect(try await run(Self.first).stillPrivate.isEmpty)
    }

    @Test(arguments: ["---\nopenbean_id: \"day:2026-12-14\"\n---\n", ""], [false, true])
    func `a diary from another Mac counts for every private recording`(properties: String, isDeleted: Bool) async throws {
        library.record(Self.monday, "Offer")
        library.record(Self.tuesday, "Lunch")
        library.label(.private, 0, of: Self.first)
        try await run(Self.first, Self.second)
        let path = vault.appendingPathComponent("OpenBean/From my other Mac.md")
        try (properties + "<!-- openbean:marks -->\n- 10:15 They said it.\n<!-- /openbean -->\n").write(to: path, atomically: true, encoding: .utf8)
        if isDeleted { try library.delete(Self.first) }
        var backlog = VaultBacklog(.init(recordings: [Self.second]))
        try await run(&backlog)
        #expect(Array(backlog.edited.keys) == ["OpenBean/From my other Mac.md"] && backlog.stillPrivate.isEmpty)
        guard !isDeleted, properties.isEmpty else { return }

        // Nobody can tell while the recording can't be read.
        let file = try #require(library.files[Self.first])
        library.files[Self.first] = .damaged(.unreadable)
        backlog.add(.init(recordings: [Self.second]))
        try await run(&backlog)
        #expect(backlog.edited.count == 1 && !backlog.isEmpty)
        library.files[Self.first] = file
        library.label(.personal, 0, of: Self.first)
        try await run(&backlog)
        #expect(backlog.edited.isEmpty && backlog.isEmpty)
    }

    @Test(arguments: [false, true]) func `a diary from another Mac counts for a recording with voice typing until a run looks at it again`(isDeleted: Bool) async throws {
        library.record(Self.monday, "Offer")
        library.record(Self.tuesday, "Lunch")
        let path = vault.appendingPathComponent("OpenBean/From my other Mac.md")
        try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "<!-- openbean:marks -->\n- 10:15 They said it.\n<!-- /openbean -->\n".write(to: path, atomically: true, encoding: .utf8)
        var backlog = VaultBacklog(.init(recordings: [Self.first, Self.second]))
        try await run(&backlog)
        #expect(backlog.edited.isEmpty)
        library.transcripts[Self.first]!.dictated = [1]
        if isDeleted { try library.delete(Self.first) }
        backlog.add(.init(recordings: [Self.first]))
        try await run(&backlog)
        #expect(Array(backlog.edited.keys) == ["OpenBean/From my other Mac.md"])
        // This run knows nothing of the voice typing.
        backlog.add(.init(recordings: [Self.second]))
        try await run(&backlog)
        #expect(Array(backlog.edited.keys) == ["OpenBean/From my other Mac.md"] && backlog.isEmpty)
        if isDeleted {
            try FileManager.default.removeItem(at: path)
        } else {
            library.transcripts[Self.first]!.dictated = []
        }
        backlog.add(.init(recordings: [Self.first]))
        try await run(&backlog)
        #expect(backlog.edited.isEmpty)
    }

    /// The other Mac gave it another title, so its name says nothing.
    @Test(arguments: [
        "From my other Mac\n",
        // Words that look like speech
        "<!-- openbean:summary -->\n> We start at 10:15\n<!-- /openbean -->\n", "<!-- openbean:summary -->\nWe start at [10:15]\n<!-- /openbean -->\n",
        // A private conversation's note says so in the language of the Mac that wrote it.
        "<!-- openbean:transcript -->\n## Transkript\n\nDieses Gespräch ist privat [siehe Einstellungen].\n<!-- /openbean -->\n",
    ]) mutating func `a folder from another Mac gets no second note of the same conversation`(body: String) async throws {
        library.record(Self.monday, "Offer")
        let isPrivate = body.contains("privat")
        if isPrivate { library.label(.private, 0, of: Self.first) }
        let other = library.home.appendingPathComponent("Other"), folder = other.appendingPathComponent("OpenBean/Work")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let text = "---\nopenbean_id: \"\(Self.first)#0\"\n---\n\(body)"
        try text.write(to: folder.appendingPathComponent("Lunch.md"), atomically: true, encoding: .utf8)
        destination = try await sync.connect(other, kind: .markdown, names: NoteNames(), since: .distantPast, others: [destination])
        let report = try await run(Self.first)
        let own = Self.texts(in: other).filter { $0.value.contains("openbean_id: \"\(Self.first)#0\"") }
        #expect(own == ["OpenBean/Work/Lunch.md": text] && report.stillPrivate.isEmpty)
        #expect(Self.texts(in: other).keys.contains { $0.contains("Transcripts/") } == !isPrivate)
    }

    /// OpenBean remembers what was at a place before. That says nothing about the note that is there now.
    @Test(arguments: ["transcript", "note"], [false, true])
    func `a note from another Mac in the place of a copy gets no second one`(copied: String, looksLikeSpeech: Bool) async throws {
        library.record(Self.monday, "Offer")
        library.record(Self.tuesday, "Lunch")
        try await run(Self.first)
        let id = copied == "note" ? "\(Self.first)#0" : VaultID.transcript(.init(recording: Self.first, uid: 0))
        let copy = try #require(Self.texts(in: vault).values.first { NoteDocument($0).noteID == id })
        let path = "OpenBean/Theirs.md", file = vault.appendingPathComponent(path)
        try copy.write(to: file, atomically: true, encoding: .utf8)
        try await run(Self.first)
        let text = "---\nopenbean_id: \"\(Self.second)#0\"\n---\n" + (looksLikeSpeech ? "<!-- openbean:summary -->\nWe start at [10:15]\n<!-- /openbean -->\n" : "Theirs\n")
        try text.write(to: file, atomically: true, encoding: .utf8)
        let again = try await sync.connect(vault, kind: .markdown, names: NoteNames(), since: .distantPast)
        #expect(again.id == destination.id)
        try await run(Self.second)
        #expect(Self.texts(in: vault).filter { NoteDocument($0.value).noteID == "\(Self.second)#0" } == [path: text])
    }

    /// The user can copy a part of a note with only one of its markers.
    @Test(arguments: [
        ("<!-- openbean:transcript -->\n[10:15:02] Priya: Hello\n", true), ("[10:15:02] Priya: Hello\n<!-- /openbean -->\n", true),
        ("# My note\n\n[10:15:02] Priya: Hello\n<!-- /openbean -->\n\nMine\n", true),
        ("<!-- openbean:marks -->\n- **10:15** · [[Offer]]\n  > Hello\n", true), ("- **10:15** · [[Offer]]\n  > Hello\n<!-- /openbean -->\n", true),
        ("<!-- openbean:summary -->\nWe start at [10:15](https://example.com)\n", false), ("<!-- openbean:my_todos -->\n- [ ] **Now** · call\n", false), ("[10:15:02] Mine: no marker\n", false),
    ]) func `a part of a transcript or a diary without its other marker counts too`(text: String, counts: Bool) async throws {
        library.record(Self.monday, "Offer")
        library.record(Self.tuesday, "Lunch")
        library.label(.private, 0, of: Self.first)
        try await run(Self.first, Self.second)
        try text.write(to: vault.appendingPathComponent("OpenBean/Excerpt.md"), atomically: true, encoding: .utf8)
        var backlog = VaultBacklog(.init(recordings: [Self.second]))
        try await run(&backlog)
        #expect((backlog.stillPrivate["OpenBean/Excerpt.md"] != nil || backlog.edited["OpenBean/Excerpt.md"] != nil) == counts)
    }

    /// The rest of the file is what OpenBean wrote, or its id tells which note it is. Neither says anything about the part.
    @Test(arguments: ["copy", "note", "transcript", "diary"], ["<!-- openbean:transcript -->\n[10:15:02] Priya: Hello\n", "<!-- openbean:marks -->\n- **10:15** · [[Offer]]\n  > Hello\n"])
    func `a part of a private conversation counts in every note`(host: String, part: String) async throws {
        /// OpenBean remembers what a place can hold, so each text gets a folder of its own.
        func warnings(_ edit: (String) throws -> String) async throws -> [String] { try await Self().warnings(host, edit) }
        let close = "<!-- /openbean -->\n", lines = part.drop { $0 != "\n" }.dropFirst()
        #expect(try await warnings { $0 + "\nMine\n" }.isEmpty)
        #expect(try await !warnings { $0 + "\n" + part }.isEmpty)
        #expect(try await !warnings { $0 + "\n" + part + close }.isEmpty)
        // Pasted into a section, its closing marker ends that one.
        for end in ["", "\nMine\n"] {
            for place in ["first", "last"] {
                #expect(try await !warnings { body in
                    let ends = body.ranges(of: close).map(\.lowerBound), at = try #require(place == "first" ? ends.first : ends.last)
                    return body[..<at] + lines + close + end + body[at...]
                }.isEmpty)
            }
        }
    }

    /// The user can also copy a moment's quote alone, together with the marker above it or the end of its section and the start of the next.
    /// All markers pair up then.
    @Test(arguments: ["copy", "note", "transcript", "unknown transcript", "diary"], ["", "| a |", "See:"])
    func `a quote of a private conversation counts in every note`(host: String, before: String) async throws {
        let close = "<!-- /openbean -->\n", quote = before + "> Hello\n"
        func warnings(_ part: String) async throws -> [String] {
            try await Self().warnings(host) { body in
                let at = try #require(body.range(of: close)?.lowerBound)
                return body[..<at] + part + body[at...]
            }
        }
        #expect(try await !warnings(quote + close + "\n<!-- openbean:decisions -->\n").isEmpty)
        #expect(try await !warnings(quote + close).isEmpty)
        // Without an id, a changed text can be any transcript.
        if host != "copy" { #expect(try await warnings("Hello\n").isEmpty) }
    }

    /// Its text doesn't have to look as OpenBean writes it, and all markers can pair up although it went into the note's own section.
    @Test(arguments: ["copy", "transcript"], ["links", "summary", "marks", nil])
    func `the end of a private transcript within a public one counts`(host: String, next: String?) async throws {
        let close = "<!-- /openbean -->\n"
        #expect(try await Self().warnings(host) { body in
            let at = try #require(body.ranges(of: close).last?.lowerBound)
            return body[..<at] + "[10:15:02] Priya: Hello\n" + close + (next.map { "<!-- openbean:\($0) -->\n" } ?? "My notes ") + body[at...]
        }.contains(where: VaultID.isTranscript))
    }

    @Test(arguments: [("---\ntags: []\n---\n>Hello\n<!-- /openbean -->\n", true), ("> Mine<br>and\n", false), ("<b>Hello</b>\n<!--\nMine\n-->\n<!-- /openbean -->\n", false)])
    func `a quote needs no space after its sign`(text: String, counts: Bool) {
        #expect(NoteDocument(text).speech(besides: nil, written: [[]], inConversation: false) { _ in nil } == (counts ? [.diary] : []))
    }

    /// What a file is said to repeat of the private conversation after the user's edit
    private func warnings(_ host: String, _ edit: (String) throws -> String) async throws -> [String] {
        library.record(Self.monday, "Offer")
        library.record(Self.tuesday, "Lunch")
        library.addDay("2026-12-15", [ConversationRef(recording: Self.second, uid: 0)])
        library.label(.private, 0, of: Self.first)
        var work = VaultBacklog.Work(recordings: [Self.first, Self.second])
        work.days = ["2026-12-15"]
        var backlog = VaultBacklog(work)
        let now = Self.tuesday.addingTimeInterval(2 * 86_400)
        try await run(&backlog, now: now)
        let id = ["note": "\(Self.second)#0", "diary": VaultID.day("2026-12-15")][host] ?? VaultID.transcript(.init(recording: Self.second, uid: 0))
        let (own, text) = try #require(Self.texts(in: vault).first { NoteDocument($0.value).noteID == id })
        // Another Mac can have cut the recording in another way.
        let isCopy = host == "copy", isUnknown = host == "unknown transcript", path = isCopy || isUnknown ? "OpenBean/Transcripts/Copy.md" : own
        let body = isCopy ? String(text[text.range(of: "\n---\n")!.upperBound...])
            : isUnknown ? text.replacing(id, with: VaultID.transcript(.init(recording: Self.second, uid: 7))) : text
        try edit(body).write(to: vault.appendingPathComponent(path), atomically: true, encoding: .utf8)
        backlog.add(work)
        try await run(&backlog, now: now)
        func found() -> Set<String> {
            (backlog.stillPrivate[path] ?? []).union(backlog.edited[path] ?? []).filter { VaultID.recording(of: $0) == Self.first || VaultID.recordingInSomeDiary($0) == Self.first }
        }
        let ids = found()
        // OpenBean remembers the file from then on, and still says the same.
        for _ in 0..<2 {
            backlog.add(work)
            try await run(&backlog, now: now)
            #expect(found() == ids)
        }
        return Array(ids)
    }

    /// A diary has marked moments only on some days.
    @Test func `the marked moments of another day count in a diary without any`() async throws {
        library.record(Self.monday, "Offer")
        library.record(Self.tuesday, "Lunch")
        library.addDay("2026-12-15", [ConversationRef(recording: Self.second, uid: 0)])
        library.label(.private, 0, of: Self.first)
        var work = VaultBacklog.Work(recordings: [Self.second])
        work.days = ["2026-12-15"]
        var backlog = VaultBacklog(work)
        let now = Self.tuesday.addingTimeInterval(2 * 86_400), path = "OpenBean/Diary/2026-12-15.md"
        try await run(&backlog, now: now)
        for (part, counts) in [("Mine\n", false), ("<!-- openbean:marks -->\n- **10:15** · [[Offer]]\n  > Hello\n<!-- /openbean -->\n", true)] {
            let file = vault.appendingPathComponent(path), text = try String(contentsOf: file, encoding: .utf8)
            try (text + "\n" + part).write(to: file, atomically: true, encoding: .utf8)
            backlog.add(work)
            try await run(&backlog, now: now)
            #expect(backlog.edited[path]?.contains { VaultID.recordingInSomeDiary($0) == Self.first } == counts)
        }
    }

    /// The end of a transcript can come with the opening marker of a diary's section, so all markers pair up.
    @Test(arguments: [false, true]) func `the end of a private transcript counts in a diary with and without marked moments`(hasMoments: Bool) async throws {
        library.record(Self.monday, "Offer")
        library.record(Self.tuesday, "Lunch")
        let ref = ConversationRef(recording: Self.second, uid: 0)
        library.addDay("2026-12-15", [ref], marks: hasMoments ? [DiaryMark(ref: ref, at: 1, wall: Self.tuesday, quote: ["Lunch 1, line 1"])] : [])
        library.label(.private, 0, of: Self.first)
        var work = VaultBacklog.Work(recordings: [Self.first, Self.second])
        work.days = ["2026-12-15"]
        var backlog = VaultBacklog(work)
        let now = Self.tuesday.addingTimeInterval(2 * 86_400), path = "OpenBean/Diary/2026-12-15.md"
        try await run(&backlog, now: now)
        let file = vault.appendingPathComponent(path), text = try String(contentsOf: file, encoding: .utf8)
        #expect(text.contains("openbean:marks") == hasMoments)
        let at = try #require(text.ranges(of: "<!-- /openbean -->").last?.lowerBound)
        try (text[..<at] + "[10:15:02] Priya: Hello\n<!-- /openbean -->\n<!-- openbean:marks -->\n" + text[at...]).write(to: file, atomically: true, encoding: .utf8)
        backlog.add(work)
        try await run(&backlog, now: now)
        let ids = (backlog.stillPrivate[path] ?? []).union(backlog.edited[path] ?? [])
        #expect(ids.contains { VaultID.isTranscript($0) && VaultID.recording(of: $0) == Self.first })
    }

    /// OpenBean doesn't know which sections the other Mac wrote. The end of the transcript came with the next opening marker.
    @Test(arguments: [false, true]) func `the end of a private transcript counts in another Mac's diary`(hasSpeech: Bool) async throws {
        library.record(Self.monday, "Offer")
        library.record(Self.tuesday, "Lunch")
        library.label(.private, 0, of: Self.first)
        try await run(Self.first, Self.second)
        let path = "OpenBean/From my other Mac.md"
        try """
        ---
        openbean_id: "day:2026-12-14"
        ---
        <!-- openbean:overview -->
        A day.
        \(hasSpeech ? "[10:15:02] Priya: Hello" : "Priya called at 10:15.")
        <!-- /openbean -->
        <!-- openbean:marks -->
        - **10:15** · [[Offer]]
        <!-- /openbean -->

        """.write(to: vault.appendingPathComponent(path), atomically: true, encoding: .utf8)
        var backlog = VaultBacklog(.init(recordings: [Self.second]))
        try await run(&backlog)
        #expect(backlog.stillPrivate[path]?.contains { VaultID.isTranscript($0) && VaultID.recording(of: $0) == Self.first } ?? false == hasSpeech)
    }

    /// Its own notes give no reason to look at it, and the conversation's note has no speech of the transcript.
    @Test func `an unidentified transcript in the place of a private conversation's note gets a warning`() async throws {
        library.record(Self.monday, "Offer")
        library.record(Self.tuesday, "Lunch")
        library.label(.private, 0, of: Self.first)
        try await run(Self.first, Self.second)
        let name = try #require(files.first { $0.value.contains("\(Self.first)#0") }?.key), path = "OpenBean/" + name
        try Self.unidentified.write(to: vault.appendingPathComponent(path), atomically: true, encoding: .utf8)
        #expect(try await run(Self.second).stillPrivate[path]?.compactMap(VaultID.recording) == [Self.first])
    }

    /// The library can become readable in the middle of a run.
    @Test func `a recording that couldn't be read at the start of a run is looked at again`() async throws {
        library.record(Self.monday, "Offer")
        library.record(Self.tuesday, "Lunch")
        library.label(.private, 0, of: Self.first)
        try await run(Self.second)
        try Self.unidentified.write(to: vault.appendingPathComponent("OpenBean/From my other Mac.md"), atomically: true, encoding: .utf8)
        library.unreadableOnce = [Self.first]
        var backlog = VaultBacklog(.init(recordings: [Self.second]))
        backlog.begin()
        let first = try await write(#require(backlog.next()))
        backlog.finish(first)
        #expect(first.unchecked == [Self.first] && !backlog.isEmpty)
        backlog.begin()
        let second = try await write(#require(backlog.next()))
        backlog.finish(second)
        #expect(second.report.stillPrivate.count == 1 && second.unchecked.isEmpty && backlog.isEmpty)
    }

    @Test func `a warning about a recording that can't be read stays until it can`() async throws {
        library.record(Self.monday, "Offer")
        library.record(Self.tuesday, "Lunch")
        let file = try #require(library.files[Self.first])
        library.files[Self.first] = .damaged(.unreadable)
        let path = vault.appendingPathComponent("OpenBean/From my other Mac.md")
        try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Self.unidentified.write(to: path, atomically: true, encoding: .utf8)
        var backlog = VaultBacklog(.init(recordings: [Self.second]))
        for _ in 0..<2 {
            backlog.begin()
            let outcome = try await write(#require(backlog.next()))
            backlog.finish(outcome)
            #expect(outcome.unchecked == [Self.first] && !backlog.isEmpty)
        }
        library.files[Self.first] = file
        backlog.begin()
        let outcome = try await write(#require(backlog.next()))
        backlog.finish(outcome)
        #expect(outcome.unchecked.isEmpty && backlog.isEmpty)
    }

    @Test func `a transcript that the user deleted needs no warning while its recording can't be read`() async throws {
        library.record(Self.monday, "Offer")
        try await run(Self.first)
        library.files[Self.first] = .damaged(.unreadable)
        let name = try #require(files.keys.first { $0.hasPrefix("Transcripts/") }), root = vault.appendingPathComponent("OpenBean")
        // A copy counts as the transcript does.
        try FileManager.default.copyItem(at: root.appendingPathComponent(name), to: root.appendingPathComponent("Copy.md"))
        try FileManager.default.removeItem(at: root.appendingPathComponent(name))
        let work = VaultBacklog.Work(recordings: [Self.first])
        #expect(try await write(work).unchecked == [Self.first])
        try FileManager.default.removeItem(at: root.appendingPathComponent("Copy.md"))
        #expect(try await write(work).unchecked.isEmpty)
        #expect(try await write(work).unchecked.isEmpty)
    }

    @Test mutating func `only recordings from after the user turned it on get notes`() async throws {
        library.record(Self.monday, "Before")
        library.record(Self.tuesday, "After")
        try library.say("Water the plants", in: Self.first, at: Self.monday)
        try library.say("Call the plumber", in: Self.second, at: Self.tuesday)
        library.addDay("2026-12-14", [ConversationRef(recording: Self.first, uid: 0)])
        destination.since = Self.tuesday
        var backlog = VaultBacklog(.init(recordings: [Self.first, Self.second], days: ["2026-12-14"]))
        try await run(&backlog)
        #expect(Set(files.keys) == ["Personal/2026-12-15 1000 After.md", "Transcripts/2026-12-15 1000 After (transcript).md", "Open to-dos.md"])
        #expect(files["Open to-dos.md"]?.contains("Call the plumber") == true && files["Open to-dos.md"]?.contains("Water the plants") == false)

        // Turned off and on again. The notes there already stay up to date, although the recording is older now.
        destination.since = .distantFuture
        library.record(Self.tuesday, "After all")
        #expect(try await run(Self.second).written.isEmpty == false)
        #expect(files["Personal/2026-12-15 1000 After all.md"] != nil)
    }

    @Test func `a second run from the same library changes nothing`() async throws {
        library.record(Self.monday, "Monday", conversations: 2)
        library.record(Self.tuesday, "Tuesday")
        try library.say("Send the offer", due: "2026-12-18", in: Self.first, at: Self.monday)
        try library.say("Send the offer", in: Self.second, at: Self.tuesday)
        library.addDay("2026-12-14", [ConversationRef(recording: Self.first, uid: 0), ConversationRef(recording: Self.first, uid: 1)])
        library.addDay("2026-12-15", [ConversationRef(recording: Self.second, uid: 0)])
        #expect(try await run(Self.first, Self.second).written.count == 9)
        #expect(try await run(Self.first, Self.second) == VaultReport())
    }

    @Test func `voice typing never reaches a transcript`() async throws {
        library.record(Self.monday, "Monday")
        // The cut is older than the log, so it still counts the second line as part of the conversation.
        library.transcripts[Self.first]!.dictated = [1]
        try await run(Self.first)
        let transcript = try #require(files["Transcripts/2026-12-14 1000 Monday (transcript).md"])
        #expect(transcript.contains("line 1") && !transcript.contains("line 2") && transcript.contains("line 3"))
    }

    @Test(arguments: [false, true])
    func `voice typing inside another line never reaches a note`(isNotedLater: Bool) async throws {
        let id = Self.first, ref = ConversationRef(recording: id, uid: 0)
        let lines = [(0.0, 20.0, "Water the plants"), (5, 6, "My typing"), (21, 22, "Call the plumber")].map { ConversationFile.Line(start: $0.0, end: $0.1, text: $0.2) }
        library.recordings[id] = VaultRecording(start: Self.monday, title: "Monday")
        library.transcribe(id, lines, dictated: isNotedLater ? [] : [1])
        library.addDay("2026-12-14", [ref], marks: [DiaryMark(ref: ref, at: 1, wall: Self.monday, quote: [])])
        if isNotedLater {
            try await run(id)
            #expect(files.values.filter { $0.contains("My typing") }.count == 2)
            library.transcripts[id]!.dictated = [1]
        }
        try await run(id)
        #expect(files.filter { $0.value.contains("My typing") }.keys.sorted() == [])
        #expect(files.values.filter { $0.contains("Water the plants") }.count == 2 && files.values.contains { $0.contains("Call the plumber") })
        // The line around it doesn't count against the notes that were just written.
        #expect(try await run(id) == VaultReport())
    }

    @Test func `a recording whose voice typing is unknown waits`() async throws {
        library.record(Self.monday, "Monday")
        let transcript = library.transcripts.removeValue(forKey: Self.first)
        var backlog = VaultBacklog(.init(recordings: [Self.first]))
        try await run(&backlog)
        #expect(files.keys.sorted() == ["Open to-dos.md"])
        #expect(!backlog.isEmpty)
        library.transcripts[Self.first] = transcript
        try await run(&backlog)
        #expect(files.count == 3 && backlog.isEmpty)
    }

    @Test func `a transcript that isn't cut yet stays as it was`() async throws {
        library.record(Self.monday, "Monday")
        try await run(Self.first)
        library.transcripts[Self.first]!.spoken[0].text = "Something else"
        library.transcripts[Self.first]!.shown[0] = "Something else"
        #expect(try await run(Self.first) == VaultReport())
    }

    /// The app cleans filler words out of the shown text.
    @Test func `a new transcript without words empties the note of the old one`() async throws {
        library.record(Self.monday, "Monday")
        library.record(Self.tuesday, "Tuesday")
        library.transcripts[Self.second]!.marks = [5]
        let lines = library.transcripts[Self.first]!.spoken, name = "Transcripts/2026-12-14 1000 Monday (transcript).md"
        func hum(_ id: UInt32) { library.transcripts[id]!.shown = library.transcripts[id]!.shown.map { _ in "" } }
        hum(Self.second)
        try await run(Self.first, Self.second)
        #expect(files[name]?.contains("line 1") == true)
        // A conversation without words gets no transcript note.
        #expect(files.keys.filter { $0.hasPrefix("Transcripts/") } == [name])
        library.transcribe(Self.first, lines.map { .init(start: $0.start, end: $0.end, text: "Hmm") })
        hum(Self.first)
        library.transcripts[Self.first]!.marks = [5]
        try await run(Self.first)
        #expect(files.filter { $0.value.contains("line 1") || $0.value.contains("⚑") }.keys.sorted() == [])
        #expect(try await run(Self.first) == VaultReport())
        // It is still a transcript, so it goes once the conversation is private.
        library.label(.private, 0, of: Self.first)
        try await run(Self.first)
        #expect(files[name] == nil)
        library.label(.personal, 0, of: Self.first)
        try await run(Self.first)
        #expect(files[name] == nil)
        library.transcribe(Self.first, lines)
        try await run(Self.first)
        #expect(files[name]?.contains("line 1") == true)
    }

    /// The record of a removed transcript has the words of a copy, or of the original that the user takes out of a backup.
    @Test(arguments: ["Copy.md", "Transcripts/2026-12-14 1000 Monday (transcript).md"])
    func `an empty transcript is written only over the original`(returned: String) async throws {
        library.record(Self.monday, "Monday")
        try await run(Self.first)
        let name = "Transcripts/2026-12-14 1000 Monday (transcript).md", text = try #require(files[name])
        library.label(.private, 0, of: Self.first)
        try await run(Self.first)
        #expect(files[name] == nil)
        library.transcribe(Self.first, library.transcripts[Self.first]!.spoken.map { .init(start: $0.start, end: $0.end, text: "Hmm") })
        library.transcripts[Self.first]!.shown = ["", "", ""]
        try Data(text.utf8).write(to: vault.appendingPathComponent("OpenBean/" + returned))
        library.label(.personal, 0, of: Self.first)
        for _ in 0..<2 {
            try await run(Self.first)
            #expect(files.keys.filter { $0.contains("transcript") || $0 == returned } == [returned])
            #expect(files[returned]?.contains("line 1") == (returned == "Copy.md"))
        }
    }

    /// The user takes the transcript out of a backup into another folder. It is still the note, so it gets the present words
    /// and goes back to its place.
    @Test func `a removed transcript that returns to another folder is the note again`() async throws {
        library.record(Self.monday, "Monday")
        try await run(Self.first)
        let name = "2026-12-14 1000 Monday (transcript).md", text = try #require(files["Transcripts/" + name])
        library.label(.private, 0, of: Self.first)
        try await run(Self.first)
        let lines = library.transcripts[Self.first]!.spoken
        library.transcribe(Self.first, lines.map { .init(start: $0.start, end: $0.end, text: "Hmm") })
        library.transcripts[Self.first]!.shown = ["", "", ""]
        try Data(text.utf8).write(to: vault.appendingPathComponent("OpenBean/Personal/" + name))
        library.label(.personal, 0, of: Self.first)
        try await run(Self.first)
        #expect(files.filter { $0.key.contains("transcript") }.map { $0.value.contains("line 1") } == [false])
        library.transcribe(Self.first, lines)
        try await run(Self.first)
        #expect(files["Transcripts/" + name]?.contains("line 1") == true)
        #expect(files.keys.filter { $0.contains("transcript") } == ["Transcripts/" + name])
    }

    @Test func `a to-do changes in every note that lists it`() async throws {
        library.record(Self.monday, "Monday")
        library.record(Self.tuesday, "Tuesday")
        try library.say("Send the offer", in: Self.first, at: Self.monday)
        try await run(Self.first)
        try library.say("Send the offer", due: "2026-12-18", in: Self.second, at: Self.tuesday)
        try await run(Self.second)
        #expect(files["Personal/2026-12-14 1000 Monday.md"]?.contains("2026-12-18") == true)
        #expect(files["Personal/2026-12-15 1000 Tuesday.md"]?.contains("mentioned again") == true)

        let id = try #require(library.todos.todos.keys.first)
        try library.todos.setStatus(id, .done, at: Self.tuesday, by: "mac")
        try await run(Self.first, Self.second)
        #expect(files["Open to-dos.md"]?.contains("- [x] Send the offer") == true)
        #expect(files["Personal/2026-12-14 1000 Monday.md"]?.contains("- [x] Send the offer") == true)
        try await run(Self.second, now: Self.tuesday.addingTimeInterval(86_400))
        #expect(files["Open to-dos.md"]?.contains("Send the offer") == false)
        #expect(files["Personal/2026-12-15 1000 Tuesday.md"]?.contains("- [x] Send the offer") == true)
    }

    @Test func `a diary that is written alone keeps the links to where its to-dos began`() async throws {
        library.record(Self.monday, "Monday")
        library.record(Self.tuesday, "Tuesday")
        for (id, at) in [(Self.first, Self.monday), (Self.second, Self.tuesday)] { try library.say("Send the offer", in: id, at: at) }
        library.addDay("2026-12-15", [ConversationRef(recording: Self.second, uid: 0)])
        try library.todos.setStatus(#require(library.todos.todos.keys.first), .done, at: Self.tuesday, by: "mac")
        try await run(Self.first, Self.second)
        let before = files, later = Self.tuesday.addingTimeInterval(86_400)
        #expect(before["Diary/2026-12-15.md"]?.contains("2026-12-14%201000%20Monday") == true)
        var backlog = VaultBacklog(.init(days: ["2026-12-15"]))
        try await run(&backlog, now: later)
        #expect(files["Diary/2026-12-15.md"] == before["Diary/2026-12-15.md"])
        #expect(files["Personal/2026-12-15 1000 Tuesday.md"] == before["Personal/2026-12-15 1000 Tuesday.md"])
    }

    /// The to-do is about the second recording then, although nobody touched it.
    @Test func `a to-do that loses its first conversation is new in the next one`() async throws {
        library.record(Self.monday, "Monday")
        library.record(Self.tuesday, "Tuesday")
        for (id, at) in [(Self.first, Self.monday), (Self.second, Self.tuesday)] { try library.say("Send the offer", in: id, at: at) }
        try await run(Self.first, Self.second)
        #expect(files["Personal/2026-12-15 1000 Tuesday.md"]?.contains("mentioned again") == true)
        nonisolated(unsafe) var changes: Set<UInt32> = []
        library.todos.willChange = { changes.formUnion($0) }
        try library.todos.willDelete(Self.first)
        // The app can quit before the deletion is done, so the work is known already.
        let work = changes
        #expect(work == [Self.first, Self.second])
        try library.delete(Self.first)
        try library.todos.forget(Self.first)
        var backlog = VaultBacklog(.init(recordings: work))
        try await run(&backlog)
        let note = try #require(files["Personal/2026-12-15 1000 Tuesday.md"])
        #expect(note.contains("Send the offer") && !note.contains("mentioned again"), "\(note)")
    }

    @Test func `nothing is forgotten while the folder is away`() async throws {
        library.record(Self.monday, "Monday")
        let away = library.home.appendingPathComponent("Away"), state = library.folder
        try FileManager.default.moveItem(at: vault, to: away)
        try FileManager.default.removeItem(at: away)
        var backlog = VaultBacklog(.init(recordings: [Self.first]))
        await #expect(throws: VaultProblem.missing) { try await run(&backlog) }
        #expect(!FileManager.default.fileExists(atPath: vault.path))
        // The app quits and starts again.
        try backlog.save(destination.id, in: state)
        var later = try #require(VaultBacklog.load(destination.id, in: state))
        #expect(!later.isEmpty)
        try FileManager.default.createDirectory(at: vault, withIntermediateDirectories: true)
        try await run(&later)
        #expect(files.count == 3 && later.isEmpty)
    }

    @Test func `a quote goes with its recording`() async throws {
        library.record(Self.monday, "Monday")
        library.record(Self.monday.addingTimeInterval(7200), "Later")
        let later = UInt32(Self.monday.addingTimeInterval(7200).timeIntervalSince1970), ref = ConversationRef(recording: later, uid: 0)
        library.addDay("2026-12-14", [ConversationRef(recording: Self.first, uid: 0), ref],
                       marks: [DiaryMark(ref: ref, at: 1, wall: Self.monday, quote: ["Later 1, line 1"])])
        try await run(Self.first, later)
        #expect(files["Diary/2026-12-14.md"]?.contains("> Later 1, line 1") == true)
        try library.delete(later)
        try await run(later)
        #expect(files["Diary/2026-12-14.md"]?.contains("Later 1, line 1") == false)
        // The note of the deleted recording stays, without its link to the app.
        #expect(files["Personal/2026-12-14 1200 Later.md"]?.contains("openbean://") == false)
    }

    /// Heart mode is off, so nobody writes the day again.
    @Test(arguments: [false, true]) func `a day has no link to a deleted recording`(hasSummary: Bool) async throws {
        library.record(Self.monday, "Monday")
        library.record(Self.monday.addingTimeInterval(7200), "Later")
        let later = UInt32(Self.monday.addingTimeInterval(7200).timeIntervalSince1970), ref = ConversationRef(recording: later, uid: 0)
        library.addDay("2026-12-14", [ConversationRef(recording: Self.first, uid: 0), ref],
                       marks: [DiaryMark(ref: ref, at: 1, wall: Self.monday, quote: ["Later 1, line 1"])])
        if !hasSummary { library.days["2026-12-14"]?.conversations[1].summary = nil }
        library.days["2026-12-14"]?.diary?.highlights = [.init(text: "A walk.", refs: [ref])]
        try await run(Self.first, later)
        try FileManager.default.removeItem(at: vault.appendingPathComponent("OpenBean/Personal/2026-12-14 1200 Later.md"))
        try library.delete(later)
        var backlog = VaultBacklog(.init(recordings: [later], days: ["2026-12-14"]))
        try await run(&backlog)
        let day = try #require(files["Diary/2026-12-14.md"])
        #expect(!day.contains("openbean://"), "\(day)")
        #expect(day.contains("- A walk. (12:00)\n") && day.contains("** · Said\n") && day.contains("[Open note](../Personal/2026-12-14%201000%20Monday.md)"), "\(day)")
        #expect(day.contains("### 12:00–12:00 Said\n" + (hasSummary ? "\nIt was said.\n" : "<!-- /openbean -->")), "\(day)")
    }

    /// Every link to a note that leads nowhere
    private var brokenLinks: [String] {
        files.flatMap { path, text in
            text.matches(of: #/\]\(([^):#]+\.md)(?:#[^)]*)?\)/#).map { String($0.1) }.filter { link in
                let folder = vault.appendingPathComponent("OpenBean").appendingPathComponent(path).deletingLastPathComponent()
                return !FileManager.default.fileExists(atPath: folder.appendingPathComponent(link.removingPercentEncoding ?? link).standardizedFileURL.path)
            }.map { "\(path): \($0)" }
        }
    }

    @Test(arguments: [false, true]) func `after a journey a run renames only the notes of its own recordings`(sharesTodo: Bool) async throws {
        let later = UInt32(Self.monday.addingTimeInterval(7200).timeIntervalSince1970)
        library.record(Self.monday, "Monday")
        library.record(Self.monday.addingTimeInterval(7200), "Later")
        if sharesTodo {
            try library.say("Call Ben", in: Self.first, at: Self.monday)
            try library.say("Call Ben", in: later, at: Self.monday.addingTimeInterval(7200))
        }
        library.addDay("2026-12-14", [Self.first, later].map { ConversationRef(recording: $0, uid: 0) })
        var backlog = VaultBacklog(.init(recordings: [Self.first, later], days: ["2026-12-14"]))
        try await run(&backlog)
        #expect(brokenLinks == [] && files["Diary/2026-12-14.md"]?.contains("1200%20Later.md") == true, "\(files)")

        library.zone = TimeZone(identifier: "America/Los_Angeles")!
        backlog = VaultBacklog(.init(days: ["2026-12-14"]))
        try await run(&backlog)
        #expect(brokenLinks == [] && files["Personal/2026-12-14 1000 Monday.md"] != nil, "\(files.keys)")
        try await run(later)
        #expect(brokenLinks == [] && files["Personal/2026-12-14 1000 Monday.md"] != nil && files["Personal/2026-12-14 0300 Later.md"] != nil, "\(files.keys)")
        #expect(files["Diary/2026-12-14.md"]?.contains("0300%20Later.md") == true)
        try await run(Self.first)
        #expect(brokenLinks == [] && files["Personal/2026-12-14 0100 Monday.md"] != nil, "\(files.keys)")
    }

    /// The transcript stays as it is when a new one can't be shown, and it links back to its conversation.
    @Test func `a conversation keeps its name while its transcript stays`() async throws {
        library.record(Self.monday, "Monday")
        try await run(Self.first)
        library.recordings[Self.first] = VaultRecording(start: Self.monday, title: "Kickoff")
        library.transcripts[Self.first] = VaultTranscript(spoken: [.init(start: 0, end: 1, text: "Another cut")], shown: ["Another cut"])
        try await run(Self.first)
        #expect(brokenLinks == [] && files["Personal/2026-12-14 1000 Monday.md"]?.contains("title: Kickoff") == true, "\(files)")
    }

    @Test func `a conversation keeps its name while a diary that nobody writes links to it`() async throws {
        library.record(Self.monday, "Monday")
        library.addDay("2026-12-14", [ConversationRef(recording: Self.first, uid: 0)])
        var backlog = VaultBacklog(.init(recordings: [Self.first], days: ["2026-12-14"]))
        try await run(&backlog)
        let day = library.days.removeValue(forKey: "2026-12-14")
        library.recordings[Self.first] = VaultRecording(start: Self.monday, title: "Kickoff")
        try await run(Self.first)
        #expect(brokenLinks == [] && files["Personal/2026-12-14 1000 Monday.md"]?.contains("title: Kickoff") == true, "\(files)")
        // Once the diary is there again, the name follows.
        library.days["2026-12-14"] = day
        try await run(Self.first)
        #expect(brokenLinks == [] && files["Personal/2026-12-14 1000 Kickoff.md"] != nil, "\(files.keys)")
    }

    @Test func `a diary follows a rename also from two days away`() async throws {
        library.zone = TimeZone(identifier: "Pacific/Kiritimati")!
        let morning = try #require(ISO8601DateFormatter().date(from: "2026-12-14T04:30:00+14:00")), id = UInt32(morning.timeIntervalSince1970)
        library.record(morning, "Morning")
        library.addDay("2026-12-14", [ConversationRef(recording: id, uid: 0)])
        var backlog = VaultBacklog(.init(recordings: [id], days: ["2026-12-14"]))
        try await run(&backlog)
        library.zone = TimeZone(identifier: "Pacific/Pago_Pago")!
        try await run(id)
        #expect(brokenLinks == [] && files["Personal/2026-12-13 0330 Morning.md"] != nil, "\(files)")
    }

    @Test func `a private transcript still goes when its recording is deleted before the run`() async throws {
        library.record(Self.monday, "Monday", conversations: 2)
        try await run(Self.first)
        library.label(.private, 1, of: Self.first)
        try library.delete(Self.first)
        try await run(Self.first)
        #expect(files.keys.filter { $0.hasPrefix("Transcripts/") } == ["Transcripts/2026-12-14 1000 Monday (transcript).md"])
        #expect(!files.values.contains { $0.contains("Monday 2, line") })
    }

    @Test func `the summary of a recording is that of its only conversation`() async throws {
        library.record(Self.monday, "Monday")
        library.record(Self.tuesday, "Tuesday", conversations: 2)
        for id in [Self.first, Self.second] {
            library.recordings[id]!.summary = RecordingSummary(title: "By an agent", summary: "An agent wrote this.", keyPoints: ["A point"])
        }
        try await run(Self.first, Self.second)
        #expect(files["Personal/2026-12-14 1000 Monday.md"]?.contains("An agent wrote this.") == true)
        #expect(files["Personal/2026-12-15 1000 Tuesday.md"]?.contains("An agent wrote this.") == false)
        library.recordings[Self.first]!.leftOut = [library.files[Self.first]!.segments[0].span]
        try await run(Self.first)
        #expect(files["Personal/2026-12-14 1000 Monday.md"]?.contains("An agent wrote this.") == false)
    }

    @Test func `a summary from before private speech was gone isn't that of the rest`() async throws {
        library.record(Self.monday, "Monday", conversations: 2)
        let all = library.transcripts[Self.first]!.spoken, clinic = library.files[Self.first]!.segments[1].span
        library.recordings[Self.first]!.summary = RecordingSummary(title: "Both", summary: "The results are fine.", keyPoints: [])
        library.label(.private, 1, of: Self.first)
        library.transcribe(Self.first, Array(all[..<3]))
        try await run(Self.first)
        #expect(note("Personal/2026-12-14 1000")?.contains("The results are fine.") == false)
        library.recordings[Self.first]!.leftOut = [clinic]
        try await run(Self.first)
        #expect(note("Personal/2026-12-14 1000")?.contains("The results are fine.") == true)
    }

    // MARK: Private time

    /// What became of the private speech when the recording was transcribed again
    enum Fate: CaseIterable { case split, dictated, gone, back }

    @Test(arguments: Fate.allCases)
    func `private speech leaves the transcript and the diary's quotes, whatever a new cut makes of it`(_ fate: Fate) async throws {
        let id = Self.first, shop = ConversationRef(recording: id, uid: 0), clinic = ConversationRef(recording: id, uid: 1)
        func say(_ text: String, _ starts: [Double]) -> [ConversationFile.Line] { starts.map { .init(start: $0, end: $0 + 8, text: "\(text) at \($0)") } }
        let before = say("Shop", [0, 10, 20, 30]), after = say("Zebra", [240, 250])
        library.recordings[id] = VaultRecording(start: Self.monday, title: "Monday")
        // Speech in the pause makes it one conversation at first.
        library.transcribe(id, before + (fate == .split ? say("Hm", [120, 200]) : []) + after)
        let said = fate == .split ? shop : clinic
        library.addDay("2026-12-14", [shop, said], marks: [
            DiaryMark(ref: shop, at: 1, wall: Self.monday, quote: ["Shop at 0.0"]), DiaryMark(ref: said, at: 241, wall: Self.monday, quote: ["Zebra at 240.0"]),
        ])
        try await run(id)
        #expect(files.values.filter { $0.contains("Zebra") }.count == 2)

        if fate == .split { library.transcribe(id, before + after) }
        library.label(.private, 1, of: id)
        switch fate {
        case .split: break
        case .dictated: library.transcribe(id, before + after, dictated: [4, 5])
        case .gone: library.transcribe(id, before)
        case .back:
            library.transcribe(id, before)
            library.transcribe(id, before + after)
        }
        // The diary itself isn't written again.
        try await run(id)
        #expect(files.filter { $0.value.contains("Zebra") }.keys.sorted() == [])
        #expect(note("Transcripts/2026-12-14 1000")?.contains("Shop at 30.0") == true)
        #expect(files["Diary/2026-12-14.md"]?.contains("> Shop at 0.0 Shop at 10.0") == true)
    }

    @Test func `only the private transcript goes while the cut doesn't fit the transcript`() async throws {
        library.record(Self.monday, "Monday", conversations: 2)
        try await run(Self.first)
        library.label(.private, 1, of: Self.first)
        library.transcripts[Self.first]!.spoken[0].text = "Something else"
        try await run(Self.first)
        #expect(files.keys.filter { $0.hasPrefix("Transcripts/") } == ["Transcripts/2026-12-14 1000 Monday (transcript).md"])
        #expect(note("Personal/2026-12-14 1000")?.contains("Full transcript") == true)
        #expect(!files.values.contains { $0.contains("Monday 2, line") || $0.contains("Something else") })
    }

    /// The app takes its pass before it looks at the destinations. The user can turn one off while the check of the folders waits.
    @Test func aRunThatWasStoppedBeforeItReadsWritesNothing() async throws {
        library.record(Self.monday, "Offer")
        let coverage = try await readCoverage(of: destination, with: sync)
        let reader = VaultReader(library, coverage: coverage, boundary: boundary, words: VaultWords(), now: Self.tuesday)
        let pass = sync.pass()
        sync.withdraw()

        await #expect(throws: VaultPass.Withdrawn.self) {
            try await reader.write(.init(recordings: [Self.first]), to: destination, with: sync, during: pass)
        }
        #expect(Self.texts(in: vault).isEmpty)

        try await run(Self.first)
        #expect(!Self.texts(in: vault).isEmpty)
    }

    @Test(arguments: [false, true])
    func `a conversation that becomes private while its notes are written never shows up`(isQuitting: Bool) async throws {
        library.record(Self.monday, "Monday")
        library.record(Self.tuesday, "Tuesday")
        let ref = ConversationRef(recording: Self.first, uid: 0), state = library.folder
        library.addDay("2026-12-14", [ref], marks: [DiaryMark(ref: ref, at: 1, wall: Self.monday, quote: ["Monday 1, line 1"])])
        var backlog = VaultBacklog(.init(recordings: [Self.first, Self.second]))
        // Its transcript was read by then.
        library.reading = { [library] id in if id == Self.second { library.label(.private, 0, of: Self.first) } }
        backlog.begin()
        let work = backlog.next()
        await #expect(throws: VaultPass.Withdrawn.self) { try await write(#require(work)) }
        #expect(files.isEmpty)
        library.reading = { _ in }

        // The app notes the change the moment it is saved, and begins again.
        backlog.add(.init(recordings: [Self.first]))
        try backlog.save(destination.id, in: state)
        if isQuitting { backlog = try #require(VaultBacklog.load(destination.id, in: state)) }
        try await run(&backlog)
        #expect(backlog.isEmpty)
        #expect(!files.values.contains { $0.contains("Monday 1, line") })
        #expect(files["Personal/2026-12-14 1000 Monday.md"]?.contains("so its transcript stays in OpenBean") == true)
        #expect(files["Transcripts/2026-12-15 1000 Tuesday (transcript).md"] != nil)
    }

    @Test func `what the user dictated stays out of a run that read it before`() async throws {
        library.record(Self.monday, "Monday")
        library.record(Self.tuesday, "Tuesday")
        library.reading = { [library] id in
            if id == Self.second { library.transcribe(Self.first, library.transcripts[Self.first]!.spoken, dictated: [1]) }
        }
        await #expect(throws: VaultPass.Withdrawn.self) { try await write(.init(recordings: [Self.first, Self.second])) }
        #expect(files.isEmpty)
        library.reading = { _ in }
        try await run(Self.first, Self.second)
        #expect(files["Transcripts/2026-12-14 1000 Monday (transcript).md"]?.contains("Monday 1, line 3") == true)
        #expect(!files.values.contains { $0.contains("Monday 1, line 2") })
    }

    @Test func `a conversation that became private right before the app quits loses its transcript after the next start`() async throws {
        library.record(Self.monday, "Monday")
        try await run(Self.first)
        try VaultBacklog().save(destination.id, in: library.folder)
        var backlogs = [destination.id: VaultBacklog()]
        library.hiding = { [sync] in try sync.willHide([$0], in: &backlogs) }
        #expect(library.label(.private, 0, of: Self.first))

        var backlog = try #require(VaultBacklog.load(destination.id, in: library.folder))
        try await run(&backlog)
        #expect(!files.isEmpty && !files.values.contains { $0.contains("Monday 1, line") })
    }

    @Test(arguments: [false, true])
    func `a private quote goes with the last recording of its day`(isPrivate: Bool) async throws {
        library.record(Self.monday, "Monday")
        let ref = ConversationRef(recording: Self.first, uid: 0), diary = "Diary/2026-12-14.md"
        library.addDay("2026-12-14", [ref], marks: [DiaryMark(ref: ref, at: 1, wall: Self.monday, quote: ["Monday 1, line 1"])])
        try await run(Self.first)
        let before = try #require(files[diary])
        #expect(before.contains("Monday 1, line 1"))
        // The folder is away while all this happens.
        if isPrivate { library.label(.private, 0, of: Self.first) }
        try library.delete(Self.first)
        library.days = [:]
        try await run(Self.first)
        if isPrivate {
            #expect(files[diary]?.contains("Monday 1, line") == false && files[diary]?.contains("Marked moments") == false)
            #expect(files[diary]?.contains("A day.") == true)
        } else {
            #expect(files[diary] == before)
        }
    }

    @Test func `a changed diary note with a private quote is reported`() async throws {
        library.record(Self.monday, "Monday")
        let ref = ConversationRef(recording: Self.first, uid: 0), diary = vault.appendingPathComponent("OpenBean/Diary/2026-12-14.md")
        library.addDay("2026-12-14", [ref], marks: [DiaryMark(ref: ref, at: 1, wall: Self.monday, quote: ["Monday 1, line 1"])])
        try await run(Self.first)
        let mine = try String(contentsOf: diary, encoding: .utf8) + "Mine\n"
        try mine.write(to: diary, atomically: true, encoding: .utf8)
        library.label(.private, 0, of: Self.first)
        try library.delete(Self.first)
        var backlog = VaultBacklog(.init(recordings: [Self.first]))
        library.days = [:]
        try await run(&backlog)
        #expect(backlog.edited == ["OpenBean/Diary/2026-12-14.md": ["day:2026-12-14"]])
        #expect(files["Diary/2026-12-14.md"] == mine)
    }

    @Test mutating func `a day with a recording from before gets no note`() async throws {
        let late = Self.monday.addingTimeInterval(7200), id = UInt32(late.timeIntervalSince1970)
        let old = ConversationRef(recording: Self.first, uid: 0), new = ConversationRef(recording: id, uid: 0)
        library.record(Self.monday, "Before")
        library.record(late, "After")
        let marks = [old, new].map { DiaryMark(ref: $0, at: 1, wall: Self.monday, quote: []) }
        library.addDay("2026-12-14", [old, new], marks: marks)
        destination.since = late
        try await run(id)
        #expect(files.keys.filter { $0.hasPrefix("Diary/") }.isEmpty)
        #expect(files["Personal/2026-12-14 1200 After.md"]?.contains("2026-12-14.md") == false)
    }

    @Test func `a recording that comes back keeps its transcripts until it is cut again`() async throws {
        library.record(Self.monday, "Monday", conversations: 2)
        library.label(.private, 1, of: Self.first)
        try await run(Self.first)
        let before = files.filter { $0.key.hasPrefix("Transcripts/") }
        #expect(before.count == 1)
        let folder = library.home.appendingPathComponent("recording"), url = folder.appendingPathComponent("segments.json")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try #require(library.files[Self.first]).encoded().write(to: url)
        try ConversationFile.removeRecording(folder, keepingPrivateTimeFrom: Self.monday)
        library.files[Self.first] = ConversationFile.load(url)
        var backlog = VaultBacklog(.init(recordings: [Self.first]))
        try await run(&backlog)
        #expect(files.filter { $0.key.hasPrefix("Transcripts/") } == before && !backlog.isEmpty)
    }

    @Test func `a part that a new cut split off and that became private goes, although the recording is deleted`() async throws {
        let id = Self.first
        func say(_ text: String, _ starts: [Double]) -> [ConversationFile.Line] { starts.map { .init(start: $0, end: $0 + 8, text: "\(text) at \($0)") } }
        library.recordings[id] = VaultRecording(start: Self.monday, title: "Monday")
        library.transcribe(id, say("Shop", [0, 10, 20, 30]) + say("Hm", [120, 200]) + say("Zebra", [240, 250]))
        try await run(id)
        #expect(files.values.contains { $0.contains("Zebra") })

        library.transcribe(id, say("Shop", [0, 10, 20, 30]) + say("Zebra", [240, 250]))
        library.label(.private, 1, of: id)
        try library.delete(id)
        try await run(id)
        #expect(files.filter { $0.value.contains("Zebra") }.keys.sorted() == [])
    }

    @Test func `a diary note loses a private quote when its day is gone`() async throws {
        library.record(Self.monday, "Monday")
        let ref = ConversationRef(recording: Self.first, uid: 0)
        library.addDay("2026-12-14", [ref], marks: [DiaryMark(ref: ref, at: 1, wall: Self.monday, quote: ["Monday 1, line 1", "Monday 1, line 2"])])
        try await run(Self.first)
        #expect(files["Diary/2026-12-14.md"]?.contains("> Monday 1, line 1") == true)
        // The user chose another hour for the start of a day.
        library.days = [:]
        library.label(.private, 0, of: Self.first)
        try await run(Self.first)
        #expect(files["Diary/2026-12-14.md"]?.contains("Monday 1, line") == false)
    }

    @Test(arguments: [false, true])
    func `a run about another recording doesn't leave private speech in the folder`(isMoved: Bool) async throws {
        library.record(Self.monday, "Monday", conversations: 2)
        library.record(Self.tuesday, "Tuesday")
        let ref = ConversationRef(recording: Self.first, uid: 0), other = ConversationRef(recording: Self.first, uid: 1)
        library.addDay("2026-12-14", [ref, other], marks: [
            DiaryMark(ref: ref, at: 1, wall: Self.monday, quote: ["Monday 1, line 1"]),
            DiaryMark(ref: other, at: 3601, wall: Self.monday.addingTimeInterval(3601), quote: ["Monday 2, line 1"]),
        ])
        try await run(Self.first, Self.second)
        let transcripts = vault.appendingPathComponent("OpenBean/Transcripts")
        let transcript = try #require(files.first { $0.key.hasPrefix("Transcripts/") && $0.value.contains("Monday 1, line 1") }?.key)
        if isMoved {
            try FileManager.default.moveItem(at: vault.appendingPathComponent("OpenBean/" + transcript), to: transcripts.appendingPathComponent("Backup.md"))
        }
        library.label(.private, 0, of: Self.first)

        let report = try await run(Self.second)
        let left = files.filter { $0.value.contains("Monday 1, line") }.keys.map { "OpenBean/" + $0 }.sorted()
        #expect(left == (isMoved ? ["OpenBean/Transcripts/Backup.md"] : []))
        #expect(report.stillPrivate.keys.sorted() == left)
        #expect(files.contains { $0.key.hasPrefix("Transcripts/") && $0.value.contains("Monday 2, line 1") })
        #expect(files["Diary/2026-12-14.md"]?.contains("> Monday 2, line 1") == true)
    }

    /// The first folder took the transcript out while it was private, and never heard that it is public again.
    @Test(arguments: [false, true])
    mutating func `a copy of a folder keeps a transcript that is public again`(isDeleted: Bool) async throws {
        library.record(Self.monday, "Monday")
        try await run(Self.first)
        library.label(.private, 0, of: Self.first)
        try await run(Self.first)
        library.label(.personal, 0, of: Self.first)
        let a = destination, other = library.home.appendingPathComponent("Other"), copy = library.home.appendingPathComponent("Copy")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        destination = try await sync.connect(other, kind: .markdown, names: NoteNames(), since: .distantPast, others: [a])
        try await run(Self.first)
        library.record(Self.tuesday, "Tuesday")
        if isDeleted { try library.delete(Self.first) }

        try FileManager.default.copyItem(at: other, to: copy)
        destination = try await sync.connect(copy, kind: .markdown, names: NoteNames(), since: .distantPast, others: [a, destination])
        func transcripts() -> [String] {
            Self.texts(in: copy).filter { $0.key.contains("Transcripts/") && $0.value.contains("Monday 1, line 1") }.keys.sorted()
        }
        #expect(transcripts().count == 1)
        for id in [Self.second, Self.first] {
            #expect(try await run(id).stillPrivate.isEmpty)
            #expect(transcripts().count == 1)
        }
    }

    /// The first folder took all of it out while it was one private conversation. Half of it is public now.
    @Test(arguments: [false, true])
    mutating func `a copy of a folder keeps the public half of what was private once`(isDeleted: Bool) async throws {
        let id = Self.first
        func say(_ text: String, _ starts: [Double]) -> [ConversationFile.Line] { starts.map { .init(start: $0, end: $0 + 8, text: "\(text) at \($0)") } }
        library.recordings[id] = VaultRecording(start: Self.monday, title: "Monday")
        library.transcribe(id, say("Shop", [0, 10, 20, 30]) + say("Hm", [120, 200]) + say("Zebra", [240, 250]))
        try await run(id)
        library.label(.private, 0, of: id)
        try await run(id)
        #expect(files.filter { $0.key.hasPrefix("Transcripts/") }.isEmpty)
        library.transcribe(id, say("Shop", [0, 10, 20, 30]) + say("Zebra", [240, 250]))
        library.label(.personal, 0, of: id)
        library.label(.private, 1, of: id)

        let a = destination, other = library.home.appendingPathComponent("Other"), copy = library.home.appendingPathComponent("Copy")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        destination = try await sync.connect(other, kind: .markdown, names: NoteNames(), since: .distantPast, others: [a])
        try await run(id)
        library.record(Self.tuesday, "Tuesday")
        if isDeleted { try library.delete(id) }
        try FileManager.default.copyItem(at: other, to: copy)
        destination = try await sync.connect(copy, kind: .markdown, names: NoteNames(), since: .distantPast, others: [a, destination])
        for next in [Self.second, id] {
            #expect(try await run(next).stillPrivate.isEmpty)
            let transcripts = Self.texts(in: copy).filter { $0.key.contains("Transcripts/") }.values
            #expect(transcripts.filter { $0.contains("Shop at 0.0") }.count == 1)
            #expect(!transcripts.contains { $0.contains("Zebra") })
        }
    }

    @Test func `a change to a recording that is on the recorder only doesn't cancel its deletion`() async throws {
        library.record(Self.monday, "Monday")
        try await run(Self.first)
        library.label(.private, 0, of: Self.first)
        var backlog = VaultBacklog(.init(recordings: [Self.first]))
        try library.delete(Self.first, isOnRecorder: true)
        // The user gives it another title.
        backlog.add(.init(recordings: [Self.first]))
        try await run(&backlog)
        #expect(files.keys.filter { $0.hasPrefix("Transcripts/") }.isEmpty)
    }

    @Test func `a transcript goes when all of it turns out to be voice typing`() async throws {
        library.record(Self.monday, "Monday")
        try await run(Self.first)
        library.transcribe(Self.first, library.transcripts[Self.first]!.spoken, dictated: [0, 1, 2])
        try await run(Self.first)
        #expect(files.filter { $0.value.contains("Monday 1, line") }.keys.sorted() == [])
    }

    @Test func `nothing is written while nobody can tell what was private in deleted recordings`() async throws {
        library.record(Self.monday, "Monday")
        try await run(Self.first)
        let before = files, times = DeletedPrivateTimes.url(in: library.folder)
        library.record(Self.tuesday, "Tuesday")
        try Data("broken".utf8).write(to: times)
        await #expect(throws: VaultProblem.lostPrivateTimes) { try await self.run(Self.first, Self.second) }
        #expect(files == before)

        try FileManager.default.removeItem(at: times)
        try await run(Self.first, Self.second)
        #expect(files.count > before.count)
    }

    /// A public conversation without a title of its own goes by the recording's, which can come from what is private now.
    @Test(arguments: [0, 1]) func `a recording's title stays out of the notes while a part is private`(hidden: Int) async throws {
        library.record(Self.monday, "Appointments", conversations: 2)
        library.addDay("2026-12-14", [0, 1].map { ConversationRef(recording: Self.first, uid: $0) })
        library.recordings[Self.first]!.title = "Divorce lawyer"
        /// The title of each conversation's note, by its number
        func titles() -> [Int: String] {
            Dictionary(uniqueKeysWithValues: files.filter { $0.key.hasPrefix("Personal/") }.map { path, text in
                (text.contains("conversation: 1") ? 1 : 0, String(path.dropFirst("Personal/2026-12-14 1000 ".count).dropLast(3)))
            })
        }
        try await run(Self.first)
        #expect(titles() == [0: "Divorce lawyer", 1: "Divorce lawyer"])

        library.label(.private, hidden, of: Self.first)
        try await run(Self.first)
        #expect(titles() == [hidden: "Divorce lawyer", 1 - hidden: "Conversation"])
        #expect(!files.contains { $0.key.hasPrefix("Transcripts/") && ($0.key + $0.value).contains("Divorce") })
        #expect(files["Diary/2026-12-14.md"]?.components(separatedBy: " Divorce lawyer `").count == 2)

        // This summary was written without the private conversation.
        let span = library.files[Self.first]!.segments[hidden]
        library.recordings[Self.first]!.summary = RecordingSummary(title: "Garden", summary: "About the garden.")
        library.recordings[Self.first]!.leftOut = [span.start...span.end]
        try await run(Self.first)
        #expect(titles()[1 - hidden] == "Conversation")
        library.recordings[Self.first]!.title = "Garden"
        try await run(Self.first)
        #expect(titles() == [0: "Garden", 1: "Garden"])
    }

    @Test mutating func `a day with a note stays as it is when a recording from before joins it`() async throws {
        let late = Self.monday.addingTimeInterval(7200), id = UInt32(late.timeIntervalSince1970)
        library.record(late, "After")
        library.addDay("2026-12-14", [ConversationRef(recording: id, uid: 0)])
        destination.since = late
        try await run(id)
        let before = try #require(files["Diary/2026-12-14.md"])
        library.record(Self.monday, "Before")
        library.addDay("2026-12-14", [ConversationRef(recording: Self.first, uid: 0), ConversationRef(recording: id, uid: 0)])
        try await run(id)
        #expect(files["Diary/2026-12-14.md"] == before)
    }
}

extension VaultReaderTests {
    @Test func staleEditedAfterRecut() async throws {
        let start = Self.monday, id = Self.first
        var backlog = VaultBacklog()
        library.record(start, "Monday", conversations: 2)
        backlog.add(.init(recordings: [id]))
        try await run(&backlog)
        let note = try #require(files.first { $0.key.hasPrefix("Transcripts/") && $0.value.contains("Monday 2, line 1") })
        let path = vault.appendingPathComponent("OpenBean/" + note.key)
        try "edited".write(to: path, atomically: true, encoding: .utf8)
        backlog.add(.init(recordings: [id]))
        try await run(&backlog)
        #expect(backlog.edited.count == 1)

        library.record(start, "Monday", conversations: 1)
        try FileManager.default.removeItem(at: path)
        backlog.add(.init(recordings: [id]))
        try await run(&backlog)
        #expect(backlog.edited.isEmpty)
    }
}
