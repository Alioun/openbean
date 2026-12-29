// SPDX-License-Identifier: Apache-2.0

import Foundation
import Observation
import OpenBeanLibrary
import OpenBeanVoice

/// 每日日记：段摘要（写回 segments.json）→ 当天日记（Library/days/<日期>/day.json）→ 日记笔记（笔记文件夹/日记/<日期>.md）。
///
/// - 只在设置「每天写一篇日记」开着时做；切段（ConversationStore）不管开关、不花钱，照常做。
/// - 所有大模型调用排在 NoteService 的队列里，和整条录音的摘要一个一个来。
/// - 增量：段摘要只给还没有的段写（转写改了只有文字变了的段会丢掉旧摘要）；一天的输入（段的指纹和段摘要）
///   没变就不重算日记，所以过去的日子不会反复调用大模型。什么时候算：一条录音转写完 / 重新摘要 / 词表改了字之后，
///   算它涉及的那几天；App 启动和打开开关时算今天和昨天；「今天」页可以手动算某一天。
/// - 失败（服务没开、超时、回复不可用）：已经写好的段摘要留着（每段是完整的），当天日记不写半成品，写日志，下次再试。
///   「回复不可用」按 RetryLedger 退避（10 分钟、1 小时），同一份输入失败 3 次就不再自动试：那一段跳过（日记用其余的段写），
///   那一天的日记标成没写成，等内容变了或用户手动重试。服务不通不算失败次数。
/// - 「认出我的声音」开着、录音扫过且有标签（SpeakerScan.outcome == .labelled）时，段摘要带着「哪句是佩戴者说的」写，
///   日记按他说了多少排。标签后来才有（声纹学好以后补算的）时不自动重写旧的段摘要（那要把以前的转写都再发一遍）：
///   只在手动「重新摘要」一条录音、手动「写这天的日记」时，把那几段标签比摘要新的重写。
@MainActor @Observable
final class DiaryService {
    @ObservationIgnored weak var notes: NoteService?
    @ObservationIgnored private let settings: Settings
    /// 日文件变了就加 1
    private(set) var revision = 0
    /// 正在写日记的天（yyyy-MM-dd）
    private(set) var working: Set<String> = []
    @ObservationIgnored private var cache: [String: DayFile] = [:]
    @ObservationIgnored private var missing: Set<String> = []
    /// 日记没写成的天 → 原因（心力模式页显示，能手动重试）
    private(set) var problems: [String: DayProblem] = [:]
    /// 自动重试的退避记录（存在录音库里，重启也记得）
    @ObservationIgnored private lazy var ledger: RetryLedger = {
        var l = (try? Data(contentsOf: Self.ledgerURL)).flatMap { try? JSONDecoder().decode(RetryLedger.self, from: $0) } ?? RetryLedger()
        l.prune()
        return l
    }()
    private static var ledgerURL: URL { AppPaths.library.appendingPathComponent("llm-retry.json") }

    private func saveLedger() {
        if let d = try? JSONEncoder().encode(ledger) { try? d.write(to: Self.ledgerURL, options: .atomic) }
    }

    /// 某一天的日记为什么没写成
    struct DayProblem: Equatable {
        enum Kind: Equatable {
            /// 模型的回复不能用，等一会儿自动再试
            case retrying(at: Date)
            /// 试了几次都不行，不再自动试
            case gaveUp
            /// 服务不通（下次同步再试）
            case unreachable
            /// 有的段不是照现在的转写切的（下次同步再试）
            case transcriptChanged
        }
        var kind: Kind
        /// 失败次数
        var failures: Int
        /// RetryLedger 里的原因（unusable / truncated / refused）
        var reason: String
    }

    func problem(_ day: Date) -> DayProblem? { problems[key(day)] }

    private static func problem(_ st: RetryLedger.State) -> DayProblem? {
        switch st {
        case .allowed: return nil
        case let .waiting(until, n, why): return DayProblem(kind: .retrying(at: until), failures: n, reason: why)
        case let .gaveUp(n, why): return DayProblem(kind: .gaveUp, failures: n, reason: why)
        }
    }

    private static func segKey(_ ref: ConversationRef) -> String { "seg:\(ref)" }
    private static func dayKey(_ key: String) -> String { "day:\(key)" }

    init(settings: Settings) {
        self.settings = settings
    }

    private var library: LibraryStore? { notes?.library }
    var boundary: DayBoundary { DayBoundary(startHour: settings.dayStartHour) }
    func key(_ day: Date) -> String { DayFile.key(day, calendar: boundary.calendar) }

    // MARK: 读

