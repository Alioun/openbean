// SPDX-License-Identifier: Apache-2.0

import Foundation
import Observation
import OpenBeanLibrary
import OpenBeanVoice

/// Keeps the notes in the user's folders up to date with the library. `VaultReader` decides what a run writes, and
/// `VaultSync` writes it on a thread of its own.
@MainActor @Observable
final class VaultService {
    enum Problem: Equatable {
        /// Nothing was written.
        case folder(VaultProblem)
        /// These files couldn't be written.
        case files([String])
        /// This many recordings can't be read in the library. Nobody knows whether their notes may stay.
        case recordings(Int)
        case other

        init(_ error: any Error) { self = (error as? VaultProblem).map(Self.folder) ?? .other }
    }

    struct Status {
        var backlog: VaultBacklog
        var isWriting = false
        var problem: Problem?
        /// The notes in the folder, by id. Nil until they are read from the library at launch.
        private(set) var paths: [String: String]?
        private(set) var coverage: VaultCoverage

        init(_ destination: NoteDestination) {
            backlog = VaultBacklog.load(destination.id, in: AppPaths.library) ?? VaultBacklog()
            coverage = VaultCoverage(destination, known: [:])
        }

        mutating func found(_ paths: [String: String], _ quotes: [String: [VaultQuote]], in destination: NoteDestination) {
            self.paths = paths
            coverage = VaultCoverage(destination, known: quotes)
        }
    }

    /// By the id of a destination that is on
    private(set) var status: [String: Status] = [:]
    @ObservationIgnored weak var notes: NoteService?
    @ObservationIgnored private let settings: Settings
    @ObservationIgnored private let sync = VaultSync(library: AppPaths.library)
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var setup: Task<Void, any Error>?
    /// Something changed while a run was on, maybe in a destination it was done with
    @ObservationIgnored private var hasNews = false

    init(settings: Settings) {
        self.settings = settings
        for d in active { status[d.id] = Status(d) }
    }

    // MARK: What the notes cover

    private var active: [NoteDestination] { settings.noteDestinations.filter(\.isOn) }

    func destination(_ kind: NoteDestination.Kind) -> NoteDestination? { settings.noteDestinations.first { $0.kind == kind } }

    /// Whether this recording gets the new notes, so that today's writer leaves it alone
    func covers(_ id: UInt32) -> Bool {
        guard !active.isEmpty, let r = notes?.library?.recordings.first(where: { $0.id == id }), !r.isDictation else { return false }
        return active.contains { status[$0.id]?.coverage.covers(recording: id, from: r.start) == true }
    }

    func covers(_ day: DayFile) -> Bool {
        let all = active.isEmpty ? [] : notes?.library?.recordings ?? []
        return active.contains { status[$0.id]?.coverage.covers(day) { id in all.first { $0.id == id }?.start } == true }
    }

    /// The notes about a recording's conversations. Doesn't look into the folder, which can be slow.
    func files(of id: UInt32) -> [URL] {
        active.flatMap { d in
            let own = Set((notes?.library?.conversations.uids(id) ?? []).map { VaultID.conversation(ConversationRef(recording: id, uid: $0)) })
            return urls((status[d.id]?.paths ?? [:]).filter { own.contains($0.key) && !$0.value.isEmpty }.values, in: d)
        }
    }

    /// Whether a folder may still have notes, also one that is turned off
    var mayHaveNotes: Bool { !settings.noteDestinations.isEmpty }

    /// Transcripts from this recording that may repeat private speech and that OpenBean leaves alone
    func transcriptsLeft(of id: UInt32) -> [URL] { active.flatMap { urls(stillPrivate(id, in: $0), in: $0) } }

    private func stillPrivate(_ id: UInt32, in d: NoteDestination) -> [String] {
        (status[d.id]?.backlog.stillPrivate ?? [:]).filter { $0.value.contains { VaultID.recording(of: $0) == id } }.map(\.key)
    }

    func urls(_ paths: some Sequence<String>, in d: NoteDestination) -> [URL] {
        paths.sorted().map { URL(fileURLWithPath: d.path).appendingPathComponent($0) }
    }

    // MARK: What changed

    /// A recording's transcript, summary, title, labels or to-dos changed. When the notes aren't about it, `willHide` may still have
    /// left work.
    func changed(_ id: UInt32) { if concerns(id) { add(.init(recordings: [id])) } else { run() } }

    func changed(_ day: DayFile) { if covers(day) || active.contains(where: { status[$0.id]?.paths == nil }) { add(.init(days: [day.date])) } }

