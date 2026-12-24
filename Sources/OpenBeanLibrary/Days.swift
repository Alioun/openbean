// SPDX-License-Identifier: Apache-2.0

import CryptoKit
import Foundation

/// 指向某条录音的某一段对话：写成 `<录音 id>#<uid>`（`Conversation.uid`，重新切段后不变），日记里每条结论都带一个或几个
public struct ConversationRef: Hashable, Sendable, Comparable, Codable, CustomStringConvertible {
    public var recording: UInt32
    public var uid: Int

    public init(recording: UInt32, uid: Int) {
        self.recording = recording
        self.uid = uid
    }

    public init?(_ s: String) {
        let p = s.split(separator: "#")
        guard p.count == 2, let r = UInt32(p[0]), let i = Int(p[1]), i >= 0 else { return nil }
        recording = r
        uid = i
    }

    public var description: String { "\(recording)#\(uid)" }
    public static func < (a: Self, b: Self) -> Bool { (a.recording, a.uid) < (b.recording, b.uid) }

    public init(from decoder: Decoder) throws {
        let s = try decoder.singleValueContainer().decode(String.self)
        guard let r = ConversationRef(s) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "bad ref \(s)"))
        }
        self = r
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(description)
    }
}

/// `Library/days/<YYYY-MM-DD>/day.json`：一天的对话段列表和（开着「每天写一篇日记」时）当天的日记。
///
/// - 一段对话归哪天按这段的开始时刻（墙上时间）和 DayBoundary 算，不按录音的开始时刻：跨过分界的长录音会分到两天。
/// - `signature` 是当天所有输入（段的指纹和段摘要）的指纹：没变就不重算，过去的日子不会反复调用大模型。
/// - 日记里每条「要点」「定了的事」「待办」「人」「事」都带出处（refs）。写的时候已经校验过出处存在，读的人还可以再查。
/// - 读的时候宽容：缺字段用默认值、多出来的字段忽略、坏掉的项跳过。
public struct DayFile: Codable, Sendable, Hashable {
    public static let currentVersion = 1

    public enum Status: String, Codable, Sendable {
        /// 有概述、定了的事、待办、人和事
        case diary
        /// 内容太少：只列对话，不写概述
        case brief
    }

    public var version: Int
    /// yyyy-MM-dd
    public var date: String
    /// 写的时候用的时区和「一天从几点开始」
    public var timeZone: String
    public var dayStartHour: Int
    public var signature: String
    public var status: Status
    /// 当天的对话段，按开始时刻排
    public var conversations: [DayConversation]
    public var diary: Diary?
    public var model: String?
    public var createdAt: Date
    /// 这次生成用了几次大模型、多少秒，丢掉了几条出处对不上的结论
    public var stats: DayStats?
    /// 当天的重点标记，按时刻排（代码从段和转写摘出来，不经大模型；内容太少、不写概述的日子也有）
    public var marks: [DiaryMark]
    /// 写日记的模型在设备外时，没给它看的私密对话。nil：都给它看了
    public var leftOut: [ConversationRef]?
    /// 读的时候有一项、一个出处或一段对话的时间读不出来。说不清里面有没有私密的，按有算。不写进文件：重写一天时整份重新生成
    public private(set) var isDamaged = false

    public init(version: Int = DayFile.currentVersion, date: String, timeZone: String, dayStartHour: Int, signature: String,
                status: Status, conversations: [DayConversation], diary: Diary?, model: String?, createdAt: Date,
                stats: DayStats? = nil, marks: [DiaryMark] = [], leftOut: [ConversationRef]? = nil) {
        self.leftOut = leftOut
        self.marks = marks
        self.version = version
        self.date = date
        self.timeZone = timeZone
        self.dayStartHour = dayStartHour
        self.signature = signature
        self.status = status
        self.conversations = conversations
        self.diary = diary
        self.model = model
        self.createdAt = createdAt
        self.stats = stats
    }

