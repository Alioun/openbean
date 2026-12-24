// SPDX-License-Identifier: Apache-2.0

import Foundation
@testable import OpenBeanLibrary
@testable import OpenBeanVoice
import Testing

/// The text of the notes in a user's folder, from a made-up library
struct VaultNotesTests {
    private static let zone = TimeZone(identifier: "Europe/Berlin")!
    private static let morning: UInt32 = 1_797_585_300, next: UInt32 = 1_797_671_700
    /// A call at work, a private talk with a doctor, and an announcement the wearer only overheard
    private static let offer = ConversationRef(recording: morning, uid: 0), clinic = ConversationRef(recording: morning, uid: 1),
                       train = ConversationRef(recording: morning, uid: 2)
    /// A phone call the next day, in a recording of its own
    private static let sister = ConversationRef(recording: next, uid: 0)

    private static func date(_ s: String) -> Date { try! Date("\(s):00+01:00", strategy: .iso8601) }

    private static func todo(_ id: String, _ text: String, mine: Bool?, owner: String? = nil, due: CalendarDay? = nil, in refs: ConversationRef...) -> Todo {
        let mentions = refs.enumerated().map { TodoMention(place: .conversation($1), at: date("2026-12-18T10:15").addingTimeInterval(Double($0)), position: 0) }
        var t = Todo(id: TodoID(id)!, TodoReport(text: text, mine: mine, owner: owner, due: due), at: mentions[0])
        mentions.dropFirst().forEach { t.add($0) }
        return t
    }

    private static let sendOffer = todo("ob-offer1", "Send the offer", mine: true, due: CalendarDay("2026-12-21"), in: offer, sister)
    private static let checkMeter = todo("ob-meter1", "Check the meter", mine: false, owner: "Priya", in: offer)
    private static let bookTest = todo("ob-blood1", "Book the blood test", mine: true, in: clinic)

    private static func library() -> VaultSnapshot {
        func conversation(_ ref: ConversationRef, _ from: String, _ to: String, _ label: ConversationLabel?, kind: String? = "conversation",
                          _ summary: ConversationSummary?, share: Double = 0.5) -> Conversation {
            let start = date("2026-12-1\(ref == sister ? 9 : 8)T\(from)")
            var c = Conversation(index: ref.uid, uid: ref.uid, from: ref.uid * 10, to: ref.uid * 10 + 9, start: Double(ref.uid) * 1000, end: Double(ref.uid) * 1000 + 600,
                                 wallStart: start, wallEnd: date("2026-12-1\(ref == sister ? 9 : 8)T\(to)"), kind: kind, summary: summary,
                                 wearer: WearerStats(lines: 9, labelled: 9, wearerLines: 4, share: share, labelsAt: start))
            c.label = label.map { AppliedLabel($0, source: .manual, at: start, by: "mac") }
            return c
        }
        let all = [
            (offer, conversation(offer, "10:15", "10:42", .work, ConversationSummary(
                title: "Stadtwerke: offer", summary: "Priya wants the offer before Christmas.", keyPoints: ["Budget is 40k"], decisions: ["Two phases"], people: ["Priya"]))),
            (clinic, conversation(clinic, "11:00", "11:20", .private, ConversationSummary(
                title: "Clinic", summary: "The results are fine.", decisions: ["Come back in May"], people: ["Dr. Okafor"]))),
            (train, conversation(train, "12:00", "12:05", nil, ConversationSummary(title: "Train delay", summary: "The train is late.", people: ["The conductor"]), share: 0)),
            (sister, conversation(sister, "18:00", "18:30", .personal, ConversationSummary(title: "Call with Mina", summary: "They talked about Christmas."))),
        ]
        var library = VaultSnapshot(timeZone: zone)
        for (ref, c) in all {
            library.entries[ref] = .init(c, title: c.summary!.title, day: ref == sister ? "2026-12-19" : "2026-12-18")
            library.conversations.insert(ref)
            library.transcripts[ref] = [.init(start: Double(ref.uid) * 1000 + 5, text: "Mina: Zebra \(ref)", marks: ref == offer ? [6] : [])]
        }
        library.files = [morning, next].reduce(into: [:]) { files, id in
            files[id] = ConversationFile(transcriptHash: "x", params: .standard, segments: all.filter { $0.0.recording == id }.map(\.1))
        }
        library.todos = [offer: [ListedTodo(sendOffer), ListedTodo(checkMeter)], clinic: [ListedTodo(bookTest)], sister: [ListedTodo(sendOffer)]]
        library.openTodos = [ListedTodo(sendOffer), ListedTodo(bookTest), ListedTodo(checkMeter)]
        func day(_ key: String, _ refs: [ConversationRef], _ diary: Diary, _ marks: [DiaryMark], _ todos: [Todo]) -> VaultSnapshot.Day {
            let conversations = refs.map { ref in
                let c = library.entries[ref]!.conversation
                return DayConversation(ref: ref, wallStart: c.wallStart, wallEnd: c.wallEnd, kind: c.kind, title: c.summary?.title, summary: c.summary?.summary,
                                       wearerShare: c.wearer?.share)
            }
            return .init(DayFile(date: key, timeZone: zone.identifier, dayStartHour: 4, signature: "x", status: .diary, conversations: conversations, diary: diary,
                                 model: "m", createdAt: date("2026-12-19T08:00"), marks: marks), todos: todos.map { ListedTodo($0) })
        }
        library.days = [
            day("2026-12-18", [offer, clinic, train],
                Diary(overview: "A busy Friday.", highlights: [DiaryItem(text: "Budget is 40k", refs: [offer], mine: false)],
                      decisions: [DiaryItem(text: "Two phases", refs: [offer]), DiaryItem(text: "Come back in May", refs: [clinic])],
                      people: [DiaryName(name: "Priya", refs: [offer]), DiaryName(name: "Dr. Okafor", refs: [clinic]), DiaryName(name: "The conductor", refs: [train])]),
                [DiaryMark(ref: offer, at: 6, wall: date("2026-12-18T10:16"), quote: ["Zebra offer"]), DiaryMark(ref: clinic, at: 1010, wall: date("2026-12-18T11:02"), quote: ["Zebra clinic"])],
                [sendOffer, bookTest, checkMeter]),
            day("2026-12-19", [sister], Diary(overview: "A quiet Saturday."), [], [sendOffer]),
        ]
        return library
    }

