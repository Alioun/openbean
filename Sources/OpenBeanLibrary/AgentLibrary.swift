// SPDX-License-Identifier: Apache-2.0

import Foundation

/// The library as an MCP client may see it. A client passes what it reads to its own model, so private content is dropped
/// here, before any lookup: the words, summary, to-dos and decisions of a private conversation, and every text that a
/// model wrote with one of them in view. Times and the fact that a conversation is private stay visible.
///
/// It caches what it read, so make one per tool call. Labels that can't be read count as private. The app may change or delete
/// a recording during the call, and it deletes the labels last. So every reader takes the labels before the content.
public final class AgentLibrary {
    private let library: RecordingLibrary
    /// Each recording's labels as this call first found them. Everything in an answer goes by the same ones.
    private var files: [UInt32: ConversationFile?] = [:]
    /// The recordings that the reader may know something of now
    private var read: Set<UInt32> = []
    private lazy var todos = TodoStore(library: library.folder)
    /// The to-dos this call may show of a recording or a conversation. An answer counts the ones it shows, not those of a later look.
    private var lists: [TodoPlace: [Todo]] = [:]

    public init(_ library: RecordingLibrary) { self.library = library }

    /// A recording without its title, which `title(_:)` gives when it is safe to show
    public struct Recording: Sendable, Hashable {
        let raw: LibraryRecording

        public var id: UInt32 { raw.id }
        public var start: Date { raw.start }
        public var end: Date? { raw.end }
        public var duration: Double { raw.duration }
        public var downloaded: Bool { raw.downloaded }
        public var source: RecordingSource { raw.source }
    }

    // MARK: Recordings

    public func recordings(in range: DateInterval? = nil) throws -> [Recording] {
        try library.recordings(in: range).map(Recording.init)
    }

    public func recording(_ id: UInt32) throws -> Recording? { try library.recording(id).map(Recording.init) }

    private func file(_ id: UInt32) -> ConversationFile? {
        read.insert(id)
        return peek(id)
    }

    /// The labels, without counting the recording as read
    private func peek(_ id: UInt32) -> ConversationFile? {
        if let known = files[id] { return known }
        let f = ConversationFile.load(library.file(id, "segments.json"))
        files[id] = .some(f)
        return f
    }

    public func holdsPrivate(_ id: UInt32) -> Bool { file(id)?.holdsPrivate ?? false }
    /// The times of the private conversations of every recording read so far. The reader got nothing from them. From any other time
    /// it may know something, also where it saw no words, because summaries and to-dos can tell of it. A recording whose labels
    /// can't be read isn't listed.
    public var leftOut: [UInt32: Set<ClosedRange<Double>>] {
        files.filter { read.contains($0.key) }.compactMapValues { f in f.map { $0.privateSpans.map(Set.init) } ?? [] }
    }

    /// The times of a recording whose words the reader may not have got: the private ones, and where the words aren't shown also
    /// those of conversations without a summary. Nil when its labels can't be read.
    public func unheard(_ id: UInt32, showsWords: Bool) -> Set<ClosedRange<Double>>? {
        guard let file = file(id) else { return [] }
        guard let spans = file.privateSpans else { return nil }
        guard !showsWords else { return Set(spans) }
        // The conversations' summaries are only shown when they fit the transcript
        let fits = library.transcript(id).value.map { file.transcriptHash == ConversationFile.fingerprint($0.lines) } ?? false
        return Set(spans).union(file.segments.filter { !fits || $0.summary == nil }.map(\.span))
    }

    /// Whether words from this time of the recording went to a model outside the device
    public func wasSent(_ id: UInt32, _ time: ClosedRange<Double>) -> Bool {
        (file(id)?.allSentTimes ?? []).contains {
            ConversationMatching.shareTime(time.lowerBound, time.upperBound, $0.lowerBound, $0.upperBound)
        }
    }

