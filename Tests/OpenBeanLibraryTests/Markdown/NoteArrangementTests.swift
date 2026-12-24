// SPDX-License-Identifier: Apache-2.0

@testable import OpenBeanLibrary
import Testing

struct NoteArrangementTests {
    private static let own = [NoteProperty("title", .text("Garden")), NoteProperty("date", .text("2026-12-14")), NoteProperty("tags", .list(["recording"]))]

    /// The properties of a new note, and then those for each other title
    private static func properties(_ template: String, titles: [String], edit: (String) -> String = { $0 }) -> [String] {
        func values(_ title: String) -> [String: String] { ["title": title, "title_yaml": "\"\(title)\"", "summary": "", "date": "2026-12-14"] }
        func merge(_ text: String, _ record: NoteSyncRecord, _ title: String) -> NoteMerge {
            var own = own
            own[0].value = .text(title)
            return NoteDocument(text).merged(with: NoteContent(properties: own, sections: [], values: values(title)), since: record, path: "A.md", resolve: { _ in nil })
        }
        var body = "---\n\(template)\n---\nMine {{title}}\n"
        let arranged = NoteArrangement(takingPropertiesFrom: &body, values(titles[0]))
        #expect(body == "Mine {{title}}\n")
        let record = NoteSyncRecord(noteID: "1#0", path: "A.md", writing: NoteDocument(arranged.text), arranged: arranged, todoSections: [], resolve: { _ in nil })
        var last = merge(arranged.text, record, titles[0]), all = [last.document.text]
        for title in titles.dropFirst() {
            last = merge(edit(last.document.text), last.record, title)
            all.append(last.document.text)
        }
        return all.map { $0.split(separator: "\n").dropFirst().dropLast().filter { !$0.hasPrefix("title: ") && $0 != "date: 2026-12-14" }.joined(separator: "\n") }
    }

    /// What the properties are for each title. `~` stands for OpenBean's own tags.
    struct Case: Sendable {
        var template: String, titles: [String], expected: [String]

        init(_ template: String, _ titles: [String], _ expected: [String]) {
            self.template = template
            self.titles = titles
            self.expected = expected.map { $0.hasSuffix("~") ? $0.dropLast() + "tags:\n  - recording" : $0 }
        }
    }