    /// The user ticked a to-do or took the tick back.
    func changed(_ todo: Todo) { for id in Set(todo.mentions.map(\.place.recording)) { changed(id) } }

    /// To-dos that these recordings mention are about to change. `changed` follows for the recording it is about, and the others can have
    /// notes that say where a to-do began.
    func willChangeTodos(of ids: Set<UInt32>) {
        for d in active {
            let noted = ids.filter { mayHaveNotes(of: $0, in: d) }
            guard !noted.isEmpty else { continue }
            status[d.id]?.backlog.add(.init(recordings: noted))
            save(d.id)
        }
    }

    /// A recording was cut into conversations anew. `changed` follows when their summaries are done. The backlog has it from
    /// now on in case the app quits before. What the new cut hides doesn't wait.
    func recut(_ id: UInt32, isHiding: Bool) {
        for d in active where mayHaveNotes(of: id, in: d) {
            status[d.id]?.backlog.add(.init(recordings: [id]))
            save(d.id)
        }
        if isHiding { run() }
    }

    /// Something in these recordings is about to become private or voice typing. A run that read them before writes nothing more, and
    /// begins again after `changed` or `recut`. Throws when the app couldn't tell after a restart that their notes have to change. The
    /// work is still kept in memory then.
    ///
    /// Every recording counts, because the folder can have a copy of a note that OpenBean has no record of.
    func willHide(_ ids: Set<UInt32>) throws {
        var backlogs = status.mapValues(\.backlog)
        defer { for (id, backlog) in backlogs { status[id]?.backlog = backlog } }
        try sync.willHide(ids, in: &backlogs)
    }

    /// The user is about to delete a recording. Throws when nobody could tell later what was private in it. It has to stay then.
    func willDelete(_ id: UInt32) throws {
        guard let library = notes?.library else { return }
        let transcript = LibrarySource(library).transcript(id)
        try DeletedPrivateTimes.willDelete(id, library.conversations.file(id), lines: transcript?.spoken ?? [], dictated: transcript?.dictated ?? [],
                                           in: AppPaths.library)
        // The diary can link to the recording, also without a quote from it. It keeps the day it was written for, whatever the time zone
        // is now.
        add(.init(recordings: [id], days: library.notes.diary.daysReferencing(id)))
    }

    private func concerns(_ id: UInt32) -> Bool { covers(id) || active.contains { mayHaveNotes(of: id, in: $0) } }

    /// Whether notes there are about this recording or repeat something from it. Also true while nobody has read which notes there
    /// are. A run leaves out what it doesn't need.
    private func mayHaveNotes(of id: UInt32, in d: NoteDestination) -> Bool {
        status[d.id]?.paths == nil || status[d.id]?.coverage.hasNotes(from: id) == true || !stillPrivate(id, in: d).isEmpty
            || status[d.id]?.backlog.hasWork(about: id) == true
    }

    private func add(_ work: VaultBacklog.Work) {
        guard !work.isEmpty else { return }
        for d in active {
            status[d.id]?.backlog.add(work)
            save(d.id)
        }
        run()
    }

    private var boundary: DayBoundary { DayBoundary(startHour: settings.dayStartHour) }

    private func save(_ id: String) {
        do { try status[id]?.backlog.save(id, in: AppPaths.library) } catch { Log.write("笔记文件夹 \(id) 的待写清单没存下：\(error)") }
    }

    // MARK: Runs

    /// At launch. The jobs that `NoteService` queues after this know what the notes cover.
    func start() {
        guard !active.isEmpty else { return run() }
        notes?.enqueue { [weak self] in
            guard let self else { return }
            for d in self.active { await self.open(d) }
            self.run()
        }
    }

    var hasProblem: Bool { status.values.contains { $0.problem != nil } }

    /// Tries again what failed.
    func retry() { if hasProblem { run() } }

    /// Reads which notes there are, and adds what a run has to look at.
    private func open(_ d: NoteDestination) async {
        do {
            let privacy = VaultPrivacy(try sync.deletedPrivateTimes())
            try await readNotes(d)
            let present = (notes?.library?.recordings ?? []).filter { !$0.isDictation }
            guard let coverage = status[d.id]?.coverage else { return }
            status[d.id]?.backlog.open(coverage, present: Dictionary(present.map { ($0.id, $0.start) }) { a, _ in a }, under: privacy)
            status[d.id]?.problem = nil
            save(d.id)
        } catch {
            status[d.id]?.problem = Problem(error)
            Log.write("笔记文件夹 \(d.id) 的记录读不出来：\(error)")
        }
    }

