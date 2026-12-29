// SPDX-License-Identifier: Apache-2.0

#if os(macOS)
import AppKit
#endif
import Foundation
import Observation
import OpenBeanLibrary
import OpenBeanVoice

/// 存在录音文件夹里的摘要（summary.json）
struct StoredSummary: Codable, Sendable {
    var summary: RecordingSummary
    var createdAt: Date
    var model: String
    /// 摘要自动填进去的标题；用户没改过标题时，重新摘要会换成新标题
    var appliedTitle: String?
    /// 写它的模型在设备外时，没给它看的私密对话的时间（秒，相对录音开头）。nil：都给它看了
    var leftOut: [ClosedRange<Double>]?
    /// agent 写的：它可能没看到的话的时间（`LibrarySummary.mayLack`）
    var mayLack: [ClosedRange<Double>]?
    /// 写它的版本已经会记哪些段发出去过（`Conversation.sentOffDevice`）。以前的没有
    var knowsSent: Bool?
}

/// 写到知识库里的笔记（note.json，录音的和日记的）：路径，写入后的修改时间和写进去的内容的指纹
struct NoteRecord: Codable {
    var path: String
    var writtenAt: Date
    /// 以前的记录没有
    var fingerprint: String?
    /// 以前写过、现在不再写的文件：用户改过的、留在别的文件夹里的。标成私密时要查里面还有没有转写
    var earlier: [String]?
    /// 只有日记的：以前的日文件里有过的录音。日文件换掉或去掉以后，笔记里可能还有它们的话
    var recordings: [UInt32]?

    /// 写笔记，再记到 record。新文件记不下来就不留着：以后标成私密时，OpenBean 找不到它
    static func write(_ text: String, to url: URL, record: URL, after old: NoteRecord?) throws {
        let fm = FileManager.default
        let isNew = !fm.fileExists(atPath: url.path)
        try text.write(to: url, atomically: true, encoding: .utf8)
        let kept = NoteRules.earlier(old?.paths ?? [], besides: url.path)
        let new = NoteRecord(path: url.path, writtenAt: modified(url) ?? Date(), fingerprint: NoteRules.fingerprint(Data(text.utf8)),
                             earlier: kept.isEmpty ? nil : kept, recordings: old?.recordings)
        do { try JSONEncoder().encode(new).write(to: record, options: .atomic) } catch {
            if isNew { try? fm.removeItem(at: url) }
            throw error
        }
    }

    var paths: [String] { [path] + (earlier ?? []) }

    /// 写完之后文件变过
    var isEdited: Bool {
        let url = URL(fileURLWithPath: path)
        return NoteRules.edited(try? Data(contentsOf: url), fingerprint: fingerprint, modified: Self.modified(url) ?? .distantPast, writtenAt: writtenAt)
    }

    private static func modified(_ url: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }
}

/// 手动摘要失败的原因
struct SummaryError {
    var message: String
    /// 失败的是这一段的「仍要摘要」：要重试，去它的标签那里再点一次。整条录音的「重试」不会给它写摘要
    var conversation: ConversationRef?
}

/// 录音摘要 + 知识库笔记。
/// 任务排成一队依次执行，免得同时下载的几条录音一起压到本机模型上。
///
/// 覆盖规则：记下每条笔记写了什么（指纹）。之后再写（重新摘要、自动写入、补写）时，
/// 文件没被改过就原地覆盖；文件被用户改过（NoteRules.edited）就不动它，另写一份新文件
/// （同名规则加 -HHmm），并改为记住新文件。手动「保存笔记」遇到改过的文件会先问：替换还是另存。
@MainActor @Observable
final class NoteService {
    /// 正在摘要的录音 → 进度（0…1）
    private(set) var summarizing: [UInt32: Double] = [:]
    /// 手动摘要失败的原因（自动摘要失败只写日志）
    private(set) var errors: [UInt32: SummaryError] = [:]
    /// 补写笔记的进度
    private(set) var backfill: (done: Int, total: Int)?
    /// 摘要变了就加一，界面靠它刷新（缓存本身不参与观察，免得在界面刷新时改状态）
    private(set) var revision = 0
    @ObservationIgnored private var summaries: [UInt32: StoredSummary] = [:]
    /// 没有摘要的录音（免得每次刷新都去读磁盘）
    @ObservationIgnored private var noSummary: Set<UInt32> = []

    @ObservationIgnored weak var library: LibraryStore?
    @ObservationIgnored let settings: Settings
    @ObservationIgnored private var queue: Task<Void, Never>?
    /// 每日日记（段摘要、当天日记、日记笔记），和摘要共用这一个队列
    @ObservationIgnored let diary: DiaryService
    /// 新版笔记（Obsidian 库、Markdown 文件夹）。它管的录音，这里不再写笔记
    @ObservationIgnored let vault: VaultService
    /// 待办的记录。摘要、日记和笔记里的待办都从这里来
    @ObservationIgnored let todos = TodoStore(library: AppPaths.library)

