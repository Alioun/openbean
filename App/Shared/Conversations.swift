// SPDX-License-Identifier: Apache-2.0

import Foundation
import Observation
import OpenBeanLibrary
import OpenBeanVoice

/// 每条录音按停顿切成的对话段（`<id>/segments.json`，格式和切段规则见 OpenBeanLibrary 的 ConversationFile、Segmenter）。
///
/// - 什么时候算：转写完成（含重新转写）和词表回填改了转写之后，立刻重算这一条（在写笔记之前，笔记要用段）；
///   App 启动后在后台把所有已转写的录音过一遍，文件缺了、过时了（转写比它新、规则或参数变了）才重算。
/// - 不用大模型、不花钱，跟「每天写一篇日记」开不开无关。语音输入片段不切。
/// - 删本机副本时文件跟着录音文件夹一起删，这里只丢缓存。录音还在录音豆上、又有私密的段时，留一份只有私密时间的（见 removeRecording）。
@MainActor @Observable
final class ConversationStore {
    @ObservationIgnored weak var library: LibraryStore?
    /// 界面读段时依赖它：哪条录音的段变了就加 1
    private(set) var revision = 0
    @ObservationIgnored private var cache: [UInt32: ConversationFile] = [:]
    @ObservationIgnored private var missing: Set<UInt32> = []
    /// 每条录音的段被重算 / 丢掉的次数：后台补算回来时据此判断结果是不是已经过时
    @ObservationIgnored private var generation: [UInt32: Int] = [:]
    @ObservationIgnored private var backfillTask: Task<Void, Never>?

    nonisolated static func url(_ id: UInt32) -> URL {
        AppPaths.library.appendingPathComponent(String(id)).appendingPathComponent("segments.json")
    }

    /// 这条录音的 segments.json；没算过、没转写时为 nil。读坏了时带着 `damage`，要判断私密的地方按它当私密
    func file(_ id: UInt32) -> ConversationFile? {
        _ = revision
        if let f = cache[id] { return f }
        if missing.contains(id) { return nil }
        guard let f = ConversationFile.load(Self.url(id)) else { missing.insert(id); return nil }
        // 这次没读出来（手机锁着）的不记住，下次再读
        if f.damage != .unreadable { cache[id] = f }
        return f
    }

    /// 这条录音的对话段（没算过、没转写时为空）
    func conversations(_ id: UInt32) -> [Conversation] { file(id)?.segments ?? [] }

    func conversation(_ ref: ConversationRef) -> Conversation? { conversations(ref.recording).first { $0.uid == ref.uid } }

    func uids(_ id: UInt32) -> Set<Int> { Set(conversations(id).map(\.uid)) }

    /// 里面有没有私密的段。读坏了的当有
    func holdsPrivate(_ id: UInt32) -> Bool { file(id)?.holdsPrivate ?? false }

    /// 待办记在哪：有段摘要的录音记在各段上（only：只要这一段），别的记在整条录音上
    func todoPlaces(_ id: UInt32, only: Conversation? = nil) -> [TodoPlace] {
        let all = conversations(id)
        guard all.contains(where: { $0.summary != nil }) else { return [.recording(id)] }
        return (only.map { [$0] } ?? all).map { .conversation(ConversationRef(recording: id, uid: $0.uid)) }
    }

    /// 按当前转写重算这一条并写盘（转写完成、词表回填之后调用）。很快：几千句也只是一遍线性扫描加一次哈希
    func refresh(_ id: UInt32) {
        guard let library, let r = library.recordings.first(where: { $0.id == id }), !r.isDictation, r.transcribed else { return }
        let segs = library.transcript(id)
        let lines = segs.map { ConversationFile.Line(start: $0.start, end: $0.end, text: $0.text) }
        let previous = file(id)
        guard previous?.damage != .unreadable else {
            Log.write("切段 \(id)：segments.json 现在读不出来，先不切")
            return
        }
        guard Self.dictationLogReadable(for: r) else {
            Log.write("切段 \(id)：语音输入记录读不出来，" + (previous == nil ? "先不切" : "留着原来的段"))
            return
        }
        let skip = Self.voiceTypingLines(for: r, segments: segs)
        let f = ConversationFile.build(lines, recordingStart: r.start,
                                       wallApprox: ConversationFile.likelyPaused(start: r.start, end: r.end, duration: r.duration),
                                       previous: previous, marks: library.marks(id), voiceTyping: skip)
        guard store(f, id) else { return }
        Log.write("切段 \(id)：\(f.segments.count) 段" + (skip.isEmpty ? "" : "，跳过语音输入 \(skip.count) 句"))
    }

