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

    /// The transcript notes that may not stay: those of private conversations. When a recording holds private time, those of
    /// conversations that a new cut took away go too, because their text may be private now, and so do those with no line left.
    public func removing(_ ids: Set<String>) -> [String] {
        ids.filter { id in
            guard let ref = VaultID.conversation(ofTranscript: id), let file = library.files[ref.recording] else { return false }
            guard let c = library.entries[ref]?.conversation else { return file.holdsPrivate }
            return !writes(.transcript, c) || (file.holdsPrivate && library.transcripts[ref]?.isEmpty == true)
        }.sorted()
    }

    // MARK: A conversation

    private func conversation(_ ref: ConversationRef, _ entry: VaultSnapshot.Entry) -> VaultNote {
        let c = entry.conversation, label = c.label?.value ?? .personal
        let folder = names.folder(label == .work ? names.work : names.personal)
        return VaultNote(id: VaultID.conversation(ref), folder: folder, name: name(entry)) { [self] links in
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
        let template = NoteTemplate.withoutHelp(template.replacingOccurrences(of: "\r\n", with: "\n"))
        func names(_ text: String) -> [String] { NotePlaceholder.all(in: text).map(\.name) }
        func keys(_ names: [String]) -> Set<String> { Set(names.flatMap { Self.templateSections[$0] ?? [] }) }
        func chunks(_ text: String) -> [String] { NoteTemplate.chunks(of: text) { Self.templateSections[$0] != nil } }
        // All that the template has below the properties, also what this note doesn't show
        var whole = template.replacingOccurrences(of: #"\{\{[#/][a-z_]+\}\}"#, with: "", options: .regularExpression)
        _ = NoteArrangement(takingPropertiesFrom: &whole, values)
        let mentioned = keys(names(whole)), placing = keys(chunks(whole).compactMap(NoteTemplate.placeholder(aloneIn:)))
        var blocks = values, placed: Set<String> = []
        // Both are the same link.
        let hasTranscript = names(whole).contains("transcript")
        if hasTranscript { blocks["segments"] = "" }

        var body = NoteTemplate.keepingBlocks(template, blocks)
        var out = NoteArrangement(takingPropertiesFrom: &body, values)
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
            if text.components(separatedBy: "\n").contains(where: NoteDocument.isMarker) { out.add(text, filledWith: values) }
            else if names(text).contains(where: { values[$0] != nil }) { out.fill(text, showing: keys(names(text)).subtracting(placing), values) }
            else { out.add(text) }
        }
        out.unlisted = Set(sections.map(\.key)).subtracting(mentioned)
        return .init(NoteContent(sections: sections), arranged: out)
    }

    private func transcript(_ ref: ConversationRef, _ entry: VaultSnapshot.Entry, _ lines: [VaultSnapshot.Line]) -> VaultNote? {
        let c = entry.conversation, label = c.label?.value ?? .personal
        guard writes(.transcript, c), !lines.isEmpty else { return nil }
        let title = "\(entry.title) (\(names.transcript))"
        return VaultNote(id: VaultID.transcript(ref), folder: names.folder(names.transcripts), name: "\(name(entry)) (\(names.transcript))") { [self] links in
            let body = lines.map { line in
                let flag = line.marks.isEmpty ? "" : "⚑ " + line.marks.map { "[\(Summarizer.clock($0))] " }.joined()
                return "[\(Summarizer.clock(line.start))] \(flag)\(line.text)"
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
        let key = day.file.date
        return VaultNote(id: VaultID.day(key), folder: names.folder(names.diary), name: key) { [self] links in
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
            return Routing.standard(part, to: kind.routing, label: isPrivate ? .private : c?.label?.value, overheard: byRef[ref]?.wearerShare == 0)
        }
        func sources(_ refs: [ConversationRef]) -> String {
            let all = refs.compactMap { ref in clock(ref).map { link(to: ref, $0, links) } }
            return all.isEmpty ? "" : " (\(all.joined(separator: ", ")))"
        }
        let highlights = (diary?.highlights ?? []).map { item in
            "- \(item.text)" + (item.mine.map { " *(\($0 ? words.saidByMe : words.saidByOthers))*" } ?? "") + sources(item.refs)
        }
        let marks = file.marks.map { m in
            var line = "- **\((m.wallApprox ? "~" : "") + time(m.wall))** · " + link(to: m.ref, title(m.ref, byRef[m.ref]), links)
            if !m.quote.isEmpty, writes(.transcript, m.ref) { line += "\n  > " + m.quote.joined(separator: " ") }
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
        let todos = day.todos.filter { t in
            Routing.standard(todoFrom: t.places, to: kind.routing) { library.entries[$0]?.conversation }
        }
        let shown = file.status == .brief ? file.conversations : file.conversations.filter { $0.kind != "fragment" }
        let conversations = shown.map { c in
            let until = "\(clock(c.ref) ?? "")–\(time(c.wallEnd))"
            var text = "### \(until) \(title(c.ref, c))\(c.kind == "media" ? " (\(words.media))" : "")\(tags(c.ref))\n\n"
            if let s = c.summary, !s.isEmpty { text += s + " " }
            else if c.kind == nil, library.entries[c.ref]?.conversation.isPrivate == true { text += words.noSummary + " " }
            return text + link(to: c.ref, words.openNote, links)
        }
        return [
            .init(key: "overview", heading: words.overview, body: diary?.overview ?? ""),
            .init(key: "highlights", heading: words.highlights, body: highlights.joined(separator: "\n")),
            .init(key: "marks", heading: words.marked, body: marks.joined(separator: "\n")),
            .init(key: "decisions", heading: words.decisions, body: decisions.joined(separator: "\n")),
        ] + todoSections(todos) { origin(of: $0, on: file.date, links) } + [
            .init(key: "people", heading: words.people, body: people.joined(separator: ", ")),
            .init(key: "conversations", heading: words.conversations, body: conversations.joined(separator: "\n\n")),
        ]
    }

    /// Such as ` `work` `overheard``
    private func tags(_ ref: ConversationRef) -> String {
        guard let c = library.entries[ref]?.conversation else { return "" }
        return " `\((c.label?.value ?? .personal).rawValue)`" + (c.overheard ? " `overheard`" : "")
    }

    private func title(_ ref: ConversationRef, _ c: DayConversation?) -> String { library.entries[ref]?.title ?? c?.title ?? words.transcript }

    /// To the conversation's note, or to the app when it has none
    private func link(to ref: ConversationRef, _ label: String, _ links: NoteLinks) -> String {
        links.link(to: VaultID.conversation(ref), label: label)?.description
            ?? appLink(label, ref.recording)
    }

    private func appLink(_ label: String, _ recording: UInt32) -> String {
        "[\(label.replacingOccurrences(of: "[", with: "(").replacingOccurrences(of: "]", with: ")"))](openbean://open/\(recording))"
    }

    // MARK: To-dos

    private func openTodos(_ todos: [ListedTodo]) -> VaultNote {
        VaultNote(id: VaultID.openTodos, folder: NoteNames.root, name: names.openTodos) { [self] links in
            // Nobody said whose it is, but somebody was named.
            func isMine(_ t: ListedTodo) -> Bool { t.mine ?? (t.owner ?? "").isEmpty }
            let mine = todos.filter(isMine), others = todos.filter { !isMine($0) }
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
        if let ref = place.conversation { return ref }
        return library.entries.filter { $0.key.recording == place.recording }.min { $0.value.conversation.from < $1.value.conversation.from }?.key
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

    /// The template's text in parts that can have markers around them: a blank line, a heading, a placeholder for a section on a line of
    /// its own, or a paragraph, list, quote, table, piece of code or comment as a whole. A marker from another note stands alone, unless
    /// it is in code or in a comment.
    static func chunks(of text: String, isSection: (String) -> Bool) -> [String] {
        let lines = text.components(separatedBy: "\n")
        var out: [[String]] = []
        /// Whether the next line can go on with the last part
        var isOpen = false
        /// What ends the code or the comment that the lines are in
        var end: String?
        for (i, line) in lines.enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let mark = end {
                out[out.count - 1].append(line)
                if mark == "-->" ? line.contains(mark) : trimmed.hasPrefix(mark) && trimmed.allSatisfy({ $0 == mark.first }) { end = nil }
                continue
            }
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                end = String(trimmed.prefix { $0 == trimmed.first })
            } else if let start = line.range(of: "<!--", options: .backwards), !line[start.upperBound...].contains("-->") {
                end = "-->"
            }
            // An indented line after a blank one goes on with a list.
            let next = lines[(i + 1)...].first { !$0.allSatisfy(\.isWhitespace) }
            let isGap = trimmed.isEmpty && !(isOpen && next?.first?.isWhitespace == true)
            let isAlone = isGap || NoteDocument.isMarker(line) || end == nil && (placeholder(aloneIn: line).map(isSection) == true || isHeading(trimmed))
            if isOpen, !isAlone { out[out.count - 1].append(line) } else { out.append([line]) }
            isOpen = !isAlone
        }
        return out.map { $0.joined(separator: "\n") }
    }

    private static func isHeading(_ line: String) -> Bool { line.range(of: #"^#{1,6}(\s|$)"#, options: .regularExpression) != nil }
}