    /// Forgets the recordings that it read only to pick `shown`. One that it reads again counts as read again.
    public func forget(except shown: [Recording]) {
        read.formIntersection(shown.map(\.id))
    }

    /// Call it for every recording or conversation whose to-dos an answer shows. The to-dos may take their words from other
    /// recordings, so the reader counts as having read those too.
    public func showsTodos(of recording: UInt32, conversation uid: Int? = nil) {
        cite(list(uid.map { .conversation(ConversationRef(recording: recording, uid: $0)) } ?? .recording(recording)))
    }

    /// Call it for the matches an answer shows or tells of. Only the to-dos among them that matched count.
    public func shows(_ matches: [Match]) { for source in Set(matches.flatMap(\.sources)) { _ = file(source) } }

    private func cite(_ todos: [Todo]) {
        for source in Set(todos.flatMap(\.sourceRecordings)) { _ = file(source) }
    }

    /// The to-dos of a conversation, or everything a recording mentions
    private func list(_ place: TodoPlace) -> [Todo] {
        if let known = lists[place] { return known }
        let found = open(place.conversation == nil ? todos.todos(ofRecording: place.recording) : todos.todos(in: [place]))
        lists[place] = found
        return found
    }

    /// The to-dos that are open by the labels on disk and by the ones this call goes by
    private func open(_ records: [Todo]) -> [Todo] { todos.withoutPrivate(records, seen: peek) }

    public func hasTranscript(_ id: UInt32) -> Bool { library.hasTranscript(id) }
    /// Also true for a summary that `summary(_:)` keeps back
    public func hasSummary(_ id: UInt32) -> Bool { library.hasSummary(id) }

    /// The title. The one on a recording with a private conversation may name what that was about, also when a summary gave
    /// it, because it can stay from an older one. So such a recording shows the title its summary has now. So does one whose
    /// transcript is gone: it was just deleted, the index still lists it, and nobody can tell what its labels were.
    public func title(_ r: Recording) -> String? {
        if let t = r.raw.title, !holdsPrivate(r.id), hasTranscript(r.id) || !r.raw.transcribed { return t }
        return summary(r.id).flatMap { $0.title.isEmpty ? nil : $0.title }
    }

    /// The summary without private to-dos (see `showsTodos`). Nil when its writer saw a conversation that is private now.
    public func summary(_ id: UInt32) -> LibrarySummary? {
        let file = file(id)
        guard var s = library.summary(id).value, file?.isFreeOfPrivate(leavingOut: s.leftOut) ?? true else { return nil }
        s.actionItems = list(.recording(id)).map(\.line)
        return s
    }

    /// The transcript without private lines
    public func transcript(_ id: UInt32) -> RecordingLibrary.Load<[LibrarySegment]> {
        let file = file(id), read = library.transcript(id)
        guard case let .ok(all) = read else { return read }
        let hidden = ModelGate.mcpClient.withheld(all.lines, file: file)
        return .ok(hidden.isEmpty ? all : all.indices.filter { !hidden.contains($0) }.map { all[$0] })
    }

    /// The conversations (see `showsTodos`). A private one has its times and label and nothing else. Empty when they don't fit the transcript.
    public func conversations(_ id: UInt32) -> [Conversation] {
        guard let f = file(id), let all = library.transcript(id).value,
              f.transcriptHash == ConversationFile.fingerprint(all.lines) else { return [] }
        return f.segments.filter { $0.to <= all.count }.map { c in
            var c = c
            guard ModelGate.mcpClient.admits(c) else {
                c.summary = nil
                c.edits = nil
                c.kind = nil
                return c
            }
            c.summary?.list(list(.conversation(ConversationRef(recording: id, uid: c.uid))))
            return c
        }
    }

