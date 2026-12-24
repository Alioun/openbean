// SPDX-License-Identifier: Apache-2.0

import Foundation
import OpenBeanLibrary

/// What the notes in a user's folder need from the library
@MainActor
public protocol VaultSource {
    var todos: TodoStore { get }
    /// Nil for a recording that isn't here or has no transcript, and for a dictation
    func recording(_ id: UInt32) -> VaultRecording?
    /// The recording's `segments.json`
    func conversationFile(_ id: UInt32) -> ConversationFile?
    /// Nil while nobody can tell which lines are voice typing
    func transcript(_ id: UInt32) -> VaultTranscript?
    /// The diary of a day such as `2026-12-18`
    func day(_ key: String) -> DayFile?
}

public struct VaultRecording: Sendable {
    public var start: Date
    public var title: String?
    /// The summary of the recording as a whole
    public var summary: RecordingSummary?
    /// The time that `summary` doesn't cover, in seconds from the start. Nil when nobody noted it.
    public var leftOut: [ClosedRange<Double>]?

    public init(start: Date, title: String? = nil, summary: RecordingSummary? = nil, leftOut: [ClosedRange<Double>]? = nil) {
        self.start = start
        self.title = title
        self.summary = summary
        self.leftOut = leftOut
    }
}

public struct VaultTranscript: Sendable {
    /// As transcribed. The conversations count these lines.
    public var spoken: [ConversationFile.Line]
    /// The same lines as the user reads them, with their speakers. Empty where nothing is left to read.
    public var shown: [String]
    /// Seconds from the start of the recording
    public var marks: [Double]
    /// The lines that are voice typing
    public var dictated: Set<Int>

    public init(spoken: [ConversationFile.Line], shown: [String], marks: [Double] = [], dictated: Set<Int> = []) {
        self.spoken = spoken
        self.shown = shown
        self.marks = marks
        self.dictated = dictated
    }
}

/// Reads what changed notes need from the library, and hands it to the writer.
@MainActor
public struct VaultReader {
    let source: any VaultSource
    let coverage: VaultCoverage
    let boundary: DayBoundary
    let words: VaultWords
    /// The user's `note-template.md`, if they changed it
    let template: String?
    /// How many to-dos a day lists
    let todoCap: Int?
    let now: Date

    public init(_ source: any VaultSource, coverage: VaultCoverage, boundary: DayBoundary, words: VaultWords, template: String? = nil,
                todoCap: Int? = nil, now: Date = Date()) {
        self.source = source
        self.coverage = coverage
        self.boundary = boundary
        self.words = words
        self.template = template
        self.todoCap = todoCap
        self.now = now
    }

    /// Writes one part of the backlog to the user's folder. Returns the destination too, whose folder may have moved.
    public func write(_ backlog: inout VaultBacklog, to destination: NoteDestination, with sync: VaultSync) async throws -> (report: VaultReport, destination: NoteDestination)? {
        guard let work = backlog.next() else { return nil }
        let (library, skipped) = await snapshot(for: work)
        let notes = VaultNotes(library, names: destination.names, kind: destination.kind, words: words)
        let result = try await sync.sync(destination, removing: { notes.removing($0) }, detaching: { ids in
            ids.filter { id in VaultID.recording(of: id).map(work.deleted.contains) ?? false }.sorted()
        }, notes: { notes.all })
        backlog.finish(result.report, notes: Set(notes.all.map(\.id)), checked: Set(library.files.keys), skipped: skipped)
        return result
    }

    /// `skipped` has the recordings that can't be read right now.
    func snapshot(for work: VaultBacklog.Work) async -> (library: VaultSnapshot, skipped: Set<UInt32>) {
        var library = VaultSnapshot(timeZone: boundary.calendar.timeZone), skipped = Set<UInt32>(), days = work.days
        library.template = template

        let changed = work.recordings.sorted().filter { id in source.recording(id).map { coverage.covers(recording: id, from: $0.start) } ?? false }
        for id in changed {
            await Task.yield()
            guard name(id, in: &library) else { skipped.insert(id); continue }
            guard let transcript = source.transcript(id) else { skipped.insert(id); continue }
            for (ref, lines) in lines(of: id, in: transcript, library) {
                library.conversations.insert(ref)
                library.transcripts[ref] = lines
            }
        }
        // A new mention changes a to-do in the notes that list it already.
        let listing = Set(changed.flatMap { source.todos.todos(ofRecording: $0) }.flatMap(\.mentions).map(\.place.recording)).subtracting(changed)
        for id in listing.sorted() where name(id, in: &library) { addKnown(library.entries.keys.filter { $0.recording == id }, to: &library) }

        for (ref, entry) in library.entries where library.conversations.contains(ref) { days.insert(entry.day) }
        for key in days.sorted() {
            await Task.yield()
            guard let file = source.day(key) else { continue }
            let recordings = Set(file.conversations.map(\.ref.recording))
            guard coverage.covers(day: key, starts: Dictionary(uniqueKeysWithValues: recordings.compactMap { id in source.recording(id).map { (id, $0.start) } })) else { continue }
            for id in recordings { name(id, in: &library) }
            let refs = file.conversations.map(\.ref)
            library.days.append(.init(file, todos: listed(in: refs.flatMap { places(of: $0, in: library) }, day: key, cap: todoCap)))
            // Their notes link to the day's.
            addKnown(refs, to: &library)
        }

        if source.todos.isReadable { library.openTodos = openTodos(in: &library) }
        for ref in library.conversations { library.todos[ref] = listed(in: places(of: ref, in: library)) }
        return (library, skipped)
    }

