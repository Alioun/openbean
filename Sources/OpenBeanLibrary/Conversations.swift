// SPDX-License-Identifier: Apache-2.0

import CryptoKit
import Foundation

/// `<录音 id>/segments.json`：一条录音按停顿切成的对话段（「段」= 一场连续的谈话，不是转写里的一句）。
///
/// - 只存句子下标、时间和（以后的）段摘要，不复制转写文字；原文以 transcript.json 为准。
/// - 切法由转写算出来，可以随时重算：`transcriptHash` 和转写对不上（重新转写、词表回填改了字）、
///   切段规则或参数变了，就整份作废重算；重算时范围和文字都没变的段保留它的摘要。
/// - 重算不换身份：新的段按共同的时间认出它就是哪一段旧的（`ConversationMatching`），接过 `uid` 和用户改过的内容。
/// - 读的时候宽容：缺字段用默认值，多出来的字段忽略，坏掉的段跳过。日期写成 ISO 8601 字符串，
///   也认 App 的 JSONEncoder 默认格式（2001 年起的秒数）。
public struct ConversationFile: Codable, Sendable, Hashable {
    /// 文件格式版本
    public static let currentVersion = 1

    public var version: Int
    /// 写这份时的切段规则版本（Segmenter.version）
    public var segmenter: Int
    /// 转写的指纹（ConversationFile.fingerprint）
    public var transcriptHash: String
    /// 只有每句起止的指纹：和新的转写一样，就是只改了字（比如词表回填），话没挪过。旧文件里没有
    private var timesHash: String?
    /// 段的时间是按哪份转写算的。只改了字时不变
    var timesID: String { timesHash ?? transcriptHash }
    public var params: Segmenter.Params
    public var segments: [Conversation]
    /// 切段时当作语音输入跳过的句子下标（升序；见 VoiceTypingLog）。没有时文件里不写
    public var voiceTyping: [Int]
    /// 下一个从没用过的 `Conversation.uid`：去掉的段的号不再给别的段用
    public var nextUID: Int
    /// 现在没有私密的段盖着的私密时间（那里没有句子了，或者只剩语音输入）：只留时间、`uid`、标签这些，不留文字。
    /// 那段时间又有了句子，新的段就是私密的。用户把同一个号的段改成不私密才放开（`setLabel`）。没有时文件里不写
    public internal(set) var unheard: [Conversation] = []
    /// 删了本机副本的不私密的段：只留号、标签和时间。录音再下载、再切段时，同一段话接着用原来的号和标签，它的笔记不会多出一份，也不会换地方或写成别的段。
    /// 没有时文件里不写
    var past: [PastConversation] = []
    /// 整条录音的声音发给过云端转写（发之前就记），所以每一段都发出去过，云端没认出话的那些也是。没有时文件里不写
    public var uploaded = false
    /// 发给过设备外的模型、现在没有段盖着的时间（那里没有句子了，或者删了本机副本）：又有了句子，新的段也算发出去过。没有时文件里不写
    public internal(set) var sentTimes: [ClosedRange<Double>] = []
    /// 读这份文件时丢了东西，丢掉的可能是私密的段。写回去时记一笔（`isDamaged`），下次读出来是 `.broken`
    public internal(set) var damage: Damage?

    public enum Damage: Sendable, Hashable {
        /// 文件在，但读不出来（没权限、磁盘出错、手机锁着）：先别重算，不然会盖掉还好的内容
        case unreadable
        /// 不是 JSON，或者有的段坏了：重算时认不出来的段都当私密
        case broken
    }

    public init(version: Int = ConversationFile.currentVersion, segmenter: Int = Segmenter.version, transcriptHash: String,
                params: Segmenter.Params, segments: [Conversation], voiceTyping: [Int] = [], nextUID: Int = 0) {
        self.version = version
        self.segmenter = segmenter
        self.transcriptHash = transcriptHash
        self.params = params
        self.segments = segments
        self.voiceTyping = voiceTyping
        self.nextUID = Self.unused(nextUID, segments)
    }

    /// 文件里记的号小了（或旧文件没记）时，从现有的段推出来
    private static func unused(_ stored: Int, _ segments: [Conversation]) -> Int {
        max(stored, (segments.map(\.uid).max() ?? -1) + 1)
    }

    /// 和这份转写、这套参数、这组语音输入句子还对得上（对不上就该重算）
    public func isCurrent(transcriptHash h: String, params p: Segmenter.Params = .standard, voiceTyping v: Set<Int> = []) -> Bool {
        damage == nil && version == Self.currentVersion && segmenter == Segmenter.version && transcriptHash == h && params == p
            && Set(voiceTyping) == v
    }

    // MARK: 算

    /// 转写的一句：只用到时间和文字
    public struct Line: Sendable, Hashable {
        public var start: Double
        public var end: Double
        public var text: String
        public init(start: Double, end: Double, text: String) {
            self.start = start
            self.end = end
            self.text = text
        }
    }