    /// The moments the user marked, each with its conversation. Nil when the recording has no `marks.json`.
    public func marks(_ id: UInt32) -> [(at: Double, conversation: Int?)]? {
        guard let marks = library.marks(id) else { return nil }
        let all = conversations(id)
        let spans = library.transcript(id).value?.map { (start: $0.start, end: $0.end) } ?? []
        return marks.map { m in
            let line = MarkPlacement.line(for: m, spans: spans)
            return (m, line.flatMap { i in all.first { $0.lines.contains(i) }?.uid })
        }
    }

    /// The note's path. Its file name holds the title, and the note holds private summaries.
    public func notePath(_ id: UInt32) -> String? { holdsPrivate(id) ? nil : library.notePath(id) }

    // MARK: Days

    /// The day without private items. `isKeptBack`: a model wrote the diary with a private conversation in view, or nobody can
    /// tell because the file is damaged. So its own sentences are gone too. Nil when it was written for days that start at
    /// another hour than `startHour`.
    public func day(_ key: String, startHour: Int) -> (file: DayFile, isKeptBack: Bool)? {
        guard var day = library.day(key), day.dayStartHour == startHour else { return nil }
        let hidden = Set(day.conversations.filter(isPrivate).map(\.ref))
        let isKeptBack = day.isDamaged || !hidden.isSubset(of: day.leftOut ?? [])
        day.conversations.removeAll { hidden.contains($0.ref) }
        // Without its entry, nobody can tell which words a source meant when the day was written
        let shown = Set(day.conversations.map(\.ref))
        func isHidden(_ ref: ConversationRef) -> Bool { !shown.contains(ref) }
        day.marks.removeAll { isHidden($0.ref) }
        guard var d = day.diary else { return (day, isKeptBack) }
        if isKeptBack {
            d.overview = nil
            d.highlights = []
            d.decisions = []
        }
        func isOpen(_ x: DiaryItem) -> Bool { !x.refs.contains(where: isHidden) }
        d.highlights = d.highlights.filter(isOpen)
        d.decisions = d.decisions.filter(isOpen)
        let refs = day.conversations.map(\.ref)
        let todos = open(todos.todos(in: refs.flatMap { (peek($0.recording)?.segments ?? []).todoPlaces(of: $0.recording, only: $0.uid) }))
        cite(todos)
        d.list((todos.filter { $0.mine == true } + todos.filter { $0.mine != true }).map { ListedTodo($0) }, conversations: refs)
        for names in [\Diary.people, \Diary.things] {
            d[keyPath: names] = d[keyPath: names].compactMap { name in
                var n = name
                n.refs.removeAll(where: isHidden)
                return n.refs.isEmpty ? nil : n
            }
        }
        // Whatever is shown tells of its sources. The app adds some of it on the device, also from what the model left out. The model
        // wrote its sentences with every other conversation in view.
        var told = (d.highlights + d.decisions).flatMap(\.refs) + (d.people + d.things).flatMap(\.refs)
        if d.overview?.isEmpty == false || !(d.highlights + d.decisions).isEmpty { told += refs.filter { day.leftOut?.contains($0) != true } }
        read.formUnion(told.map(\.recording))
        day.diary = d
        return (day, isKeptBack)
    }

    /// Nobody can tell what a deleted recording's conversations were, so they count as private. Its folder says nothing, because
    /// the app creates an empty one whenever it looks for a file in it.
    private func isPrivate(_ ref: ConversationRef) -> Bool {
        labels(ref.recording)?.isPrivate(uid: ref.uid) ?? !hasTranscript(ref.recording)
    }

    private func isPrivate(_ entry: DayConversation) -> Bool { labels(entry.ref.recording)?.isPrivate(entry) ?? isPrivate(entry.ref) }

    /// Nil also for a file that only tells what was sent or uploaded, because it names no conversation
    private func labels(_ id: UInt32) -> ConversationFile? { peek(id).flatMap { $0.hasCut || $0.holdsPrivate ? $0 : nil } }

    // MARK: Search