    init(settings: Settings) {
        self.settings = settings
        // 大模型回复不能用时，包里记的元数据（结束原因、字数、推理）写进 App 的日志
        LLMLog.sink = { Log.write($0) }
        do { try todos.finishDeletions() } catch { Log.write("上次没删完的录音，待办没去掉，下次启动再试：\(error)") }
        do {
            if let r = try TodoMigration.run(library: AppPaths.library, store: todos,
                                                boundary: DayBoundary(startHour: settings.dayStartHour), by: settings.deviceID) {
                Log.write("待办搬进记录：\(r.todos) 条" + (r.unread.isEmpty ? "" : "，读不出来、下次再试：\(r.unread.joined(separator: "、"))"))
            }
        } catch {
            Log.write("待办没搬成，下次启动再试：\(error)")
        }
        if !todos.unreadable.isEmpty { Log.write("读不出来的待办，原样留着：\(todos.unreadable.sorted().joined(separator: "、"))") }
        #if os(macOS)
        AgentLLMQueue(library: AppPaths.library).removeAll()
        #endif
        diary = DiaryService(settings: settings)
        vault = VaultService(settings: settings)
        diary.notes = self
        vault.notes = self
        todos.willChange = { [weak vault] ids in MainActor.assumeIsolated { vault?.willChangeTodos(of: ids) } }
    }

    // MARK: 存取

    private func summaryURL(_ id: UInt32) -> URL? { library?.folder(id).appendingPathComponent("summary.json") }
    private func noteRecordURL(_ id: UInt32) -> URL? { library?.folder(id).appendingPathComponent("note.json") }

    func summary(_ id: UInt32) -> RecordingSummary? {
        _ = revision
        return stored(id).map { withTodos($0.summary, id) }
    }

    func stored(_ id: UInt32) -> StoredSummary? {
        if let s = summaries[id] { return s }
        if noSummary.contains(id) { return nil }
        guard let url = summaryURL(id), let d = try? Data(contentsOf: url),
              let s = try? JSONDecoder().decode(StoredSummary.self, from: d) else { noSummary.insert(id); return nil }
        summaries[id] = s
        return s
    }

    /// 写整条摘要的模型，只给还不会记哪些段发出去过的版本写的
    func untrackedModel(_ id: UInt32) -> String? { stored(id).flatMap { $0.knowsSent == true ? nil : $0.model } }

    /// 整条录音的摘要没有讲到这一段（没有摘要，或写的时候没给模型看）
    func leavesOut(_ c: Conversation, _ id: UInt32) -> Bool {
        _ = revision
        return stored(id).map { c.sharesTime(with: $0.leftOut) } ?? true
    }

    // MARK: 待办

    /// 界面、导出和笔记里的待办都从 listedTodos 来：有记录的能勾，记录读不出来的照摘要里存着的列，不能勾
    func listedTodos(ofRecording id: UInt32) -> [ListedTodo] {
        todos.listed(ofRecording: id) { keptTodos($0, stored($0)?.summary) }
    }

    /// 这些地方说的待办，本人的在前。day：这是哪天的列表（DayFile.key），那天以前勾过的还没搬进记录时不能勾
    func listedTodos(in places: [TodoPlace], day: String? = nil, cap: Int? = nil) -> [ListedTodo] {
        todos.listed(in: places, day: day, cap: cap) { keptTodos($0, stored($0)?.summary) }
    }

    /// 段摘要和整条摘要里存着的待办
    private func keptTodos(_ id: UInt32, _ summary: RecordingSummary?) -> TodoStore.KeptTodos {
        _ = revision
        return (library?.conversations.conversations(id) ?? [], summary?.actionItems ?? [])
    }

    /// 摘要里的待办换成记录里现在的样子
    private func withTodos(_ s: RecordingSummary, _ id: UInt32) -> RecordingSummary {
        var s = s
        s.actionItems = todos.listed(ofRecording: id) { keptTodos($0, s) }.map(\.line)
        return s
    }

    func setDone(_ id: TodoID, _ done: Bool) {
        do {
            try todos.setStatus(id, done ? .done : .open, by: settings.deviceID)
            if let todo = todos.todos[id] { vault.changed(todo) }
        } catch { Log.write("待办 \(id) 没勾上：\(error)") }
    }

    /// 这条录音还有几条没勾掉的待办。筛选时每条录音都要问一遍，所以摘要只看缓存，不读盘（配合 preload）
    func openTodoCount(_ id: UInt32) -> Int {
        todos.openCount(ofRecording: id) { keptTodos($0, summaries[$0]?.summary) }
    }

    /// 整条录音自己的摘要列出的待办。leftOut：写摘要的模型没看到的私密段的时间。
    /// mayLack：agent 可能没看到的时间。knowsRest：其余的话它都看到了（agent 不一定读完）
    private func reconcileTodos(_ actionItems: [String], _ r: Recording, leftOut: [ClosedRange<Double>]? = nil,
                                mayLack: [ClosedRange<Double>]? = nil, knowsRest: Bool = false) throws {
        try todos.reconcile(actionItems.map { TodoReport(text: $0) },
                            from: .init(recording: r.id, at: r.start, in: library?.conversations.file(r.id), leftOut: leftOut,
                                        mayLack: mayLack, knowsRest: knowsRest))
    }