    nonisolated static func dictationWindows(for recording: Recording) -> [Range<Double>] {
        guard recording.source == .heart else { return [] }
        let log = VoiceTypingLog.readForCloud(VoiceTypingLog.url(library: AppPaths.library))
        return log?.dictationWindows(recordingStart: Date(timeIntervalSince1970: TimeInterval(recording.id)),
                                     recordingEnd: recording.end, duration: recording.duration, syncedAt: recording.syncedAt)
            ?? [0..<Double.greatestFiniteMagnitude]
    }

    /// 语音输入记录坏了时不知道该跳过哪些句子：不切段、不重切，也不写摘要和笔记，等记录能读了再说
    nonisolated static func dictationLogReadable(for recording: Recording) -> Bool {
        recording.source != .heart || VoiceTypingLog.readForCloud(VoiceTypingLog.url(library: AppPaths.library)) != nil
    }

    nonisolated static func voiceTypingLines(for recording: Recording, segments: [TranscriptSegment]) -> Set<Int> {
        guard recording.source == .heart else { return [] }
        if segments.contains(where: { $0.cloudTranscribed == true }) {
            let spans = segments.map { ($0.cloudWindow?.lowerBound ?? $0.start, $0.cloudWindow?.upperBound ?? $0.end) }
            return VoiceTypingLog.excludedCloudLines(spans, windows: dictationWindows(for: recording))
        }
        return VoiceTypingLog.read(VoiceTypingLog.url(library: AppPaths.library))
            .voiceTypingLines(segments.map { ($0.start, $0.end) }, recordingStart: Date(timeIntervalSince1970: TimeInterval(recording.id)))
    }

    /// 写回一段的段摘要。等大模型的时候转写可能变了：这段还在、指纹也还对得上才写，返回写没写成。
    /// `guess`：模型猜的个人 / 工作，用户自己标过的不动
    func setSummary(_ ref: ConversationRef, hash: String, kind: String, summary: ConversationSummary?, model: String,
                    wearer: WearerStats? = nil, guess: ConversationLabel?) -> Bool {
        guard var f = file(ref.recording), f.damage == nil,
              let i = f.segments.firstIndex(where: { $0.uid == ref.uid && $0.hash == hash }) else { return false }
        if let guess {
            f.segments[i].label = .resolve(f.segments[i].label, AppliedLabel(guess, source: .summarizer, at: Date(), by: model))
        }
        f.segments[i].kind = kind
        f.segments[i].summary = summary
        f.segments[i].summaryModel = model
        f.segments[i].summarizedAt = Date()
        f.segments[i].wearer = wearer
        return store(f, ref.recording)
    }

    /// 用户标的个人 / 工作 / 私密，比模型猜的优先。这段没了、文件读坏了、或没写成时返回 false，标签还是原来的
    func setLabel(_ ref: ConversationRef, _ value: ConversationLabel, by device: String) -> Bool {
        guard var f = file(ref.recording), f.setLabel(ref.uid, value, by: device) else { return false }
        return store(f, ref.recording)
    }

    /// 要把这几段发给设备外的模型了：先记下来，用户以后标成私密时能说清楚哪些已经发出去过。
    /// 没记成返回 false，这次就不能发
    func noteSent(_ refs: Set<ConversationRef>) -> Bool {
        for (id, refs) in Dictionary(grouping: refs, by: \.recording) {
            guard var f = file(id) else { continue }
            guard f.damage == nil else { return false }
            let uids = Set(refs.map(\.uid))
            let new = f.segments.indices.filter { uids.contains(f.segments[$0].uid) && f.segments[$0].sentOffDevice != true }
            guard !new.isEmpty else { continue }
            for i in new { f.segments[i].sentOffDevice = true }
            guard store(f, id) else { return false }
        }
        return true
    }

    /// 等启动后的补算跑完（日记要用补算出来的段）
    func waitForBackfill() async { await backfillTask?.value }

    /// 删了本机副本
    func forget(_ id: UInt32) {
        cache[id] = nil
        missing.remove(id)
        generation[id, default: 0] += 1
        revision += 1
    }

    /// 写成了才换掉缓存里的，免得界面显示一个没存下的标签。
    private func store(_ f: ConversationFile, _ id: UInt32) -> Bool {
        do {
            try f.encoded().write(to: Self.url(id), options: .atomic)
        } catch {
            Log.write("写 segments.json 失败 \(id)：\(error)")
            return false
        }
        cache[id] = f
        missing.remove(id)
        generation[id, default: 0] += 1
        revision += 1
        return true
    }

    // MARK: 启动后补算