    /// 转写的指纹：每句的起止（毫秒精度）和文字。文字用显示的那份（过了词表的），词表回填改了字指纹就变
    public static func fingerprint(_ lines: [Line]) -> String {
        var h = SHA256()
        h.update(data: Data("v1\n".utf8))
        for l in lines {
            h.update(data: Data(String(format: "%.3f|%.3f|", l.start, l.end).utf8))
            h.update(data: Data(l.text.utf8))
            h.update(data: Data([0x0A]))
        }
        return h.finalize().prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    /// 录音中途停过（暂停后续写）：结束时刻 − 开始时刻 比录音时长多出 5 秒以上。
    /// 这时段内的偏移加到开始时刻上只是近似（暂停的时间不在音频里）。结束时刻不知道（设备给 0）时当作没停过
    public static func likelyPaused(start: Date, end: Date?, duration: Double) -> Bool {
        guard let end, end > start else { return false }
        return end.timeIntervalSince(start) - duration > 5
    }

    /// 切段并生成一份新文件。`previous` 里范围和文字都没变的段，留下它的种类和摘要；
    /// 时间对得上的段（不管文字变没变）接过旧段的 `uid` 和用户改过的内容，对不上的拿一个没用过的号。
    /// `marks` 是这条录音的重点标记（marks.json，秒）：先归句再归段（见 `MarkPlacement`），写进每段的 `marks`。
    /// `voiceTyping` 是要跳过的句子（录音豆在录时用语音输入说的话，见 VoiceTypingLog）：只用其余的句子切段、
    /// 算段的起止和指纹；为了让各段仍然首尾相接、盖住整份转写，跳过的句子归进它前面的那段（在开头的归第一段），
    /// 记在那段的 `voiceTyping` 里。全是跳过的句子时没有段。
    /// `uploaded`：这份转写来自云端。记进文件，以后换成本机转写也还记着。
    /// 和私密的旧段有一点共同时间的新段都是私密的，直到用户改它：私密不跟着「最像的那段」走，切开、合并都不会丢。
    /// 换了转写时，离私密的旧段不到 `ConversationMatching.drift` 的也算，除非那段的时间和话都没变，或每一句的时间都没变
    /// （只改了字，比如词表回填）；「发出去过」也这样认。
    /// 私密的时间不会自己变少：新的私密段没盖住的部分留在 `unheard` 里，不管重算几次
    public static func build(_ lines: [Line], recordingStart: Date, wallApprox: Bool,
                             params: Segmenter.Params = .standard, previous: ConversationFile? = nil,
                             marks: [Double] = [], voiceTyping: Set<Int> = [], uploaded: Bool = false) -> ConversationFile {
        let markLines = MarkPlacement.byLine(marks, spans: lines.map { ($0.start, $0.end) })
        let kept = lines.indices.filter { !voiceTyping.contains($0) }
        let pieces = Segmenter.split(kept.map { Segmenter.Line(start: lines[$0].start, end: lines[$0].end) }, params: params)
        let spans = pieces.map { $0.start...max($0.start, $0.end) }
        let live = previous?.segments ?? [], known = live + (previous?.unheard ?? [])
        let old = Dictionary(live.map { ("\($0.from)-\($0.to)-\($0.hash)", $0) }, uniquingKeysWith: { a, _ in a })
        let sent = previous?.allSentTimes ?? [], hash = fingerprint(lines)
        let timesHash = fingerprint(lines.map { Line(start: $0.start, end: $0.end, text: "") })
        let drift = previous?.transcriptHash == hash || previous?.timesHash == timesHash ? 0 : ConversationMatching.drift
        let uids = ConversationMatching.uids(spans, live: live, unheard: previous?.unheard ?? [], past: previous?.past ?? [])
        var nextUID = previous?.nextUID ?? 0
        let segs = pieces.enumerated().map { k, p -> Conversation in
            let from = k == 0 ? 0 : kept[p.lines.lowerBound]
            let to = k == pieces.count - 1 ? lines.count : kept[pieces[k + 1].lines.lowerBound]
            let range = from..<to
            let skipped = range.filter { voiceTyping.contains($0) }
            let words = fingerprint(range.filter { !voiceTyping.contains($0) }.map { lines[$0] })
            var c = Conversation(index: k, uid: nextUID, from: from, to: to, start: p.start, end: p.end,
                                 wallStart: recordingStart.addingTimeInterval(p.start), wallEnd: recordingStart.addingTimeInterval(p.end),
                                 wallApprox: wallApprox, cut: p.cut, candidates: p.candidates.map { kept[$0] }, hash: words,
                                 marks: range.flatMap { markLines[$0] ?? [] }.sorted(), voiceTyping: skipped)
            // 同一个号可能有几份：现在的段排在前面，它的改动最新
            if let uid = uids[k], let o = known.first(where: { $0.uid == uid }) {
                c.inherit(from: o)
            } else if let old = previous?.past.first(where: { $0.uid == uids[k] }) {
                (c.uid, c.label) = (old.uid, old.label)
            } else {
                nextUID += 1
            }
            // 这段的话以前可能在的时间
            let slack = known.contains { $0.hash == words } ? 0 : drift, past = (spans[k].lowerBound - slack)...(spans[k].upperBound + slack)
            let shared = known.filter { $0.sharesTime(with: [past]) }
            if let mark = shared.compactMap(\.label).filter({ $0.value == .private }).max(by: { $0.at < $1.at }) { c.label = mark }
            if sent.contains(where: { ConversationMatching.shareTime(past.lowerBound, past.upperBound, $0.lowerBound, $0.upperBound) }) { c.sentOffDevice = true }
            if let o = old["\(c.from)-\(c.to)-\(words)"] {
                c.kind = o.kind
                c.summary = o.summary
                c.summaryModel = o.summaryModel
                c.summarizedAt = o.summarizedAt
                c.wearer = o.wearer
                c.knowsSent = o.knowsSent
            } else if previous?.damage != nil {
                c.label = .unreadable
            }
            return c
        }
        var f = ConversationFile(transcriptHash: hash, params: params, segments: segs,
                                 voiceTyping: voiceTyping.filter { lines.indices.contains($0) }.sorted(), nextUID: nextUID)
        f.timesHash = timesHash
        f.uploaded = uploaded || previous?.uploaded == true
        f.sentTimes = sent.flatMap { ConversationMatching.uncovered($0, by: spans) }
        f.past = (previous?.past ?? []).filter { p in !segs.contains { $0.uid == p.uid } }
        f.unheard = known.filter(\.isPrivate).flatMap { o in
            // 自己的段没了、并进了别的段：跟着那段的号，用户改那段的标签时一起放开。看这个号的所有时间，不只看这一份的
            let parts = known.filter { $0.uid == o.uid }.map(\.span)
            let uid = segs.contains { $0.uid == o.uid } ? o.uid : segs.first { $0.sharesTime(with: parts) }?.uid ?? o.uid
            return ConversationMatching.uncovered(o.span, by: spans).map { o.withoutText(uid: uid, in: $0, recordingStart: recordingStart) }
        }
        // 旧的读坏了，这次又一段都没有：还是说不准丢了哪些私密的段，接着算读坏了
        if segs.isEmpty { f.damage = previous?.damage }
        return f
    }

    // MARK: 读写

    public static func read(_ url: URL) -> ConversationFile? {
        guard let d = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(ConversationFile.self, from: d)
    }

    /// 和 `read` 一样，但读坏了时不说「没有」：返回一份空的、带 `damage` 的。只有文件不存在才是 nil。
    /// 要判断私密的地方用这个
    public static func load(_ url: URL) -> ConversationFile? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        guard let d = try? Data(contentsOf: url) else { return damaged(.unreadable) }
        return (try? JSONDecoder().decode(ConversationFile.self, from: d)) ?? damaged(.broken)
    }

