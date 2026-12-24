// SPDX-License-Identifier: Apache-2.0

import Foundation

/// 录音库唯一的写操作：agent（经 MCP）替一条录音写 summary.json。
/// 格式和 App 的 StoredSummary（App/Shared/Notes.swift）一模一样，App 读进来就当自己写的摘要用；
/// 标题、笔记由 App 从 AgentInbox 接手后按自动摘要的规则处理。
extension RecordingLibrary {
    public enum SummaryWriteError: Error, Equatable, CustomStringConvertible {
        case unknownRecording(UInt32)
        case noTranscript(UInt32)
        /// 已经有摘要，又没说 replace
        case exists(UInt32)
        /// 标题或摘要是空的
        case empty(String)
        case writeFailed(String)

        public var description: String {
            switch self {
            case let .unknownRecording(id): return "No recording with id \(id). Use list_recordings to find ids."
            case let .noTranscript(id): return "Recording \(id) has no transcript yet, so there is nothing to summarize."
            case let .exists(id): return "Recording \(id) already has a summary. Pass replace: true to overwrite it."
            case let .empty(field): return "\(field) must not be empty."
            case let .writeFailed(why): return "Could not write the summary: \(why)"
            }
        }
    }

    /// summary.json 的形状：和 App 的 StoredSummary 一致（Date 用 JSONEncoder 默认格式，2001-01-01 起的秒数）
    struct SummaryFile: Codable {
        struct Body: Codable {
            var title: String
            var summary: String
            var keyPoints: [String]
            var actionItems: [String]
        }
        var summary: Body
        var createdAt: Date
        var model: String
        var appliedTitle: String?
        var leftOut: [ClosedRange<Double>]?
        var mayLack: [ClosedRange<Double>]?
    }

    /// 写一条录音的摘要（原子替换）。录音不存在、没有转写、已有摘要且没说 replace 时拒绝。
    /// leftOut：写的人没看到的私密段的时间。mayLack：它可能没看到的时间（`LibrarySummary.mayLack`）。
    /// 新写的 appliedTitle 为空；替换时沿用旧文件的 appliedTitle，App 才认得出现在的标题是上次摘要给的、可以换掉
    @discardableResult
    public func saveSummary(_ id: UInt32, title: String, summary: String, keyPoints: [String], actionItems: [String],
                            model: String, replace: Bool, leftOut: [ClosedRange<Double>]? = nil,
                            mayLack: [ClosedRange<Double>]? = nil, now: Date = Date()) throws -> LibrarySummary {
        func clean(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines) }
        func cleanList(_ xs: [String]) -> [String] { xs.map(clean).filter { !$0.isEmpty } }
        let title = clean(title), text = clean(summary)
        guard !title.isEmpty else { throw SummaryWriteError.empty("title") }
        guard !text.isEmpty else { throw SummaryWriteError.empty("summary") }
        guard try recording(id) != nil else { throw SummaryWriteError.unknownRecording(id) }
        guard let segs = transcript(id).value, !segs.isEmpty else { throw SummaryWriteError.noTranscript(id) }

        let url = file(id, "summary.json")
        var appliedTitle: String?
        if FileManager.default.fileExists(atPath: url.path) {
            guard replace else { throw SummaryWriteError.exists(id) }
            appliedTitle = (try? Data(contentsOf: url)).flatMap(Parse.json).flatMap { ($0 as? [String: Any])?["appliedTitle"] as? String }
        }
        let body = SummaryFile.Body(title: title, summary: text, keyPoints: cleanList(keyPoints), actionItems: cleanList(actionItems))
        let model = clean(model).isEmpty ? "agent" : clean(model)
        let f = SummaryFile(summary: body, createdAt: now, model: model, appliedTitle: appliedTitle, leftOut: leftOut, mayLack: mayLack)
        do {
            try JSONEncoder().encode(f).write(to: url, options: .atomic)
        } catch {
            throw SummaryWriteError.writeFailed(error.localizedDescription)
        }
        return LibrarySummary(title: title, summary: text, keyPoints: body.keyPoints, actionItems: body.actionItems,
                              model: model, createdAt: now, appliedTitle: appliedTitle, leftOut: leftOut, mayLack: mayLack)
    }
}