    /// 后台把已转写的录音过一遍：segments.json 缺了或过时了才重算。再调用一次会中断正在跑的那遍、重新开始
    func backfill() {
        let previous = backfillTask
        previous?.cancel()
        backfillTask = Task { [weak self] in
            await previous?.value
            await self?.runBackfill()
        }
    }

    private func runBackfill() async {
        guard let library else { return }
        let t0 = Date()
        let targets = library.recordings.filter { $0.transcribed && !$0.isDictation }
        var redone = 0
        for r in targets {
            if Task.isCancelled {
                Log.write("切段补算：中断，已重算 \(redone) 条")
                return
            }
            // 正在转写的这条，转写完会自己算
            if library.transcribing[r.id] != nil { continue }
            let gen = generation[r.id, default: 0]
            let id = r.id
            let approx = ConversationFile.likelyPaused(start: r.start, end: r.end, duration: r.duration)
            let result = await Task.detached(priority: .utility) {
                Self.rebuildIfStale(r, wallApprox: approx)
            }.value
            // 等的时候这条被重算或删掉了：以那次为准
            guard let f = result, generation[id, default: 0] == gen,
                  library.recordings.contains(where: { $0.id == id && $0.transcribed }) else { continue }
            // 心力模式的录音还没有段：转写完时语音输入记录读不出来，摘要和笔记也没写，现在补上
            let wasWaiting = r.source == .heart && !FileManager.default.fileExists(atPath: Self.url(id).path)
            guard store(f, id) else { continue }
            if wasWaiting { library.notes.afterTranscription(id) }
            redone += 1
        }
        Log.write(String(format: "切段补算：%d 条已转写的录音，重算 %d 条，用时 %.1f 秒",
                         targets.count, redone, Date().timeIntervalSince(t0)))
    }

    /// 过时了就返回要写的一份（不写盘），没过时返回 nil。
    /// 先只看文件：segments.json 比 transcript.json 新、规则和参数也一样，就不读转写
    /// 心力模式录音还要看语音输入时间段（voice-typing.json）比 segments.json 新没有
    nonisolated static func rebuildIfStale(_ recording: Recording, wallApprox: Bool) -> ConversationFile? {
        let id = recording.id
        let fm = FileManager.default
        let tURL = AppPaths.library.appendingPathComponent(String(id)).appendingPathComponent("transcript.json")
        let sURL = url(id)
        func mtime(_ u: URL) -> Date? { (try? fm.attributesOfItem(atPath: u.path))?[.modificationDate] as? Date }
        guard let tTime = mtime(tURL) else { return nil }
        let vTime = recording.source == .heart ? mtime(VoiceTypingLog.url(library: AppPaths.library)) : nil
        let old = ConversationFile.load(sURL)
        // 现在读不出来：不重算，免得盖掉用户标过的私密
        if old?.damage == .unreadable { return nil }
        if let old, old.damage == nil, let sTime = mtime(sURL), sTime >= tTime, sTime >= (vTime ?? .distantPast),
           old.version == ConversationFile.currentVersion, old.segmenter == Segmenter.version, old.params == .standard {
            return nil
        }
        guard dictationLogReadable(for: recording) else { return nil }
        guard let d = try? Data(contentsOf: tURL), let segs = try? JSONDecoder().decode([TranscriptSegment].self, from: d) else { return nil }
        let lines = segs.map { ConversationFile.Line(start: $0.start, end: $0.end, text: $0.text) }
        let skip = voiceTypingLines(for: recording, segments: segs)
        // 内容没变、只是文件时间旧了（比如转写被原样重写）：原样再写一遍，下次启动就不用再读转写
        if let old, old.isCurrent(transcriptHash: ConversationFile.fingerprint(lines), voiceTyping: skip) { return old }
        let marks = RecordingMarks.read(AppPaths.library.appendingPathComponent(String(id))
            .appendingPathComponent(RecordingMarks.fileName))?.marks ?? []
        return ConversationFile.build(lines, recordingStart: recording.start, wallApprox: wallApprox, previous: old, marks: marks,
                                      voiceTyping: skip)
    }
}

extension Conversation {
    func isCut(from segments: [TranscriptSegment]) -> Bool {
        isCut(from: segments.map { ConversationFile.Line(start: $0.start, end: $0.end, text: $0.text) })
    }

    func spokenTexts(in segments: [TranscriptSegment]) -> [String] {
        spokenLines.compactMap { segments.indices.contains($0) ? segments[$0].text : nil }
    }

    /// 「09:12–09:40」；时间只是近似时前面加「约」
    var clockRange: String {
        let f = Date.FormatStyle(date: .omitted, time: .shortened)
        let s = "\(wallStart.formatted(f))–\(wallEnd.formatted(f))"
        return wallApprox ? String(localized: "about \(s)") : s
    }
}