    /// A folder with everything the made-up library writes
    private final class Vault {
        let home: URL, folder: URL
        let sync: VaultSync
        var destination: NoteDestination

        init(_ kind: NoteDestination.Kind = .obsidian) async throws {
            home = FileManager.default.temporaryDirectory.appendingPathComponent("openbean-notes-\(UUID().uuidString)")
            folder = home.appendingPathComponent("Vault")
            try FileManager.default.createDirectory(at: folder.appendingPathComponent(".obsidian"), withIntermediateDirectories: true)
            sync = VaultSync(library: home.appendingPathComponent("Library"))
            destination = try await sync.connect(folder, kind: kind, names: NoteNames(), since: .distantPast)
        }

        deinit { try? FileManager.default.removeItem(at: home) }

        @discardableResult
        func write(_ library: VaultSnapshot) async throws -> VaultReport {
            let notes = VaultNotes(library, names: destination.names, kind: destination.kind, words: VaultWords())
            return try await sync.sync(destination, removing: { notes.removing($0) }, notes: { notes.all }).report
        }

        /// By path below `OpenBean`, without the section markers
        var files: [String: String] {
            get throws {
                let root = folder.appendingPathComponent("OpenBean")
                let paths = try FileManager.default.subpathsOfDirectory(atPath: root.path).filter { $0.hasSuffix(".md") }
                return try Dictionary(uniqueKeysWithValues: paths.map { ($0, try String(contentsOf: root.appendingPathComponent($0), encoding: .utf8)) })
            }
        }
    }

    private static let offerPath = "Work/2026-12-18 1015 Stadtwerke- offer.md", clinicPath = "Personal/2026-12-18 1100 Clinic.md",
                       trainPath = "Personal/2026-12-18 1200 Train delay.md", sisterPath = "Personal/2026-12-19 1800 Call with Mina.md"

