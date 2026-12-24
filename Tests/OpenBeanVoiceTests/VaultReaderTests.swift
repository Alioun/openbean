// SPDX-License-Identifier: Apache-2.0

import Foundation
@testable import OpenBeanLibrary
@testable import OpenBeanVoice
import Testing

/// Which notes a run writes, from a made-up library that changes
@MainActor
struct VaultReaderTests {
    private static let zone = TimeZone(identifier: "Europe/Berlin")!
    private static let boundary = { var c = Calendar(identifier: .gregorian); c.timeZone = zone; return DayBoundary(calendar: c) }()
    private static let monday = try! Date("2026-12-14T10:00:00+01:00", strategy: .iso8601), tuesday = monday.addingTimeInterval(86_400)
    private static let first = UInt32(monday.timeIntervalSince1970), second = UInt32(tuesday.timeIntervalSince1970)

    /// Recordings with a conversation of three lines each, or two with a long pause between them
    @MainActor
    private final class Library: VaultSource {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("openbean-reader-\(UUID().uuidString)")
        let todos: TodoStore
        var recordings: [UInt32: VaultRecording] = [:]
        var files: [UInt32: ConversationFile] = [:]
        var transcripts: [UInt32: VaultTranscript] = [:]
        var days: [String: DayFile] = [:]

        init() throws {
            try FileManager.default.createDirectory(at: home.appendingPathComponent("Vault"), withIntermediateDirectories: true)
            todos = TodoStore(library: home.appendingPathComponent("Library"))
        }

        deinit { try? FileManager.default.removeItem(at: home) }

        func recording(_ id: UInt32) -> VaultRecording? { recordings[id] }
        func conversationFile(_ id: UInt32) -> ConversationFile? { files[id] }
        func transcript(_ id: UInt32) -> VaultTranscript? { transcripts[id] }
        func day(_ key: String) -> DayFile? { days[key] }

        func record(_ start: Date, _ title: String, conversations: Int = 1) {
            let id = UInt32(start.timeIntervalSince1970)
            let lines = (0..<conversations).flatMap { c in
                (0..<3).map { i in ConversationFile.Line(start: Double(c) * 3600 + Double(i) * 10, end: Double(c) * 3600 + Double(i) * 10 + 8, text: "\(title) \(c + 1), line \(i + 1)") }
            }
            recordings[id] = VaultRecording(start: start, title: title)
            transcribe(id, lines)
        }

        /// A new transcript of a recording, cut into conversations
        func transcribe(_ id: UInt32, _ lines: [ConversationFile.Line], dictated: Set<Int> = []) {
            transcripts[id] = VaultTranscript(spoken: lines, shown: lines.map(\.text), dictated: dictated)
            files[id] = ConversationFile.build(lines, recordingStart: recordings[id]!.start, wallApprox: false, previous: files[id], voiceTyping: dictated)
        }

        func label(_ label: ConversationLabel, _ uid: Int, of id: UInt32) {
            let isSet = files[id]!.setLabel(uid, label, by: "mac")
            #expect(isSet)
        }

        func say(_ text: String, due: String? = nil, in id: UInt32, at: Date) throws {
            try todos.reconcile([TodoReport(text: text, mine: true, due: due.flatMap { CalendarDay($0) })],
                                from: .init(place: .conversation(ConversationRef(recording: id, uid: 0)), at: at, conversations: [0]))
        }

        func addDay(_ key: String, _ refs: ConversationRef..., marks: [DiaryMark] = []) {
            days[key] = DayFile(date: key, timeZone: zone.identifier, dayStartHour: 4, signature: "x", status: .diary, conversations: refs.map { ref in
                let c = files[ref.recording]!.segments.first { $0.uid == ref.uid }!
                return DayConversation(ref: ref, wallStart: c.wallStart, wallEnd: c.wallEnd, kind: "conversation", title: "Said", summary: "It was said.")
            }, diary: Diary(overview: "A day."), model: "m", createdAt: monday, marks: marks)
        }
    }

    private let library: Library
    private let sync: VaultSync
    private let vault: URL
    private var destination: NoteDestination

    init() async throws {
        library = try Library()
        vault = library.home.appendingPathComponent("Vault")
        sync = VaultSync(library: library.home.appendingPathComponent("Library"))
        destination = try await sync.connect(vault, kind: .markdown, names: NoteNames(), since: .distantPast)
    }