    /// 某一天（DayBoundary.day(of:) 给的那天 0 点）的日文件。「一天从几点开始」改过之后写的旧文件不算
    func day(_ day: Date) -> DayFile? {
        _ = revision
        let k = key(day)
        let f: DayFile?
        if let c = cache[k] { f = c } else if missing.contains(k) { f = nil } else {
            f = DayFile.read(DayFile.url(library: AppPaths.library, date: k))
            if let f { cache[k] = f } else { missing.insert(k) }
        }
        guard let f, f.dayStartHour == settings.dayStartHour else { return nil }
        return f
    }

    // MARK: 「认出我的声音」的标签

    /// 规则见 WearerLabels（开关开着、这条按声纹判定过）
    private func labelsNewer(_ r: Recording, _ c: Conversation) -> Bool {
        WearerLabels.summaryIsStale(c, enabled: library?.speakers.enabled == true, scan: r.speakerScan)
    }

    private func wearerStats(_ r: Recording, _ c: Conversation, _ segs: [TranscriptSegment]) -> WearerStats? {
        WearerLabels.stats(c, segments: segs, enabled: library?.speakers.enabled == true, scan: r.speakerScan)
    }

    // MARK: 段摘要

    /// 给这条录音还没有段摘要的段写段摘要（force：全部重写）。全部写完返回 true；服务不可用或出错返回 false（写日志）
    @discardableResult
    func summarizeConversations(_ id: UInt32, force: Bool, backend: (any LLMBackend)?, labelsNewer: Bool = false) async -> Bool {
        do { try await summarize(id, force: force, backend: backend, labelsNewer: labelsNewer); return true } catch {
            if let deferred = error as? Deferred {
                Log.write("段摘要 \(id)：上次的回复不能用，\(deferred.text)")
            } else {
                Log.write("段摘要 \(id) 没写完：\(error)，下次再试")
            }
            return false
        }
    }

    /// 段摘要在退避中，这次没有发请求
    private struct Deferred: Error {
        let state: RetryLedger.State
        var text: String {
            if case let .waiting(until, n, _) = state {
                return "已失败 \(n) 次，\(until.formatted(date: .omitted, time: .shortened)) 之后再自动试"
            }
            return "不再自动试"
        }
    }

    /// 段不是照现在的转写切的，不能拿来合成整条的摘要
    struct TranscriptChanged: Error {}

    /// 最近一次段摘要没写完的退避状态（日记那一层用来给出原因）
    @ObservationIgnored private var lastSegmentState: RetryLedger.State = .allowed

    /// 现在的模型该写、还没写摘要的段。没有模型时按设备外的算
    private func awaitsSummary(_ c: Conversation) -> Bool {
        c.kind == nil && ModelGate(sendsTextOffDevice: notes?.backend?.sendsTextOffDevice ?? true).admits(c)
    }