    private static let cases: [Case] = [
        Case("tags: [Garden, {{title}}]", ["Garden", "Rose", "Garden"],
             ["tags:\n  - Garden\n  - recording", "tags:\n  - Garden\n  - recording\n  - Rose", "tags:\n  - Garden\n  - recording"]),
        Case("tags: [meeting, {{title}}]", ["Garden", "Garden, Rose"],
             ["tags:\n  - meeting\n  - Garden\n  - recording", "tags:\n  - meeting\n  - Garden, Rose\n  - recording"]),
        Case("tags: \"#meeting {{title}}\"", ["A b", "private"], ["tags:\n  - meeting\n  - A b\n  - recording", "tags:\n  - meeting\n  - recording"]),
        Case("tag: {{title}}\nTags: [private, {{title}}]", ["a", "Private"], ["tag:\n  - a\nTags:\n  - private\n  - a\n~", "tag: []\nTags:\n  - private\n~"]),
        Case("tags: [recording, {{title}}]", ["recording", "x"], ["~", "tags:\n  - recording\n  - x"]),
        Case("about: '{{ title }}: {{title_yaml}}' # mine", ["a", "it's #1"], ["about: \"a: a\" # mine\n~", "about: \"it's #1: it's #1\" # mine\n~"]),
        Case("about:\n  - \"[[{{title}}]]\"\n  # mine\n  - \"{{summary}}\"\n  - B", ["A"], ["about:\n  - \"[[A]]\"\n  # mine\n  - B\n~"]),
        Case("about: {{summary}}", ["a"], ["about: \"\"\n~"]),
        Case("tags: [\"#{{title}}\", \"##{{title}}\", \" {{title}}\", b]", ["#private", "Rose", "#Private"],
             ["tags:\n  - b\n  - recording", "tags:\n  - b\n  - recording\n  - Rose", "tags:\n  - b\n  - recording"]),
        Case("\"# Subject\": \"{{title}}\"\n'a: b':\n  - {{title}}\non: {{title}} # mine", ["a", "b"],
             ["\"# Subject\": a\n'a: b':\n  - a\non: a # mine\n~", "\"# Subject\": b\n'a: b':\n  - b\non: b # mine\n~"]),
        Case("list: # all\n  - MyFolder # {{title}}\n  # {{title}}\n  - \"{{title}}\" # favourite\n  - B # b", ["a", "c"],
             ["list: # all\n  - MyFolder\n  - a # favourite\n  - B # b\n~", "list: # all\n  - MyFolder\n  - c # favourite\n  - B # b\n~"]),
        Case("list: # {{title}}\n  - {{title}} # {{title}}\nother: [a, {{title}}] # {{title}}", ["b"], ["list:\n  - b\nother:\n  - a\n  - b\n~"]),
        Case("project: # {{title}}\n  Sales # mine\nabout: # why\n  {{title}} # {{title}}", ["a", "b"],
             ["project:\n  Sales # mine\nabout: a # why\n~", "project:\n  Sales # mine\nabout: b # why\n~"]),
        Case("project: \"Sales\" # mine\n  # {{title}}\n  # why\nabout: '{{title}}'\n  # {{title}}", ["a", "b"],
             ["project: \"Sales\" # mine\n  # why\nabout: a\n~", "project: \"Sales\" # mine\n  # why\nabout: b\n~"]),
        Case("list:\n  - {{summary}} # summary\n  - {{title}} # title", ["a", "b"], ["list:\n  - a # title\n~", "list:\n  - b # title\n~"]),
        Case("list:\n  - {{title}} # title\n  - Garden # mine", ["Garden", "a"], ["list:\n  - Garden # mine\n~", "list:\n  - Garden # mine\n  - a\n~"]),
    ]

    @Test(arguments: cases) func `a property with placeholders stays up to date`(_ c: Case) {
        #expect(Self.properties(c.template, titles: c.titles) == c.expected)
    }

    @Test(arguments: [
        "a: b # {{title}}\nc: {{title}} # {{title}}", "a: b\n# {{title}}\nc: {{title}}", "a: b\nc: {{title}}\n{{title}}: c\nd: |\n  {{title}}\ne: {f: {{title}}}\n  {{title}}",
        "a: b\nc: {{title}}\nc: also {{title}}\nopenbean_id: {{title}}",
    ]) func `what OpenBean can't keep up to date is left out`(template: String) {
        #expect(Self.properties(template, titles: ["Old", "New"]) == ["Old", "New"].map { "a: b\nc: \($0)\ntags:\n  - recording" })
    }