    @discardableResult
    private func run(_ backlog: inout VaultBacklog, now: Date = Self.tuesday) async throws -> [VaultReport] {
        var reports: [VaultReport] = []
        backlog.begin()
        while true {
            let coverage = VaultCoverage(destination, known: try await sync.ids(of: destination.id))
            let reader = VaultReader(library, coverage: coverage, boundary: Self.boundary, words: VaultWords(), now: now)
            guard let result = try await reader.write(&backlog, to: destination, with: sync) else { return reports }
            reports.append(result.report)
        }
    }

    @discardableResult
    private func run(_ recordings: UInt32..., now: Date = Self.tuesday) async throws -> VaultReport {
        var backlog = VaultBacklog(.init(recordings: Set(recordings)))
        let report = try #require(await run(&backlog, now: now).first)
        #expect(backlog.isEmpty)
        return report
    }

    /// By path below `OpenBean`
    private var files: [String: String] {
        let root = vault.appendingPathComponent("OpenBean")
        let paths = (try? FileManager.default.subpathsOfDirectory(atPath: root.path).filter { $0.hasSuffix(".md") }) ?? []
        return Dictionary(uniqueKeysWithValues: paths.map { ($0, (try? String(contentsOf: root.appendingPathComponent($0), encoding: .utf8)) ?? "") })
    }

    @Test mutating func `only recordings from after the user turned it on get notes`() async throws {
        library.record(Self.monday, "Before")
        library.record(Self.tuesday, "After")
        try library.say("Water the plants", in: Self.first, at: Self.monday)
        try library.say("Call the plumber", in: Self.second, at: Self.tuesday)
        library.addDay("2026-12-14", ConversationRef(recording: Self.first, uid: 0))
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
        library.addDay("2026-12-14", ConversationRef(recording: Self.first, uid: 0), ConversationRef(recording: Self.first, uid: 1))
        library.addDay("2026-12-15", ConversationRef(recording: Self.second, uid: 0))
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

    @Test func `nothing is forgotten while the folder is away`() async throws {
        library.record(Self.monday, "Monday")
        let away = library.home.appendingPathComponent("Away"), state = library.home.appendingPathComponent("Library")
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
        library.addDay("2026-12-14", ConversationRef(recording: Self.first, uid: 0), ref,
                       marks: [DiaryMark(ref: ref, at: 1, wall: Self.monday, quote: ["The secret word"])])
        try await run(Self.first, later)
        #expect(files["Diary/2026-12-14.md"]?.contains("The secret word") == true)
        library.recordings[later] = nil
        library.files[later] = nil
        var backlog = VaultBacklog(.init(days: ["2026-12-14"], deleted: [later]))
        try await run(&backlog)
        #expect(files["Diary/2026-12-14.md"]?.contains("The secret word") == false)
        // The note of the deleted recording stays, without its link to the app.
        #expect(files["Personal/2026-12-14 1200 Later.md"]?.contains("openbean://") == false)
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
        #expect(files["Personal/2026-12-14 1000 Monday.md"]?.contains("The results are fine.") == false)
        library.recordings[Self.first]!.leftOut = [clinic]
        try await run(Self.first)
        #expect(files["Personal/2026-12-14 1000 Monday.md"]?.contains("The results are fine.") == true)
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
        library.addDay("2026-12-14", shop, said, marks: [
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
        #expect(files["Transcripts/2026-12-14 1000 Monday (transcript).md"]?.contains("Shop at 30.0") == true)
        #expect(files["Diary/2026-12-14.md"]?.contains("Shop at 0.0") == (fate != .split))
    }

    @Test func `no transcript stays when nobody can tell which lines are private`() async throws {
        library.record(Self.monday, "Monday", conversations: 2)
        try await run(Self.first)
        library.label(.private, 1, of: Self.first)
        library.transcripts[Self.first]!.spoken[0].text = "Something else"
        try await run(Self.first)
        #expect(files.keys.filter { $0.hasPrefix("Transcripts/") }.isEmpty)
        #expect(files["Personal/2026-12-14 1000 Monday.md"]?.contains("Full transcript") == false)
    }
}