    /// Adds a recording's conversations, so that notes can name them. False when nobody knows them right now.
    @discardableResult
    private func name(_ id: UInt32, in library: inout VaultSnapshot) -> Bool {
        if library.files[id] != nil { return true }
        guard let recording = source.recording(id), let file = source.conversationFile(id), file.damage == nil else { return false }
        library.files[id] = file
        let isOnly = file.segments.count == 1
        for var c in file.segments {
            // The summary can also be about private speech that a new transcript lacks.
            if isOnly, c.summary == nil, let s = recording.summary, !c.sharesTime(with: recording.leftOut),
               c.isPrivate || file.isFreeOfPrivate(leavingOut: recording.leftOut) {
                c.summary = ConversationSummary(title: s.title, summary: s.summary, keyPoints: s.keyPoints)
            }
            library.entries[ConversationRef(recording: id, uid: c.uid)] = .init(
                c, title: VaultSnapshot.title(of: c, recording: recording.title, isOnly: isOnly, fallback: words.untitled),
                day: DayFile.key(boundary.day(of: c.wallStart), calendar: boundary.calendar))
        }
        return true
    }

    /// Takes the conversations that have notes already into the run.
    private func addKnown(_ refs: [ConversationRef], to library: inout VaultSnapshot) {
        library.conversations.formUnion(refs.filter { library.entries[$0] != nil && coverage.known.contains(VaultID.conversation($0)) })
    }

    /// What each conversation of a recording may show. Nil for one that was cut from another transcript than this one, and
    /// nothing at all when nobody can tell which of its lines are private.
    private func lines(of id: UInt32, in transcript: VaultTranscript, _ library: VaultSnapshot) -> [(ref: ConversationRef, lines: [VaultSnapshot.Line]?)] {
        guard let file = library.files[id] else { return [] }
        let marks = MarkPlacement.byLine(transcript.marks, spans: transcript.spoken.map { ($0.start, $0.end) })
        let hidden = file.privateLines(in: transcript.spoken).union(transcript.dictated)
        return file.segments.map { c in
            let ref = ConversationRef(recording: id, uid: c.uid)
            guard c.isCut(from: transcript.spoken) else { return (ref, file.holdsPrivate ? [] : nil) }
            return (ref, c.spokenLines.filter { !hidden.contains($0) && transcript.shown.indices.contains($0) }.compactMap { i in
                transcript.shown[i].isEmpty && marks[i] == nil ? nil : .init(start: transcript.spoken[i].start, text: transcript.shown[i], marks: marks[i] ?? [])
            })
        }
    }

    private func places(of ref: ConversationRef, in library: VaultSnapshot) -> [TodoPlace] {
        [.conversation(ref)] + (library.home(ofRecording: ref.recording) == ref ? [.recording(ref.recording)] : [])
    }

    private func listed(in places: [TodoPlace], day: String? = nil, cap: Int? = nil) -> [ListedTodo] {
        source.todos.listed(in: places, day: day, cap: cap) { id in
            (source.conversationFile(id)?.segments ?? [], source.recording(id)?.summary?.actionItems ?? [])
        }
    }

    /// The open to-dos of recordings with notes, and those closed today, the most urgent first
    private func openTodos(in library: inout VaultSnapshot) -> [ListedTodo] {
        let today = boundary.interval(of: boundary.day(of: now)).start
        let todos = source.todos.todos.values.filter { t in
            t.status == .open || t.history[t.history.count - 1].at >= today
        }.filter { t in
            t.mentions.contains { m in source.recording(m.place.recording).map { coverage.covers(recording: m.place.recording, from: $0.start) } ?? false }
        }
        func order(_ t: Todo) -> (String, Date, String) { (t.due.value?.description ?? "9999", t.mentions.map(\.at).min() ?? .distantPast, t.id.rawValue) }
        for id in Set(todos.flatMap(\.mentions).map(\.place.recording)) { name(id, in: &library) }
        return todos.sorted { order($0) < order($1) }.map { ListedTodo($0) }
    }
}