    /// 删掉一条录音的文件夹。它还在录音豆上时给 `recordingStart`：给过号（哪怕现在一段都没有）、或者有话发出去过的话，留下一份只有时间、号和标签的
    /// segments.json，没有文字。这样标题照样算私密的，录音再下载、再转写时那段时间也还是私密的，也还说得清发出去过，
    /// 每段对话也还是原来的号。
    /// 标签读坏了时也留一份，里面是还读得出来的私密时间，读它的人照样当读坏了，也就是都算私密。
    /// note.json 也留着：笔记文件还在，录音回来以后接着写那一份，标成私密时也找得到它。
    /// segments.json 最后才动，删到一半停下来时标签还在。transcript.json 倒数第二：没有标签的录音，有它在才说得清不是私密的。
    /// `uploaded`：转写来自云端。以前的版本只在转写里记着，标签读坏了时也要留下
    public static func removeRecording(_ folder: URL, keepingPrivateTimeFrom recordingStart: Date?, uploaded: Bool = false) throws {
        let url = folder.appendingPathComponent("segments.json")
        var kept: Data?
        if let recordingStart {
            var old = load(url) ?? .withoutCut()
            if uploaded, !old.uploaded {
                old.uploaded = true
                // 转写先删，删到一半停下来也要留着。读不出来的不能盖掉
                if old.damage != .unreadable { try old.encoded().write(to: url, options: .atomic) }
            }
            if old.holdsPrivate || old.uploaded || !old.allSentTimes.isEmpty || old.nextUID > 0 { kept = try old.timesOnly(recordingStart: recordingStart).encoded() }
        }
        let fm = FileManager.default, names = try fm.contentsOfDirectory(atPath: folder.path)
        let keepsNote = recordingStart != nil && names.contains("note.json")
        let others = names.filter { $0 != "segments.json" && !(keepsNote && $0 == "note.json") }
        for name in others.filter({ $0 != "transcript.json" }) + others.filter({ $0 == "transcript.json" }) {
            try fm.removeItem(at: folder.appendingPathComponent(name))
        }
        if let kept {
            try kept.write(to: url, options: .atomic)
        } else if keepsNote {
            if names.contains("segments.json") { try fm.removeItem(at: url) }
        } else {
            try fm.removeItem(at: folder)
        }
    }

    private func timesOnly(recordingStart: Date) -> ConversationFile {
        var f = ConversationFile(version: 0, segmenter: 0, transcriptHash: "", params: params, segments: [], nextUID: nextUID)
        f.damage = damage
        f.uploaded = uploaded
        f.sentTimes = allSentTimes
        f.past = segments.filter { !$0.isPrivate }.map { PastConversation(uid: $0.uid, label: $0.label, start: $0.start, end: $0.end) } + past
        f.unheard = privateParts.map {
            var c = $0.withoutText(uid: $0.uid, in: $0.span, recordingStart: recordingStart)
            c.edits = nil
            return c
        }
        return f
    }

    /// 发出去过的时间，不管现在有没有段盖着
    var allSentTimes: [ClosedRange<Double>] {
        sentTimes + (segments + unheard).filter { $0.sentOffDevice == true }.map(\.span).filter { !sentTimes.contains($0) }
    }

    /// 这些时间的话要发给设备外的模型了：盖着它们的段记下来，没有段盖着的留着时间，等切了段再算。已经都记过时返回 false
    public mutating func noteSent(_ times: [ClosedRange<Double>]) -> Bool {
        let before = self
        for i in segments.indices where segments[i].sharesTime(with: times) { segments[i].sentOffDevice = true }
        sentTimes += times.flatMap { ConversationMatching.uncovered($0, by: segments.map(\.span)) }.filter { !sentTimes.contains($0) }
        return self != before
    }

    /// 还没切段的录音，要先记下它发出去过时用
    public static func withoutCut() -> ConversationFile {
        ConversationFile(version: 0, segmenter: 0, transcriptHash: "", params: .standard, segments: [])
    }

    static func damaged(_ damage: Damage) -> ConversationFile {
        var f = withoutCut()
        f.damage = damage
        return f
    }

    /// 从一份转写切出来的，哪怕一段都没有。删了本机副本留下的、上传前先记的那份没有指纹
    public var hasCut: Bool { !transcriptHash.isEmpty }

    // MARK: 私密

    /// 有私密的段（包括 `unheard`），或者读坏了、说不准有没有
    public var holdsPrivate: Bool { damage != nil || !unheard.isEmpty || segments.contains(where: \.isPrivate) }

    /// 这一段是不是私密的。号认不出来（重新切段后没了）时，这条录音里有私密的段就算是
    public func isPrivate(uid: Int) -> Bool {
        segments.first { $0.uid == uid }?.isPrivate ?? holdsPrivate
    }

    /// 现在私密的段的时间（秒，相对录音开头），包括 `unheard`；读坏了时 nil（说不准）
    public var privateSpans: [ClosedRange<Double>]? {
        damage == nil ? privateParts.map(\.span) : nil
    }

    /// 除了这一段，这条录音里没有别的私密的话。转写里没有了的也算别的，同一个号的也一样：下次转写可能把它们切成另一段
    func isOnlyPrivate(uid: Int) -> Bool {
        damage == nil && unheard.isEmpty && segments.allSatisfy { !$0.isPrivate || $0.uid == uid }
    }

    private var privateParts: [Conversation] { segments.filter(\.isPrivate) + unheard }