    enum Keys: String, CodingKey {
        case version, date, timeZone, dayStartHour, signature, status, conversations, diary, model, createdAt, stats, marks, leftOut
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        date = try c.decode(String.self, forKey: .date)
        version = (try? c.decodeIfPresent(Int.self, forKey: .version)) ?? 0
        timeZone = (try? c.decodeIfPresent(String.self, forKey: .timeZone)) ?? TimeZone.current.identifier
        dayStartHour = (try? c.decodeIfPresent(Int.self, forKey: .dayStartHour)) ?? 4
        signature = (try? c.decodeIfPresent(String.self, forKey: .signature)) ?? ""
        status = (try? c.decodeIfPresent(Status.self, forKey: .status)) ?? .brief
        var lost = false
        conversations = c.readable(.conversations, required: true, lost: &lost)
        do { diary = try c.decodeIfPresent(Diary.self, forKey: .diary) } catch { (diary, lost) = (nil, true) }
        model = try? c.decodeIfPresent(String.self, forKey: .model)
        createdAt = ISODate.decode(c, .createdAt) ?? .distantPast
        stats = try? c.decodeIfPresent(DayStats.self, forKey: .stats)
        marks = c.readable(.marks, lost: &lost)
        leftOut = try? c.decodeIfPresent([ConversationRef].self, forKey: .leftOut)
        // 出处和标记都只指这天的段：指着一段没有的，就是那段丢了
        let known = Set(conversations.map(\.ref))
        isDamaged = lost || diary?.isDamaged == true || !(diary?.refs ?? []).union(marks.map(\.ref)).isSubset(of: known)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        try c.encode(version, forKey: .version)
        try c.encode(date, forKey: .date)
        try c.encode(timeZone, forKey: .timeZone)
        try c.encode(dayStartHour, forKey: .dayStartHour)
        try c.encode(signature, forKey: .signature)
        try c.encode(status, forKey: .status)
        try c.encode(conversations, forKey: .conversations)
        try c.encode(diary, forKey: .diary)
        try c.encode(model, forKey: .model)
        try c.encode(ISODate.string(createdAt), forKey: .createdAt)
        try c.encodeIfPresent(stats, forKey: .stats)
        if !marks.isEmpty { try c.encode(marks, forKey: .marks) }
        try c.encodeIfPresent(leftOut, forKey: .leftOut)
    }

    // MARK: 文件

    public static func folder(library: URL, date: String) -> URL {
        library.appendingPathComponent("days").appendingPathComponent(date)
    }

    public static func url(library: URL, date: String) -> URL {
        folder(library: library, date: date).appendingPathComponent("day.json")
    }

    public static func read(_ url: URL) -> DayFile? {
        guard let d = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(DayFile.self, from: d)
    }

    public func encoded() throws -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        return try e.encode(self)
    }

    /// 一天的名字（yyyy-MM-dd）。day 是 DayBoundary.day(of:) 给的那天 0 点，按 calendar 的时区写
    public static func key(_ day: Date, calendar: Calendar) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: day)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    /// key 的反过来：那天的 0 点；格式不对返回 nil
    public static func day(_ key: String, calendar: Calendar) -> Date? {
        let p = key.split(separator: "-").compactMap { Int($0) }
        guard p.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: p[0], month: p[1], day: p[2]))
    }

    /// 一组输入的指纹：顺序无关
    public static func signature(_ parts: [String]) -> String {
        var h = SHA256()
        for p in parts.sorted() { h.update(data: Data(p.utf8)); h.update(data: Data([0x0A])) }
        return h.finalize().prefix(16).map { String(format: "%02x", $0) }.joined()
    }
}