    /// labelsNewer：也重写标签比摘要新的段（只有手动写某天的日记时）。anyway：只写用户允许的这一段，私密的也发
    func summarize(_ id: UInt32, force: Bool, backend: (any LLMBackend)?, labelsNewer: Bool = false, anyway: SummaryPermission? = nil) async throws {
        guard let library, let notes, let r = library.recordings.first(where: { $0.id == id }), r.transcribed, !r.isDictation else { return }
        let todo = library.conversations.conversations(id).filter {
            anyway.map { [uid = $0.uid] in $0.conversation.uid == uid } ?? (force || $0.kind == nil || (labelsNewer && self.labelsNewer(r, $0)))
        }
        guard !todo.isEmpty else { try dropLostTodos(id); return }
        guard let backend else { throw URLError(.badURL) }
        // Keep the text and the indices of excluded dictations from the same transcript.
        let segs = library.transcript(id)
        guard await backend.check() == .ok else { throw URLError(.cannotConnectToHost) }
        let gated = GatedSummarizer(await notes.summarizer(backend))
        let cap = settings.todoCap
        let timed = segs.map { TimedLine(start: $0.start, text: $0.text) }
        let t0 = Date()
        var calls = 0, dropped = 0, droppedMine = 0, labelled = 0, unverified = 0
        let spans = segs.map { (start: $0.start, end: $0.end) }
        lastSegmentState = .allowed
        // 私密的先写：切开后，旧待办先由说它的那段认走
        var rest = Array((todo.filter(\.isPrivate) + todo.filter { !$0.isPrivate }).reversed())
        // A new title renames the conversation's note, and the notes that link to it have to follow, also when only a diary needed the summary.
        var hasSaved = false
        defer { if hasSaved { notes.vault.changed(id) } }
        while let next = rest.popLast() {
            // 等别的段的时候标签可能改了、段可能重新切过，照现在的来
            let ref = ConversationRef(recording: id, uid: next.uid)
            guard let file = library.conversations.file(id), let c = file.segments.first(where: { $0.uid == next.uid }),
                  c.hash == next.hash else { continue }
            // 用户在这段里做了重点标记的句子：送给模型的转写里注明（下标相对这段）
            // 录音豆在录时用语音输入说的句子（Conversation.voiceTyping）不送给模型
            let spoken = c.spokenLines
            guard !spoken.isEmpty else { continue }
            let asks = gated.needsRequest(c, transcript: timed)
            guard !asks || gated.admits(c, anyway: anyway) else {
                Log.write("段摘要 \(ref)：私密，模型在设备外，" + (anyway == nil ? "跳过" : "用户允许之后变了，不发"))
                continue
            }
            guard c.isCut(from: segs) else {
                Log.write("段摘要 \(ref)：段和现在的转写对不上，跳过")
                continue
            }
            let lk = Self.segKey(ref)
            if force { ledger.reset(lk) }
            switch ledger.state(lk, signature: c.hash) {
            case .allowed: break
            case .gaveUp:
                // 试够了：这段跳过，日记用其余的段写；内容变了或手动重试时再来
                lastSegmentState = ledger.state(lk, signature: c.hash)
                Log.write("段摘要 \(ref)：回复不能用已到 \(RetryLedger.maxFailures) 次，跳过这段")
                continue
            case let st:
                lastSegmentState = st
                throw Deferred(state: st)
            }
            let markedLines = Set(c.marks.compactMap { MarkPlacement.line(for: $0, spans: spans) })
            let marked = Set(spoken.enumerated().filter { markedLines.contains($0.element) }.map(\.offset))
            // 「认出我的声音」：佩戴者说的句子（下标相对这段）；标签不能用时 nil，提示词和以前一样
            let stats = wearerStats(r, c, segs)
            let wearer = stats.map { _ in Set(spoken.enumerated().filter { segs[$0.element].isWearer == true }.map(\.offset)) }
            // 别人说的句子也标出来（[other]）；isWearer 为 nil 的是不知道（[?]），不当作别人
            let other = stats == nil ? [] : Set(spoken.enumerated().filter { segs[$0.element].isWearer == false }.map(\.offset))
            var source = TodoMatching.Source(c, of: id, in: file)
            var res: ConversationSummarizer.Result
            do {
                // 用 agent 当大模型时告诉它这是哪一段
                let known = gated.offered(notes.todos.candidates(for: source, isPrivate: c.isPrivate, gate: gated.gate))
                let sent = asks ? notes.sources(of: known).union([.conversation(ref)]) : []
                res = try await notes.send(sent, through: gated.gate, purpose: "conversation summary \(ref)", allowed: anyway?.conversation) {
                    try await gated.summarize(c, transcript: timed, marked: marked, wearer: wearer, other: other, todoCap: cap,
                                              day: CalendarDay(c.wallStart), known: known, anyway: anyway)
                }
            } catch is NoteService.Withdrawn {
                rest.append(next)
                continue
            } catch {
                if RetryLedger.counts(error) {
                    ledger.failed(lk, signature: c.hash, reason: RetryLedger.reason(error))
                    saveLedger()
                    lastSegmentState = ledger.state(lk, signature: c.hash)
                } else {
                    lastSegmentState = .allowed
                }
                throw error
            }
            if ledger.entries[lk] != nil { ledger.succeeded(lk); saveLedger() }
            calls += res.calls
            dropped += res.droppedNames
            droppedMine += res.droppedMine
            unverified += res.unverifiedMine
            if stats != nil { labelled += 1 }
            // 等大模型的时候可能重新切过段：这段没了或文字变了，这份摘要和里面的待办都不要
            guard let now = library.conversations.file(id),
                  now.segments.contains(where: { $0.uid == c.uid && $0.hash == c.hash }) else { continue }
            source = .init(c, of: id, in: now, isWritten: res.summary != nil)
            try notes.todos.reconcile(res.todos, from: source)
            // 段摘要里存一份记录现在的样子，MCP 和写日记时读
            res.summary?.list(notes.todos.todos(in: [source.place]))
            guard library.conversations.setSummary(ref, hash: c.hash, kind: res.kind, summary: res.summary,
                                                   model: backend.modelName, wearer: stats, guess: res.label) else { throw NoteService.NotSaved() }
            hasSaved = true
        }
        try dropLostTodos(id)
        Log.write(String(format: "段摘要 %u：%d 段，%d 次调用，%.0f 秒，丢掉转写里找不到的名字 %d 个",
                         id, todo.count, calls, Date().timeIntervalSince(t0), dropped)
                  + (labelled > 0 ? "；\(labelled) 段带本人标签，对不上本人原话、改成别人的待办 \(droppedMine) 条，说是本人说的、核不出来的要点 \(unverified) 条" : ""))
    }

    /// 重新切段后有的段没了，它们的话在别的段里。剩下的公开段都有摘要之后，只有没了的段提过的待办去掉
    private func dropLostTodos(_ id: UInt32) throws {
        guard let notes, let file = library?.conversations.file(id) else { return }
        try notes.todos.dropLostConversations(of: id, in: file)
    }

