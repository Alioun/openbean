// SPDX-License-Identifier: Apache-2.0

import Foundation
import OpenBeanLibrary

/// What the notes in a user's folder need from the library
@MainActor
public protocol VaultSource {
    var todos: TodoStore { get }
    /// Every recording that can have a `segments.json`, also one without a transcript
    var ids: [UInt32] { get }
    /// Nil for a recording that isn't here or has no transcript, and for a dictation
    func recording(_ id: UInt32) -> VaultRecording?
    /// The recording's `segments.json`
    func conversationFile(_ id: UInt32) -> ConversationFile?
    /// Empty when no transcript exists. Nil when the transcript or its voice typing can't be read.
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

    /// The title for the note of one of its conversations. A recording's title can tell of all that was said. So while a part is private, only
    /// the private notes have it, or it comes from a summary without the private parts.
    func title(for c: Conversation, in file: ConversationFile) -> String? {
        c.isPrivate || !file.holdsPrivate || title == summary?.title && file.isFreeOfPrivate(leavingOut: leftOut) ? title : nil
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

    /// Writes one part of the backlog to the user's folder. Returns the destination too, whose folder may have moved. A caller that
    /// decides on its own whether to write takes the pass at that moment, and nothing gets written once it is withdrawn.
    public func write(_ work: VaultBacklog.Work, to destination: NoteDestination, with sync: VaultSync, during pass: VaultPass? = nil,
                      activeDestinations: [NoteDestination]? = nil) async throws
        -> (outcome: VaultBacklog.Outcome, destination: NoteDestination) {
        // Both before the first look at the library, so that nothing gets written that became private since.
        let pass = pass ?? sync.pass(), privacy = VaultPrivacy(try sync.deletedPrivateTimes())
        let (library, skipped, unreadable) = await snapshot(for: work, under: privacy, withheld: try await sync.withheld(in: destination.id))
        let all = VaultNotes(library, names: destination.names, kind: destination.kind, words: words).all
        // The notes of a deleted recording belong to the user. They only lose their link to the app.
        let given = coverage.known.keys.filter { VaultID.recording(of: $0).map { work.recordings.contains($0) && source.recording($0) == nil } ?? false }
        var (report, found) = try await sync.sync(destination, during: pass, under: library.privacy, detaching: given,
                                                 activeDestinations: activeDestinations, notes: { all })
        report.edited = report.edited.mapValues { $0.subtracting(given) }.filter { !$0.value.isEmpty }
        let forbidden = coverage.known.filter { library.privacy.verdict(on: $0.value) == .forbidden }.keys
        // The folder can also have a note that another Mac wrote, about a recording that this run has no other reason to look at.
        return (.init(report, notes: Set(all.map(\.id) + given + forbidden), looked: library.privacy.known, skipped: skipped,
                      unchecked: report.unchecked(of: skipped.union(unreadable))), found)
    }

    /// `withheld` has the speech that OpenBean took out of notes earlier. `skipped` has the recordings of the work that can't be read right now.
    /// `unreadable` has every recording whose private times nobody could tell in this run, also for a moment only.
    func snapshot(for work: VaultBacklog.Work, under privacy: VaultPrivacy, withheld: [VaultQuote] = []) async
        -> (library: VaultSnapshot, skipped: Set<UInt32>, unreadable: Set<UInt32>) {
        var library = VaultSnapshot(timeZone: boundary.calendar.timeZone, privacy: privacy), days = work.days
        library.template = template
        var unreadable = Set<UInt32>()
        // A note about any recording can turn up in any batch.
        for id in source.ids {
            await Task.yield()
            let file = source.conversationFile(id)
            library.privacy.glimpse(at: id, file)
            if file?.damage != nil { unreadable.insert(id) }
        }
        var skipped = Set<UInt32>(), transcripts: [UInt32: VaultTranscript] = [:], looked = Set<UInt32>()
        /// Finds out what notes may repeat from a recording. One without a transcript here can still have private times.
        func look(at id: UInt32) async {
            guard looked.insert(id).inserted else { return }
            await Task.yield()
            let transcript = source.transcript(id)
            transcripts[id] = transcript
            let canTell = library.privacy.look(at: id, source.conversationFile(id), lines: transcript?.spoken ?? [], dictated: transcript?.dictated)
            if canTell { unreadable.remove(id) } else { skipped.insert(id) }
        }

        for id in work.recordings.sorted() { await look(at: id) }
        // A glimpse can forbid speech that a full read knows is allowed. All batches need the same verdict for withdrawn speech.
        for id in Set(withheld.compactMap(\.recording)).sorted() { await look(at: id) }
        let changed = work.recordings.sorted().filter(isCovered)
        for id in changed {
            guard !skipped.contains(id), let transcript = transcripts[id], name(id, in: &library) else { skipped.insert(id); continue }
            for c in library.files[id]!.segments {
                let ref = ConversationRef(recording: id, uid: c.uid)
                library.conversations.insert(ref)
                library.movable.insert(ref)
                library.transcripts[ref] = lines(of: c, id, in: transcript, library.privacy)
            }
        }
        // A new mention changes a to-do in the notes that list it already.
        let listing = Set(changed.flatMap { source.todos.todos(ofRecording: $0) }.flatMap(\.mentions).map(\.place.recording)).subtracting(changed)
        for id in listing.sorted() where name(id, in: &library) { addKnown(library.entries.keys.filter { $0.recording == id }, to: &library) }

        var written: [String: Set<ConversationRef>] = [:]
        for (ref, entry) in library.entries where library.conversations.contains(ref) {
            days.insert(entry.day)
            // It may have been another day when its diary was written. Two time zones can be more than a day apart.
            for key in neighbors(of: entry.day) where coverage.known[VaultID.day(key)] != nil {
                let refs = written[key] ?? Set(source.day(key)?.conversations.map(\.ref) ?? [])
                written[key] = refs
                if refs.contains(ref) { days.insert(key) }
            }
        }
        // A diary can repeat something from a recording that belongs to another day now, or to none. One that has to go comes back
        // without it at once.
        for (id, quotes) in coverage.known where quotes.contains(where: { quote in
            quote.recording.map { work.recordings.contains($0) || library.privacy.verdict(on: [quote]) == .forbidden } ?? false
        }) {
            if let day = VaultID.day(ofDiary: id) { days.insert(day) }
        }
        for key in days.sorted() {
            for recording in (coverage.known[VaultID.day(key)] ?? []).compactMap(\.recording) { await look(at: recording) }
            guard let file = source.day(key), coverage.covers(file, start: { source.recording($0)?.start }) else { continue }
            for id in Set(file.conversations.map(\.ref.recording)) { name(id, in: &library) }
            var quotes: [DiaryMark: [VaultSnapshot.Line]] = [:]
            for mark in file.marks {
                await look(at: mark.ref.recording)
                guard let transcript = transcripts[mark.ref.recording] else { continue }
                quotes[mark] = quote(at: mark, in: transcript, library)
            }
            let refs = file.conversations.map(\.ref)
            library.deleted.formUnion((refs + file.marks.map(\.ref)).map(\.recording).filter { source.recording($0) == nil })
            library.days.append(.init(file, todos: listed(in: refs.flatMap { places(of: $0, in: library) }, day: key, cap: todoCap), quotes: quotes))
            // Their notes link to the day's.
            addKnown(refs, to: &library)
        }

        if source.todos.isReadable { library.openTodos = openTodos() }
        for ref in library.conversations { library.todos[ref] = listed(in: places(of: ref, in: library)) }
        // A line links to the conversation that the to-do began in, and its label follows all of them.
        let lines = (library.openTodos ?? []) + library.days.flatMap(\.todos) + library.todos.values.joined()
        for id in Set(lines.flatMap(\.places).map(\.recording)) { name(id, in: &library) }
        return (library, skipped, unreadable)
    }

    /// Adds a recording's conversations, so that notes can name them. False when nobody knows them right now.
    @discardableResult
    private func name(_ id: UInt32, in library: inout VaultSnapshot) -> Bool {
        if library.files[id] != nil { return true }
        guard let recording = source.recording(id), let file = source.conversationFile(id), file.damage == nil, file.hasCut else { return false }
        library.files[id] = file
        let isOnly = file.segments.count == 1
        for var c in file.segments {
            // The summary can also be about private speech that a new transcript lacks.
            if isOnly, c.summary == nil, let s = recording.summary, !c.sharesTime(with: recording.leftOut),
               c.isPrivate || file.isFreeOfPrivate(leavingOut: recording.leftOut) {
                c.summary = ConversationSummary(title: s.title, summary: s.summary, keyPoints: s.keyPoints)
            }
            library.entries[ConversationRef(recording: id, uid: c.uid)] = .init(
                c, title: VaultSnapshot.title(of: c, recording: recording.title(for: c, in: file), isOnly: isOnly, fallback: words.untitled),
                day: DayFile.key(boundary.day(of: c.wallStart), calendar: boundary.calendar))
        }
        return true
    }

    private func neighbors(of key: String) -> [String] {
        guard let day = DayFile.day(key, calendar: boundary.calendar) else { return [] }
        return [-2, -1, 1, 2].map { DayFile.key(boundary.day(day, offsetBy: $0), calendar: boundary.calendar) }
    }

    /// Takes the conversations that have notes already into the run.
    private func addKnown(_ refs: [ConversationRef], to library: inout VaultSnapshot) {
        library.conversations.formUnion(refs.filter { library.entries[$0] != nil && coverage.known[VaultID.conversation($0)] != nil })
    }

    /// What the transcript note of a conversation shows. Nil when the conversation was cut from another transcript than this one, or when no
    /// line of it may be shown. When none of the lines has words, all of them come without text.
    private func lines(of c: Conversation, _ recording: UInt32, in transcript: VaultTranscript, _ privacy: VaultPrivacy) -> [VaultSnapshot.Line]? {
        guard c.isCut(from: transcript.spoken) else { return nil }
        let marks = MarkPlacement.byLine(transcript.marks, spans: transcript.spoken.map { ($0.start, $0.end) })
        let allowed = c.lines.filter { transcript.shown.indices.contains($0) && isAllowed(transcript.spoken[$0], of: recording, privacy) }
        let hasWords = allowed.contains { !transcript.shown[$0].isEmpty }
        return allowed.isEmpty ? nil : allowed.compactMap { i in
            hasWords && transcript.shown[i].isEmpty && marks[i] == nil ? nil : .init(transcript.spoken[i].span, text: transcript.shown[i], marks: marks[i] ?? [])
        }
    }

    /// The marked line and the ones around it. The day's own quote may come from an older transcript, and doesn't say from when.
    private func quote(at mark: DiaryMark, in transcript: VaultTranscript, _ library: VaultSnapshot) -> [VaultSnapshot.Line] {
        let id = mark.ref.recording, lines = transcript.spoken
        guard let i = MarkPlacement.line(for: mark.at, spans: lines.map { ($0.start, $0.end) }),
              let c = library.files[id]?.segments.first(where: { $0.lines.contains(i) }), c.isCut(from: lines) else { return [] }
        return MarkPlacement.lines(around: i, within: c.lines) { !isAllowed(lines[$0], of: id, library.privacy) }.map { i in
            .init(lines[i].span, text: lines[i].text.trimmingCharacters(in: .whitespacesAndNewlines))
        }.filter { !$0.text.isEmpty }
    }

    private func isCovered(_ id: UInt32) -> Bool { source.recording(id).map { coverage.covers(recording: id, from: $0.start) } ?? false }

    private func isAllowed(_ line: ConversationFile.Line, of recording: UInt32, _ privacy: VaultPrivacy) -> Bool {
        privacy.verdict(on: [privacy.quote(recording, [line.span])]) == .allowed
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
    private func openTodos() -> [ListedTodo] {
        let today = boundary.interval(of: boundary.day(of: now)).start
        let todos = source.todos.todos.values.filter { t in
            t.status == .open || t.history[t.history.count - 1].at >= today
        }.filter { t in
            t.mentions.contains { isCovered($0.place.recording) }
        }
        func order(_ t: Todo) -> (String, Date, String) { (t.due.value?.description ?? "9999", t.mentions.map(\.at).min() ?? .distantPast, t.id.rawValue) }
        return todos.sorted { order($0) < order($1) }.map { ListedTodo($0) }
    }
}