/// 日文件里的一段对话（从 segments.json 抄过来的摘要，方便只读 day.json 的人）
public struct DayConversation: Codable, Sendable, Hashable {
    public var ref: ConversationRef
    public var wallStart: Date
    public var wallEnd: Date
    /// 写的时候这一段的 `Conversation.hash`：现在还一样，就还是同样的话。旧的日文件没有
    public var hash: String?
    public var wallApprox: Bool
    public var kind: String?
    public var title: String?
    public var summary: String?
    /// 佩戴者说话的时长占比（「认出我的声音」开着、这段有能用的标签时才有；0 = 他没说话，是旁听到的）
    public var wearerShare: Double?

    public init(ref: ConversationRef, wallStart: Date, wallEnd: Date, hash: String? = nil, wallApprox: Bool = false,
                kind: String? = nil, title: String? = nil, summary: String? = nil, wearerShare: Double? = nil) {
        self.hash = hash
        self.wearerShare = wearerShare
        self.ref = ref
        self.wallStart = wallStart
        self.wallEnd = wallEnd
        self.wallApprox = wallApprox
        self.kind = kind
        self.title = title
        self.summary = summary
    }

    enum Keys: String, CodingKey { case ref, wallStart, wallEnd, hash, wallApprox, kind, title, summary, wearerShare }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        ref = try c.decode(ConversationRef.self, forKey: .ref)
        guard let start = ISODate.decode(c, .wallStart), let end = ISODate.decode(c, .wallEnd) else {
            throw DecodingError.dataCorruptedError(forKey: .wallEnd, in: c, debugDescription: "bad time")
        }
        (wallStart, wallEnd) = (start, end)
        hash = try? c.decodeIfPresent(String.self, forKey: .hash)
        wallApprox = (try? c.decodeIfPresent(Bool.self, forKey: .wallApprox)) ?? false
        kind = try? c.decodeIfPresent(String.self, forKey: .kind)
        title = try? c.decodeIfPresent(String.self, forKey: .title)
        summary = try? c.decodeIfPresent(String.self, forKey: .summary)
        wearerShare = try? c.decodeIfPresent(Double.self, forKey: .wearerShare)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        try c.encode(ref, forKey: .ref)
        try c.encode(ISODate.string(wallStart), forKey: .wallStart)
        try c.encode(ISODate.string(wallEnd), forKey: .wallEnd)
        try c.encodeIfPresent(hash, forKey: .hash)
        try c.encode(wallApprox, forKey: .wallApprox)
        try c.encodeIfPresent(kind, forKey: .kind)
        try c.encodeIfPresent(title, forKey: .title)
        try c.encodeIfPresent(summary, forKey: .summary)
        try c.encodeIfPresent(wearerShare, forKey: .wearerShare)
    }
}

/// 当天的日记
public struct Diary: Codable, Sendable, Hashable {
    /// 当天概述（长短跟着这天的大小，一到六句）；内容太少时没有
    public var overview: String?
    /// 当天的要点：值得记住的事实、数字、想法和教训（来自各段的要点，合并去重）。旧的日文件没有这一项
    public var highlights: [DiaryItem]
    public var decisions: [DiaryItem]
    /// 写日记那一刻待办记录的样子（list 填的），不是大模型写的。旧的日文件里是大模型写的
    public var todos: [DiaryItem]
    /// 提到的人：名字照转写写，不合并不同写法；refs 是出现在哪几段
    public var people: [DiaryName]
    public var things: [DiaryName]
    /// 见 `DayFile.isDamaged`
    private(set) var isDamaged = false
    /// 所有条目的出处
    var refs: Set<ConversationRef> { Set((highlights + decisions + todos).flatMap(\.refs) + (people + things).flatMap(\.refs)) }

    /// 佩戴者自己的待办 / 别人的（和不知道是谁的）待办
    public var myTodos: [DiaryItem] { todos.filter { $0.mine == true } }
    public var otherTodos: [DiaryItem] { todos.filter { $0.mine != true } }