    /// 转写里没有了、又没有摘要讲到的私密时间
    var unheardWithoutSummary: [Conversation] { withoutSummary(unheard) }

    /// 私密的、又没有自己摘要的段：别的摘要没提到的待办可能是那时说的。
    /// now、isWritten：正在写的那一段，这次有没有写出摘要（太短的没有）
    func privateWithoutSummary(now uid: Int? = nil, _ isWritten: Bool = true) -> [Conversation] {
        withoutSummary(privateParts, now: uid, isWritten)
    }

    private func withoutSummary(_ parts: [Conversation], now uid: Int? = nil, _ isWritten: Bool = true) -> [Conversation] {
        let done = Set(segments.filter { $0.summary != nil }.map(\.uid))
        return parts.filter { $0.uid == uid ? !isWritten : !done.contains($0.uid) }
    }

    /// 模型写的一份东西没用这几段时间的话（`leftOut`），现在私密的段是不是都在里面。是的话它里面没有私密的内容，
    /// 设备外也能看；没记、或后来又有别的话成了私密的，就不能。按时间不按 `uid`：重新切段后同一个号可能盖住更多的话。
    /// 读 JSON 时小数末位可能差一点，差不到 1 毫秒算一样
    public func isFreeOfPrivate(leavingOut leftOut: [ClosedRange<Double>]?) -> Bool {
        guard holdsPrivate else { return true }
        guard let leftOut, let privateSpans else { return false }
        return privateSpans.allSatisfy { p in
            leftOut.contains { $0.lowerBound <= p.lowerBound + 0.001 && p.upperBound <= $0.upperBound + 0.001 }
        }
    }

    /// 日文件里的这一段现在算不算私密。它是照当时的切法写的，同一个号后来可能让出了一部分话给私密的段。
    /// 话一句没变的不算。变了、又挨着私密的段的（不到 `ConversationMatching.drift`）就算。
    /// 和自己这一段都对不上、看不出是哪段话的也算
    public func isPrivate(_ entry: DayConversation) -> Bool {
        guard holdsPrivate else { return false }
        guard damage == nil, let now = segments.first(where: { $0.uid == entry.ref.uid }), !now.isPrivate else { return true }
        if !now.hash.isEmpty, now.hash == entry.hash { return false }
        let drift = ConversationMatching.drift
        func isBeside(_ c: Conversation) -> Bool { c.wallStart <= entry.wallEnd + drift && entry.wallStart <= c.wallEnd + drift }
        return !isBeside(now) || privateParts.contains(where: isBeside)
    }

    /// 用户标的个人 / 工作 / 私密，比模型猜的优先。改成不私密时，这个号留在 `unheard` 里的时间也放开。
    /// 这段没了、或文件读坏了时返回 false，什么都不改
    public mutating func setLabel(_ uid: Int, _ value: ConversationLabel, at: Date = Date(), by device: String) -> Bool {
        guard damage == nil, let i = segments.firstIndex(where: { $0.uid == uid }) else { return false }
        // 时钟往回拨过也算最新的
        let at = max(at, segments[i].label?.at ?? .distantPast)
        segments[i].label = .resolve(segments[i].label, AppliedLabel(value, source: .manual, at: at, by: device))
        if !segments[i].isPrivate { unheard.removeAll { $0.uid == uid } }
        return true
    }

    /// 是不是照这份转写切的，下标也都在里面。不是时句子下标指着别的句子
    public func isCut(from lines: [Line]) -> Bool {
        damage == nil && transcriptHash == Self.fingerprint(lines) && voiceTyping.allSatisfy(lines.indices.contains)
            && segments.allSatisfy { $0.from >= 0 && $0.to <= lines.count }
    }

    /// 这份转写里哪些句子是私密的（含段里的语音输入）。不是照这份转写切的时，只要有私密的段，就整份都算
    public func privateLines(in lines: [Line]) -> Set<Int> {
        guard holdsPrivate else { return [] }
        guard isCut(from: lines) else { return Set(lines.indices) }
        // 私密时间里的语音输入可能归在前一段里。重新转写后，私密的话也可能挪进旁边的语音输入里
        let drift = ConversationMatching.drift
        let dictated = voiceTyping.filter { i in
            privateParts.contains { ConversationMatching.shareTime(lines[i].start - drift, lines[i].end + drift, $0.start, $0.end) }
        }
        return Set(segments.filter(\.isPrivate).flatMap(\.lines) + dictated)
    }

    public func encoded() throws -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        return try e.encode(self)
    }

    enum Keys: String, CodingKey { case version, segmenter, transcriptHash, timesHash, params, segments, voiceTyping, nextUID, unheard, past, uploaded, sentTimes, isDamaged }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        version = (try? c.decodeIfPresent(Int.self, forKey: .version)) ?? 0
        segmenter = (try? c.decodeIfPresent(Int.self, forKey: .segmenter)) ?? 0
        transcriptHash = (try? c.decodeIfPresent(String.self, forKey: .transcriptHash)) ?? ""
        timesHash = try? c.decodeIfPresent(String.self, forKey: .timesHash)
        params = (try? c.decodeIfPresent(Segmenter.Params.self, forKey: .params)) ?? .standard
        let read = try? c.decodeIfPresent([Lenient<Conversation>].self, forKey: .segments)
        segments = (read ?? []).compactMap(\.value)
        // 没有这一项就用默认值，在、但读不出来（null 也算）是 nil
        func field<T: Decodable>(_ key: Keys, absent: T) -> T? { c.contains(key) ? try? c.decode(T.self, forKey: key) : absent }
        let kept = field(.unheard, absent: [Lenient<Conversation>]())
        unheard = (kept ?? []).compactMap(\.value)
        // 少了它们，私密的话或发出去过的话就认不出来：在、但读不出来，也算坏了
        let typed = field(.voiceTyping, absent: [Int]())
        let sent = field(.sentTimes, absent: [ClosedRange<Double>]())
        let cloud = field(.uploaded, absent: false)
        let isWhole = read?.count == segments.count && kept?.count == unheard.count && !c.contains(.isDamaged)
            && typed != nil && sent != nil && cloud != nil
        damage = isWhole ? nil : .broken
        voiceTyping = typed ?? []
        past = (try? c.decodeIfPresent([PastConversation].self, forKey: .past)) ?? []
        nextUID = max(Self.unused((try? c.decodeIfPresent(Int.self, forKey: .nextUID)) ?? 0, segments + unheard), (past.map(\.uid).max() ?? -1) + 1)
        uploaded = cloud ?? false
        sentTimes = sent ?? []
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        try c.encode(version, forKey: .version)
        try c.encode(segmenter, forKey: .segmenter)
        try c.encode(transcriptHash, forKey: .transcriptHash)
        try c.encodeIfPresent(timesHash, forKey: .timesHash)
        try c.encode(params, forKey: .params)
        try c.encode(segments, forKey: .segments)
        if !voiceTyping.isEmpty { try c.encode(voiceTyping, forKey: .voiceTyping) }
        try c.encode(nextUID, forKey: .nextUID)
        if !unheard.isEmpty { try c.encode(unheard, forKey: .unheard) }
        if !past.isEmpty { try c.encode(past, forKey: .past) }
        if uploaded { try c.encode(true, forKey: .uploaded) }
        if !sentTimes.isEmpty { try c.encode(sentTimes, forKey: .sentTimes) }
        if damage != nil { try c.encode(true, forKey: .isDamaged) }
    }
}