    @Test func `what the template or the user says comes before OpenBean's own value`() {
        #expect(Self.properties("date: on {{date}}\nx: {{unknown}}", titles: ["a", "b"]).last == "date: on 2026-12-14\nx: {{unknown}}\ntags:\n  - recording")
        #expect(Self.properties("about: {{title}}\ntags: [{{title}}, b]", titles: ["a", "c"]) { $0.replacing("about: a", with: "about: me").replacing("  - b\n", with: "") }.last
            == "about: me\ntags:\n  - c\n  - recording")
    }

    @Test func `a value takes the place and the comment of the one before it, also when another one is empty by then`() {
        let values = [["summary": "S", "title": "a"], ["summary": "", "title": "b"], ["summary": "T", "title": "c"]]
        for name in ["list", "tags"] {
            var template = "---\n\(name):\n  - {{summary}} # summary\n  - {{title}} # title\n---\n"
            let arranged = NoteArrangement(takingPropertiesFrom: &template, values[0])
            var text = arranged.text, all = [text]
            var record = NoteSyncRecord(noteID: "1#0", path: "A.md", writing: NoteDocument(text), arranged: arranged, todoSections: [], resolve: { _ in nil })
            for values in values.dropFirst() {
                // A user who writes `#` before a tag means the same one.
                if name == "tags" { text = text.replacing("- a", with: "- \"#a\"") }
                let next = NoteDocument(text).merged(with: NoteContent(sections: [], values: values), since: record, path: "A.md", resolve: { _ in nil })
                (text, record) = (next.document.text, next.record)
                all.append(text)
            }
            #expect(all == ["  - S # summary\n  - a # title\n", "  - b # title\n", "  - c # title\n  - T\n"].map { "---\n\(name):\n\($0)---\n" })
        }
    }

    /// One value can become what another one was, or what stays in the list anyway.
    @Test(arguments: [
        ("list", "  - {{title}} # title\n  - {{summary}} # summary", ["title": "A", "summary": ""], ["title": "B", "summary": "A"], "  - B # title\n  - A\n"),
        ("list", "  - {{title}} # title\n  - {{summary}} # summary", ["title": "A", "summary": "B"], ["title": "B", "summary": "A"], "  - B # title\n  - A # summary\n"),
        ("tags", "  - {{title}} # title", ["title": "personal", "tags": "personal"], ["title": "Garden", "tags": "personal"], "  - Garden # title\n  - personal\n"),
        ("tags", "  - meeting # mine\n  - {{title}} # title", ["title": "meeting", "tags": "personal"], ["title": "Garden", "tags": "personal"], "  - meeting # mine\n  - personal\n  - Garden\n"),
    ] as [(String, String, [String: String], [String: String], String)])
    func `a comment stays with its placeholder`(_ name: String, _ items: String, _ first: [String: String], _ second: [String: String], _ result: String) {
        var template = "---\n\(name):\n\(items)\n---\n"
        let arranged = NoteArrangement(takingPropertiesFrom: &template, first)
        func content(_ values: [String: String]) -> NoteContent {
            NoteContent(properties: values["tags"].map { [NoteProperty("tags", .list([$0]))] } ?? [], sections: [], values: values)
        }
        let empty = NoteSyncRecord(noteID: "1#0", path: "A.md", writing: NoteDocument(arranged.text), arranged: arranged, todoSections: [], resolve: { _ in nil })
        let old = NoteDocument(arranged.text).merged(with: content(first), since: empty, path: "A.md", resolve: { _ in nil })
        let new = old.document.merged(with: content(second), since: old.record, path: "A.md", resolve: { _ in nil })
        #expect(new.document.text == "---\n\(name):\n\(result)---\n", "\(old.document.text)")
    }

    /// The title becomes what OpenBean or the user has in the list too, and then another one.
    @Test(arguments: [
        ("", "  - Rose # subject\n  - recording\n  - personal\n"), ("  - personal\n", "  - Rose # subject\n  - recording\n  - personal\n"),
        ("  - personal # mine\n", "  - personal # mine\n  - recording\n  - Rose\n"),
    ]) func `a comment stays while two items of a list have one value`(mine: String, expected: String) {
        for isFirst in [true, false] {
            var template = "---\ntags:\n  - {{title}} # subject\n---\n"
            func content(_ title: String) -> NoteContent {
                NoteContent(properties: [NoteProperty("tags", .list(["recording", "personal"]))], sections: [], values: ["title": title])
            }
            let arranged = NoteArrangement(takingPropertiesFrom: &template, ["title": "Garden"])
            let line = "  - Garden # subject\n"
            var text = arranged.text.replacing(line, with: isFirst ? line + mine : mine + line), all: [String] = []
            var record = NoteSyncRecord(noteID: "1#0", path: "A.md", writing: NoteDocument(arranged.text), arranged: arranged, todoSections: [], resolve: { _ in nil })
            for title in ["Garden", "personal", "Rose"] {
                let next = NoteDocument(text).merged(with: content(title), since: record, path: "A.md", resolve: { _ in nil })
                (text, record) = (next.document.text, next.record)
                all.append(text)
            }
            #expect(all.last == "---\ntags:\n\(expected)---\n", "\(all)")
        }
    }

    /// Two places of the template have one value for a while, or one of them has what the template says itself.
    @Test(arguments: [
        ("  - {{title}}\n  - {{date}} # day\n", ["Garden", "14", "Rose"], "  - 14 # day\n  - Rose\n"),
        ("  - {{date}} # day\n  - {{title}}\n", ["Garden", "14", "Rose"], "  - 14 # day\n  - Rose\n"),
        ("  - {{title}} # subject\n  - {{date}}\n", ["Garden", "14", "Rose"], "  - Rose # subject\n  - 14\n"),
        ("  - {{title}}\n  - {{date}} # day\n", ["14", "Rose"], "  - 14 # day\n  - Rose\n"),
        ("  - meeting\n  - {{title}} # subject\n", ["Garden", "meeting", "Rose"], "  - Rose # subject\n  - meeting\n"),
        ("  - meeting\n  - {{title}} # subject\n", ["meeting", "Rose"], "  - Rose # subject\n  - meeting\n"),
        ("  - meeting # mine\n  - {{title}} # subject\n", ["Garden", "meeting", "Rose"], "  - meeting # mine\n  - Rose\n"),
    ]) func `a comment stays while two places of the template have one value`(items: String, titles: [String], expected: String) {
        for name in ["list", "tags"] {
            var template = "---\n\(name):\n\(items)---\n"
            let arranged = NoteArrangement(takingPropertiesFrom: &template, ["title": titles[0], "date": "14"])
            var text = arranged.text, all = [text]
            var record = NoteSyncRecord(noteID: "1#0", path: "A.md", writing: NoteDocument(text), arranged: arranged, todoSections: [], resolve: { _ in nil })
            for title in titles {
                let next = NoteDocument(text).merged(with: NoteContent(sections: [], values: ["title": title, "date": "14"]), since: record, path: "A.md", resolve: { _ in nil })
                (text, record) = (next.document.text, next.record)
                all.append(text)
            }
            #expect(text == "---\n\(name):\n\(expected)---\n", "\(all)")
        }
    }

    /// Icon fonts use characters that no other text has.
    @Test func `the template's icons stay as they are`() {
        var template = "---\nicon: \u{E000}\nabout: \u{E001} {{title}}\n---\n\u{E000} {{title}} \u{E001}\n"
        let arranged = NoteArrangement(takingPropertiesFrom: &template, ["title": "Garden"])
        #expect(arranged.text == "---\nicon: \u{E000}\nabout: \u{E001} Garden\n---\n")
        #expect(template == "\u{E000} {{title}} \u{E001}\n")
        // YAML can name the same characters, and a title can have them.
        template = "---\nabout: \"\\uE000 {{title}} \\U0000E001\"\nname: {{title}}\n---\n"
        #expect(NoteArrangement(takingPropertiesFrom: &template, ["title": "\u{E002} Garden"]).text.contains("\u{E002} Garden \u{E001}"))
    }

    /// The user wrote `#` before their tag, which is the same one.
    @Test func `a comment stays when the user has the tag with its sign`() {
        var template = "---\ntags:\n  - {{title}} # subject\n---\n"
        let arranged = NoteArrangement(takingPropertiesFrom: &template, ["title": "Garden"])
        var text = arranged.text.replacing("# subject\n", with: "# subject\n  - \"#personal\"\n")
        var record = NoteSyncRecord(noteID: "1#0", path: "A.md", writing: NoteDocument(arranged.text), arranged: arranged, todoSections: [], resolve: { _ in nil })
        for title in ["Garden", "personal", "Rose"] {
            let next = NoteDocument(text).merged(with: NoteContent(sections: [], values: ["title": title]), since: record, path: "A.md", resolve: { _ in nil })
            (text, record) = (next.document.text, next.record)
        }
        #expect(text == "---\ntags:\n  - Rose # subject\n  - personal\n---\n")
    }

    /// Only the items with the link change. A line that the user added stays as it is.
    @Test func `the comments in a list stay when its recording is deleted`() {
        var template = "---\nlinks:\n  - \"[Open]({{link}})\" # app\n  - {{title}} # subject\n  - \"{{summary}} {{link}}\" # both\n  - fixed # word\n---\n"
        let arranged = NoteArrangement(takingPropertiesFrom: &template, ["link": "openbean://open/1", "title": "Garden", "summary": "Rose"])
        let mine = "  - \"openbean://open/1\" # mine\n", text = String(arranged.text.dropLast(4)) + mine + "---\n"
        var record = NoteSyncRecord(noteID: "1#0", path: "A.md", writing: NoteDocument(arranged.text), arranged: arranged, todoSections: [], resolve: { _ in nil })
        record.accept(NoteDocument(text), path: "A.md", resolve: { _ in nil })
        let left = NoteDocument(text).merged(with: NoteDocument(text).detached(record), since: record, path: "A.md", resolve: { _ in nil })
        #expect(left.document.text == "---\nlinks:\n  - Garden # subject\n  - Rose # both\n  - fixed # word\n\(mine)---\n")
        let again = left.document.merged(with: left.document.detached(left.record), since: left.record, path: "A.md", resolve: { _ in nil })
        #expect(again.document.text == left.document.text)
    }

    /// Two places of a template, a word of its own, OpenBean's tags and two lines of the user's, with values that often meet and comments beside
    /// some. The user's items and comments stay, a place's comment stands only beside its own value, and it stays as long as the place has a
    /// value that no other comment is beside.
    @Test func `no order of values gives a comment to another item`() {
        var generator = Generator(state: 1)
        let words = ["A", "B", "C", "D", ""]
        for run in 0..<4000 {
            func values() -> [String: String] { ["title": words.randomElement(using: &generator)!, "summary": words.randomElement(using: &generator)!] }
            func merge(_ text: String, _ record: NoteSyncRecord, _ values: [String: String], _ tags: [String]) -> NoteMerge {
                NoteDocument(text).merged(with: NoteContent(properties: [NoteProperty("tags", .list(tags))], sections: [], values: values), since: record, path: "A.md", resolve: { _ in nil })
            }
            var now = values(), commented = Set(["title", "summary", "fixed"].filter { _ in Int.random(in: 0..<3, using: &generator) > 0 })
            func item(_ value: String, _ name: String) -> String { "- \(value)" + (commented.contains(name) ? " # \(name)" : "") }
            let places = [item("{{title}}", "title"), item("{{summary}}", "summary"), item("C", "fixed")].shuffled(using: &generator).prefix(Int.random(in: 2...3, using: &generator))
            var names = Set(["title", "summary", "fixed"].filter { name in places.contains { $0.contains(name == "fixed" ? "- C" : "{{\(name)}}") } })
            names.formIntersection(commented)
            let hasFixed = places.contains { $0.hasPrefix("- C") }, shown = ["title", "summary"].filter { name in places.contains { $0.contains("{{\(name)}}") } }
            var template = "---\ntags:\n" + places.map { "  \($0)\n" }.joined() + "---\n", hasTwice = false
            let arranged = NoteArrangement(takingPropertiesFrom: &template, now)
            let empty = NoteSyncRecord(noteID: "1#0", path: "A.md", writing: NoteDocument(arranged.text), arranged: arranged, todoSections: [], resolve: { _ in nil })
            var last = merge(arranged.text, empty, now, ["own"]), log = [last.document.text], mine: [String] = []
            func lines() -> [String] { last.document.text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) } }
            for _ in 0..<6 {
                var text = last.document.text
                // The user adds a line, at the start or the end of the list.
                if mine.count < 2, Bool.random(using: &generator), let word = words.dropLast().randomElement(using: &generator) {
                    if lines().contains(where: { $0.hasPrefix("- \(word)") }) { hasTwice = true }
                    let line = "- \(word)" + (Bool.random(using: &generator) ? " # mine\(mine.count)" : "")
                    mine.append(line)
                    text = Bool.random(using: &generator) ? text.replacing("tags:\n", with: "tags:\n  \(line)\n") : String(text.dropLast(4)) + "  \(line)\n---\n"
                }
                let before = Set(lines()), old = now, tags = ["own"] + (Bool.random(using: &generator) ? ["B"] : [])
                now = values()
                last = merge(text, last.record, now, tags)
                log.append("\(now) \(tags)\n\(last.document.text)")
                let after = lines(), found = after.filter { $0.hasPrefix("- ") }.map { String($0.dropFirst(2).prefix { $0 != " " }) }
                let wanted = Set(shown.map { now[$0]! }.filter { !$0.isEmpty } + (hasFixed ? ["C"] : []) + tags + mine.map { String($0.dropFirst(2).prefix(1)) })
                #expect((hasTwice || found.count == Set(found).count) && Set(found) == wanted, "\(run) \(log.joined(separator: "\n"))")
                #expect(mine.filter { $0.contains("#") }.allSatisfy(after.contains), "\(run) \(log.joined(separator: "\n"))")
                // Which line is whose can't be told once an item stands there twice.
                if hasTwice { continue }
                for name in names {
                    func value(_ name: String, _ values: [String: String]) -> String { name == "fixed" ? "C" : values[name]! }
                    let new = value(name, now)
                    #expect(after.allSatisfy { !$0.hasSuffix("# \(name)") || $0 == "- \(new) # \(name)" }, "\(run) \(log.joined(separator: "\n"))")
                    let isAlone = !new.isEmpty && !names.contains { $0 != name && value($0, now) == new } && !mine.contains { $0.hasPrefix("- \(new) #") }
                    if isAlone, before.contains("- \(value(name, old)) # \(name)") { #expect(after.contains("- \(new) # \(name)"), "\(run) \(log.joined(separator: "\n"))") }
                }
            }
        }
    }

    private struct Generator: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return (state ^ (state >> 33)) &* 0xff51afd7ed558ccd
        }
    }

    /// The second round of values has none for the block. A deleted note's text has no values at all.
    @Test func `a part of the template keeps its place while its values are empty`() {
        let block = "{{summary}} {{key_points}}", empty = ["summary": "", "key_points": "", "title": "A"]
        func values(_ s: String) -> [String: String] { ["summary": s, "key_points": "", "title": "A"] }
        var arranged = NoteArrangement()
        for text in [block, "# {{title}}"] {
            arranged.fill(text, showing: ["summary", "key_points"], values("Old"))
            arranged.add("")
        }
        arranged.add("Mine\n")
        let record = NoteSyncRecord(noteID: "1#0", path: "A.md", writing: NoteDocument(arranged.text), arranged: arranged, todoSections: [], resolve: { _ in nil })
        func merge(_ text: String, _ record: NoteSyncRecord, _ values: [String: String]) -> NoteMerge {
            NoteDocument(text).merged(with: NoteContent(sections: [], values: values), since: record, path: "A.md", resolve: { _ in nil })
        }
        let gone = merge(arranged.text, record, empty)
        #expect(gone.document.text == arranged.text.replacing("Old \n", with: "").replacing("Old\n", with: ""))
        let back = merge(gone.document.text, gone.record, values("New"))
        #expect(back.document.text.replacing("New", with: "Old") == arranged.text, "\(back.document.text)")
        // One the user deletes meanwhile stays away.
        let deleted = gone.document.text.replacing("<!-- openbean:text-1 -->\n<!-- /openbean -->\n", with: "")
        #expect(deleted != gone.document.text && merge(deleted, gone.record, values("New")).document.text == deleted)
        let detached = NoteDocument(gone.document.text).merged(with: NoteDocument(gone.document.text).detached(gone.record), since: gone.record, path: "A.md", resolve: { _ in nil })
        #expect(detached.document.text == gone.document.text)
    }

    /// Both items belong to the template, and the second one's old value is the first one's new value.
    @Test(arguments: [
        ("B", "C", "", "  - B # title\n  - C # summary\n"), ("B", "A", "", "  - B # title\n  - A # summary\n"), ("B", "B", "", "  - B # summary\n"),
        ("", "A", "", "  - A # summary\n"), ("A", "C", "", "  - A # title\n  - C # summary\n"),
        // The user has the value already, on a line of their own.
        ("C", "D", "  - C # mine\n", "  - D # summary\n  - C # mine\n"),
    ]) func `each item of a list keeps the comment of its place in the template`(title: String, summary: String, mine: String, expected: String) {
        var template = "---\nlist:\n  - {{title}} # title\n  - {{summary}} # summary\n---\n"
        let arranged = NoteArrangement(takingPropertiesFrom: &template, ["title": "A", "summary": "B"])
        let record = NoteSyncRecord(noteID: "1#0", path: "A.md", writing: NoteDocument(arranged.text), arranged: arranged, todoSections: [], resolve: { _ in nil })
        let next = NoteDocument(arranged.text.replacing("# summary\n", with: "# summary\n" + mine))
            .merged(with: NoteContent(sections: [], values: ["title": title, "summary": summary]), since: record, path: "A.md", resolve: { _ in nil })
        #expect(next.document.text == "---\nlist:\n\(expected)---\n")
    }

    @Test func `text that the user changed or deleted stays that way, and text they put back changes again`() {
        func merge(_ text: String, _ record: NoteSyncRecord, _ title: String) -> NoteMerge {
            NoteDocument(text).merged(with: NoteContent(sections: [.init(key: "summary", heading: "Summary", body: "Short")], values: ["title": title]), since: record,
                                      path: "A.md", resolve: { _ in nil })
        }
        var arranged = NoteArrangement()
        for (n, text) in ["# {{title}}", "About {{title}}", "{{title}} again"].enumerated() {
            if n > 0 { arranged.add("") }
            arranged.fill(text, showing: ["summary"], ["title": "Old"])
        }
        let record = NoteSyncRecord(noteID: "1#0", path: "A.md", writing: NoteDocument(arranged.text), arranged: arranged, todoSections: [], resolve: { _ in nil })
        let edited = arranged.text.replacing("# Old", with: "# Mine").replacing("<!-- openbean:text-3 -->\nOld again\n<!-- /openbean -->", with: "")
        let changed = merge(edited, record, "New")
        #expect(changed.document.text == edited.replacing("About Old", with: "About New") && changed.newerSections.isEmpty)
        let back = merge(changed.document.text.replacing("# Mine", with: "# Old"), changed.record, "Newer").document.text
        #expect(back.contains("# Newer\n") && back.contains("About Newer\n") && !back.contains("again") && !back.contains("Short"), "\(back)")
    }

    /// The library takes the user's title in, so the template can't add to it.
    @Test func `the title is the library's`() {
        for own in ["title: My {{title}}", "title: Fixed\nopenbean_id: \"\"", "title:\nopenbean_id: 1\ntitle: again", "title: [a]"] {
            var template = "---\n\(own)\n---\n"
            #expect(NoteArrangement(takingPropertiesFrom: &template, ["title": "Garden"]).text == "---\ntitle: Garden\n---\n")
        }
    }

    @Test(arguments: [
        ("# Garden: [Open](openbean://open/1)", "# Garden:"), ("[Index](openbean://open/7) of [Open](openbean://open/1)", "[Index](openbean://open/7) of"),
        ("See openbean://open/12 and openbean://open/1", "See openbean://open/12 and"), ("- **App:** [Open](openbean://open/1)", "- **App:**"),
        ("[meeting] [Open [a]](openbean://open/1)", "[meeting]"), ("Mine <openbean://open/1>", "Mine"), ("> [Open](openbean://open/1)", nil),
        ("openbean://open/1", nil), ("- ", "- "), ("⭐ [Open](openbean://open/1)", "⭐"), ("✅ openbean://open/1", "✅"),
        ("❤️ <openbean://open/1>", "❤️"), ("| → [Open](openbean://open/1) |", nil), ("· + [Open](openbean://open/1)", nil),
    ] as [(String, String?)]) func `only the links to a recording go, and a line that had nothing else`(text: String, left: String?) {
        #expect(NoteDocument.withoutLinks(text, to: 1) == left)
    }
}