    /// 只看缓存，不读盘（侧栏数字、「今天」这类一次要看很多条的地方用；配合 preload）
    func cachedSummary(_ id: UInt32) -> RecordingSummary? {
        _ = revision
        return summaries[id].map { withTodos($0.summary, id) }
    }

    /// 在后台把这些录音的 summary.json 读进缓存，读完刷新一次界面。已经在缓存里（或确定没有）的跳过
    func preload(_ ids: [UInt32]) {
        let todo = ids.filter { summaries[$0] == nil && !noSummary.contains($0) && !preloading.contains($0) }
        guard !todo.isEmpty else { return }
        preloading.formUnion(todo)
        let root = AppPaths.library
        Task.detached(priority: .utility) {
            var found: [UInt32: StoredSummary] = [:]
            for id in todo {
                let dir = root.appendingPathComponent(String(id))
                if let d = try? Data(contentsOf: dir.appendingPathComponent("summary.json")),
                   let s = try? JSONDecoder().decode(StoredSummary.self, from: d) { found[id] = s }
            }
            await MainActor.run {
                for id in todo {
                    self.preloading.remove(id)
                    // 读盘期间刚生成的新摘要优先
                    if self.summaries[id] == nil {
                        if let s = found[id] { self.summaries[id] = s } else { self.noSummary.insert(id) }
                    }
                }
                self.revision += 1
            }
        }
    }
    @ObservationIgnored private var preloading: Set<UInt32> = []

    private func noteRecord(_ id: UInt32) -> NoteRecord? {
        guard let url = noteRecordURL(id), let d = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(NoteRecord.self, from: d)
    }

    /// OpenBean 给这条录音写过的笔记文件
    func notePaths(_ id: UInt32) -> [String] { noteRecord(id)?.paths ?? [] }

    /// 删除本机副本之前调用：标签要跟着文件一起删了，先记下哪些话是私密的，私密的转写不能留在用户的文件夹里，
    /// 私密的待办也不能变成不私密的。没记成返回 false，这次就不能删。
    /// 先记笔记的：待办没记成、录音留着时，多记一次私密的时间没有坏处
    func willDelete(_ id: UInt32) -> Bool {
        do {
            try vault.willDelete(id)
            try todos.willDelete(id)
            return true
        } catch {
            Log.write("录音 \(id) 哪些话是私密的没记下，先不删：\(error)")
            return false
        }
    }

    /// 删除本机副本之后调用（summary.json 跟着录音文件夹一起删了；知识库里的笔记不动，录音还在录音豆上时 note.json 也留着）
    /// canReturn：录音还在录音豆上，会再下载回来
    func forget(_ id: UInt32, canReturn: Bool) {
        diary.recordingRemoved(id)
        summaries[id] = nil
        do { try todos.forget(id, canReturn: canReturn) } catch { Log.write("录音 \(id) 的待办没去掉：\(error)") }
        noSummary.remove(id)
        errors[id] = nil
        revision += 1
    }

