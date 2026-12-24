// SPDX-License-Identifier: Apache-2.0

import Foundation

/// 访问 OpenBean App 的录音库（`<数据目录>/Library`）。私密的内容也在里面：给 MCP 客户端看的经过 `AgentLibrary`。
///除了 agent 写摘要（saveSummary，见 SummaryWriter.swift）都只读。
///
/// App 可能正在写这些文件：它都是整份原子替换，但这里仍不假设文件完整——读不了、解析不了的
/// 当作「暂时不可用」，跳过并继续，从不抛到调用方之外。
/// 语音输入留下的片段（isDictation）不算录音，一律过滤掉。
public struct RecordingLibrary: Sendable {
    /// Library 文件夹（里面有 index.json 和每条录音的 <id>/ 文件夹）
    public let folder: URL

    public init(folder: URL) {
        self.folder = folder
    }

    public enum LibraryError: Error, Equatable, CustomStringConvertible {
        /// 没有 index.json：App 没装、没同步过，或路径不对
        case notFound(String)
        /// index.json 读不了或不是 JSON 数组（可能正被写）
        case unreadable(String)

        public var description: String {
            switch self {
            case let .notFound(p): return "No OpenBean recording library at \(p). Open OpenBean and sync a recording first, or check the path."
            case let .unreadable(p): return "The recording library index at \(p) could not be read right now. Try again in a moment."
            }
        }
    }

    /// 单个文件的读取结果
    public enum Load<T: Sendable>: Sendable {
        case ok(T)
        /// 文件不存在
        case missing
        /// 文件在但读不了或解析不了（可能正被写）
        case unreadable

        public var value: T? { if case let .ok(v) = self { return v } else { return nil } }
    }

    var indexURL: URL { folder.appendingPathComponent("index.json") }
    func file(_ id: UInt32, _ name: String) -> URL {
        folder.appendingPathComponent(String(id)).appendingPathComponent(name)
    }

    public var exists: Bool { FileManager.default.fileExists(atPath: indexURL.path) }

    // MARK: 索引

    /// 所有录音（不含语音输入片段），新的在前。index.json 里坏掉的项跳过，id 重复的取第一项。
    public func recordings() throws -> [LibraryRecording] {
        guard FileManager.default.fileExists(atPath: indexURL.path) else { throw LibraryError.notFound(folder.path) }
        guard let data = try? Data(contentsOf: indexURL), let items = Parse.json(data) as? [Any] else {
            throw LibraryError.unreadable(indexURL.path)
        }
        var seen = Set<UInt32>()
        return items.compactMap(Parse.recording)
            .filter { !$0.isDictation && seen.insert($0.id).inserted }
            .sorted { $0.start != $1.start ? $0.start > $1.start : $0.id > $1.id }
    }

    public func recording(_ id: UInt32) throws -> LibraryRecording? {
        try recordings().first { $0.id == id }
    }

    /// 开始时间落在 range 里的录音（左闭右开），新的在前
    public func recordings(in range: DateInterval?) throws -> [LibraryRecording] {
        let all = try recordings()
        guard let range else { return all }
        return all.filter { $0.start >= range.start && $0.start < range.end }
    }

    // MARK: 每条录音的文件

    private func load<T>(_ url: URL, _ parse: (Any) -> T?) -> Load<T> {
        guard FileManager.default.fileExists(atPath: url.path) else { return .missing }
        guard let data = try? Data(contentsOf: url), let json = Parse.json(data), let v = parse(json) else { return .unreadable }
        return .ok(v)
    }

    /// 转写的句子，按开始时间排序；坏掉的句子跳过
    public func transcript(_ id: UInt32) -> Load<[LibrarySegment]> {
        load(file(id, "transcript.json")) { json in
            (json as? [Any]).map { $0.compactMap(Parse.segment).sorted { $0.start < $1.start } }
        }
    }

    public func summary(_ id: UInt32) -> Load<LibrarySummary> {
        load(file(id, "summary.json"), Parse.summary)
    }

    /// 重点标记（秒，相对录音开头）。没有 marks.json（加这个功能之前下载的）或读不了时为 nil
    public func marks(_ id: UInt32) -> [Double]? {
        RecordingMarks.read(file(id, RecordingMarks.fileName))?.marks
    }

    /// 知识库里那份 Markdown 笔记的路径（note.json 记的；文件本身可能已被用户移走）
    public func notePath(_ id: UInt32) -> String? {
        load(file(id, "note.json")) { json -> String? in
            guard let p = (json as? [String: Any])?["path"] as? String, !p.isEmpty else { return nil }
            return p
        }.value
    }

    /// 某天（yyyy-MM-dd）的日文件 days/<日期>/day.json；没有或读不了返回 nil
    public func day(_ key: String) -> DayFile? {
        DayFile.read(DayFile.url(library: folder, date: key))
    }

    /// 有没有转写：以文件为准（index 里的 transcribed 可能和文件不同步）
    public func hasTranscript(_ id: UInt32) -> Bool {
        FileManager.default.fileExists(atPath: file(id, "transcript.json").path)
    }

    public func hasSummary(_ id: UInt32) -> Bool {
        summary(id).value != nil
    }
}

/// 子串匹配和前后文片段
public enum TextMatch {
    static let options: String.CompareOptions = [.caseInsensitive, .widthInsensitive]

    public static func contains(_ text: String, _ query: String) -> Bool {
        text.range(of: query, options: options) != nil
    }

    /// 命中处前后各约 radius 个字；before / after 是相邻的句子，各取靠近命中的一段
    public static func snippet(_ text: String, _ query: String, before: String = "", after: String = "", radius: Int = 60) -> String {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let r = t.range(of: query, options: options) else { return String(t.prefix(radius * 2)) }
        let headRoom = t.distance(from: t.startIndex, to: r.lowerBound)
        let tailRoom = t.distance(from: r.upperBound, to: t.endIndex)
        let lo = t.index(r.lowerBound, offsetBy: -min(radius, headRoom))
        let hi = t.index(r.upperBound, offsetBy: min(radius, tailRoom))
        var s = String(t[lo..<hi])
        if lo > t.startIndex { s = "…" + s } else {
            // 命中靠近句首：补上一句的结尾
            let b = before.trimmingCharacters(in: .whitespacesAndNewlines)
            let room = radius - headRoom
            if !b.isEmpty, room > 10 { s = (b.count > room ? "…" + String(b.suffix(room)) : b) + " " + s }
        }
        if hi < t.endIndex { s += "…" } else {
            let a = after.trimmingCharacters(in: .whitespacesAndNewlines)
            let room = radius - tailRoom
            if !a.isEmpty, room > 10 { s += " " + (a.count > room ? String(a.prefix(room)) + "…" : a) }
        }
        return s
    }
}