    @Test func `every kind of note gets its file, and a private conversation gets no transcript`() async throws {
        let vault = try await Vault()
        let report = try await vault.write(Self.library())
        #expect(try Set(vault.files.keys) == [
            Self.offerPath, Self.clinicPath, Self.trainPath, Self.sisterPath, "Diary/2026-12-18.md", "Diary/2026-12-19.md", "Open to-dos.md",
            "Transcripts/2026-12-18 1015 Stadtwerke- offer (transcript).md", "Transcripts/2026-12-18 1200 Train delay (transcript).md",
            "Transcripts/2026-12-19 1800 Call with Mina (transcript).md",
        ])
        #expect(report.failed.isEmpty && report.edited.isEmpty)
        #expect(try await vault.write(Self.library()) == VaultReport())
    }

    @Test func `a conversation note has its properties, sections and links`() async throws {
        let vault = try await Vault()
        try await vault.write(Self.library())
        let note = try #require(vault.files[Self.offerPath])
        for part in ["title: \"Stadtwerke: offer\"", "type: conversation", "2026-12-18", "10:42", "label: work", "openbean_id: \"\(Self.offer)\"",
                     "[Open in OpenBean](openbean://open/\(Self.morning)) · [[OpenBean/Diary/2026-12-18|Diary 2026-12-18]]", "## Summary\n\nPriya wants",
                     "## Key points\n\n- Budget is 40k", "## Decisions\n\n- Two phases", "## My to-dos", "- [ ] Send the offer", "## Other people's to-dos",
                     "Check the meter (Priya)", "[[2026-12-18 1015 Stadtwerke- offer (transcript)|Full transcript]]"] {
            #expect(note.contains(part), "\(part) isn't in:\n\(note)")
        }
        // The to-do began there, so the later conversation points back at it.
        #expect(try #require(vault.files[Self.sisterPath]).contains("[[2026-12-18 1015 Stadtwerke- offer#^ob-offer1|mentioned again]]"))
        #expect(!note.contains("mentioned again"))
        let transcript = try #require(vault.files["Transcripts/2026-12-18 1015 Stadtwerke- offer (transcript).md"])
        #expect(transcript.contains("[[2026-12-18 1015 Stadtwerke- offer|Back to the conversation]]"))
        #expect(transcript.contains("[00:05] ⚑ [00:06] Mina: Zebra"))
    }

    @Test func `private words stay out of every file, and overheard conversations list no to-dos or people`() async throws {
        let vault = try await Vault()
        var library = Self.library()
        library.todos[Self.train] = [ListedTodo(Self.todo("ob-train1", "Move back from the platform", mine: nil, in: Self.train))]
        try await vault.write(library)
        let files = try vault.files, all = files.values.joined()
        #expect(!all.contains("Zebra \(Self.clinic)") && !all.contains("Zebra clinic") && all.contains("Zebra offer"))
        #expect(files[Self.clinicPath]?.contains("so its transcript stays in OpenBean") == true)
        #expect(files[Self.clinicPath]?.contains("Book the blood test") == true)
        #expect(!all.contains("Move back from the platform") && !all.contains("The conductor"))
        #expect(files[Self.trainPath]?.contains("- overheard") == true)
    }

    @Test func `the diary links to its conversations and their labels`() async throws {
        let vault = try await Vault()
        var library = Self.library()
        // This one was recorded before the user turned the notes on.
        library.conversations.remove(Self.train)
        try await vault.write(library)
        let note = try #require(vault.files["Diary/2026-12-18.md"])
        for part in ["## Overview\n\nA busy Friday.", "- Budget is 40k *(said by others)* ([[2026-12-18 1015 Stadtwerke- offer|10:15]])",
                     "- Two phases ([[2026-12-18 1015 Stadtwerke- offer|10:15]]) `work`", "Priya ([[2026-12-18 1015 Stadtwerke- offer|10:15]]), Dr. Okafor",
                     "- **10:16** · [[2026-12-18 1015 Stadtwerke- offer|Stadtwerke: offer]]\n  > Zebra offer",
                     "### 10:15–10:42 Stadtwerke: offer `work`\n\nPriya wants the offer before Christmas. [[2026-12-18 1015 Stadtwerke- offer|Open note]]",
                     "### 11:00–11:20 Clinic `private`", "### 12:00–12:05 Train delay `personal` `overheard`",
                     "The train is late. [Open note](openbean://open/\(Self.morning))"] {
            #expect(note.contains(part), "\(part) isn't in:\n\(note)")
        }
    }

    @Test func `open to-dos stand by person and link to where they were said`() async throws {
        let vault = try await Vault()
        try await vault.write(Self.library())
        let note = try #require(vault.files["Open to-dos.md"])
        let mine = try #require(note.range(of: "## My to-dos")), waiting = try #require(note.range(of: "## Waiting for\n\n### Priya\n\n- [ ] Check the meter"))
        #expect(mine.lowerBound < waiting.lowerBound)
        #expect(note.contains("[[2026-12-18 1015 Stadtwerke- offer#^ob-offer1|2026-12-18 10:15]]"))
        #expect(!note.contains("(Priya)"))
        // An empty list stays a note, so that links to it lead somewhere.
        var library = Self.library()
        library.openTodos = []
        try await vault.write(library)
        #expect(try #require(vault.files["Open to-dos.md"]).contains("Check the meter") == false)
    }

    @Test func `a to-do nobody knows the side of waits for its owner, and is the user's without one`() async throws {
        let vault = try await Vault()
        var library = Self.library()
        library.openTodos = [Self.checkMeter, Self.todo("ob-boile1", "Order the boiler", mine: nil, owner: "Priya", in: Self.offer),
                             Self.todo("ob-keys01", "Find the keys", mine: nil, in: Self.offer)].map { ListedTodo($0) }
        try await vault.write(library)
        let note = try #require(vault.files["Open to-dos.md"])
        let waiting = try #require(note.range(of: "## Waiting for\n\n### Priya\n\n"))
        #expect(note[..<waiting.lowerBound].contains("- [ ] Find the keys") && !note[..<waiting.lowerBound].contains("Order the boiler"))
        #expect(note[waiting.upperBound...].contains("- [ ] Check the meter") && note[waiting.upperBound...].contains("- [ ] Order the boiler"))
        #expect(!note.contains("(Priya)"))
    }

    @Test func `a plain folder gets relative links`() async throws {
        let vault = try await Vault(.markdown)
        try await vault.write(Self.library())
        let files = try vault.files
        #expect(!files.values.joined().contains("[["))
        #expect(files["Diary/2026-12-18.md"]?.contains("[10:15](../Work/2026-12-18%201015%20Stadtwerke-%20offer.md)") == true)
        #expect(files[Self.offerPath]?.contains("[Diary 2026-12-18](../Diary/2026-12-18.md)") == true)
    }

    @Test func `a transcript goes away when its conversation becomes private, also after a new cut`() async throws {
        let vault = try await Vault()
        try await vault.write(Self.library())
        var library = Self.library()
        library.entries[Self.offer]!.conversation.label = AppliedLabel(.private, source: .manual, at: .now, by: "mac")
        // The recording was cut anew, and the overheard part has another number now.
        library.files[Self.morning]!.segments = [Self.offer, Self.clinic].map { library.entries[$0]!.conversation }
        library.entries[Self.train] = nil
        library.conversations.remove(Self.train)
        library.transcripts[Self.train] = nil
        try await vault.write(library)
        #expect(try vault.files.keys.filter { $0.hasPrefix("Transcripts/") } == ["Transcripts/2026-12-19 1800 Call with Mina (transcript).md"])
        #expect(try vault.files["Personal/2026-12-18 1015 Stadtwerke- offer.md"]?.contains("Full transcript") == false)
    }

    @Test func `transcripts that weren't read again stay as they are`() async throws {
        let vault = try await Vault()
        try await vault.write(Self.library())
        var library = Self.library()
        library.transcripts = [:]
        #expect(try await vault.write(library) == VaultReport())
    }

    @Test func `the user's template keeps its headings and properties`() async throws {
        let vault = try await Vault()
        var library = Self.library()
        library.template = NoteTemplate.help + """
        ---
        title: {{title_yaml}}
        project: Boiler
        tags: [meeting]
        ---
        # {{title}} on {{date}}
        {{#summary}}
        ## What happened

        {{summary}}
        {{/summary}}
        {{#key_points}}
        ## Facts

        {{key_points}}
        {{/key_points}}

        ## To do

        {{action_items}}

        My own footer
        """
        try await vault.write(library)
        let note = try #require(vault.files[Self.offerPath])
        for part in ["project: Boiler", "- meeting\n  - recording", "type: conversation", "# Stadtwerke: offer on 2026-12-18", "## Facts", "Priya wants the offer", "Other people's to-dos", "My own footer"] {
            #expect(note.contains(part), "\(part) isn't in:\n\(note)")
        }
        #expect(!note.contains("Placeholders") && !note.contains("## Summary") && !note.contains("## My to-dos") && !note.contains("Full transcript"))
        #expect(note.components(separatedBy: "## What happened").count == 2)
        // Key points that come later get a heading, because the template's own one was left out.
        let sister = try #require(vault.files[Self.sisterPath])
        #expect(!sister.contains("## Facts"))
        library.entries[Self.sister]!.conversation.summary!.keyPoints = ["Dinner at seven"]
        #expect(try await vault.write(library).written == ["OpenBean/" + Self.sisterPath])
        #expect(try #require(vault.files[Self.sisterPath]).contains("## Key points\n\n- Dinner at seven"))
        #expect(try await vault.write(library) == VaultReport())
    }

    @Test(arguments: [("My title", true, "My title"), (nil, true, "Recording"), (nil, false, "Summary")] as [(String?, Bool, String)])
    func `the user's title comes first`(edited: String?, isOnly: Bool, expected: String) {
        var c = Self.library().entries[Self.offer]!.conversation
        c.summary!.title = "Summary"
        if let edited { c.edits = ConversationEdits(title: Stamped(edited, at: .now, by: "mac")) }
        #expect(VaultSnapshot.title(of: c, recording: "Recording", isOnly: isOnly, fallback: "Conversation") == expected)
    }
}