    var notesFolder: URL? {
        let p = settings.notesFolder
        guard !p.isEmpty else { return nil }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: p, isDirectory: &isDir), isDir.boolValue else { return nil }
        return URL(fileURLWithPath: p, isDirectory: true)
    }

    /// 按后端的上下文长度定好分块预算的 Summarizer（读到的长度记 10 分钟，换了服务地址、模型或后端就重读）
    func summarizer(_ backend: any LLMBackend) async -> Summarizer {
        let key = "\((backend as? LLMService)?.endpoint.absoluteString ?? "on-device")|\(backend.modelName)"
        let out = backend.preferredMaxOutput ?? 1000
        if let c = contextCache, c.key == key, Date().timeIntervalSince(c.at) < 600 {
            return Summarizer(backend: backend, budget: Summarizer.budget(for: backend, contextLength: c.length, maxOutput: out),
                              maxOutput: out, glossary: AppPaths.readGlossary())
        }
        let n = await backend.contextLength()
        contextCache = (key, n, Date())
        let b = Summarizer.budget(for: backend, contextLength: n, maxOutput: out)
        Log.write("大模型上下文：\(n.map(String.init) ?? "读不到")，每块 \(b) token")
        return Summarizer(backend: backend, budget: b, maxOutput: out, glossary: AppPaths.readGlossary())
    }
    @ObservationIgnored private var contextCache: (key: String, length: Int?, at: Date)?

    /// 整理用的后端（Mac：润色那个 OpenAI 兼容服务；iOS：端侧模型或选的服务）；没有可用的返回 nil
    var backend: (any LLMBackend)? { settings.llmBackend }

    /// 写进摘要、日记记录的模型名
    var modelName: String { backend?.modelName ?? settings.polishModel }

    /// 转写后写完（或没写成）日记时报给心力模式的四步条
    @ObservationIgnored var onDiaryResult: ((UInt32, SyncRun.DiaryResult) -> Void)?

    func canSummarize(_ r: Recording) -> Bool {
        !r.isDictation && r.transcribed && !(library?.transcript(r.id).isEmpty ?? true)
    }

    // MARK: 队列

    /// 等队列里现在和之后排进来的活都做完（iOS 的后台处理任务等日记写完再结束）
    func drain() async {
        while let q = queue {
            await q.value
            if queue == q { return }
        }
    }

    func enqueue(_ job: @escaping @MainActor () async -> Void) {
        let prev = queue
        queue = Task { @MainActor in
            await prev?.value
            await job()
        }
    }

    /// 正在发给设备外模型的请求
    @ObservationIgnored private var outgoing: OutgoingRequest?

    typealias Withdrawn = OutgoingRequest.Withdrawn

    /// 没存下来：段摘要，或「这几段发出去过」（那样就不发）
    struct NotSaved: Error {}

    /// 所有带着对话内容的请求都从这里发，sources 是里面的话来自哪些段（待办的来源见 sources(of:)）。模型在设备外时：
    /// 里面有私密的就不发（allowed：用户允许为它写这一份摘要的那段），真要发出去之前记下这几段发出去过，发的时候其中一条录音
    /// 有了私密的段就停下。carrying：请求里的话不正好是 sources 的那几段时，给出它们的时间
    func send<T: Sendable>(_ sources: Set<TodoPlace>, through gate: ModelGate, carrying: ConversationStore.Times? = nil, purpose: String,
                           allowed: ConversationRef? = nil, _ request: @escaping @Sendable () async throws -> T) async throws -> T {
        guard gate.sendsTextOffDevice, let conversations = library?.conversations else {
            return try await LLMPurpose.$current.withValue(purpose) { try await request() }
        }
        let refs = Set(sources.compactMap(\.conversation))
        guard !refs.contains(where: { $0 != allowed && conversations.isPrivate($0) }) else { throw Withdrawn() }
        let times = carrying ?? conversations.times(of: sources)
        let running = OutgoingRequest(sources) { guard conversations.noteSent(times) else { throw NotSaved() } }
        outgoing = running
        defer { outgoing = nil }
        return try await running.run { try await LLMPurpose.$current.withValue(purpose) { try await request() } }
    }

    /// 这条录音里有私密的段了：正在发的请求带着它的话就停下
    func withdraw(_ recording: UInt32) { outgoing?.withdraw(recording) }

    /// 这些待办里可能有哪些段的话。删了本机副本、可能还会回来的录音没有段，记的是整条录音
    func sources(of todos: [Todo]) -> Set<TodoPlace> {
        todos.reduce(into: []) { all, t in all.formUnion(t.sources { library?.conversations.conversations($0) ?? [] }) }
    }

    /// 转写完成后：按设置自动摘要、写笔记（语音输入片段不处理）。
    /// 开着每日日记时：先给各段写段摘要（开着摘要时整条的摘要由段摘要合成，不再另读一遍转写），最后更新涉及的那几天的日记
    func afterTranscription(_ id: UInt32) {
        guard let r = library?.recordings.first(where: { $0.id == id }), !r.isDictation else { return }
        guard settings.summarizeRecordings || settings.mode.writesRecordingNotes || summarizesConversations(id) else { return }
        enqueue { [weak self] in
            guard let self else { return }
            if self.settings.summarizeRecordings { await self.runSummary(id, manual: false) }
            else if self.summarizesConversations(id) { _ = await self.diary.summarizeConversations(id, force: false, backend: self.backend) }
            if self.settings.mode.writesRecordingNotes { _ = self.writeNote(id, mode: .auto) }
            self.vault.changed(id)
            if self.settings.mode.writesDiary { self.onDiaryResult?(id, await self.diary.refreshDays(touching: id)) }
        }
    }

    /// 这条录音按段写摘要：开着每日日记，或它有新版笔记
    private func summarizesConversations(_ id: UInt32) -> Bool { settings.mode.summarizesConversations(inNewNotes: vault.covers(id)) }

    /// 转写文字变了（词表回填）：写过的笔记、用户没改过就重写；没写过、或改过的都不动。不重新摘要整条录音；
    /// 开着每日日记时，文字变了的那几段重写段摘要（没变的段留着），再更新那几天的日记
    func transcriptChanged(_ id: UInt32) {
        let hasNote = noteRecord(id) != nil
        guard hasNote || summarizesConversations(id) else { return }
        enqueue { [weak self] in
            guard let self else { return }
            if self.summarizesConversations(id) { _ = await self.diary.summarizeConversations(id, force: false, backend: self.backend) }
            if hasNote { _ = self.writeNote(id, mode: .refresh) }
            self.vault.changed(id)
            if self.settings.mode.writesDiary { await self.diary.refreshDays(touching: id) }
        }
    }

    /// 「摘要」/「重新摘要」；写过笔记（或开着自动笔记）就顺手更新笔记
    func summarize(_ id: UInt32) {
        guard summarizing[id] == nil else { return }
        begin(id)
        enqueue { [weak self] in
            guard let self else { return }
            await self.runSummary(id, manual: true)
            if self.settings.mode.writesRecordingNotes || self.noteRecord(id) != nil { _ = self.writeNote(id, mode: .auto) }
            self.vault.changed(id)
            // 手动重做只动这一条：不顺带给同一天别的录音补段摘要、重写日记（那会把别的录音也发给大模型）。
            // 日记下次同步时跟上，或在日记那里手动重写
        }
    }

    // MARK: 摘要

    func begin(_ id: UInt32) {
        summarizing[id] = 0
        errors[id] = nil
    }

    /// 能用的后端；没有时说明原因，返回 nil
    private func readyBackend(_ id: UInt32, manual: Bool) async -> (any LLMBackend)? {
        guard let backend else { fail(id, manual, Self.noBackendMessage(settings.llmChoice)); return nil }
        let status = await backend.check()
        if status == .ok { return backend }
        if manual {
            fail(id, manual, status == .unauthorized && backend is LLMService
                ? String(localized: "The LLM server rejected the API key. Check it in Settings → AI & agents.")
                : Self.unreachableMessage(backend, status))
        } else {
            Log.write("跳过摘要 \(id)：服务不可用（\(status)）")
        }
        return nil
    }

    private func report(_ error: Error, _ id: UInt32, manual: Bool) {
        switch error {
        case is ModelGate.Refusal:
            fail(id, manual, String(localized: "This recording is private and the chosen model runs outside your devices, so no summary was written."))
        case Summarizer.Failure.tooShort:
            Log.write("跳过摘要 \(id)：转写太短")
            if manual { errors[id] = SummaryError(message: String(localized: "This recording is too short to summarise.")) }
        case is DiaryService.TranscriptChanged:
            fail(id, manual, String(localized: "This recording's conversations don't match its transcript yet. Try again after the next sync."))
        case is NotSaved:
            fail(id, manual, String(localized: "No summary was written because OpenBean couldn't save to its library. Check available disk space and try again."))
        default:
            Log.write("摘要失败 \(id)：\(error)")
            guard manual else { return }
            fail(id, manual, error is Summarizer.Failure
                 ? String(localized: "The model's reply could not be used. Try again or use a larger model.")
                 : String(localized: "The LLM server didn't answer. Check that it's running, then try again."))
        }
    }

    /// 用户允许为这一段私密对话写一份摘要（「仍要摘要」）。排队的时候这段的话或选的模型变了，就不发
    func runAnyway(_ allowed: SummaryPermission) async {
        let id = allowed.conversation.recording
        defer {
            summarizing[id] = nil
            errors[id]?.conversation = allowed.conversation
        }
        guard let library, let r = library.recordings.first(where: { $0.id == id }),
              let backend = await readyBackend(id, manual: true) else { return }
        summarizing[id] = 0.02
        do {
            try await diary.summarize(id, force: true, backend: backend, anyway: allowed)
            guard library.conversations.conversation(allowed.conversation)?.kind != nil else {
                return fail(id, true, String(localized: "This conversation or the chosen model has changed, so no summary was written. Choose “Summarise anyway” again if you still want one."))
            }
            // 录音只有这一段：整条的摘要就是它
            let all = library.conversations.conversations(id)
            guard all.count == 1, let own = all[0].summary else { return }
            var s = RecordingSummary(own)
            s.actionItems = []
            try reconcileTodos([], r)
            keep(StoredSummary(summary: s, createdAt: Date(), model: backend.modelName, appliedTitle: stored(id)?.appliedTitle, knowsSent: true), for: r)
        } catch { report(error, id, manual: true) }
    }

    private func runSummary(_ id: UInt32, manual: Bool) async {
        defer { summarizing[id] = nil }
        guard let library, let r = library.recordings.first(where: { $0.id == id }), canSummarize(r),
              let backend = await readyBackend(id, manual: manual) else { return }
        summarizing[id] = 0.02
        let gated = GatedSummarizer(await summarizer(backend))
        // 从这里到 send 中间不能再等：发出去的话和它们来自哪些段要是同一刻的
        guard ConversationStore.dictationLogReadable(for: r) else {
            fail(id, manual, String(localized: "The summary wasn't written because the voice typing log can't be read."))
            return
        }
        let (lines, skipped) = transcriptLines(r)
        let t0 = Date()
        do {
            var s: RecordingSummary
            let leftOut: [ClosedRange<Double>]?
            let fromConversations = summarizesConversations(id)
            if fromConversations {
                // 开着每日日记，或它有新版笔记：以段摘要为准，整条的摘要由它们合成（一段时直接用，多段时合并一次）
                (s, leftOut) = try await diary.recordingSummary(id, force: manual)
            } else {
                let file = library.conversations.file(id)
                let open = (file?.segments ?? []).filter { gated.gate.admits($0) }.map { TodoPlace.conversation(ConversationRef(recording: id, uid: $0.uid)) }
                // 还没照这份转写切段的录音，发出去的是整条
                let whole: [TodoPlace] = file?.isCut(from: lines) == true ? [] : [.recording(id)]
                (s, leftOut) = try await send(Set(open + whole), through: gated.gate, purpose: "recording summary \(id)") {
                    try await gated.summarize(lines, skipping: skipped, file: file) { p in
                        Task { @MainActor [weak self] in
                            if self?.summarizing[id] != nil { self?.summarizing[id] = max(p, 0.02) }
                        }
                    }
                }
            }
            // 等大模型的时候录音可能删了
            guard library.recordings.contains(where: { $0.id == id && $0.transcribed }) else { return }
            // 转写或要跳过的语音输入也可能变了：这份摘要和里面的待办都不要，照现在的重写
            guard transcriptLines(r) == (lines, skipped) else {
                Log.write("摘要 \(id)：等的时候转写变了，重写")
                return await runSummary(id, manual: manual)
            }
            // 由段摘要合成的：待办已经记在各段上，合并出来的不要
            if fromConversations { s.actionItems = [] }
            let old = stored(id)
            try reconcileTodos(s.actionItems, r, leftOut: leftOut, knowsRest: !fromConversations)
            keep(StoredSummary(summary: s, createdAt: Date(), model: backend.modelName, appliedTitle: old?.appliedTitle, leftOut: leftOut,
                               knowsSent: true), for: r)
            errors[id] = nil
            Log.write("已摘要 \(id)：\(lines.count) 句，\(Int(Date().timeIntervalSince(t0))) 秒")
        } catch is Withdrawn {
            Log.write("摘要 \(id)：等的时候有一段标成了私密，照现在的标签重写")
            return await runSummary(id, manual: manual)
        } catch { report(error, id, manual: manual) }
    }

    /// 现在的转写，和里面用语音输入说的句子（不进摘要）
    private func transcriptLines(_ r: Recording) -> (lines: [ConversationFile.Line], skipped: Set<Int>) {
        guard let segments = library?.transcript(r.id) else { return ([], []) }
        return (segments.map { .init(start: $0.start, end: $0.end, text: $0.text) }, ConversationStore.voiceTypingLines(for: r, segments: segments))
    }

    /// 新摘要落地：没有用户自己起的标题（或者标题就是上次摘要给的）时用摘要的标题，进缓存、写 summary.json、刷新界面。
    /// 里面的待办存一份记录现在的样子，MCP 读的是这份
    private func keep(_ new: StoredSummary, for r: Recording) {
        var stored = new
        stored.summary = withTodos(new.summary, r.id)
        // 写摘要的时候用户可能改了标题，r 是开始时的
        let current = (library?.recordings.first { $0.id == r.id } ?? r).title
        if NoteRules.applyTitle(generated: new.summary.title, current: current, lastApplied: new.appliedTitle) {
            library?.rename(r.id, to: new.summary.title)
            stored.appliedTitle = new.summary.title
        }
        summaries[r.id] = stored
        noSummary.remove(r.id)
        revision += 1
        if let url = summaryURL(r.id), let d = try? JSONEncoder().encode(stored) { try? d.write(to: url, options: .atomic) }
    }

    /// 接手 agent（MCP 的 save_summary）写好的摘要：AgentInbox 里记着的每一条。App 启动时、收到 openbean://agent/inbox 时做。
    /// 处理完（笔记也写过了，或录音已经不在了）才从收件箱删掉：排着队的笔记没写就退出，下次启动再来一遍（填标题按规则不会重复改）
    func importAgentSummaries() {
        let inbox = AgentInbox(library: AppPaths.library)
        for id in inbox.pendingSummaries() {
            guard let r = library?.recordings.first(where: { $0.id == id }), !r.isDictation else { inbox.clearSummary(id); continue }
            reloadSummary(r) { inbox.clearSummary(id) }
        }
    }

    /// 丢掉缓存重新读盘，再按自动摘要的规则填标题、写笔记（和「重新摘要」一样：开着自动笔记或写过笔记时）。全做完调 done
    private func reloadSummary(_ r: Recording, done: @escaping @MainActor () -> Void) {
        let id = r.id
        summaries[id] = nil
        noSummary.remove(id)
        guard let s = stored(id) else { revision += 1; done(); return }
        do { try reconcileTodos(s.summary.actionItems, r, leftOut: s.leftOut, mayLack: s.mayLack) } catch {
            Log.write("agent 摘要 \(id) 的待办没记下，下次启动再试：\(error)")
            return
        }
        keep(s, for: r)
        errors[id] = nil
        Log.write("agent 写了摘要 \(id)（\(s.model)）")
        vault.changed(id)
        guard settings.mode.writesRecordingNotes || noteRecord(id) != nil else { done(); return }
        enqueue { [weak self] in
            _ = self?.writeNote(id, mode: .auto)
            done()
        }
    }

    /// 没有可用的后端时（地址填得不对；iOS 上还没选模型）
    static func noBackendMessage(_ choice: LLMChoice) -> String {
        #if os(macOS)
        choice == .agent
            ? String(localized: "Agents aren't allowed to write summaries. Allow it in Settings → AI & agents.")
            : String(localized: "The LLM server address isn't valid. Check it in Settings → AI & agents.")
        #else
        String(localized: "Choose a model for summaries in Settings.")
        #endif
    }

    /// 后端不可用时
    static func unreachableMessage(_ backend: any LLMBackend, _ status: LLMService.Status) -> String {
        #if os(macOS)
        if backend is AgentBridge {
            return String(localized: "No agent is connected. Ask your agent to serve OpenBean's requests, for example with the write_heart_diary prompt.")
        }
        if let cli = (backend as? CLIBackend)?.cli {
            return CLIText.problem(cli, status)
        }
        return String(localized: "The LLM server is not reachable. Check Settings → AI & agents.")
        #else
        if backend is OnDeviceLLM, case let .unreachable(why) = status, let a = OnDeviceAvailability(rawValue: why) {
            return OnDeviceText.unavailable(a)
        }
        return String(localized: "The model isn't available. Check it in Settings.")
        #endif
    }

    private func fail(_ id: UInt32, _ manual: Bool, _ message: String) {
        if manual { errors[id] = SummaryError(message: message) }
        Log.write("摘要 \(id)：\(message)")
    }

    // MARK: 笔记

    enum WriteMode {
        /// 自动：改过的文件不动，另写一份
        case auto
        /// 手动保存：改过的文件先返回 .edited 让界面问
        case ask
        /// 替换（用户确认过）
        case replace
        /// 另存一份新文件
        case newFile
        /// 刷新：只重写 OpenBean 写过、用户没改过的那份；改过或找不到就不写
        case refresh

        var rule: NoteRules.Mode {
            switch self {
            case .auto: return .auto
            case .ask: return .ask
            case .replace: return .replace
            case .newFile: return .newFile
            case .refresh: return .refresh
            }
        }
    }

    enum WriteResult {
        case written(URL)
        /// 用户改过这份笔记（只在 .ask 时返回）
        case edited(URL)
        case skipped(String)
    }

    /// 写（或重写）这条录音的笔记，规则见类型说明。有新版笔记的录音只刷新以前写过的那份
    @discardableResult
    func writeNote(_ id: UInt32, mode: WriteMode) -> WriteResult {
        guard mode == .refresh || !vault.covers(id) else { return .skipped("") }
        guard let dir = notesFolder else { return .skipped(String(localized: "Choose a notes folder in Settings → General.")) }
        guard let library, let r = library.recordings.first(where: { $0.id == id }), !r.isDictation, r.transcribed else {
            return .skipped(String(localized: "Not transcribed yet."))
        }
        let segs = library.transcript(id)
        guard !segs.isEmpty else { return .skipped(String(localized: "No speech found.")) }
        // 语音输入记录读不出来：不知道该去掉哪些句子，就不写，已有的笔记也不动
        guard ConversationStore.dictationLogReadable(for: r) else {
            Log.write("语音输入记录读不出来，没写笔记 \(id)")
            return .skipped(String(localized: "The note wasn't written because the voice typing log can't be read."))
        }
        // 语音输入说的话不写进笔记，和摘要、日记一样
        let dictated = ConversationStore.voiceTypingLines(for: r, segments: segs)
        let fm = FileManager.default

        var target: URL?
        if let rec = noteRecord(id) {
            let old = URL(fileURLWithPath: rec.path)
            // 只认当前笔记文件夹里还在的那份；换了文件夹就在新文件夹里另写
            if old.deletingLastPathComponent().standardizedFileURL.path == dir.standardizedFileURL.path,
               fm.fileExists(atPath: old.path) {
                let edited = rec.isEdited
                switch NoteRules.existing(edited: edited, mode: mode.rule) {
                case .newFile: target = nil
                case .ask: return .edited(old)
                case .skip: return .skipped("edited")
                case .overwrite: target = old
                }
                if edited, mode == .auto { Log.write("笔记被改过，另写一份：\(old.lastPathComponent)") }
            }
        }
        // 笔记没被改过、录音后来有了标题（摘要给的或用户起的）：文件名跟着改成「日期-标题」
        var oldName: URL?
        if let old = target, let title = r.title, !title.isEmpty {
            let name = NoteTemplate.fileName(title: title, start: r.start) {
                $0 != old.lastPathComponent && fm.fileExists(atPath: dir.appendingPathComponent($0).path)
            }
            let renamed = dir.appendingPathComponent(name)
            if name != old.lastPathComponent, (try? fm.moveItem(at: old, to: renamed)) != nil {
                Log.write("笔记改名 \(id)：\(old.lastPathComponent) → \(name)")
                (oldName, target) = (old, renamed)
            }
        }
        if target == nil, mode == .refresh { return .skipped("no note") }
        // 整条都是语音输入：不新建空笔记；已有的那份照常重写，把以前写进去的话去掉
        if target == nil, dictated.count == segs.count { return .skipped(String(localized: "No speech found.")) }
        if target == nil {
            let name = NoteTemplate.fileName(title: r.title, start: r.start) { fm.fileExists(atPath: dir.appendingPathComponent($0).path) }
            target = dir.appendingPathComponent(name)
        }
        guard let url = target else { return .skipped("") }

        let text = noteText(r, in: library)
        guard let record = noteRecordURL(id) else { return .skipped("") }
        do {
            try NoteRecord.write(text, to: url, record: record, after: noteRecord(id))
        } catch {
            // note.json 里还是原来的名字
            if let oldName { try? fm.moveItem(at: url, to: oldName) }
            Log.write("写笔记失败 \(id)：\(error)")
            return .skipped(error.localizedDescription)
        }
        Log.write("已写笔记 \(id)：\(url.lastPathComponent)")
        return .written(url)
    }

    /// 这条录音的笔记现在该写成什么样
    func noteText(_ r: Recording, in library: LibraryStore) -> String {
        let id = r.id, segs = library.transcript(id)
        // 对话段：转写在笔记里按段分节（{{segments}}），私密的段不写转写
        let file = library.conversations.file(id)
        let (sections, kept) = NoteTemplate.sections(
            file: file, lines: transcriptLines(r).lines, start: r.start, end: r.start.addingTimeInterval(r.duration),
            unsummarized: Set((file?.segments ?? []).filter { lacksSummary($0, of: id) }.map(\.uid)), notice: Self.privateNotice)
        var summary = stored(id)?.summary
        summary?.actionItems = listedTodos(ofRecording: id).filter { t in
            Routing.standard(todoFrom: t.places, to: .markdown, conversation: library.conversations.conversation)
        }.map(\.line)
        let values = NoteTemplate.Values(title: r.displayTitle, start: r.start, duration: r.duration, recordingID: id,
                                         summary: summary,
                                         // 笔记里的转写跟着「去掉语气词」的设置（下标不变，干净版里空了的句子不写）
                                         lines: zip(segs, library.exportLines(id)).map { TimedLine(start: $0.start, text: $1) },
                                         sections: sections,
                                         marks: MarkPlacement.byLine(library.marks(id), spans: segs.map { ($0.start, $0.end) }),
                                         excluded: ConversationStore.voiceTypingLines(for: r, segments: segs).union(kept))
        return NoteTemplate.render(AppPaths.readNoteTemplate(), values)
    }

    private static var privateNotice: NoteTemplate.PrivateNotice {
        .init(transcript: String(localized: "This conversation is private, so its transcript stays in OpenBean."),
              noSummary: noSummaryText)
    }
    static var noSummaryText: String {
        String(localized: "No summary was written, because a private conversation is only summarised by a model on your own devices.")
    }

    /// 已写过的笔记文件（在当前笔记文件夹里且还在）
    func noteURL(_ id: UInt32) -> URL? {
        guard let dir = notesFolder, let rec = noteRecord(id) else { return nil }
        let u = URL(fileURLWithPath: rec.path)
        guard u.deletingLastPathComponent().standardizedFileURL.path == dir.standardizedFileURL.path,
              FileManager.default.fileExists(atPath: u.path) else { return nil }
        return u
    }

    /// 给已经转写好、还没有笔记的录音补写笔记；开着自动摘要时先给没有摘要的补摘要（已有摘要的不重做）
    func backfillNotes() {
        guard backfill == nil, notesFolder != nil, let library else { return }
        let ids = library.recordings.filter { canSummarize($0) && noteURL($0.id) == nil && !vault.covers($0.id) }.map(\.id)
        guard !ids.isEmpty else { backfill = (0, 0); clearBackfillSoon(); return }
        backfill = (0, ids.count)
        enqueue { [weak self] in
            guard let self else { return }
            for (n, id) in ids.enumerated() {
                if self.settings.summarizeRecordings, self.summary(id) == nil {
                    self.summarizing[id] = 0
                    await self.runSummary(id, manual: false)
                }
                self.writeNote(id, mode: .auto)
                self.backfill = (n + 1, ids.count)
            }
            Log.write("补写笔记 \(ids.count) 条")
            self.clearBackfillSoon()
        }
    }

    private func clearBackfillSoon() {
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            self?.backfill = nil
        }
    }

    #if os(macOS)
    /// 选笔记文件夹（App 没有沙盒，直接存路径）
    @discardableResult
    func chooseFolder() -> Bool {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = String(localized: "Choose")
        panel.message = String(localized: "Choose a folder for recording notes, for example a folder in your Obsidian vault.")
        if let dir = notesFolder { panel.directoryURL = dir }
        guard panel.runModal() == .OK, let url = panel.url else { return false }
        settings.notesFolder = url.path
        return true
    }
    #endif
}
