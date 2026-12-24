// SPDX-License-Identifier: Apache-2.0

import Foundation
import OpenBeanLibrary

/// Writes the text of every note OpenBean keeps in a user's folder.
public struct VaultNotes: Sendable {
    let library: VaultSnapshot
    let names: NoteNames
    let kind: NoteDestination.Kind
    let words: VaultWords

    public init(_ library: VaultSnapshot, names: NoteNames, kind: NoteDestination.Kind, words: VaultWords) {
        self.library = library
        self.names = names
        self.kind = kind
        self.words = words
    }

    /// In the order they are written. Earlier conversations get a name first.
    public var all: [VaultNote] {
        let entries = library.conversations.compactMap { ref in library.entries[ref].map { (ref, $0) } }
            .sorted { ($0.1.conversation.wallStart, $0.0) < ($1.1.conversation.wallStart, $1.0) }
        return entries.flatMap { ref, entry in
            [conversation(ref, entry)] + (library.transcripts[ref].flatMap { transcript(ref, entry, $0) }.map { [$0] } ?? [])
        } + library.days.map(diary) + (library.openTodos.map { [openTodos($0)] } ?? [])
    }

    // MARK: A conversation

    private func conversation(_ ref: ConversationRef, _ entry: VaultSnapshot.Entry) -> VaultNote {
        let c = entry.conversation, label = c.label?.value ?? .personal
        let folder = names.folder(label == .work ? names.work : names.personal)
        return VaultNote(id: VaultID.conversation(ref), folder: folder, name: name(entry), canMove: library.movable.contains(ref)) { [self] links in
            let properties = [
                NoteProperty("title", .text(entry.title)), NoteProperty("type", .text("conversation")),
                NoteProperty("date", .text(format(c.wallStart, "yyyy-MM-dd"))),
                NoteProperty("start", .text(time(c.wallStart))), NoteProperty("end", .text(time(c.wallEnd))),
                NoteProperty("label", .text(label.rawValue)),
                NoteProperty("recording_id", .text(String(ref.recording))), NoteProperty("conversation", .text(String(ref.uid))),
                NoteProperty("source", .text("openbean")), NoteProperty("openbean_id", .text(VaultID.conversation(ref))),
                NoteProperty("tags", .list(["recording", label.rawValue] + (c.overheard ? ["overheard"] : []))),
            ]
            let sections = conversationSections(ref, entry, links)
            let values = templateValues(ref, entry, sections)
            var text = library.template.map { arranged($0, values, sections) } ?? .init(NoteContent(sections: sections))
            text.content.properties = properties
            // The note can have text from a template that is gone.
            text.content.values = values
            return text
        }
    }

    private func conversationSections(_ ref: ConversationRef, _ entry: VaultSnapshot.Entry, _ links: NoteLinks) -> [NoteContent.Section] {
        let c = entry.conversation
        let diary = links.link(to: VaultID.day(entry.day), label: "\(words.diary) \(entry.day)", byPath: true)
        let open = appLink(words.openInApp, ref.recording)
        let summary = c.edits?.summary?.value ?? c.summary?.summary ?? ""
        let keyPoints = c.edits?.keyPoints?.value ?? c.summary?.keyPoints ?? []
        let decisions = c.edits?.decisions?.value ?? c.summary?.decisions ?? []
        let transcript = writes(.transcript, c) ? links.link(to: VaultID.transcript(ref), label: words.fullTranscript)?.description : words.privateTranscript
        let todos = writes(.todos, c) ? library.todos[ref] ?? [] : []
        return [
            .init(key: "links", body: ([open] + (diary.map { [$0.description] } ?? [])).joined(separator: " · ")),
            .init(key: "summary", heading: words.summary, body: summary.isEmpty && c.isPrivate && c.kind == nil ? words.noSummary : summary),
            .init(key: "key_points", heading: words.keyPoints, body: bullets(keyPoints)),
            .init(key: "decisions", heading: words.decisions, body: bullets(decisions)),
        ] + todoSections(todos) { todo in
            guard let origin = home(of: todo), origin != ref else { return nil }
            return links.link(to: VaultID.conversation(origin), label: words.mentionedAgain)
        } + [.init(key: "transcript", heading: words.transcript, body: transcript ?? "")]
    }

