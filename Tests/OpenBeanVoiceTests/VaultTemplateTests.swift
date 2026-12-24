// SPDX-License-Identifier: Apache-2.0

import Foundation
@testable import OpenBeanLibrary
@testable import OpenBeanVoice
import Testing

/// Notes that the user's own template arranges, while the library changes
@MainActor
struct VaultTemplateTests {
    private static let boundary = { var c = Calendar(identifier: .gregorian); c.timeZone = VaultLibrary.zone; return DayBoundary(calendar: c) }()
    private static let id = UInt32(VaultLibrary.monday.timeIntervalSince1970)

    private let library: VaultLibrary
    private let sync: VaultSync
    private let destination: NoteDestination

    init() async throws {
        library = try VaultLibrary()
        sync = VaultSync(library: library.folder)
        destination = try await sync.connect(library.vault, kind: .markdown, names: NoteNames(), since: .distantPast)
    }

    private func write(_ template: String?) async throws {
        let coverage = VaultCoverage(destination, known: try await sync.quotes(of: destination.id))
        let reader = VaultReader(library, coverage: coverage, boundary: Self.boundary, words: VaultWords(), template: template)
        _ = try await reader.write(.init(recordings: [Self.id]), to: destination, with: sync)
    }

    /// The text of each conversation's note, by its number
    private var notes: [Int: String] {
        let root = library.vault.appendingPathComponent("OpenBean/Personal")
        let texts = ((try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []).compactMap { try? String(contentsOf: root.appendingPathComponent($0), encoding: .utf8) }
        return Dictionary(uniqueKeysWithValues: texts.map { text in (text.contains("\(Self.id)#0") ? 0 : 1, text) })
    }

    private nonisolated static let titled = """
    ---
    title: {{title_yaml}}
    aliases: [{{title_yaml}}]
    tags: [meeting, {{title_yaml}}]
    subject: {{title}} at {{time}}
    ---
    # {{title}}

    My notes about {{title}} on {{date}}

    {{summary}}
    """

    /// The template can be another one by then, or gone.
    @Test(arguments: [titled, nil, "# Another template about {{title}}"])
    func `a title that became private goes from the text of the template too`(later: String?) async throws {
        library.record(VaultLibrary.monday, "Garden", conversations: 2)
        library.recordings[Self.id]!.title = "Divorce lawyer"
        try await write(Self.titled)
        let before = try #require(notes[1])
        #expect(before.components(separatedBy: "Divorce lawyer").count == 7, "\(before)")
        library.label(.private, 0, of: Self.id)
        try await write(later)
        let after = try #require(notes[1])
        #expect(!after.contains("Divorce"), "\(after)")
        for line in ["# Conversation\n", "My notes about Conversation on 2026-12-14\n", "aliases:\n  - Conversation\n", "  - meeting\n  - Conversation\n", "subject: Conversation at 11:00\n"] {
            #expect(after.contains(line), "\(line) isn't in:\n\(after)")
        }
        #expect(!after.contains("Another template"))
    }

    @Test func `no text of the template keeps a link to a deleted recording`() async throws {
        library.record(VaultLibrary.monday, "Garden")
        try await write("""
        ---
        link: "{{link}}"
        app: openbean://open/{{recording_id}}
        links: [meeting, "{{link}}", "{{title}}"]
        tags: [meeting, "openbean://open/{{recording_id}}"]
        ---
        # {{title}}

        - Link: {{link}}
        - {{title}} is [here](openbean://open/{{recording_id}}) in the app
        [Settings](openbean://settings/notes)

        {{link}}
        """)
        #expect(try #require(notes[0]).components(separatedBy: "openbean://open/").count == 8)
        try library.delete(Self.id)
        try await write(nil)
        let after = try #require(notes[0])
        #expect(!after.contains("openbean://open/"), "\(after)")
        #expect(after.hasPrefix("---\nlink: \"\"\napp: \"\"\nlinks:\n  - meeting\n  - Garden\ntags:\n  - meeting\n  - recording\n"), "\(after)")
        #expect(after.contains("- Link:\n- Garden is  in the app\n[Settings](openbean://settings/notes)\n<!-- /openbean -->\n"), "\(after)")
    }

    /// The label decides on the folder, and nothing updates a link of the template's.
    @Test(arguments: [
        ("[agenda](./Agenda.md)", true), ("[agenda](Agenda)", true), ("[[./Agenda]]", true), ("![plan](Files/plan%201.png)", true), ("[agenda]: <./Agenda.md>", true),
        ("[[Agenda]]", false), ("[agenda](../Personal/Agenda.md)", false), ("[agenda](Nothing.md)", false), ("[agenda](https://example.com/Agenda.md)", false),
        ("[index](../../Index.md)", false),
    ], ["@\n\n{{summary}}", "<!-- openbean:summary -->\n@\n<!-- /openbean -->\n", "<!-- openbean:summary -->\n@\n<!-- /openbean -->\n\n{{summary}}"])
    func `a note stays in its folder when a link of the template would break`(_ link: (text: String, stays: Bool), template: String) async throws {
        library.record(VaultLibrary.monday, "Garden")
        let root = library.vault.appendingPathComponent("OpenBean")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Personal/Files"), withIntermediateDirectories: true)
        for path in ["Personal/Agenda.md", "Personal/Files/plan 1.png", "../Index.md"] { try Data("Mine".utf8).write(to: root.appendingPathComponent(path)) }
        let template = template.replacing("@", with: link.text)
        try await write(template)
        #expect(notes.values.contains { $0.contains(link.text) })
        library.label(.work, 0, of: Self.id)
        try await write(template)
        #expect(notes.values.contains { $0.contains(link.text) } == link.stays)
    }

    @Test func `a placeholder within text shows its value there and stays up to date`() async throws {
        library.record(VaultLibrary.monday, "Garden")
        let template = "# {{title}}\n{{#summary}}\n> About: {{summary}}\n{{/summary}}\nPoints: {{key_points}}\n\n{{ transcript }}\n\n{{segments}}\n"
        library.recordings[Self.id]!.summary = RecordingSummary(title: "Garden", summary: "Roses.", keyPoints: ["Red", "White"])
        try await write(template)
        let first = try #require(notes[0])
        #expect(first.contains("""
        <!-- openbean:text-1 -->
        # Garden
        <!-- /openbean -->
        <!-- openbean:text-2 -->
        > About: Roses.
        Points: - Red
        - White
        <!-- /openbean -->

        <!-- openbean:transcript -->

        """), "\(first)")
        #expect(first.components(separatedBy: "<!-- openbean:").count == 4, "\(first)")
        library.recordings[Self.id]!.summary = RecordingSummary(title: "Garden", summary: "Tulips.", keyPoints: ["Yellow"])
        try await write(template)
        #expect(notes[0] == first.replacing("Roses.", with: "Tulips.").replacing("- Red\n- White", with: "- Yellow"))
    }

    /// Only what the template itself says is a tag.
    @Test func `no value in the template makes the note private`() async throws {
        library.record(VaultLibrary.monday, "Garden")
        library.recordings[Self.id]!.title = "#private"
        library.recordings[Self.id]!.summary = RecordingSummary(title: "Garden", summary: "Roses\r\n#private\r\n<!-- /openbean -->\rRed", keyPoints: [])
        let template = "---\nsubject: {{title_yaml}}\ntags: [meeting, {{title_yaml}}]\n---\n{{title}} #private \\#private\n\n> {{summary}}\n"
        try await write(template)
        let first = try #require(notes[0])
        #expect(first.contains("subject: \"#private\"\n") && first.contains("tags:\n  - meeting\n  - recording\n"), "\(first)")
        #expect(first.contains("\\#private #private \\#private\n"), "\(first)")
        #expect(first.contains("> Roses\n\\#private\n\\<!-- /openbean -->\nRed\n<!-- /openbean -->\n"), "\(first)")
        library.recordings[Self.id]!.summary = RecordingSummary(title: "Garden", summary: "Tulips #private", keyPoints: [])
        try await write(template)
        #expect(notes[0] == first.replacing("Roses\n\\#private\n\\<!-- /openbean -->\nRed", with: "Tulips \\#private"))
        library.recordings[Self.id]!.title = "Garden"
        try await write(template)
        #expect(try #require(notes[0]).contains("tags:\n  - meeting\n  - recording") && notes[0]?.contains("  - Garden\n") == true)
    }

    /// A static line with the same words as a filled-in one is the user's.
    @Test func `only the text with a placeholder changes when a value does`() async throws {
        library.record(VaultLibrary.monday, "Garden")
        library.recordings[Self.id]!.title = "Garden"
        let template = """
        ---
        project: Garden
        ---
        # Garden

        # {{title}}

        project: {{title}}

        project: Garden

        ```dataview
        LIST

        WHERE title = "{{title}}"
        ```
        """
        try await write(template)
        let first = try #require(notes[0])
        library.recordings[Self.id]!.title = "Rose, red: \"x\""
        try await write(template)
        let after = try #require(notes[0])
        #expect(after.hasPrefix("---\nproject: Garden\n") && after.contains("# Garden\n\n<!-- openbean:text-1 -->\n# Rose, red: \"x\"\n<!-- /openbean -->\n"), "\(after)")
        #expect(after.contains("\nproject: Rose, red: \"x\"\n<!-- /openbean -->\n\nproject: Garden\n"), "\(after)")
        #expect(after.contains("<!-- openbean:text-3 -->\n```dataview\nLIST\n\nWHERE title = \"Rose, red: \"x\"\"\n```\n<!-- /openbean -->"), "\(after)")
        library.recordings[Self.id]!.title = "Garden"
        try await write(template)
        #expect(notes[0] == first)
    }

    /// OpenBean wrote the file, but the link in it is the user's.
    @Test(arguments: [
        ("See [[2026-12-14 1000 Garden]]", true), ("{{title}}, see [[2026-12-14 1000 Garden|this]]", true), ("---\nrelated: \"[[2026-12-14 1000 Garden]]\"\n---\n", true),
        ("---\nrelated: [\"[[2026-12-14 1000 Garden]]\", \"{{title}}\"]\n---\n", true), ("---\nsource: \"[[2026-12-14 1000 Garden]]\"\n---\n", true),
        ("---\ntags: [\"[[2026-12-14 1000 Garden]]\"]\n---\n", true), ("---\nrelated: \"{{title}}\"\n---\nSee [[Shed]]\n\n{{transcript}}", false),
    ]) func `a note that the user's template links to keeps its name`(template: String, isLinked: Bool) async throws {
        library.record(VaultLibrary.monday, "Garden")
        library.recordings[Self.id]!.title = "Garden"
        try await write(template)
        let folder = library.vault.appendingPathComponent("OpenBean/Personal")
        func names() throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".md") } }
        #expect(try names() == ["2026-12-14 1000 Garden.md"])
        library.recordings[Self.id]!.title = "Rose"
        try await write(template)
        #expect(try names() == [isLinked ? "2026-12-14 1000 Garden.md" : "2026-12-14 1000 Rose.md"])
        #expect(notes[0]?.contains("title: Rose\n") == true)
    }

    /// The note is there before its summary, and the summary can go again.
    @Test(arguments: ["{{summary}}", "{{summary}} {{key_points}}", "{{key_points}}\n{{summary}}", "> {{summary}}"])
    func `a part that is empty at first gets its text in its place`(_ part: String) async throws {
        library.record(VaultLibrary.monday, "Garden")
        let template = "## What\n\(part)\n\n## Mine\n\n{{transcript}}\n"
        try await write(template)
        let first = try #require(notes[0])
        for text in ["Roses.", "", "Tulips."] {
            library.recordings[Self.id]!.summary = RecordingSummary(title: "Garden", summary: text, keyPoints: [])
            try await write(template)
            let note = try #require(notes[0])
            if text.isEmpty { #expect(note == first); continue }
            let lines = note.components(separatedBy: "\n"), at = try #require(lines.firstIndex { $0.contains(text) })
            #expect(try #require(lines.firstIndex(of: "## What")) < at && at < lines.firstIndex(of: "## Mine")!, "\(note)")
            #expect(!note.contains("## Summary"), "\(note)")
        }
        // Without a template the note keeps the places it has.
        library.recordings[Self.id]!.summary = RecordingSummary(title: "Garden", summary: "", keyPoints: [])
        try await write(nil)
        library.recordings[Self.id]!.summary = RecordingSummary(title: "Garden", summary: "Asters.", keyPoints: [])
        try await write(nil)
        let last = try #require(notes[0])
        #expect(try #require(last.range(of: "Asters.")).lowerBound < last.range(of: "## Mine")!.lowerBound, "\(last)")
        #expect(!last.contains("## Summary"), "\(last)")
    }

    private func summarise(_ text: String) {
        library.recordings[Self.id]!.summary = RecordingSummary(title: "Garden", summary: text, keyPoints: [])
    }

    @Test(arguments: [false, true]) func `a place in the template stays while the user tries another template`(isFull: Bool) async throws {
        library.record(VaultLibrary.monday, "Garden")
        let template = "## What\n{{summary}}\n\nThe end\n"
        summarise(isFull ? "Tulips." : "")
        try await write(template)
        let first = notes[0]
        try await write("# {{title}}\n")
        #expect(notes[0] == first)
        summarise("Roses.")
        try await write(template)
        #expect(try #require(notes[0]).hasSuffix("## What\n<!-- openbean:summary -->\nRoses.\n<!-- /openbean -->\n\nThe end\n"), "\(notes[0] ?? "")")
    }

    @Test(arguments: ["# {{title}}\n", "# {{title}}\n\n{{summary}}\n", nil])
    func `a note never gets a section that its own template left out`(later: String?) async throws {
        library.record(VaultLibrary.monday, "Garden")
        summarise("Roses.")
        try await write("# {{title}}\n")
        library.recordings[Self.id]!.title = "Rose"
        try await write(later)
        #expect(try #require(notes[0]).hasSuffix("# Rose\n<!-- /openbean -->\n"), "\(notes[0] ?? "")")
    }

    @Test(arguments: [nil, "# {{title}}\n{{#summary}}\n{{summary}}\n{{/summary}}\n"])
    func `a note still gets a section that only a later template leaves out`(first: String?) async throws {
        library.record(VaultLibrary.monday, "Garden")
        try await write(first)
        #expect(notes[0]?.contains("openbean:summary") == false)
        summarise("Roses.")
        try await write("# {{title}}\n")
        #expect(try #require(notes[0]).contains("<!-- openbean:summary -->\n## Summary\n\nRoses.\n<!-- /openbean -->"), "\(notes[0] ?? "")")
    }

    /// The user can make a template of a note that is there.
    @Test(arguments: [
        "<!-- openbean:summary -->\nMy own example\n<!-- /openbean -->\n", "<!-- openbean:summary -->\nMy own example\n\n<!-- openbean:text-1 -->\nTulips.\n<!-- /openbean -->\n",
    ], ["", "{{summary}}\n\n"])
    func `markers in the template's own words are the user's text`(literal: String, place: String) async throws {
        library.record(VaultLibrary.monday, "Garden")
        for summary in ["Tulips.", "Roses."] {
            summarise(summary)
            try await write(place + "# {{title}}\n\n" + literal + "\n" + (place.isEmpty ? "" : "{{key_points}}\n"))
            let note = try #require(notes[0])
            #expect(note.contains(literal), "\(note)")
            #expect(note.contains("<!-- openbean:summary -->\n\(summary)\n<!-- /openbean -->") == !place.isEmpty, "\(note)")
        }
    }

    /// The example can say what the note says, from the start or after a later summary.
    @Test(arguments: ["{example}\n{{summary}}\n\nThe end\n", "{{summary}}\n\n{example}", "{example}\n{{summary}}\n\n{example}"],
          ["Tulips.", "Roses.", "My own example"])
    func `an example in the template stays when it says what the note says`(template: String, example: String) async throws {
        library.record(VaultLibrary.monday, "Garden")
        let literal = "<!-- openbean:summary -->\n\(example)\n<!-- /openbean -->\n", template = template.replacing("{example}", with: literal)
        for summary in ["Tulips.", "Roses.", "Tulips.", "Lilies."] {
            summarise(summary)
            try await write(template)
            #expect(try #require(notes[0]).hasSuffix(template.replacing("{{summary}}", with: "<!-- openbean:summary -->\n\(summary)\n<!-- /openbean -->")), "\(notes[0] ?? "")")
        }
    }

    /// The note from the template has the private conversation's transcript, although OpenBean wrote each byte of it.
    @Test(arguments: ["<!-- openbean:transcript -->\n[10:15:02] Priya: Hello\n<!-- /openbean -->\n", "<!-- openbean:marks -->\n- **10:15** · [[Offer]]\n  > Hello\n<!-- /openbean -->\n", nil])
    func `a transcript that the user's template has counts in each note`(part: String?) async throws {
        library.record(VaultLibrary.monday, "Garden")
        let other = VaultLibrary.monday.addingTimeInterval(86_400), hidden = UInt32(other.timeIntervalSince1970)
        library.record(other, "Offer")
        library.label(.private, 0, of: hidden)
        let coverage = VaultCoverage(destination, known: try await sync.quotes(of: destination.id))
        let reader = VaultReader(library, coverage: coverage, boundary: Self.boundary, words: VaultWords(), template: "# {{title}}\n\n{{summary}}\n\n" + (part ?? ""))
        for _ in 1...2 {
            let report = try await reader.write(.init(recordings: [Self.id, hidden]), to: destination, with: sync).outcome.report
            let path = try #require(report.scan?.asWritten.first { $0.contains("Garden") && !$0.contains("transcript") })
            let ids = (report.stillPrivate[path] ?? []).union(report.edited[path] ?? [])
            #expect(ids.contains { VaultID.recording(of: $0) == hidden || VaultID.recordingInSomeDiary($0) == hidden } == (part != nil), "\(ids)")
        }
    }

    /// The user can have the markers of a section around its placeholder.
    @Test(arguments: ["Before\n{{summary}}\n", "{{summary}}\n"]) func `a placeholder between markers of the user's gets its text`(inner: String) async throws {
        library.record(VaultLibrary.monday, "Garden")
        for summary in ["Tulips.", "Roses."] {
            summarise(summary)
            try await write("<!-- openbean:summary -->\n\(inner)<!-- /openbean -->\n\nThe end\n")
            let text = inner.replacing("{{summary}}", with: "<!-- openbean:summary -->\n\(summary)\n<!-- /openbean -->")
            #expect(try #require(notes[0]).contains("<!-- openbean:summary -->\n\(text)<!-- /openbean -->\n\nThe end\n"), "\(notes[0] ?? "")")
        }
    }

    /// OpenBean's own markers would be visible in it.
    @Test func `code with markers of the user's gets its text without more markers`() async throws {
        library.record(VaultLibrary.monday, "Garden")
        summarise("Tulips.\n<!-- /openbean -->\nRoses.")
        try await write("~~~\nTitle: {{title}}\n<!-- openbean:summary -->\nMine\n<!-- /openbean -->\nIn short: {{summary}}\n~~~\n\nThe end\n")
        let code = "~~~\nTitle: Garden\n<!-- openbean:summary -->\nMine\n<!-- /openbean -->\nIn short: Tulips.\n\\<!-- /openbean -->\nRoses.\n~~~\n\nThe end\n"
        #expect(try #require(notes[0]).contains("---\n\n" + code), "\(notes[0] ?? "")")
        try await write("~~~\nTitle: {{title}}\n<!-- openbean:summary -->\nMine\n<!-- /openbean -->\n~~~\n\nThe end\n")
        #expect(try #require(notes[0]).contains(code), "\(notes[0] ?? "")")
    }

    /// OpenBean keeps the text around the code up to date. The summary has its place in the code, so the note gets no second one.
    @Test func `code with markers of the user's stands alone`() async throws {
        library.record(VaultLibrary.monday, "Garden")
        summarise("Tulips.")
        try await write("Before: {{title}}\n~~~\n<!-- openbean:links -->\nIn short: {{summary}}\n~~~\nAfter: {{title}}\n")
        library.recordings[Self.id]!.title = "Kitchen"
        summarise("Roses.")
        try await write(nil)
        let note = try #require(notes[0])
        #expect(note.contains("Before: Kitchen") && note.contains("After: Kitchen") && note.contains("In short: Tulips.") && !note.contains("Roses."), "\(note)")
    }

    /// The first section has the place, so what comes into it later stands below the template's heading too.
    @Test func `my own to-do goes below the template's heading when only others had one before`() async throws {
        library.record(VaultLibrary.monday, "Garden")
        let template = "## Tasks\n{{action_items}}\n\nThe end\n", ref = ConversationRef(recording: Self.id, uid: 0)
        let others = TodoReport(text: "Water the roses", mine: false, owner: "Priya"), mine = TodoReport(text: "Buy a spade", mine: true)
        for reports in [[others], [others, mine]] {
            try library.todos.reconcile(reports, from: .init(place: .conversation(ref), at: VaultLibrary.monday, conversations: [0]))
            try await write(template)
        }
        let note = try #require(notes[0]), order = ["## Tasks\n<!-- openbean:my_todos -->\n", "Buy a spade", "<!-- openbean:other_todos -->\n## ", "Water the roses", "The end"]
        let places = order.map { note.range(of: $0)?.lowerBound }
        #expect(!places.contains(nil) && places.compactMap(\.self) == places.compactMap(\.self).sorted(), "\(note)")
    }

    @Test func `a summary's own first heading stays below the template's`() async throws {
        library.record(VaultLibrary.monday, "Garden")
        let template = "## What\n{{summary}}\n\nThe end\n", end = "<!-- /openbean -->\n\nThe end\n"
        for text in ["### Roses\n\nRed.", "## Tulips\n\nWhite.", "", "# Asters\n\nBlue."] {
            summarise(text)
            try await write(template)
            #expect(try #require(notes[0]).hasSuffix("## What\n<!-- openbean:summary -->\n" + (text.isEmpty ? "" : text + "\n") + end), "\(notes[0] ?? "")")
        }
        try library.delete(Self.id)
        try await write(nil)
        #expect(try #require(notes[0]).contains("## What\n<!-- openbean:summary -->\n# Asters\n\nBlue.\n<!-- /openbean -->"), "\(notes[0] ?? "")")
    }

    @Test func `the comments in a list stay when its recording is deleted`() async throws {
        library.record(VaultLibrary.monday, "Garden")
        try await write("---\nlinks:\n  - \"{{link}}\" # app\n  - {{title}} # subject\n  - \"{{title}} openbean://open/{{recording_id}}\" # both\n  - fixed # word\n---\n{{summary}}\n")
        try library.delete(Self.id)
        try await write(nil)
        #expect(try #require(notes[0]).hasPrefix("---\nlinks:\n  - Garden # subject\n  - fixed # word\ntitle:"), "\(notes[0] ?? "")")
    }

    /// The template's line was left out, so the summary gets a section when it comes.
    @Test func `a summary that comes later isn't lost`() async throws {
        library.record(VaultLibrary.monday, "Garden")
        let template = "# {{title}}\n{{#summary}}\n> About: {{summary}}\n{{/summary}}\n"
        try await write(template)
        library.recordings[Self.id]!.summary = RecordingSummary(title: "Garden", summary: "Roses.", keyPoints: [])
        try await write(template)
        #expect(try #require(notes[0]).hasSuffix("# Garden\n<!-- /openbean -->\n\n<!-- openbean:summary -->\n## Summary\n\nRoses.\n<!-- /openbean -->\n"))
    }

    /// The link and the transcript wait for the summary, as the template says.
    @Test(arguments: [
        "# {{title}}\n{{#summary}}\n## About\n{{summary}}\n\n{{link}}\n\nAll of it: {{transcript}}\n{{/summary}}\n",
        "# {{title}}\n{{#key_points}}\n{{link}}\n{{#summary}}\n{{transcript}}\n{{/summary}}\n{{/key_points}}\n{{#summary}}\n{{link}}\n{{#action_items}}\n{{transcript}}\n{{/action_items}}\n{{/summary}}\n",
    ])
    func `a section waits for the condition around it`(template: String) async throws {
        library.record(VaultLibrary.monday, "Garden")
        let hasPoints = template.contains("key_points")
        try await write(template)
        let first = try #require(notes[0])
        #expect(first.hasSuffix("# Garden\n<!-- /openbean -->\n"), "\(first)")
        try await write(template)
        #expect(notes[0] == first)
        summarise("Roses.")
        try await write(template)
        let second = try #require(notes[0])
        #expect(second.contains("Roses.") == template.contains("{{summary}}") && second.contains("openbean://") && second.contains("openbean:transcript") != hasPoints, "\(second)")
        library.recordings[Self.id]!.summary?.keyPoints = ["Red"]
        try await write(template)
        #expect(notes[0]?.contains("openbean:transcript") == true, "\(notes[0] ?? "")")
    }

    /// A condition counts at the moment the section comes, also when it was met before.
    @Test func `a section waits until all conditions around it are met at once`() async throws {
        library.record(VaultLibrary.monday, "Garden")
        let template = "# {{title}}\n{{#summary}}\n{{#key_points}}\n{{link}}\n{{/key_points}}\n{{/summary}}\n"
        for (summary, points, isShown) in [("Roses.", [], false), ("", ["Red"], false), ("Roses.", ["Red"], true)] {
            library.recordings[Self.id]!.summary = RecordingSummary(title: "Garden", summary: summary, keyPoints: points)
            try await write(template)
            #expect(notes[0]?.contains("openbean://") == isShown, "\(notes[0] ?? "")")
        }
    }

    /// The transcript isn't ready while the cut is older than the words.
    @Test(arguments: ["transcript", "segments"]) func `a section waits for the transcript around it`(name: String) async throws {
        library.record(VaultLibrary.monday, "Garden")
        let template = "# {{title}}\n{{#\(name)}}\n{{link}}\n\n{{\(name)}}\n{{/\(name)}}\n", ready = library.transcripts[Self.id]
        let newer = ConversationFile.Line(start: 0, end: 8, text: "Other words")
        library.transcripts[Self.id] = VaultTranscript(spoken: [newer], shown: [newer.text])
        try await write(template)
        #expect(try #require(notes[0]).contains("openbean://") == false)
        library.transcripts[Self.id] = ready
        try await write(template)
        #expect(try #require(notes[0]).contains("openbean:transcript"))
        #expect(try #require(notes[0]).contains("openbean://"))
    }

    /// Both placeholders are the same link, so it comes once.
    @Test func `a block for the segments shows the rest of it beside the transcript`() async throws {
        library.record(VaultLibrary.monday, "Garden")
        try await write("# {{title}}\n{{#segments}}\n{{link}}\n\n{{segments}}\n{{/segments}}\n{{#segments}}\n## Again\n{{segments}}\n{{/segments}}\n\n{{transcript}}\n")
        let note = try #require(notes[0])
        #expect(note.contains("openbean://") && !note.contains("Again"), "\(note)")
        #expect(note.components(separatedBy: "<!-- openbean:transcript -->").count == 2, "\(note)")
    }

    @Test(arguments: ["{{#segments}}\n{{segments}}\n{{/segments}}", "{{segments}}"], [
        "{{#summary}}\n{{transcript}}\n{{/summary}}\n\n", "```\n{{#summary}}\n{{transcript}}\n{{/summary}}\n```\n\n",
    ]) func `the segments keep their link while the transcript's place is hidden`(segments: String, other: String) async throws {
        library.record(VaultLibrary.monday, "Garden")
        let template = "# {{title}}\n\n\(other)\(segments)\n"
        for summary in ["", "", "Roses.", ""] {
            summarise(summary)
            try await write(template)
            let note = try #require(notes[0])
            #expect(note.components(separatedBy: "<!-- openbean:transcript -->").count == 2, "\(summary) \(note)")
        }
    }

    @Test(arguments: [
        "Full text: {{transcript}}\n\n{{segments}}", "{{segments}}\n\nFull text: {{transcript}}",
        "- {{transcript}}\n\n{{#segments}}\n{{segments}}\n{{/segments}}", "{{#summary}}\nFull text: {{transcript}}\n{{/summary}}\n\n{{segments}}",
    ], ["", "Roses."]) func `the text's own link to the transcript is the only one`(template: String, summary: String) async throws {
        library.record(VaultLibrary.monday, "Garden")
        for later in [summary, "Roses.", ""] {
            summarise(later)
            try await write("# {{title}}\n\n\(template)\n")
            let note = try #require(notes[0])
            #expect(note.components(separatedBy: "Full transcript").count == 2, "\(later) \(note)")
        }
    }

    /// Before the summary comes, the segments have a place there. Beside the transcript's link they have none.
    @Test(arguments: [
        "Full text: {{transcript}}\n\n{{segments}}", "{{segments}}\n\nFull text: {{transcript}}", "{{#segments}}\n{{segments}}\n{{/segments}}\n\n- {{transcript}}",
    ]) func `a text that waits for the summary brings the link to the transcript`(template: String) async throws {
        library.record(VaultLibrary.monday, "Garden")
        for (summary, links) in [("", 0), ("Roses.", 1), ("", 1)] {
            summarise(summary)
            try await write("# {{title}}\n{{#summary}}\n\(template)\n{{/summary}}\n")
            let note = try #require(notes[0])
            #expect(note.components(separatedBy: "Full transcript").count == links + 1, "\(summary) \(note)")
        }
    }

    /// The recorder can still have the recording, and the user downloads it once more.
    @Test func `the template's own lines are filled in again when a deleted recording returns`() async throws {
        let template = """
        ---
        source_url: openbean://open/{{recording_id}} # app
        links:
          - "{{link}}"
        ---
        # {{title}}

        - {{link}}

        Mine

        {{link}}

        The end
        """
        library.record(VaultLibrary.monday, "Garden")
        try await write(template)
        let before = try #require(notes[0])
        try library.delete(Self.id, isOnRecorder: true)
        for _ in 0..<2 {
            try await write(nil)
            let without = try #require(notes[0])
            #expect(!without.contains("openbean://"), "\(without)")
        }
        library.record(VaultLibrary.monday, "Garden")
        try await write(template)
        #expect(notes[0] == before, "\(notes[0] ?? "")")
    }

    @Test func `a list keeps its comments and order when a deleted recording returns`() async throws {
        let template = "---\nlinks:\n  - \"App: {{link}}\" # source\n  - fixed\n---\n# {{title}}\n"
        library.record(VaultLibrary.monday, "Garden")
        try await write(template)
        let before = try #require(notes[0])
        try library.delete(Self.id, isOnRecorder: true)
        for _ in 0..<2 { try await write(nil) }
        #expect(notes[0]?.contains("  - \"App:\" # source\n  - fixed\n") == true, "\(notes[0] ?? "")")
        library.record(VaultLibrary.monday, "Garden")
        try await write(template)
        #expect(notes[0] == before, "\(notes[0] ?? "")")
    }

    /// The note's text has the link while there is a summary. Then the segments below repeat it, and the key points bring a section.
    @Test(arguments: [["Roses."], ["Roses.", ""], ["", "Roses."]]) func `the segments don't repeat a text's link while its other place is hidden`(summaries: [String]) async throws {
        library.record(VaultLibrary.monday, "Garden")
        let template = "# {{title}}\n{{#summary}}\nFull text: {{transcript}}\n{{/summary}}\n{{#key_points}}\n{{transcript}}\n{{/key_points}}\n\n{{segments}}\n"
        for summary in summaries {
            summarise(summary)
            try await write(template)
            #expect(notes[0]?.components(separatedBy: "Full transcript").count == 2, "\(summary) \(notes[0] ?? "")")
        }
    }

    /// The first text that comes shows the link, whichever it is.
    @Test(arguments: [("Roses.", ""), ("", "Roses.")]) func `a text and the segments with conditions of their own each bring the link`(
        summary: String, keyPoint: String
    ) async throws {
        library.record(VaultLibrary.monday, "Garden")
        let template = "# {{title}}\n{{#summary}}\nFull text: {{transcript}}\n{{/summary}}\n{{#key_points}}\n{{segments}}\n{{/key_points}}\n"
        for (summary, keyPoints, links) in [("", [], 0), (summary, keyPoint.isEmpty ? [] : [keyPoint], 1), ("Roses.", ["Roses."], 1)] {
            library.files[Self.id]!.segments[0].summary = ConversationSummary(title: "Garden", summary: summary, keyPoints: keyPoints)
            try await write(template)
            #expect(notes[0]?.components(separatedBy: "Full transcript").count == links + 1, "\(summary) \(keyPoints) \(notes[0] ?? "")")
        }
    }

    @Test func `a section waits for its condition beside a text that shows it already`() async throws {
        library.record(VaultLibrary.monday, "Garden")
        let template = "# {{title}}\n\nFull text: {{transcript}}\n\n{{#summary}}\n{{transcript}}\n{{/summary}}\n"
        for (summary, links) in [("", 1), ("Roses.", 2), ("", 2)] {
            summarise(summary)
            try await write(template)
            let note = try #require(notes[0])
            #expect(note.components(separatedBy: "Full transcript").count == links + 1, "\(summary) \(note)")
        }
    }

    @Test func `a property keeps the segments beside a transcript in the text`() async throws {
        library.record(VaultLibrary.monday, "Garden")
        try await write("---\nrelated: \"{{#segments}}{{segments}}{{/segments}}\"\n---\n# {{title}}\n\n{{transcript}}\n")
        let note = try #require(notes[0])
        #expect(!note.contains("related: \"\"") && note.contains("related: "), "\(note)")
        #expect(note.components(separatedBy: "<!-- openbean:transcript -->").count == 2, "\(note)")
    }

    /// Nothing gives this condition a value.
    @Test func `a section stays out when its condition can't be met`() async throws {
        library.record(VaultLibrary.monday, "Garden")
        let template = "# {{title}}\n{{#people}}\n{{link}}\n{{/people}}\n{{summary}}\n"
        for summary in ["", "Roses."] {
            summarise(summary)
            try await write(template)
            #expect(notes[0]?.contains("openbean://") == false, "\(notes[0] ?? "")")
        }
    }

    @Test(arguments: [
        ("# A\nB\nC\n\nD", ["# A", "B\nC", "", "D"]),
        ("- A\n\n  B\n- C\n\n\nD", ["- A\n\n  B\n- C", "", "", "D"]),
        ("A\n{{summary}}\nB {{link}}\n{{title}}\n===", ["A", "{{summary}}", "B {{link}}\n{{title}}\n==="]),
        ("```\n# A\n\n{{summary}}\n```\nB\n\nC", ["```\n# A\n\n{{summary}}\n```\nB", "", "C"]),
        ("~~~~\n~~~\n\n~~~~\n\nC", ["~~~~\n~~~\n\n~~~~", "", "C"]),
        ("<!-- A\n\nB -->\n\n<!-- C -->\n\nD", ["<!-- A\n\nB -->", "", "<!-- C -->", "", "D"]),
        ("| A | B |\n|---|---|\n| {{title}} | C |\n## D", ["| A | B |\n|---|---|\n| {{title}} | C |", "## D"]),
        ("About {{title}}\n<!-- openbean:transcript -->\nA\n<!-- /openbean -->\nB", ["About {{title}}", "<!-- openbean:transcript -->", "A", "<!-- /openbean -->", "B"]),
        ("```\nA\n<!--openbean:marks-->\nB\n```", ["```\nA\n<!--openbean:marks-->\nB\n```"]),
        ("A\n```\n<!-- openbean:marks -->\n```\nB\n<!-- C\n<!-- /openbean -->\nD", ["A", "```\n<!-- openbean:marks -->\n```", "B", "<!-- C\n<!-- /openbean -->", "D"]),
        ("", [""]),
    ]) func `markers go only where they don't change what the user sees`(text: String, chunks: [String]) {
        #expect(NoteTemplate.chunks(of: text) { $0 == "summary" } == chunks)
    }
}