/// 一段对话的号、标签和它那时的时间（秒，相对录音开头）
struct PastConversation: Codable, Sendable, Hashable {
    var uid: Int
    var label: AppliedLabel?
    var start: Double
    var end: Double
    var span: ClosedRange<Double> { start...max(start, end) }
}

/// 重新切段以后，哪一段新的就是哪一段旧的
public enum ConversationMatching {
    /// 重新转写后，同一句话的时间最多当它挪了这么多秒
    public static let drift = 30.0

    static func withDrift(_ span: ClosedRange<Double>) -> ClosedRange<Double> { (span.lowerBound - drift)...(span.upperBound + drift) }

    /// 新段的下标 → 旧段的下标。共同的时间超过两段中较短那段的一半才算同一段；
    /// 每段旧的只交给共同时间最长的那段新的，每段新的也只接一段旧的
    public static func match(_ new: [ClosedRange<Double>], to old: [ClosedRange<Double>]) -> [Int: Int] {
        func length(_ r: ClosedRange<Double>) -> Double { r.upperBound - r.lowerBound }
        var pairs: [(new: Int, old: Int, shared: Double)] = []
        for (n, a) in new.enumerated() {
            for (o, b) in old.enumerated() where a.overlaps(b) {
                let shared = length(a.clamped(to: b))
                if a == b || shared > min(length(a), length(b)) / 2 { pairs.append((n, o, shared)) }
            }
        }
        // 一样长时取靠前的，结果和输入的顺序无关
        pairs.sort { ($1.shared, $0.old, $0.new) < ($0.shared, $1.old, $1.new) }
        var out: [Int: Int] = [:]
        var taken = Set<Int>()
        for p in pairs where out[p.new] == nil && taken.insert(p.old).inserted { out[p.new] = p.old }
        return out
    }

    /// 新段的下标 → 它接过的旧 `uid`：先在现在的段里认，认不出的再在 `unheard` 和 `past` 里认。一个号只给一段
    static func uids(_ new: [ClosedRange<Double>], live: [Conversation], unheard: [Conversation], past: [PastConversation]) -> [Int: Int] {
        var out = match(new, to: live.map(\.span)).mapValues { live[$0].uid }
        let free = (unheard.map { ($0.uid, $0.span) } + past.map { ($0.uid, $0.span) }).filter { !out.values.contains($0.0) }
        for (n, o) in match(new, to: free.map(\.1)).sorted(by: { $0.key < $1.key })
        where out[n] == nil && !out.values.contains(free[o].0) {
            out[n] = free[o].0
        }
        return out
    }

    /// `range` 里 `spans` 都没盖住的部分
    static func uncovered(_ range: ClosedRange<Double>, by spans: [ClosedRange<Double>]) -> [ClosedRange<Double>] {
        guard range.lowerBound < range.upperBound else { return spans.contains { $0.contains(range.lowerBound) } ? [] : [range] }
        var out: [ClosedRange<Double>] = []
        var start = range.lowerBound
        for s in spans.filter(range.overlaps).sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if start < s.lowerBound { out.append(start...s.lowerBound) }
            start = max(start, s.upperBound)
        }
        if start < range.upperBound { out.append(start...range.upperBound) }
        return out
    }

    /// 两段有没有共同的时间。首尾相接不算；没有时长的段（只有一句、起止一样）落在另一段里就算
    static func shareTime(_ aStart: Double, _ aEnd: Double, _ bStart: Double, _ bEnd: Double) -> Bool {
        let start = max(aStart, bStart), end = min(max(aStart, aEnd), max(bStart, bEnd))
        return start < end || (start == end && (aStart >= aEnd || bStart >= bEnd))
    }
}

/// 用户改过的内容，比以后每一次摘要都优先。没改过的项是 nil
public struct ConversationEdits: Codable, Sendable, Hashable {
    public var title: Stamped<String>?
    public var summary: Stamped<String>?
    public var keyPoints: Stamped<[String]>?
    public var decisions: Stamped<[String]>?
}