    /// 一处命中
    public struct Match: Sendable, Hashable {
        public enum Field: String, Sendable {
            case title, summary, keyPoint = "key_point", actionItem = "action_item", transcript
            /// 对话段的段摘要（标题或摘要）；转写原文不给看的录音用它代替转写
            case conversation = "conversation_summary"
        }
        public var field: Field
        /// 转写命中时：这句的开始时间（秒，相对录音开头）
        public var time: Double?
        /// 命中处前后的文字
        public var snippet: String
        /// 对话段摘要命中时：第几段
        public var conversation: Int?
        /// The recordings that a matching to-do may take its words from
        var sources: Set<UInt32> = []
    }

    public struct Hit: Sendable {
        public var recording: Recording
        /// 最多 perRecording 处，标题和摘要在前、转写按时间
        public var matches: [Match]
        /// 这条录音里的命中总数
        public var total: Int
    }

    /// 在标题、摘要（含要点、待办）和转写里找子串：不分大小写和全半角，不分词（中文没有空格）。
    /// 返回命中的录音（新的在前，最多 limit 条）和命中的录音总数。
    /// - Parameter transcriptVisible: 哪些录音的转写原文可以搜（心力模式录音默认不行，见 HeartPrivacy）；不行的搜段摘要
    public func search(_ query: String, in range: DateInterval? = nil, limit: Int = 10, perRecording: Int = 5,
                       transcriptVisible: (Recording) -> Bool = { _ in true }) throws -> (hits: [Hit], totalRecordings: Int) {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return ([], 0) }
        var hits: [Hit] = []
        var total = 0
        for r in try recordings(in: range) {
            let found = matches(in: r, query: q, transcript: transcriptVisible(r))
            guard !found.isEmpty else { continue }
            total += 1
            if hits.count < limit {
                hits.append(Hit(recording: r, matches: Array(found.prefix(perRecording)), total: found.count))
            }
        }
        return (hits, total)
    }

    /// 这条录音里所有命中
    public func matches(in r: Recording, query q: String, transcript: Bool = true) -> [Match] {
        var out: [Match] = []
        let summary = summary(r.id)
        let titles = [title(r), summary?.title].compactMap { $0 }.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        for t in titles where TextMatch.contains(t, q) { out.append(Match(field: .title, snippet: TextMatch.snippet(t, q))) }
        if let s = summary {
            if TextMatch.contains(s.summary, q) { out.append(Match(field: .summary, snippet: TextMatch.snippet(s.summary, q))) }
            for k in s.keyPoints where TextMatch.contains(k, q) { out.append(Match(field: .keyPoint, snippet: TextMatch.snippet(k, q))) }
            for t in list(.recording(r.id)) where TextMatch.contains(t.line, q) {
                out.append(Match(field: .actionItem, snippet: TextMatch.snippet(t.line, q), sources: t.sourceRecordings))
            }
        }
        if !transcript {
            for c in conversations(r.id) {
                guard let cs = c.summary else { continue }
                for t in [cs.title, cs.summary] where !t.isEmpty && TextMatch.contains(t, q) {
                    out.append(Match(field: .conversation, snippet: TextMatch.snippet(t, q), conversation: c.uid))
                }
            }
        } else if let segs = self.transcript(r.id).value {
            for (i, seg) in segs.enumerated() where TextMatch.contains(seg.text, q) {
                let before = i > 0 ? segs[i - 1].text : ""
                let after = i + 1 < segs.count ? segs[i + 1].text : ""
                out.append(Match(field: .transcript, time: seg.start,
                                 snippet: TextMatch.snippet(seg.text, q, before: before, after: after)))
            }
        }
        return out
    }
}

private extension Todo {
    var sourceRecordings: Set<UInt32> { Set(wordPlaces.map(\.recording)) }
}

private extension [LibrarySegment] {
    var lines: [ConversationFile.Line] { map { .init(start: $0.start, end: $0.end, text: $0.text) } }
}