    /// 开着日记时整条录音的摘要：以段摘要为准。一段直接用；多段时用合并提示词合成一份（一次调用）
    /// 模型在设备外时，私密的段不参加合并，leftOut 记着它们的时间
    func recordingSummary(_ id: UInt32, force: Bool) async throws -> (summary: RecordingSummary, leftOut: [ClosedRange<Double>]?) {
        try await summarize(id, force: force, backend: notes?.backend)
        guard let library, let notes, let backend = notes.backend else { throw URLError(.badURL) }
        let gated = GatedSummarizer(await notes.summarizer(backend))
        guard var file = library.conversations.file(id) else { throw Summarizer.Failure.tooShort }
        for i in file.segments.indices {
            let ref = ConversationRef(recording: id, uid: file.segments[i].uid)
            file.segments[i].summary = file.segments[i].summary.map { notes.todos.summary($0, of: ref, gate: gated.gate) }
        }
        let segs = library.transcript(id)
        guard file.segments.allSatisfy({ $0.isCut(from: segs) }) else { throw TranscriptChanged() }
        let texts = segs.map(\.text)
        let open = file.segments.filter { $0.summary != nil && gated.gate.admits($0) }.map { ConversationRef(recording: id, uid: $0.uid) }
        // 只有一份时直接用，不发请求
        let sent = open.count > 1 ? carried(by: open, through: gated.gate) : []
        return try await notes.send(sent, through: gated.gate, purpose: "recording summary \(id) (merging its conversations)") { [file] in
            try await gated.merge(file, transcript: texts)
        }
    }

    /// 这几段的段摘要里可能有哪些段的话：待办可能是和别的段共用的
    private func carried(by refs: [ConversationRef], through gate: ModelGate) -> Set<TodoPlace> {
        let places = refs.map { TodoPlace.conversation($0) }
        return notes?.sources(of: notes?.todos.todos(in: places, gate: gate) ?? []).union(places) ?? Set(places)
    }

    // MARK: 日

    /// 这条录音涉及的那几天（按段归天，再加上以前的日文件里引用过它的天）重算日记。
    /// 返回汇总的结果（心力模式页的四步条用）：哪天服务不通就算服务不通，哪天没写成就算没写成
    @discardableResult
    func refreshDays(touching id: UInt32) async -> SyncRun.DiaryResult {
        guard settings.mode.writesDiary, let library else { return .written }
        var keys = Set(DayAssignment.days(of: library.conversations.conversations(id), boundary: boundary).keys)
        keys.formUnion(daysReferencing(id))
        var results: [SyncRun.DiaryResult] = []
        for k in keys.sorted() { results.append(await refreshDay(k)) }
        return .combined(results)
    }

    /// 请求和失败后的检查用同一个后端，避免等待期间切换设置后报错对象变了
    private struct DiaryTarget {
        let backend: (any LLMBackend)?
        let issue: SyncRun.DiaryIssue

        @MainActor init(_ settings: Settings) {
            backend = settings.llmBackend
            switch settings.llmChoice {
            case .agent: issue = backend == nil ? .agentNotAllowed : .noAgent
            case .codex: issue = .codex
            case .claudeCode: issue = .claudeCode
            case .service, .onDevice, .none: issue = .server
            }
        }
    }

    /// 没写成时分清是服务不通还是别的原因，并记下这天的问题（心力模式页显示）
    private func failure(_ key: String, target: DiaryTarget, state: RetryLedger.State? = nil) async -> SyncRun.DiaryResult {
        if await target.backend?.check() != .ok {
            problems[key] = DayProblem(kind: .unreachable, failures: 0, reason: "unreachable")
            return .unavailable(target.issue)
        }
        let st = state ?? lastSegmentState
        problems[key] = Self.problem(st) ?? DayProblem(kind: .retrying(at: Date()), failures: 0, reason: "unusable")
        return .failed
    }

    /// 启动、打开开关时：今天和昨天（排进队列；先等切段补算跑完）
    func catchUp() {
        guard settings.mode.writesDiary, let notes, let library else { return }
        let today = boundary.day(of: Date())
        let keys = [key(boundary.day(today, offsetBy: -1)), key(today)]
        notes.enqueue { [weak self] in
            await library.conversations.waitForBackfill()
            for k in keys { await self?.refreshDay(k) }
        }
    }

    /// 「今天」页手动：重算某一天（排进队列）
    func requestDay(_ day: Date) {
        let k = key(day)
        // 手动重试：清掉这天和这天各段的退避记录，马上再试一次
        ledger.reset(Self.dayKey(k))
        for (r, c) in gather(boundary.interval(of: day)) { ledger.reset(Self.segKey(ConversationRef(recording: r.id, uid: c.uid))) }
        saveLedger()
        problems[k] = nil
        notes?.enqueue { [weak self] in await self?.refreshDay(k, force: true) }
    }