    private func readNotes(_ d: NoteDestination) async throws {
        let paths = try await sync.paths(of: d.id), quotes = try await sync.quotes(of: d.id)
        status[d.id]?.found(paths, quotes, in: d)
        if let coverage = status[d.id]?.coverage {
            let recordings = notes?.library?.recordings ?? []
            status[d.id]?.backlog.updateCoverage(coverage) { id in
                recordings.first { $0.id == id && $0.transcribed && !$0.isDictation }?.start
            }
        }
    }

    private func run() {
        hasNews = true
        guard task == nil else { return }
        task = Task { [weak self] in
            await self?.queueSpeechRechecks()
            while let self, self.hasNews {
                self.hasNews = false
                await self.sync.purgeReplacedFiles()
                for d in self.active { await self.write(d.id) }
                await self.queueSpeechRechecks()
            }
            self?.task = nil
        }
    }

    private func queueSpeechRechecks() async {
        let recordings = Set(notes?.library?.recordings.filter { !$0.isDictation }.map(\.id) ?? [])
        guard let work = try? await sync.speechRechecks(in: Set(active.map(\.id)), recordings: recordings) else { return }
        for (id, recheck) in work where status[id]?.backlog.addSpeechRecheck(recheck) == true {
            save(id)
            hasNews = true
        }
    }

    private func write(_ id: String) async {
        if status[id]?.paths == nil, let d = active.first(where: { $0.id == id }) { await open(d) }
        guard let library = notes?.library, status[id]?.paths != nil, status[id]?.backlog.isEmpty == false else { return }
        await library.conversations.waitForBackfill()
        status[id]?.isWriting = true
        defer { status[id]?.isWriting = false }
        status[id]?.backlog.begin()
        var failed: Set<String> = [], unchecked: Set<UInt32> = []
        do {
            // The user can turn the destination off between two parts.
            while let d = active.first(where: { $0.id == id }), let coverage = status[id]?.coverage, let work = status[id]?.backlog.next() {
                let pass = sync.pass()
                let reader = VaultReader(LibrarySource(library), coverage: coverage, boundary: boundary, words: Self.words,
                                         template: AppPaths.changedNoteTemplate(), todoCap: settings.todoCap)
                let (outcome, found) = try await reader.write(work, to: d, with: sync, during: pass, activeDestinations: active)
                if found != d, let i = settings.noteDestinations.firstIndex(of: d) { settings.noteDestinations[i] = found }
                try await readNotes(d)
                status[id]?.backlog.finish(outcome)
                save(id)
                let r = outcome.report
                failed.formUnion(r.failed.keys)
                failed.formUnion(r.unfinished.values)
                unchecked.formUnion(outcome.unchecked)
                if !(r.written.isEmpty && r.removed.isEmpty && r.edited.isEmpty && r.failed.isEmpty && r.unfinished.isEmpty) { Log.write("笔记文件夹 \(id)：写了 \(r.written.count) 份，去掉 \(r.removed.count) 份，用户改过的 \(r.edited.count) 份，没写成的 \(r.failed.count + r.unfinished.count) 份 \(r.failed.values.sorted())") }
            }
            status[id]?.problem = !failed.isEmpty ? .files(failed.sorted()) : !unchecked.isEmpty ? .recordings(unchecked.count) : nil
        } catch {
            if error is VaultPass.Withdrawn {
                hasNews = true
                Log.write("笔记文件夹 \(id)：写到一半有话成了私密的或语音输入，重新开始")
            } else {
                status[id]?.problem = Problem(error)
                Log.write("笔记文件夹 \(id) 没写成，下次再试：\(error)")
            }
            // The run may have written some of its notes.
            if let d = active.first(where: { $0.id == id }) { try? await readNotes(d) }
            save(id)
        }
    }

    // MARK: Setup

    /// Turns on the notes in a folder the user picked. Throws a `VaultProblem` when OpenBean can't write there.
    /// `since` is for the demo. Another folder of the same kind takes over from the moment the first one was turned on.
    func connect(_ folder: URL, kind: NoteDestination.Kind, since: Date? = nil) async throws {
        try await setUp {
            let old = self.destination(kind), others = self.settings.noteDestinations.filter { $0.kind != kind }
            let start = since ?? (old?.isOn == true ? old?.since : nil) ?? Date()
            return try await self.sync.connect(folder, kind: kind, names: Self.names, since: start, others: others)
        }
    }

    func reconnect(_ kind: NoteDestination.Kind) async throws {
        try await setUp {
            guard let old = self.destination(kind), !old.isOn else { return nil }
            return try await self.sync.reconnect(old, since: Date(), others: self.settings.noteDestinations.filter { $0.kind != kind })
        }
    }