/// 一段对话
public struct Conversation: Codable, Sendable, Hashable, Identifiable {
    /// 现在排在这条录音的第几段（从 0 开始）。重新切段后会变，指代一段对话时用 `uid`
    public var index: Int
    /// 这段对话的号，一直不变（`ConversationRef` 用它）。旧文件没写时等于 `index`
    public var uid: Int
    /// 转写句子下标，左闭右开
    public var from: Int
    public var to: Int
    /// 秒，相对录音开头
    public var start: Double
    public var end: Double
    /// 墙上时间 = 录音开始时刻 + 段内偏移
    public var wallStart: Date
    public var wallEnd: Date
    /// 墙上时间只是近似（录音中途暂停过）：显示成「约 HH:mm」
    public var wallApprox: Bool
    public var cut: Segmenter.Cut
    /// 段内的候选切点（句子下标），见 Segmenter
    public var candidates: [Int]
    /// 这段句子（时间和文字）的指纹：转写改了只有变了的段需要重新摘要
    public var hash: String
    /// 落在这段里的重点标记（秒，相对录音开头），从 marks.json 归过来的（见 `MarkPlacement`）
    public var marks: [Double]
    /// 这段范围里当作语音输入的句子下标（不算进段的起止、指纹和段摘要；全文照常显示）
    public var voiceTyping: [Int]
    /// conversation / monologue / media / fragment：由段摘要那一步给，没摘要时没有
    public var kind: String?
    public var summary: ConversationSummary?
    public var summaryModel: String?
    public var summarizedAt: Date?
    /// 写段摘要时这段的「认出我的声音」统计（那时这条录音有能用的标签才有）；没有 = 摘要是不带标签写的
    public var wearer: WearerStats?
    public var edits: ConversationEdits?
    /// 个人、工作还是私密，谁定的。没有 = 还没定过，按个人算
    public var label: AppliedLabel?
    /// 这段的文字或段摘要发给过设备外的模型（写之前就记）。没有 = 不知道：加这一项之前写的摘要没记
    public var sentOffDevice: Bool?
    /// 写这份段摘要的版本已经会记 `sentOffDevice`：没记就是没发。以前的没有
    public var knowsSent: Bool?

    public var isPrivate: Bool { label?.value == .private }
    /// 本人一句没说（只是旁听）。不知道时不算
    public var overheard: Bool { wearer?.share == 0 }

    public var id: Int { uid }
    public var lines: Range<Int> { from..<max(from, to) }
    public var duration: Double { max(end - start, 0) }
    /// 起止，秒，相对录音开头
    public var span: ClosedRange<Double> { start...max(start, end) }
    /// 段里不是语音输入的句子下标（段摘要、日记只用这些）
    public var spokenLines: [Int] {
        guard !voiceTyping.isEmpty else { return Array(lines) }
        let skip = Set(voiceTyping)
        return lines.filter { !skip.contains($0) }
    }

    /// 这段是不是照这份转写切的。不是时（语音输入记录读不出来，重新转写后留着旧的段）句子下标指着别的句子，
    /// 跳过语音输入的那些也不对：这段的句子不能摘、不能发给模型
    public func isCut(from transcript: [ConversationFile.Line]) -> Bool {
        from >= 0 && to <= transcript.count && hash == ConversationFile.fingerprint(spokenLines.map { transcript[$0] })
    }

    /// 接过 `old` 的身份：不管摘要要不要重写都跟着走的内容。待办记录按 `uid` 指过来，不用抄
    mutating func inherit(from old: Conversation) {
        uid = old.uid
        edits = old.edits
        label = old.label
        sentOffDevice = old.sentOffDevice
    }

    /// 和这些时间（`StoredSummary.leftOut` 那样的）有没有共同的部分
    public func sharesTime(with spans: [ClosedRange<Double>]?) -> Bool {
        spans?.contains { ConversationMatching.shareTime(start, end, $0.lowerBound, $0.upperBound) } ?? false
    }

    /// 这段里 `part` 那部分时间，号换成 `uid`：只有时间和身份，没有句子、标记和摘要
    func withoutText(uid: Int, in part: ClosedRange<Double>, recordingStart: Date) -> Conversation {
        var c = Conversation(index: index, from: 0, to: 0, start: part.lowerBound, end: part.upperBound,
                             wallStart: recordingStart.addingTimeInterval(part.lowerBound),
                             wallEnd: recordingStart.addingTimeInterval(part.upperBound), wallApprox: wallApprox)
        c.inherit(from: self)
        c.uid = uid
        return c
    }

    /// `uid` 不给时等于 `index`
    public init(index: Int, uid: Int? = nil, from: Int, to: Int, start: Double, end: Double, wallStart: Date, wallEnd: Date,
                wallApprox: Bool = false, cut: Segmenter.Cut = .recordingStart, candidates: [Int] = [], hash: String = "",
                marks: [Double] = [], voiceTyping: [Int] = [], kind: String? = nil, summary: ConversationSummary? = nil,
                summaryModel: String? = nil, summarizedAt: Date? = nil, wearer: WearerStats? = nil) {
        self.index = index
        self.uid = uid ?? index
        self.from = from
        self.to = to
        self.start = start
        self.end = end
        self.wallStart = wallStart
        self.wallEnd = wallEnd
        self.wallApprox = wallApprox
        self.cut = cut
        self.candidates = candidates
        self.hash = hash
        self.marks = marks
        self.voiceTyping = voiceTyping
        self.kind = kind
        self.summary = summary
        self.summaryModel = summaryModel
        self.summarizedAt = summarizedAt
        self.wearer = wearer
    }