    /// The sections that each placeholder in the template stands for
    private static let templateSections = ["summary": ["summary"], "key_points": ["key_points"], "action_items": ["my_todos", "other_todos"],
                                           "link": ["links"], "transcript": ["transcript"], "segments": ["transcript"]]

    /// The plain text for each placeholder
    private func templateValues(_ ref: ConversationRef, _ entry: VaultSnapshot.Entry, _ sections: [NoteContent.Section]) -> [String: String] {
        let c = entry.conversation
        var values = NoteTemplate.Values(title: entry.title, start: c.wallStart, duration: c.duration, recordingID: ref.recording, summary: nil,
                                         lines: [], timeZone: library.timeZone).dictionary
        for (name, keys) in Self.templateSections {
            values[name] = keys.compactMap { key in sections.first { $0.key == key }?.body }.filter { !$0.isEmpty }.joined(separator: "\n")
        }
        values["link"] = appLink(words.openInApp, ref.recording)
        return values
    }

    /// The user's `note-template.md`. It has headings of its own. A placeholder on a line of its own becomes a section, and any other one its
    /// plain text.
    private func arranged(_ template: String, _ values: [String: String], _ sections: [NoteContent.Section]) -> VaultNote.Text {
        let template = NoteTemplate.withoutHelp(template.replacingOccurrences(of: "\r\n", with: "\n"), keepingMarkers: true)
        func names(_ text: String) -> [String] { NotePlaceholder.all(in: text).map(\.name) }
        func keys(_ names: [String]) -> Set<String> { Set(names.flatMap { Self.templateSections[$0] ?? [] }) }
        func chunks(_ text: String) -> [String] { NoteTemplate.chunks(of: text) { Self.templateSections[$0] != nil } }
        // All that the template has below the properties, also what this note doesn't show
        var whole = template.replacingOccurrences(of: #"\{\{[#/][a-z_]+\}\}"#, with: "", options: .regularExpression)
        _ = NoteArrangement(takingPropertiesFrom: &whole, values)
        // What stands only in code or a comment that OpenBean fills in once has its place there.
        func mentionedNames(in body: String) -> [String] { chunks(body).filter { !NoteTemplate.hasMarkerLine($0) }.flatMap(names) }
        func mentions(in body: String) -> Set<String> { keys(mentionedNames(in: body)) }
        var mentioned = mentions(in: whole)
        var placed: Set<String> = []
        // Both are the same link, so a block that shows only the second one goes where the note's text shows the first one. Any other block
        // with that condition stays.
        let withoutRepeated = template.replacing(#/(?s)\{\{#segments\}\}(.*?)\{\{/segments\}\}/#) { block in
            Set(names(String(block.1))) == ["segments"] ? "{{#repeated}}\(block.1){{/repeated}}" : String(block.0)
        }
        func filled(_ template: String, _ values: [String: String]) -> (properties: NoteArrangement, body: String) {
            var body = NoteTemplate.keepingBlocks(template, values)
            return (NoteArrangement(takingPropertiesFrom: &body, values), body)
        }

        var (out, body) = filled(template, values)
        let hasTranscript = mentionedNames(in: body).contains("transcript")
        if hasTranscript { body = filled(withoutRepeated, values).body }
        // A repeated link has no place, because the note's text shows it already.
        func standing(in body: String, isRepeated: Bool) -> Set<String> {
            keys(chunks(body).compactMap(NoteTemplate.placeholder(aloneIn:)).filter { $0 != "segments" || !isRepeated })
        }
        let placing = standing(in: whole, isRepeated: hasTranscript)
        for text in chunks(body) {
            if let name = NoteTemplate.placeholder(aloneIn: text), let wanted = Self.templateSections[name] {
                if hasTranscript, name == "segments" {
                    out.add("")
                    continue
                }
                if placed.isDisjoint(with: wanted) {
                    placed.formUnion(wanted)
                    out.place(sections.filter { wanted.contains($0.key) })
                    continue
                }
            }
            if NoteTemplate.hasMarkerLine(text) { out.add(text, filledWith: values) }
            else if names(text).contains(where: { values[$0] != nil }) { out.fill(text, showing: keys(names(text)).subtracting(placing), values) }
            else { out.add(text) }
        }
        // The conditions around each section. The values can change, so it doesn't matter which ones are met now. The section's own
        // placeholder is no condition, because the section comes with its text. A text that comes under some of them can show the link too, and
        // the segments repeat it there.
        let changing = Self.templateSections.keys.filter { template.contains("{{#\($0)}}") }.sorted()
        var shown: [Set<String>: Set<String>] = [:]
        func shows(_ key: String, with names: Set<String>) -> Bool {
            let met = names.intersection(changing)
            if let keys = shown[met] { return keys.contains(key) }
            let values = values.merging(changing.map { ($0, met.contains($0) ? "x" : "") }) { $1 }
            var body = filled(template, values).body
            let isRepeated = hasTranscript || mentionedNames(in: body).contains("transcript")
            if isRepeated { body = filled(withoutRepeated, values).body }
            // A text that shows a section with a place of its own doesn't bring it there. The note's text stays, so a link that it
            // repeats now has no place later either.
            shown[met] = standing(in: body, isRepeated: isRepeated).union(mentions(in: body).subtracting(standing(in: whole, isRepeated: isRepeated)))
            return shown[met]!.contains(key)
        }
        for key in mentioned {
            let own = Set(Self.templateSections.filter { $0.value.contains(key) }.keys)
            let sets = changing.filter { !own.contains($0) }.reduce([Set<String>()]) { sets, name in sets + sets.map { $0.union([name]) } }
            var conditions: [Set<String>] = []
            for others in sets.sorted(by: { $0.count < $1.count }) where !conditions.contains(where: others.isSuperset) && shows(key, with: own.union(others)) {
                conditions.append(others)
            }
            if conditions.isEmpty { mentioned.remove(key) } else if conditions != [[]] { out.conditions[key] = conditions }
        }
        out.unlisted = Set(sections.map(\.key)).subtracting(mentioned)
        return .init(NoteContent(sections: sections), arranged: out)
    }

    private func transcript(_ ref: ConversationRef, _ entry: VaultSnapshot.Entry, _ lines: [VaultSnapshot.Line]) -> VaultNote? {
        let c = entry.conversation, label = c.label?.value ?? .personal
        guard writes(.transcript, c) else { return nil }
        let title = "\(entry.title) (\(names.transcript))", hasWords = lines.contains { !$0.text.isEmpty }
        // A conversation without words needs no transcript note. One that is there loses the old words.
        return VaultNote(id: VaultID.transcript(ref), folder: names.folder(names.transcripts), name: "\(name(entry)) (\(names.transcript))",
                         updatesOnly: !hasWords,
                         // Without words it keeps their times, and still goes when they are private.
                         quotes: hasWords ? library.quotes(ref.recording, lines) : [library.privacy.quote(ref.recording, lines.map(\.time))]) { [self] links in
            let body = !hasWords ? "" : lines.map { line in
                let flag = line.marks.isEmpty ? "" : "⚑ " + line.marks.map { "[\(Summarizer.clock($0))] " }.joined()
                return "[\(Summarizer.clock(line.time.lowerBound))] \(flag)\(line.text)"
            }.joined(separator: "\n\n")
            return .init(NoteContent(properties: [
                NoteProperty("title", .text(title)), NoteProperty("type", .text("transcript")),
                NoteProperty("date", .text(format(c.wallStart, "yyyy-MM-dd"))), NoteProperty("label", .text(label.rawValue)),
                NoteProperty("recording_id", .text(String(ref.recording))), NoteProperty("conversation", .text(String(ref.uid))),
                NoteProperty("source", .text("openbean")), NoteProperty("openbean_id", .text(VaultID.transcript(ref))),
                NoteProperty("tags", .list(["transcript"])),
            ], sections: [
                .init(key: "links", body: links.link(to: VaultID.conversation(ref), label: words.backToConversation)?.description ?? ""),
                .init(key: "transcript", heading: words.transcript, body: body),
            ]))
        }
    }

    // MARK: A day

    private func diary(_ day: VaultSnapshot.Day) -> VaultNote {
        let key = day.file.date, quotes = day.file.marks.flatMap { library.quotes($0.ref.recording, day.quotes[$0] ?? []) }
        return VaultNote(id: VaultID.day(key), folder: names.folder(names.diary), name: key, quotes: quotes) { [self] links in
            .init(NoteContent(properties: [
                NoteProperty("title", .text(key)), NoteProperty("type", .text("diary")), NoteProperty("date", .text(key)),
                NoteProperty("source", .text("openbean")), NoteProperty("openbean_id", .text(VaultID.day(key))), NoteProperty("tags", .list(["diary"])),
            ], sections: diarySections(day, links)))
        }
    }

    private func diarySections(_ day: VaultSnapshot.Day, _ links: NoteLinks) -> [NoteContent.Section] {
        let file = day.file, diary = file.diary
        let byRef = Dictionary(file.conversations.map { ($0.ref, $0) }) { a, _ in a }
        func clock(_ ref: ConversationRef) -> String? { byRef[ref].map { ($0.wallApprox ? "~" : "") + time($0.wallStart) } }
        // The day can be older than the cut, so a conversation that shares its time with a private one now counts as private. So
        // does one whose recording is gone, because nobody knows its label.
        func writes(_ part: ConversationPart, _ ref: ConversationRef) -> Bool {
            let c = library.entries[ref]?.conversation, isPrivate = byRef[ref].flatMap { library.files[ref.recording]?.isPrivate($0) } ?? true
            return Routing.standard(part, to: kind.routing, label: isPrivate ? .private : c?.label?.value, overheard: c?.overheard ?? (byRef[ref]?.wearerShare == 0))
        }
        func sources(_ refs: [ConversationRef]) -> String {
            let all = refs.compactMap { ref in clock(ref).map { link(to: ref, $0, links) ?? $0 } }
            return all.isEmpty ? "" : " (\(all.joined(separator: ", ")))"
        }
        let highlights = (diary?.highlights ?? []).map { item in
            "- \(item.text)" + (item.mine.map { " *(\($0 ? words.saidByMe : words.saidByOthers))*" } ?? "") + sources(item.refs)
        }
        let marks = file.marks.map { m in
            let label = title(m.ref, byRef[m.ref])
            var line = "- **\((m.wallApprox ? "~" : "") + time(m.wall))** · " + (link(to: m.ref, label, links) ?? label)
            if let quote = day.quotes[m], !quote.isEmpty { line += "\n  > " + quote.map(\.text).joined(separator: " ") }
            return line
        }
        let decisions = (diary?.decisions ?? []).map { item in
            var seen = Set<String>()
            return "- \(item.text)" + sources(item.refs) + item.refs.map(tags).filter { !$0.isEmpty && seen.insert($0).inserted }.joined()
        }
        let people = (diary?.people ?? []).compactMap { person -> String? in
            let refs = person.refs.filter { writes(.people, $0) }
            return refs.isEmpty && !person.refs.isEmpty ? nil : person.name + sources(refs)
        }
        let shown = file.status == .brief ? file.conversations : file.conversations.filter { $0.kind != "fragment" }
        let conversations = shown.map { c in
            let until = "\(clock(c.ref) ?? "")–\(time(c.wallEnd))"
            let heading = "### \(until) \(title(c.ref, c))\(c.kind == "media" ? " (\(words.media))" : "")\(tags(c.ref))"
            var text = c.summary ?? ""
            if text.isEmpty, c.kind == nil, library.entries[c.ref]?.conversation.isPrivate == true { text = words.noSummary }
            let below = [text, link(to: c.ref, words.openNote, links) ?? ""].filter { !$0.isEmpty }.joined(separator: " ")
            return below.isEmpty ? heading : heading + "\n\n" + below
        }
        return [
            .init(key: "overview", heading: words.overview, body: diary?.overview ?? ""),
            .init(key: "highlights", heading: words.highlights, body: highlights.joined(separator: "\n")),
            .init(key: "marks", heading: words.marked, body: marks.joined(separator: "\n")),
            .init(key: "decisions", heading: words.decisions, body: decisions.joined(separator: "\n")),
        ] + todoSections(routed(day.todos)) { origin(of: $0, on: file.date, links) } + [
            .init(key: "people", heading: words.people, body: people.joined(separator: ", ")),
            .init(key: "conversations", heading: words.conversations, body: conversations.joined(separator: "\n\n")),
        ]
    }

    /// Such as ` `work` `overheard``
    private func tags(_ ref: ConversationRef) -> String {
        guard let c = library.entries[ref]?.conversation else { return "" }
        return " `\((c.label?.value ?? .personal).rawValue)`" + (c.overheard ? " `overheard`" : "")
    }

    private func title(_ ref: ConversationRef, _ c: DayConversation?) -> String { library.entries[ref]?.title ?? c?.title ?? words.untitled }

    /// To the conversation's note, or to the app when it has none. Nil when the recording is gone too.
    private func link(to ref: ConversationRef, _ label: String, _ links: NoteLinks) -> String? {
        links.link(to: VaultID.conversation(ref), label: label)?.description
            ?? (library.deleted.contains(ref.recording) ? nil : appLink(label, ref.recording))
    }

    private func appLink(_ label: String, _ recording: UInt32) -> String {
        "[\(label.replacingOccurrences(of: "[", with: "(").replacingOccurrences(of: "]", with: ")"))](openbean://open/\(recording))"
    }

    // MARK: To-dos

    private func openTodos(_ todos: [ListedTodo]) -> VaultNote {
        VaultNote(id: VaultID.openTodos, folder: NoteNames.root, name: names.openTodos) { [self] links in
            // Nobody said whose it is, but somebody was named.
            func isMine(_ t: ListedTodo) -> Bool { t.mine ?? (t.owner ?? "").isEmpty }
            let all = routed(todos), mine = all.filter(isMine), others = all.filter { !isMine($0) }
            func lines(_ all: [ListedTodo], namesOwner: Bool) -> String {
                all.map { line($0, namesOwner: namesOwner, origin: origin(of: $0, on: nil, links)) }.joined(separator: "\n")
            }
            let groups = Dictionary(grouping: others) { $0.owner ?? "" }.sorted { $0.key.localizedStandardCompare($1.key) == .orderedAscending }
            let waiting = groups.map { owner, all in (owner.isEmpty ? "" : "### \(owner)\n\n") + lines(all, namesOwner: false) }
            return .init(NoteContent(properties: [
                NoteProperty("title", .text(names.openTodos)), NoteProperty("type", .text("todos")), NoteProperty("source", .text("openbean")),
                NoteProperty("openbean_id", .text(VaultID.openTodos)), NoteProperty("tags", .list(["todos"])),
            ], sections: [
                .init(key: "my_todos", heading: words.myTodos, body: lines(mine, namesOwner: true), holdsTodos: true),
                .init(key: "other_todos", heading: words.waitingFor, body: waiting.joined(separator: "\n\n"), holdsTodos: true),
            ]))
        }
    }

    private func routed(_ todos: [ListedTodo]) -> [ListedTodo] {
        todos.filter { t in Routing.standard(todoFrom: t.places, to: kind.routing) { library.entries[$0]?.conversation } }
    }

    private func todoSections(_ todos: [ListedTodo], origin: (ListedTodo) -> NoteLink?) -> [NoteContent.Section] {
        let mine = todos.filter { $0.mine == true }, others = todos.filter { $0.mine != true }
        func lines(_ all: [ListedTodo]) -> String { all.map { line($0, namesOwner: true, origin: origin($0)) }.joined(separator: "\n") }
        return [
            .init(key: "my_todos", heading: words.myTodos, body: lines(mine), holdsTodos: true),
            .init(key: "other_todos", heading: mine.isEmpty ? words.todos : words.otherTodos, body: lines(others), holdsTodos: true),
        ]
    }

    /// A to-do without a record can't be ticked, so it gets no checkbox.
    private func line(_ todo: ListedTodo, namesOwner: Bool, origin: NoteLink?) -> String {
        let text = namesOwner ? todo.line : todo.text
        guard let record = todo.record else { return bullets([text]) }
        return TodoLine(text: text, status: record.status, due: record.due.value, id: record.id, origin: origin).description
    }

    /// The conversation whose note has the first line of this to-do
    private func home(of todo: ListedTodo) -> ConversationRef? {
        guard case let .said(place) = todo.record?.origin else { return nil }
        return place.conversation ?? library.home(ofRecording: place.recording)
    }

    /// The time of the conversation a to-do comes from, with the date unless it is the note's own day
    private func origin(of todo: ListedTodo, on day: String?, _ links: NoteLinks) -> NoteLink? {
        guard let ref = home(of: todo), let entry = library.entries[ref] else { return nil }
        let start = entry.conversation.wallStart
        return links.link(to: VaultID.conversation(ref), label: entry.day == day ? time(start) : format(start, "yyyy-MM-dd HH:mm"))
    }

    // MARK: Small parts

    private func writes(_ part: ConversationPart, _ c: Conversation) -> Bool {
        Routing.standard(part, to: kind.routing, label: c.label?.value, overheard: c.overheard)
    }

    private func name(_ entry: VaultSnapshot.Entry) -> String { "\(format(entry.conversation.wallStart, "yyyy-MM-dd HHmm")) \(NoteTemplate.sanitize(entry.title))" }
    private func bullets(_ items: [String]) -> String {
        items.map { "- " + $0.split(whereSeparator: \.isNewline).joined(separator: " ") }.joined(separator: "\n")
    }

    private func time(_ date: Date) -> String { format(date, "HH:mm") }
    private func format(_ date: Date, _ pattern: String) -> String { NoteTemplate.format(date, pattern, library.timeZone) }
}

extension NoteTemplate {
    /// The placeholder that is all there is on the line
    static func placeholder(aloneIn line: String) -> String? {
        let line = line.trimmingCharacters(in: .whitespaces), found = NotePlaceholder.all(in: line)
        return found.first?.range == line.startIndex..<line.endIndex ? found[0].name : nil
    }