    public init(overview: String? = nil, highlights: [DiaryItem] = [], decisions: [DiaryItem] = [], todos: [DiaryItem] = [],
                people: [DiaryName] = [], things: [DiaryName] = []) {
        self.overview = overview
        self.highlights = highlights
        self.decisions = decisions
        self.todos = todos
        self.people = people
        self.things = things
    }

    /// 列出这天的待办。conversations：这天的段，出处只写这些；只有整条录音提过的，出处是这条录音当天的各段
    public mutating func list(_ listed: [ListedTodo], conversations: [ConversationRef]) {
        todos = listed.map { t in
            var refs = conversations.filter { t.places.contains(.conversation($0)) }
            if refs.isEmpty { refs = conversations.filter { t.places.contains(.recording($0.recording)) } }
            return DiaryItem(text: t.text, owner: t.unnamedOwner, refs: refs, mine: t.mine, todo: t.record?.id)
        }
    }

    enum Keys: String, CodingKey { case overview, highlights, decisions, todos, people, things }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        var lost = false
        overview = try? c.decodeIfPresent(String.self, forKey: .overview)
        highlights = c.readable(.highlights, lost: &lost)
        decisions = c.readable(.decisions, lost: &lost)
        todos = c.readable(.todos, lost: &lost)
        people = c.readable(.people, lost: &lost)
        things = c.readable(.things, lost: &lost)
        isDamaged = lost || (highlights + decisions + todos).contains(where: \.lostRefs) || (people + things).contains(where: \.lostRefs)
    }
}

/// 一条结论：文字和出处
public struct DiaryItem: Codable, Sendable, Hashable {
    public var text: String
    /// 待办的负责人（可能没有）
    public var owner: String?
    public var refs: [ConversationRef]
    /// 待办：是佩戴者自己的（true）还是别人的（false）。没有「认出我的声音」标签的日子、和旧的日文件都是 nil
    public var mine: Bool?
    /// 待办：记录的编号。旧的日文件没有
    public var todo: TodoID?
    /// 读的时候有出处读不出来
    private(set) var lostRefs = false

    public init(text: String, owner: String? = nil, refs: [ConversationRef], mine: Bool? = nil, todo: TodoID? = nil) {
        self.text = text
        self.owner = owner
        self.refs = refs
        self.mine = mine
        self.todo = todo
    }

    enum Keys: String, CodingKey { case text, owner, refs, mine, todo }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        text = try c.decode(String.self, forKey: .text)
        owner = try? c.decodeIfPresent(String.self, forKey: .owner)
        refs = c.readable(.refs, required: true, lost: &lostRefs)
        mine = try? c.decodeIfPresent(Bool.self, forKey: .mine)
        todo = try? c.decodeIfPresent(TodoID.self, forKey: .todo)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        try c.encode(text, forKey: .text)
        try c.encodeIfPresent(owner, forKey: .owner)
        try c.encode(refs, forKey: .refs)
        try c.encodeIfPresent(mine, forKey: .mine)
        try c.encodeIfPresent(todo, forKey: .todo)
    }
}

public struct DiaryName: Codable, Sendable, Hashable {
    public var name: String
    public var refs: [ConversationRef]
    /// 读的时候有出处读不出来
    private(set) var lostRefs = false

    public init(name: String, refs: [ConversationRef]) {
        self.name = name
        self.refs = refs
    }

    enum Keys: String, CodingKey { case name, refs }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        name = try c.decode(String.self, forKey: .name)
        refs = c.readable(.refs, required: true, lost: &lostRefs)
    }
}

private extension KeyedDecodingContainer {
    /// 一列里读得出来的项。有读不出来的就把 `lost` 设上。整列没有：旧的文件里可能还没有这一项，`required` 的才算读不出来
    func readable<T: Decodable>(_ key: Key, required: Bool = false, lost: inout Bool) -> [T] {
        guard contains(key) || required else { return [] }
        let read = try? decodeIfPresent([Lenient<T>].self, forKey: key), items = (read ?? []).compactMap(\.value)
        if read?.count != items.count { lost = true }
        return items
    }
}