    enum Keys: String, CodingKey {
        case index, uid, from, to, start, end, wallStart, wallEnd, wallApprox, cut, candidates, hash, marks, voiceTyping, kind, summary,
             summaryModel, summarizedAt, wearer, edits, label, sentOffDevice, knowsSent
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        // 句子范围是必需的，没有就整段不认
        from = try c.decode(Int.self, forKey: .from)
        to = try c.decode(Int.self, forKey: .to)
        guard from >= 0, to >= from else {
            throw DecodingError.dataCorruptedError(forKey: .to, in: c, debugDescription: "bad line range")
        }
        // 有标签但读不出来：不能当作没有
        label = c.contains(.label) ? (try? c.decode(AppliedLabel.self, forKey: .label)) ?? .unreadable : nil
        index = (try? c.decodeIfPresent(Int.self, forKey: .index)) ?? 0
        uid = (try? c.decodeIfPresent(Int.self, forKey: .uid)) ?? index
        start = (try? c.decodeIfPresent(Double.self, forKey: .start)) ?? 0
        end = (try? c.decodeIfPresent(Double.self, forKey: .end)) ?? start
        wallStart = ISODate.decode(c, .wallStart) ?? .distantPast
        wallEnd = ISODate.decode(c, .wallEnd) ?? wallStart
        // 私密跟着时间走。私密的段说不清是什么时间时整段不认，这份文件就算读坏了
        if label?.value == .private {
            let start = try c.decode(Double.self, forKey: .start), end = try c.decode(Double.self, forKey: .end)
            guard start <= end, ISODate.decode(c, .wallStart) != nil, ISODate.decode(c, .wallEnd) != nil else {
                throw DecodingError.dataCorruptedError(forKey: .end, in: c, debugDescription: "bad time of a private conversation")
            }
        }
        wallApprox = (try? c.decodeIfPresent(Bool.self, forKey: .wallApprox)) ?? false
        cut = (try? c.decodeIfPresent(Segmenter.Cut.self, forKey: .cut)) ?? .silence
        candidates = (try? c.decodeIfPresent([Int].self, forKey: .candidates)) ?? []
        hash = (try? c.decodeIfPresent(String.self, forKey: .hash)) ?? ""
        marks = (try? c.decodeIfPresent([Double].self, forKey: .marks)) ?? []
        voiceTyping = (try? c.decodeIfPresent([Int].self, forKey: .voiceTyping)) ?? []
        kind = try? c.decodeIfPresent(String.self, forKey: .kind)
        summary = try? c.decodeIfPresent(ConversationSummary.self, forKey: .summary)
        summaryModel = try? c.decodeIfPresent(String.self, forKey: .summaryModel)
        summarizedAt = ISODate.decode(c, .summarizedAt)
        wearer = try? c.decodeIfPresent(WearerStats.self, forKey: .wearer)
        edits = try? c.decodeIfPresent(ConversationEdits.self, forKey: .edits)
        sentOffDevice = try? c.decodeIfPresent(Bool.self, forKey: .sentOffDevice)
        knowsSent = try? c.decodeIfPresent(Bool.self, forKey: .knowsSent)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        try c.encode(index, forKey: .index)
        try c.encode(uid, forKey: .uid)
        try c.encode(from, forKey: .from)
        try c.encode(to, forKey: .to)
        try c.encode(start, forKey: .start)
        try c.encode(end, forKey: .end)
        try c.encode(ISODate.string(wallStart), forKey: .wallStart)
        try c.encode(ISODate.string(wallEnd), forKey: .wallEnd)
        try c.encode(wallApprox, forKey: .wallApprox)
        try c.encode(cut, forKey: .cut)
        try c.encode(candidates, forKey: .candidates)
        try c.encode(hash, forKey: .hash)
        try c.encode(marks, forKey: .marks)
        if !voiceTyping.isEmpty { try c.encode(voiceTyping, forKey: .voiceTyping) }
        // 没有的就写 null：一眼能看出「还没摘要」
        try c.encode(kind, forKey: .kind)
        try c.encode(summary, forKey: .summary)
        try c.encode(summaryModel, forKey: .summaryModel)
        try c.encode(summarizedAt.map(ISODate.string), forKey: .summarizedAt)
        try c.encodeIfPresent(wearer, forKey: .wearer)
        try c.encodeIfPresent(edits, forKey: .edits)
        try c.encodeIfPresent(label, forKey: .label)
        try c.encodeIfPresent(sentOffDevice, forKey: .sentOffDevice)
        try c.encodeIfPresent(knowsSent, forKey: .knowsSent)
    }
}

/// 一段对话里佩戴者说了多少（由每句的 isWearer 算出来，不含声纹和分数）。
/// isWearer 为 nil 的句子是「不知道」（太短、或录音豆没戴），既不算本人也不算别人
public struct WearerStats: Codable, Sendable, Hashable {
    /// 句子数（不含语音输入）、其中判定过的句数、判定为本人的句数
    public var lines: Int
    public var labelled: Int
    public var wearerLines: Int
    /// 本人说话的时长占全部句子时长的比例；判定过的句子太少、又没有本人的句子时为 nil（不知道，不当作「没说话」）
    public var share: Double?
    /// 用的是哪一次扫描的标签（SpeakerScan.at）：标签比这新，摘要就是旧的
    public var labelsAt: Date
    /// 写摘要时带标签的做法是第几版：比 currentFormat 旧的也算旧摘要（手动写某天的日记时重写）。
    /// 1：只标本人的句子；2：本人 / 别人 / 不知道都标，要点带核过的说话人
    public var format: Int

    public static let currentFormat = 2

    /// 一句都没有本人、但判定过的句子不到这么多时，不说「本人没说话」
    public static let minLabelledForSilence = 3

    public init(lines: Int, labelled: Int, wearerLines: Int, share: Double?, labelsAt: Date, format: Int = WearerStats.currentFormat) {
        self.format = format
        self.lines = lines
        self.labelled = labelled
        self.wearerLines = wearerLines
        self.share = share
        self.labelsAt = labelsAt
    }

    /// 由这段每句的起止和 isWearer 算
    public static func measure(_ lines: [(start: Double, end: Double, isWearer: Bool?)], labelsAt: Date) -> WearerStats {
        let total = lines.reduce(0.0) { $0 + max($1.end - $1.start, 0) }
        let mine = lines.filter { $0.isWearer == true }
        let labelled = lines.filter { $0.isWearer != nil }.count
        let secs = mine.reduce(0.0) { $0 + max($1.end - $1.start, 0) }
        var share: Double?
        if !mine.isEmpty {
            share = total > 0 ? (secs / total * 100).rounded() / 100 : Double(mine.count) / Double(lines.count)
        } else if labelled >= minLabelledForSilence {
            share = 0
        }
        return WearerStats(lines: lines.count, labelled: labelled, wearerLines: mine.count, share: share, labelsAt: labelsAt)
    }