    /// 删了某条录音的本机副本：引用过它的那几天重算
    func recordingRemoved(_ id: UInt32) {
        guard settings.mode.writesDiary else { return }
        let keys = daysReferencing(id)
        guard !keys.isEmpty else { return }
        notes?.enqueue { [weak self] in for k in keys.sorted() { await self?.refreshDay(k) } }
    }

    private func dayKeys() -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: AppPaths.library.appendingPathComponent("days").path)) ?? []
    }

    /// 读坏了的那天说不清有哪些录音，也算
    func daysReferencing(_ id: UInt32) -> Set<String> {
        Set(dayKeys().filter { name in
            let url = DayFile.url(library: AppPaths.library, date: name)
            return (cache[name] ?? DayFile.read(url)).map { $0.isDamaged || $0.conversations.contains { $0.ref.recording == id } }
                ?? FileManager.default.fileExists(atPath: url.path)
        })
    }

    /// 当天的段：开始时刻落在这一天里的（录音最早可以从前一天开始）
    private func gather(_ interval: DateInterval) -> [(Recording, Conversation)] {
        guard let library else { return [] }
        var out: [(Recording, Conversation)] = []
        for r in library.recordings where r.transcribed && !r.isDictation
            && r.start < interval.end && r.start >= interval.start.addingTimeInterval(-86_400) {
            for c in library.conversations.conversations(r.id) where c.wallStart >= interval.start && c.wallStart < interval.end {
                out.append((r, c))
            }
        }
        return out.sorted { $0.1.wallStart < $1.1.wallStart }
    }

    private static let signatureEncoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        return e
    }()

    /// 这天的段、每段佩戴者说了多少和输入的签名，都取自同一时刻。有段和现在的转写对不上时记下原因，返回 nil
    private func dayInputs(_ key: String, _ day0: Date) -> (included: [(Recording, Conversation)], shares: [ConversationRef: Double], signature: String)? {
        guard let library else { return nil }
        let included = gather(boundary.interval(of: day0))
        // 每段佩戴者说了多少（按现在的标签算，代码算，不经大模型）；没有能用的标签时 nil
        var shares: [ConversationRef: Double] = [:]
        for (id, items) in Dictionary(grouping: included, by: { $0.0.id }) {
            let t = library.transcript(id)
            guard items.allSatisfy({ $0.1.isCut(from: t) }) else {
                Log.write("日记 \(key)：录音 \(id) 的段和现在的转写对不上，下次再试")
                problems[key] = DayProblem(kind: .transcriptChanged, failures: 0, reason: "")
                return nil
            }
            for (r, c) in items {
                if let s = wearerStats(r, c, t)?.share { shares[ConversationRef(recording: id, uid: c.uid)] = s }
            }
        }
        // 带标签的一天签名换一个版本（带标签的做法改了就换：v3 只标本人，v4 要点分说话人）；没有标签的日子签名和以前一样，不会重写
        let signature = DayFile.signature(included.map { r, c in
            // 键要排序：不排序时 JSONEncoder 的键顺序每次可能不同，签名跟着变，内容没变也会重写日记
            let s = (try? Self.signatureEncoder.encode(c.summary)).map { String(decoding: $0, as: UTF8.self) } ?? ""
            let share = shares[ConversationRef(recording: r.id, uid: c.uid)].map { String(format: "|wearer=%.2f", $0) } ?? ""
            // 没有私密段的日子签名和以前一样
            return "\(r.id)#\(c.uid)|\(c.hash)|\(c.kind ?? "")|\(s)|marks=\(c.marks)" + share + (c.isPrivate ? "|private" : "")
        } + [shares.isEmpty ? "diary-v2" : "diary-v4-speakers", "start=\(settings.dayStartHour)", "tz=\(TimeZone.current.identifier)"])
        return (included, shares, signature)
    }

    /// 重算某一天的日记。返回 .written 也包括「输入没变，不用重写」和「这天已经没有录音」
    @discardableResult
    func refreshDay(_ key: String, force: Bool = false) async -> SyncRun.DiaryResult {
        guard settings.mode.writesDiary, let library, let notes, let day0 = DayFile.day(key, calendar: boundary.calendar) else { return .written }
        let url = DayFile.url(library: AppPaths.library, date: key)
        let found = gather(boundary.interval(of: day0))
        guard !found.isEmpty else {
            // 这天的录音都删了：日文件跟着去掉（知识库里的日记笔记不动）
            if FileManager.default.fileExists(atPath: url.path) {
                rememberRecordings(key)
                try? FileManager.default.removeItem(at: url)
                Log.write("日记 \(key)：已经没有录音，去掉日文件")
            }
            cache[key] = nil
            missing.insert(key)
            revision += 1
            return .written
        }
        // 先把段摘要补齐；没补齐就不写（不写半成品）。手动写这天时，标签比摘要新的段也重写（只这一天的段）
        let stale = force ? Set(found.filter { labelsNewer($0.0, $0.1) }.map(\.0.id)) : []
        if !stale.isEmpty { Log.write("日记 \(key)：\(stale.count) 条录音有段的本人标签比段摘要新，重写这些段") }
        for id in Set(found.filter { awaitsSummary($0.1) }.map(\.0.id)).union(stale).sorted() {
            let target = DiaryTarget(settings)
            guard await summarizeConversations(id, force: false, backend: target.backend, labelsNewer: stale.contains(id)) else {
                Log.write("日记 \(key)：段摘要没写完，下次再试")
                return await failure(key, target: target)
            }
        }
        guard let (before, _, sig) = dayInputs(key, day0) else { return .failed }
        if !force, let old = DayFile.read(url), old.version == DayFile.currentVersion, old.signature == sig, !old.isDamaged {
            if noteRecord(key) == nil { writeNote(old) }
            problems[key] = nil
            return .written
        }
        let dk = Self.dayKey(key)
        if force { ledger.reset(dk) }
        let st = ledger.state(dk, signature: sig)
        if st != .allowed {
            // 同一份输入上次的回复不能用：退避中或已放弃，这次不发请求
            Log.write("日记 \(key)：上次的回复不能用，\(Deferred(state: st).text)")
            problems[key] = Self.problem(st)
            return .failed
        }
        let target = DiaryTarget(settings)
        let gate = ModelGate(sendsTextOffDevice: target.backend?.sendsTextOffDevice ?? true)
        let backendReady = before.contains { gate.admits(isPrivate: $0.1.isPrivate) } ? await target.backend?.check() == .ok : true
        guard let backend = target.backend, backendReady else {
            Log.write("日记 \(key)：服务不可用，下次再试")
            problems[key] = DayProblem(kind: .unreachable, failures: 0, reason: "unreachable")
            return .unavailable(target.issue)
        }
        working.insert(key)
        defer { working.remove(key) }
        let gated = GatedSummarizer(await notes.summarizer(backend))
        // Labels, transcripts and to-dos can change while we wait. From here to `send` nothing waits,
        // so the request's text and the conversations it is checked for come from the same state.
        guard let (included, shares, now) = dayInputs(key, day0) else { return .failed }
        guard now == sig else {
            Log.write("日记 \(key)：等的时候这天的段变了，照现在的重写")
            return await refreshDay(key, force: force)
        }
        // 当天的重点标记：每个标记的时刻、所在的段和前后的原话（代码摘，不经大模型）
        let marks = Dictionary(grouping: included, by: { $0.0.id }).flatMap { id, items -> [DiaryMark] in
            let t = library.transcript(id)
            return DiaryMark.collect(recording: id, recordingStart: items[0].0.start, conversations: items.map(\.1),
                                     spans: t.map { ($0.start, $0.end) }, texts: t.map(\.text))
        }.sorted { $0.wall < $1.wall }
        var sample = ""
        let hidden = Set(included.filter { $0.1.isPrivate }.map { ConversationRef(recording: $0.0.id, uid: $0.1.uid) })
        let inputs = included.map { r, c in
            let texts = c.spokenTexts(in: library.transcript(r.id))
            if sample.count < 4000 { sample += texts.joined().prefix(4000 - sample.count) }
            let ref = ConversationRef(recording: r.id, uid: c.uid)
            return DiaryWriter.Input(ref: ref, wallStart: c.wallStart, wallEnd: c.wallEnd,
                                     kind: c.kind, summary: c.summary.map { notes.todos.summary($0, of: ref, gate: gate) },
                                     chars: texts.reduce(0) { $0 + $1.count },
                                     marks: marks.filter { $0.ref == ref }.map { $0.quote.joined(separator: " ") }
                                         .filter { !$0.isEmpty }, wearerShare: shares[ref])
        }
        let open = inputs.filter { gate.admits(isPrivate: hidden.contains($0.ref)) }
        let t0 = Date()
        let out: DiaryWriter.Output, leftOut: [ConversationRef]?
        do {
            let words = sample
            let isBrief = DiaryWriter.isBrief(open)
            func sources(_ inputs: [DiaryWriter.Input]) -> Set<TodoPlace> { isBrief ? [] : carried(by: inputs.map(\.ref), through: gate) }
            (out, leftOut) = try await notes.send(sources(open), through: gate, carrying: library.conversations.times(of: sources(DiaryWriter.usable(open))), purpose: "diary \(key)") {
                try await gated.diary(inputs, private: hidden, languageSample: words)
            }
        } catch is NoteService.Withdrawn {
            Log.write("日记 \(key)：等的时候有一段标成了私密，照现在的标签重写")
            return await refreshDay(key, force: force)
        } catch {
            Log.write("日记 \(key) 没写成：\(error)，下次再试")
            if RetryLedger.counts(error) {
                ledger.failed(dk, signature: sig, reason: RetryLedger.reason(error))
                saveLedger()
                return await failure(key, target: target, state: ledger.state(dk, signature: sig))
            }
            return await failure(key, target: target)
        }
        if ledger.entries[dk] != nil { ledger.succeeded(dk); saveLedger() }
        problems[key] = nil
        let secs = Date().timeIntervalSince(t0)
        var diary = out.diary
        let places = included.flatMap { r, c in library.conversations.todoPlaces(r.id, only: c) }
        diary?.list(notes.listedTodos(in: places, cap: settings.todoCap), conversations: inputs.map(\.ref))
        let day = DayFile(date: key, timeZone: TimeZone.current.identifier, dayStartHour: settings.dayStartHour, signature: sig,
                          status: out.status,
                          conversations: included.map { r, c in
                              DayConversation(ref: ConversationRef(recording: r.id, uid: c.uid), wallStart: c.wallStart,
                                              wallEnd: c.wallEnd, hash: c.hash, wallApprox: c.wallApprox, kind: c.kind,
                                              title: c.summary?.title, summary: c.summary?.summary,
                                              wearerShare: shares[ConversationRef(recording: r.id, uid: c.uid)])
                          },
                          diary: diary, model: backend.modelName, createdAt: Date(),
                          stats: DayStats(calls: out.calls, seconds: secs, dropped: out.dropped), marks: marks, leftOut: leftOut)
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            rememberRecordings(key)
            try day.encoded().write(to: url, options: .atomic)
        } catch {
            Log.write("写日文件失败 \(key)：\(error)")
            return .failed
        }
        cache[key] = day
        missing.remove(key)
        revision += 1
        Log.write(String(format: "已写日记 %@：%d 段，%@，%d 次调用，%.0f 秒，丢掉出处对不上的 %d 条、重复的 %d 条，待办 %d 条",
                         key, included.count, out.status.rawValue, out.calls, secs, out.dropped, out.duplicates, diary?.todos.count ?? 0))
        if out.labelled {
            Log.write("日记 \(key)：带本人标签，\(shares.count) 段知道本人说了多少（\(shares.values.filter { $0 == 0 }.count) 段没说话），"
                      + "本人的待办 \(diary?.myTodos.count ?? 0) 条、别人的 \(diary?.otherTodos.count ?? 0) 条")
        }
        if !out.dropReasons.isEmpty {
            Log.write("日记 \(key) 丢掉的条目：" + out.dropReasons.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: "，")
                      + "，要点 \(out.diary?.highlights.count ?? 0) 条")
        }
        writeNote(day)
        return .written
    }

    // MARK: 日记笔记

    private func noteRecordURL(_ key: String) -> URL { DayFile.folder(library: AppPaths.library, date: key).appendingPathComponent("note.json") }

    private func noteRecord(_ key: String) -> NoteRecord? {
        guard let d = try? Data(contentsOf: noteRecordURL(key)) else { return nil }
        return try? JSONDecoder().decode(NoteRecord.self, from: d)
    }

    /// 日文件要换掉或去掉了：里面的录音记到日记笔记的记录里，以后标成私密时还找得到这份笔记
    private func rememberRecordings(_ key: String) {
        guard var record = noteRecord(key), let old = cache[key] ?? DayFile.read(DayFile.url(library: AppPaths.library, date: key)) else { return }
        let known = Set(record.recordings ?? []), all = known.union(old.conversations.map(\.ref.recording))
        guard all != known else { return }
        record.recordings = all.sorted()
        do { try JSONEncoder().encode(record).write(to: noteRecordURL(key), options: .atomic) } catch {
            Log.write("日记 \(key)：没记下笔记里有过的录音：\(error)")
        }
    }

    /// 日记笔记所在的文件夹：设置里的相对路径（规则见 DiaryNote.folder）；不合规时用默认的子文件夹
    var noteFolder: URL? {
        guard let dir = notes?.notesFolder else { return nil }
        return DiaryNote.folder(settings.diaryFolder, notesFolder: dir, defaultName: String(localized: "Diary"))
            ?? DiaryNote.folder("", notesFolder: dir, defaultName: String(localized: "Diary"))
    }

    /// 设置里填的日记文件夹不合规（跑到笔记文件夹的上一级以外、绝对路径等）
    var diaryFolderInvalid: Bool {
        guard let dir = notes?.notesFolder else { return false }
        return DiaryNote.folder(settings.diaryFolder, notesFolder: dir, defaultName: "Diary") == nil
    }

    /// 日记笔记的小节标题，跟着 App 的语言
    static var labels: DiaryNote.Labels {
        DiaryNote.Labels(overview: String(localized: "Overview of the day"), decisions: String(localized: "Decided"),
                         todos: String(localized: "To-dos"), peopleAndThings: String(localized: "People and things mentioned"),
                         people: String(localized: "People"), things: String(localized: "Things"),
                         conversations: String(localized: "Conversations"), transcript: String(localized: "Transcript"),
                         media: String(localized: "media"), marks: String(localized: "Marked moments"),
                         highlights: String(localized: "Highlights"), myTodos: String(localized: "My to-dos"),
                         otherTodos: String(localized: "Other people's to-dos"), saidByMe: String(localized: "said by you"),
                         saidByOthers: String(localized: "said by others"), noSummary: NoteService.noSummaryText)
    }

    /// 提到这条录音的、或以前提到过的那几天的日记笔记，和它们现在该写成什么样
    func writtenNotes(touching id: UInt32) -> [(path: String, now: String)] {
        let referencing = daysReferencing(id)
        return dayKeys().sorted().flatMap { k -> [(path: String, now: String)] in
            guard let record = noteRecord(k), referencing.contains(k) || record.recordings?.contains(id) == true else { return [] }
            let paths = record.paths
            let day = cache[k] ?? DayFile.read(DayFile.url(library: AppPaths.library, date: k))
            let now = if let day, let notes, let folder = noteFolder { noteText(of: day, in: folder, notes) } else { "" }
            return paths.map { ($0, now) }
        }
    }

    /// 标签变了：这几天的日记笔记按现在的标签再写一遍。不问大模型，用户改过的、没写过的都不动
    func rewriteNotes(touching id: UInt32) {
        for k in daysReferencing(id).sorted() {
            if let day = cache[k] ?? DayFile.read(DayFile.url(library: AppPaths.library, date: k)) { writeNote(day, refresh: true) }
        }
    }

    /// 写（或重写）某天的日记笔记。规则同逐条笔记：没被改过就原地覆盖；用户改过就不动它，另写一份。
    /// refresh：只重写写过、没被改过的那份。有新版笔记的日子，这里只刷新以前写过的
    func writeNote(_ day: DayFile, refresh: Bool = false) {
        guard let notes else { return }
        notes.vault.changed(day)
        guard settings.mode.writesDiary && !notes.vault.covers(day) || refresh, let folder = noteFolder else { return }
        let fm = FileManager.default
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        var target: URL?
        if let rec = noteRecord(day.date) {
            let old = URL(fileURLWithPath: rec.path)
            if old.deletingLastPathComponent().standardizedFileURL.path == folder.standardizedFileURL.path, fm.fileExists(atPath: old.path) {
                switch NoteRules.existing(edited: rec.isEdited, mode: refresh ? .refresh : .auto) {
                case .overwrite: target = old
                case .newFile: Log.write("日记笔记被改过，另写一份：\(old.lastPathComponent)")
                case .ask, .skip: break
                }
            }
        }
        if target == nil, refresh { return }
        if target == nil {
            var name = "\(day.date).md", n = 2
            while fm.fileExists(atPath: folder.appendingPathComponent(name).path) { name = "\(day.date)-\(n).md"; n += 1 }
            target = folder.appendingPathComponent(name)
        }
        guard let url = target else { return }
        let text = noteText(of: day, in: folder, notes)
        do {
            try NoteRecord.write(text, to: url, record: noteRecordURL(day.date), after: noteRecord(day.date))
        } catch {
            Log.write("写日记笔记失败 \(day.date)：\(error)")
            return
        }
        Log.write("已写日记笔记 \(day.date)：\(url.lastPathComponent)")
    }

    /// 这天的日记笔记现在该写成什么样
    private func noteText(of day: DayFile, in folder: URL, _ notes: NoteService) -> String {
        var links: [ConversationRef: String] = [:]
        for c in day.conversations {
            links[c.ref] = notes.noteURL(c.ref.recording).map { DiaryNote.relativeLink(from: folder, to: $0) } ?? "openbean://open/\(c.ref.recording)"
        }
        let ids = Array(Set(day.conversations.map(\.ref.recording))).sorted()
        let spoken = day.conversations.reduce(0.0) { $0 + max($1.wallEnd.timeIntervalSince($1.wallStart), 0) }
        let frozen = links
        let conversations = library?.conversations
        let marked = Dictionary(day.conversations.map { entry in
            // 录音删了、不知道当时标的什么：当私密
            (entry.ref, conversations?.file(entry.ref.recording)?.isPrivate(entry) ?? true ? ConversationLabel.private : conversations?.conversation(entry.ref)?.label?.value)
        }, uniquingKeysWith: { $0 == .private ? $0 : $1 }).compactMapValues { $0 }
        return DiaryNote.render(.init(day: day, recordedSeconds: spoken, recordings: ids, labels: Self.labels, marked: marked) {
            frozen[$0] ?? "openbean://open/\($0.recording)"
        })
    }
}