/// 一个重点标记：在哪段对话、什么时刻，和标记那句前后的原话（转写，不经大模型）
public struct DiaryMark: Codable, Sendable, Hashable {
    public var ref: ConversationRef
    /// 秒，相对录音开头
    public var at: Double
    /// 墙上时间（录音开始时刻 + at）
    public var wall: Date
    /// 墙上时间只是近似（录音中途暂停过）
    public var wallApprox: Bool
    /// 标记那句和前后各一句
    public var quote: [String]

    public init(ref: ConversationRef, at: Double, wall: Date, wallApprox: Bool = false, quote: [String] = []) {
        self.ref = ref
        self.at = at
        self.wall = wall
        self.wallApprox = wallApprox
        self.quote = quote
    }

    enum Keys: String, CodingKey { case ref, at, wall, wallApprox, quote }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        ref = try c.decode(ConversationRef.self, forKey: .ref)
        at = (try? c.decodeIfPresent(Double.self, forKey: .at)) ?? 0
        wall = ISODate.decode(c, .wall) ?? .distantPast
        wallApprox = (try? c.decodeIfPresent(Bool.self, forKey: .wallApprox)) ?? false
        quote = ((try? c.decodeIfPresent([Lenient<String>].self, forKey: .quote)) ?? []).compactMap(\.value)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        try c.encode(ref, forKey: .ref)
        try c.encode(at, forKey: .at)
        try c.encode(ISODate.string(wall), forKey: .wall)
        try c.encode(wallApprox, forKey: .wallApprox)
        try c.encode(quote, forKey: .quote)
    }

    /// 一条录音里这些段的标记，按时刻排。`spans` 和 `texts` 是这条录音的转写（每句的起止、文字），
    /// 用来找标记落在哪句、摘前后各一句；段不是照这份转写切的（`Conversation.isCut`）只有时刻。
    /// `wording`：同样这些句子的另一种写法，摘这个（比如词表改之前的）
    public static func collect(recording: UInt32, recordingStart: Date, conversations: [Conversation],
                               spans: [(start: Double, end: Double)], texts: [String], wording: [String]? = nil) -> [DiaryMark] {
        let transcript = zip(spans, texts).map { ConversationFile.Line(start: $0.start, end: $0.end, text: $1) }
        return conversations.flatMap { c in
            let quotable = c.isCut(from: transcript)
            return c.marks.map { m in
                var quote: [String] = []
                if quotable, let i = MarkPlacement.line(for: m, spans: spans), c.lines.contains(i) {
                    quote = MarkPlacement.quote(wording ?? texts, line: i, within: c.lines, excluding: Set(c.voiceTyping))
                }
                return DiaryMark(ref: ConversationRef(recording: recording, uid: c.uid), at: m,
                                 wall: recordingStart.addingTimeInterval(m), wallApprox: c.wallApprox, quote: quote)
            }
        }.sorted { $0.wall < $1.wall }
    }
}

public struct DayStats: Codable, Sendable, Hashable {
    /// 合成日记用了几次大模型（不含段摘要）
    public var calls: Int
    public var seconds: Double
    /// 出处对不上、被丢掉的结论条数
    public var dropped: Int
    public init(calls: Int, seconds: Double, dropped: Int) {
        self.calls = calls
        self.seconds = seconds
        self.dropped = dropped
    }
}

// MARK: - 归天

public enum DayAssignment {
    /// 一条录音的各段分别归哪天：按段的开始时刻（墙上时间）。返回 yyyy-MM-dd → 各段的 uid
    public static func days(of conversations: [Conversation], boundary: DayBoundary) -> [String: [Int]] {
        var out: [String: [Int]] = [:]
        for c in conversations {
            out[DayFile.key(boundary.day(of: c.wallStart), calendar: boundary.calendar), default: []].append(c.uid)
        }
        return out
    }
}