    enum Keys: String, CodingKey { case lines, labelled, wearerLines, share, labelsAt, format }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        lines = (try? c.decodeIfPresent(Int.self, forKey: .lines)) ?? 0
        labelled = (try? c.decodeIfPresent(Int.self, forKey: .labelled)) ?? 0
        wearerLines = (try? c.decodeIfPresent(Int.self, forKey: .wearerLines)) ?? 0
        share = try? c.decodeIfPresent(Double.self, forKey: .share)
        labelsAt = ISODate.decode(c, .labelsAt) ?? .distantPast
        format = (try? c.decodeIfPresent(Int.self, forKey: .format)) ?? 1
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        try c.encode(lines, forKey: .lines)
        try c.encode(labelled, forKey: .labelled)
        try c.encode(wearerLines, forKey: .wearerLines)
        try c.encodeIfPresent(share, forKey: .share)
        try c.encode(ISODate.string(labelsAt), forKey: .labelsAt)
        try c.encode(format, forKey: .format)
    }
}

/// 一段对话的摘要（段摘要那一步的输出）。字段都可以空：没有就是没有，不凑数
public struct ConversationSummary: Codable, Sendable, Hashable {
    public var title: String
    public var summary: String
    /// 要点：整条录音的摘要由各段合成时用
    public var keyPoints: [String]
    public var decisions: [String]
    public var todos: [String]
    public var people: [String]
    public var things: [String]
    /// 哪几条待办是佩戴者的（`todos` 的下标，佩戴者的排在前面）：他答应要做的、或别人让他做的。
    /// nil = 这份摘要是不带「认出我的声音」标签写的（旧摘要、开关关着、录音豆没戴），不知道是谁的
    public var mine: [Int]?
    /// 每条要点是谁说的（和 keyPoints 一一对应，代码按本人 / 别人的原话核过）。nil = 不知道（没带标签、或旧的带标签摘要）
    public var said: [Speaker]?

    public init(title: String = "", summary: String = "", keyPoints: [String] = [], decisions: [String] = [],
                todos: [String] = [], people: [String] = [], things: [String] = [], mine: [Int]? = nil, said: [Speaker]? = nil) {
        self.mine = mine
        self.said = said
        self.title = title
        self.summary = summary
        self.keyPoints = keyPoints
        self.decisions = decisions
        self.todos = todos
        self.people = people
        self.things = things
    }

    enum Keys: String, CodingKey { case title, summary, keyPoints, decisions, todos, people, things, mine, said }

    /// 第 i 条要点是谁说的；不知道时 nil
    public func speaker(ofKeyPoint i: Int) -> Speaker? {
        guard let said, said.indices.contains(i) else { return nil }
        return said[i]
    }

    /// 写的时候有没有「认出我的声音」的标签
    public var labelled: Bool { mine != nil }
    /// 这条待办是不是佩戴者的；不知道时为 nil
    public func isMine(_ todo: Int) -> Bool? { mine.map { $0.contains(todo) } }
    var todosWithMine: [(text: String, mine: Bool?)] { todos.enumerated().map { ($1, isMine($0)) } }
    /// 佩戴者的待办 / 别人的待办（不带标签写的摘要：全算在 others 里）
    public var myTodos: [String] { todos.indices.filter { isMine($0) == true }.map { todos[$0] } }
    public var otherTodos: [String] { todos.indices.filter { isMine($0) != true }.map { todos[$0] } }

    /// 换成待办记录现在的样子。不带标签写的摘要仍然不知道是谁的
    public mutating func list(_ records: [Todo]) {
        todos = records.map(\.line)
        if mine != nil { mine = records.indices.filter { records[$0].mine == true } }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        func strings(_ k: Keys) -> [String] {
            ((try? c.decodeIfPresent([Lenient<String>].self, forKey: k)) ?? []).compactMap(\.value)
        }
        title = (try? c.decodeIfPresent(String.self, forKey: .title)) ?? ""
        summary = (try? c.decodeIfPresent(String.self, forKey: .summary)) ?? ""
        keyPoints = strings(.keyPoints)
        decisions = strings(.decisions)
        todos = strings(.todos)
        people = strings(.people)
        things = strings(.things)
        mine = (try? c.decodeIfPresent([Int].self, forKey: .mine)).flatMap { $0 }.map { m in m.filter { todos.indices.contains($0) } }
        // 认不出的值算不知道；长短和要点对不上时补齐或截掉
        if let raw = (try? c.decodeIfPresent([Lenient<String>].self, forKey: .said)).flatMap({ $0 }) {
            let v = raw.map { $0.value.flatMap(Speaker.init(rawValue:)) ?? .unknown }
            said = Array((v + Array(repeating: .unknown, count: max(0, keyPoints.count - v.count))).prefix(keyPoints.count))
        } else {
            said = nil
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        try c.encode(title, forKey: .title)
        try c.encode(summary, forKey: .summary)
        try c.encode(keyPoints, forKey: .keyPoints)
        try c.encode(decisions, forKey: .decisions)
        try c.encode(todos, forKey: .todos)
        try c.encode(people, forKey: .people)
        try c.encode(things, forKey: .things)
        // 不带标签写的摘要不写这一项：文件和日记的签名都和以前一样
        try c.encodeIfPresent(mine, forKey: .mine)
        try c.encodeIfPresent(said, forKey: .said)
    }
}

/// 解不了的项变成 nil，不让整个数组失败
struct Lenient<T: Decodable>: Decodable {
    let value: T?
    init(from decoder: Decoder) throws { value = try? T(from: decoder) }
}

/// 日期写成带时区的 ISO 8601 字符串；读的时候也认数字（App 的 JSONEncoder 默认：2001 年起的秒数）
enum ISODate {
    static func string(_ d: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f.string(from: d)
    }

    static func parse(_ s: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.date(from: s)
    }

    static func decode<K: CodingKey>(_ c: KeyedDecodingContainer<K>, _ key: K) -> Date? {
        if let s = try? c.decodeIfPresent(String.self, forKey: key) { return parse(s) }
        if let n = try? c.decodeIfPresent(Double.self, forKey: key), n.isFinite { return Date(timeIntervalSinceReferenceDate: n) }
        return nil
    }
}

/// 一句话（一条要点）是谁说的
public enum Speaker: String, Codable, Sendable, Hashable {
    /// 戴着录音豆的人
    case me
    /// 别人
    case other
    /// 不知道（标签不够、或核不出来）：既不当作本人，也不当作别人
    case unknown
}