    /// One destination after the other, because each has to know which folder the other one has by then.
    private func setUp(_ found: @escaping @MainActor () async throws -> NoteDestination?) async throws {
        let last = setup
        let next = Task {
            _ = await last?.result
            if let d = try await found() { try await self.turnOn(d) }
        }
        setup = next
        try await next.value
    }

    private func turnOn(_ d: NoteDestination) async throws {
        turnOff(d.kind)
        await task?.value
        // The destination counts as on only once its backlog says that everything has to be looked at. `connect` saved that, but the
        // same destination can have been on until now, and its last run saved its own.
        var new = Status(d)
        new.backlog.turnOn()
        try new.backlog.save(d.id, in: AppPaths.library)
        settings.noteDestinations = settings.noteDestinations.filter { $0.kind != d.kind } + [d]
        status[d.id] = new
        await open(d)
        run()
    }

    /// The notes stay as they are, and a run that is under way ends. Today's writer takes over again.
    func turnOff(_ kind: NoteDestination.Kind) {
        guard let i = settings.noteDestinations.firstIndex(where: { $0.kind == kind && $0.isOn }) else { return }
        settings.noteDestinations[i].isOn = false
        status[settings.noteDestinations[i].id] = nil
        sync.withdraw()
    }

    // MARK: Words

    /// Folder and file names in the language the app has when the user picks the folder
    private static var names: NoteNames {
        NoteNames(work: String(localized: "Work"), personal: String(localized: "Personal"), diary: String(localized: "Diary"),
                  transcripts: String(localized: "Transcripts"), openTodos: String(localized: "Open to-dos"), transcript: String(localized: "transcript"))
    }

    private static var words: VaultWords {
        var w = VaultWords()
        w.summary = String(localized: "Summary")
        w.keyPoints = String(localized: "Key points")
        w.decisions = String(localized: "Decisions")
        w.myTodos = String(localized: "My to-dos")
        w.otherTodos = String(localized: "Other people's to-dos")
        w.todos = String(localized: "To-dos")
        w.transcript = String(localized: "Transcript")
        w.overview = String(localized: "Overview")
        w.highlights = String(localized: "Highlights")
        w.marked = String(localized: "Marked moments")
        w.people = String(localized: "People")
        w.conversations = String(localized: "Conversations")
        w.waitingFor = String(localized: "Waiting for")
        w.openInApp = String(localized: "Open in OpenBean")
        w.diary = String(localized: "Diary")
        w.fullTranscript = String(localized: "Full transcript")
        w.backToConversation = String(localized: "Back to the conversation")
        w.openNote = String(localized: "Open note")
        w.mentionedAgain = String(localized: "mentioned again")
        w.saidByMe = String(localized: "said by you")
        w.saidByOthers = String(localized: "said by others")
        w.media = String(localized: "media")
        w.privateTranscript = String(localized: "This conversation is private, so its transcript stays in OpenBean.")
        w.noSummary = NoteService.noSummaryText
        w.untitled = String(localized: "Conversation")
        return w
    }
}

/// The app's library as the notes read it
@MainActor
private struct LibrarySource: VaultSource {
    let library: LibraryStore
    let recordings: [UInt32: Recording]

    init(_ library: LibraryStore) {
        self.library = library
        recordings = Dictionary(library.recordings.map { ($0.id, $0) }) { a, _ in a }
    }

    var todos: TodoStore { library.notes.todos }

    var ids: [UInt32] { library.recordings.map(\.id) }

    func recording(_ id: UInt32) -> VaultRecording? {
        guard let r = recordings[id], r.transcribed, !r.isDictation else { return nil }
        let stored = library.notes.stored(id)
        return VaultRecording(start: r.start, title: r.title, summary: stored?.summary, leftOut: stored?.leftOut)
    }

    func conversationFile(_ id: UInt32) -> ConversationFile? { library.conversations.file(id) }

    func transcript(_ id: UInt32) -> VaultTranscript? {
        guard let r = recordings[id] else { return VaultTranscript(spoken: [], shown: []) }
        guard r.isDictation || ConversationStore.dictationLogReadable(for: r), let segments = library.readableTranscript(id) else { return nil }
        let dictated = r.isDictation ? Set(segments.indices) : ConversationStore.voiceTypingLines(for: r, segments: segments)
        return VaultTranscript(spoken: segments.map { .init(start: $0.start, end: $0.end, text: $0.text) }, shown: library.exportLines(id),
                               marks: library.marks(id), dictated: dictated)
    }

    func day(_ key: String) -> DayFile? {
        let diary = library.notes.diary
        return DayFile.day(key, calendar: diary.boundary.calendar).flatMap(diary.day)
    }
}