    static func hasMarkerLine(_ text: String) -> Bool { text.components(separatedBy: "\n").contains(where: NoteDocument.isMarker) }

    /// The template's text in parts that can have markers around them: a blank line, a heading, a placeholder for a section on a line of
    /// its own, or a paragraph, list, quote, table, piece of code or comment as a whole. A marker from another note stands alone. Code or a
    /// comment around one is a part of its own.
    static func chunks(of text: String, isSection: (String) -> Bool) -> [String] {
        let lines = text.components(separatedBy: "\n")
        var out: [[String]] = []
        /// Whether the next line can go on with the last part
        var isOpen = false
        var next = 0
        while next < lines.count {
            let i = next, line = lines[i], trimmed = line.trimmingCharacters(in: .whitespaces)
            if let end = endOfCode(in: lines, from: i) {
                let part = Array(lines[i...end]), isAlone = part.contains(where: NoteDocument.isMarker)
                if isOpen, !isAlone { out[out.count - 1] += part } else { out.append(part) }
                isOpen = !isAlone
                next = end + 1
                continue
            }
            next = i + 1
            // An indented line after a blank one goes on with a list.
            let below = lines[next...].first { !$0.allSatisfy(\.isWhitespace) }
            let isGap = trimmed.isEmpty && !(isOpen && below?.first?.isWhitespace == true)
            let isAlone = isGap || NoteDocument.isMarker(line) || placeholder(aloneIn: line).map(isSection) == true || isHeading(trimmed)
            if isOpen, !isAlone { out[out.count - 1].append(line) } else { out.append([line]) }
            isOpen = !isAlone
        }
        return out.map { $0.joined(separator: "\n") }
    }

    /// The last line of the code or the comment that starts on a line and goes on below it
    private static func endOfCode(in lines: [String], from i: Int) -> Int? {
        let line = lines[i], trimmed = line.trimmingCharacters(in: .whitespaces), rest = lines[(i + 1)...]
        if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
            let fence = trimmed.prefix { $0 == trimmed.first }
            return rest.firstIndex {
                let s = $0.trimmingCharacters(in: .whitespaces)
                return s.hasPrefix(fence) && s.allSatisfy { $0 == fence.first }
            } ?? lines.count - 1
        }
        guard let start = line.range(of: "<!--", options: .backwards), !line[start.upperBound...].contains("-->") else { return nil }
        return rest.firstIndex { $0.contains("-->") } ?? lines.count - 1
    }

    private static func isHeading(_ line: String) -> Bool { line.range(of: #"^#{1,6}(\s|$)"#, options: .regularExpression) != nil }
}
