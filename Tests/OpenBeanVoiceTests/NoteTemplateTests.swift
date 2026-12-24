// SPDX-License-Identifier: Apache-2.0

import OpenBeanLibrary
@testable import OpenBeanVoice
import XCTest

final class NoteTemplateTests: XCTestCase {
    private let tz = TimeZone(identifier: "Asia/Shanghai")!
    private var start: Date { Date(timeIntervalSince1970: 1_794_467_493) } // 2026-11-12 15:11:33 +08:00

    private func values(_ summary: RecordingSummary?) -> NoteTemplate.Values {
        NoteTemplate.Values(title: "周会 \"Q4\"", start: start, duration: 93.6, recordingID: 1_794_467_493, summary: summary,
                            lines: [TimedLine(start: 0, text: "大家好。"), TimedLine(start: 65.4, text: "下周五发布。")], timeZone: tz)
    }

    func testDefaultTemplateWithActionItems() {
        let s = RecordingSummary(title: "周会", summary: "讨论发布。", keyPoints: ["周五发布", "预算不变"], actionItems: ["小王写文档"])
        let md = NoteTemplate.render(NoteTemplate.defaultTemplate, values(s))
        XCTAssertEqual(md, """
        ---
        title: "周会 \\"Q4\\""
        created_at: 2026-11-12T15:11:33+08:00
        duration: "01:34"
        source: openbean
        recording_id: 1794467493
        tags: [recording]
        ---

        ## Summary

        讨论发布。

        ## Key points

        - 周五发布
        - 预算不变

        ## Action items

        - [ ] 小王写文档

        [Open in OpenBean](openbean://open/1794467493)

        ## Transcript

        [00:00] 大家好。

        [01:05] 下周五发布。

        """)
    }

    func testDefaultTemplateWithoutActionItemsOrSummary() {
        let s = RecordingSummary(title: "周会", summary: "讨论发布。", keyPoints: ["周五发布"])
        let md = NoteTemplate.render(NoteTemplate.defaultTemplate, values(s))
        XCTAssertFalse(md.contains("Action items"))
        XCTAssertTrue(md.contains("- 周五发布\n\n[Open in OpenBean]"))

        let bare = NoteTemplate.render(NoteTemplate.defaultTemplate, values(nil))
        XCTAssertFalse(bare.contains("## Summary"))
        XCTAssertFalse(bare.contains("## Key points"))
        XCTAssertTrue(bare.contains("tags: [recording]\n---\n\n[Open in OpenBean](openbean://open/1794467493)\n\n## Transcript"))
    }

    func testCustomTemplatePlaceholders() {
        let tpl = NoteTemplate.help + "# {{title}} ({{date}} {{time}})\n{{ duration }} {{unknown}} {{#action_items}}TODO{{/action_items}}{{#summary}}S={{summary}}{{/summary}}"
        let md = NoteTemplate.render(tpl, values(RecordingSummary(title: "x", summary: "Hi {{title}}")))
        // 说明注释去掉；未知占位符保留；值里的 {{title}} 不再替换
        XCTAssertEqual(md, "# 周会 \"Q4\" (2026-11-12 15:11)\n01:34 {{unknown}} S=Hi {{title}}")
    }

    /// 旧笔记的写法不变：开头的注释一律去掉，不管里面写了什么
    func testFirstCommentIsHelp() {
        for start in ["<!-- openbean note template. Optional: {{transcript}} -->", "<!-- openbean:summary -->"] {
            XCTAssertEqual(NoteTemplate.render(start + "\n# {{title}}", values(nil)), "# 周会 \"Q4\"")
        }
    }

    func testSanitize() {
        XCTAssertEqual(NoteTemplate.sanitize("a/b:c*d?\"e\"<f>|g"), "a-b-c-d-e-f-g")
        XCTAssertEqual(NoteTemplate.sanitize("  [[链接]] #标签 ^块  "), "链接- -标签 -块")
        XCTAssertEqual(NoteTemplate.sanitize("line\nbreak\ttab"), "line break tab")
        XCTAssertEqual(NoteTemplate.sanitize("..hidden."), "hidden")
        XCTAssertEqual(NoteTemplate.sanitize("///"), "Recording")
        XCTAssertEqual(NoteTemplate.sanitize(String(repeating: "长", count: 200)).count, 80)
    }

    func testFileNameCollisions() {
        var taken: Set<String> = []
        func name() -> String { NoteTemplate.fileName(title: "周会/复盘", start: start, timeZone: tz) { taken.contains($0) } }
        XCTAssertEqual(name(), "2026-11-12-周会-复盘.md")
        taken.insert("2026-11-12-周会-复盘.md")
        XCTAssertEqual(name(), "2026-11-12-周会-复盘-1511.md")
        taken.insert("2026-11-12-周会-复盘-1511.md")
        XCTAssertEqual(name(), "2026-11-12-周会-复盘-1511-2.md")
    }

    func testFileNameWithoutTitleUsesTime() {
        var taken: Set<String> = []
        func name(_ t: String?) -> String { NoteTemplate.fileName(title: t, start: start, timeZone: tz) { taken.contains($0) } }
        XCTAssertEqual(name(nil), "2026-11-12-1511.md")
        XCTAssertEqual(name("  "), "2026-11-12-1511.md")
        taken.insert("2026-11-12-1511.md")
        XCTAssertEqual(name(nil), "2026-11-12-1511-2.md")
    }

    func testSegmentsWithOneSectionIsTheTranscript() {
        var v = values(nil)
        let plain = NoteTemplate.render("{{transcript}}", v)
        XCTAssertEqual(NoteTemplate.render("{{segments}}", v), plain)
        v.sections = [NoteTemplate.Section(lines: 0..<2, start: start, end: start.addingTimeInterval(70))]
        XCTAssertEqual(NoteTemplate.render("{{segments}}", v), plain)
    }

    func testSegmentsWithSeveralSectionsGetHeadings() {
        var v = values(nil)
        v.sections = [NoteTemplate.Section(lines: 0..<1, start: start, end: start.addingTimeInterval(3)),
                      NoteTemplate.Section(lines: 1..<2, start: start.addingTimeInterval(65.4), end: start.addingTimeInterval(1800),
                                           approximate: true, title: "发布 #计划")]
        XCTAssertEqual(NoteTemplate.render("{{segments}}", v), """
        ### 15:11–15:11

        [00:00] 大家好。

        ### ~15:12–15:41 发布 -计划

        [01:05] 下周五发布。
        """)
        // 默认模板用的就是它
        XCTAssertTrue(NoteTemplate.render(NoteTemplate.defaultTemplate, v).contains("### 15:11–15:11"))
    }

    func testSegmentsIgnoresRangesOutsideTheTranscript() {
        var v = values(nil)
        v.sections = [NoteTemplate.Section(lines: 0..<1, start: start, end: start),
                      NoteTemplate.Section(lines: 5..<9, start: start, end: start)]
        XCTAssertEqual(NoteTemplate.render("{{segments}}", v), NoteTemplate.render("{{transcript}}", v))
    }

    // MARK: 不写进笔记的句子（语音输入）

    /// 五句，三段：0..<2、2..<3、3..<5
    private func dictationValues(excluded: Set<Int>, marks: [Int: [Double]] = [:]) -> NoteTemplate.Values {
        let texts = ["大家好。", "帮我回邮件。", "删掉这一行。", "下周五发布。", "散会。"]
        func section(_ r: Range<Int>, _ title: String) -> NoteTemplate.Section {
            NoteTemplate.Section(lines: r, start: start.addingTimeInterval(Double(r.lowerBound) * 600),
                                 end: start.addingTimeInterval(Double(r.upperBound) * 600), title: title)
        }
        return NoteTemplate.Values(title: "t", start: start, duration: 3000, recordingID: 1, summary: nil,
                                   lines: texts.enumerated().map { TimedLine(start: Double($0.offset) * 600, text: $0.element) },
                                   timeZone: tz, sections: [section(0..<2, "开场"), section(2..<3, "口述"), section(3..<5, "发布")],
                                   marks: marks, excluded: excluded)
    }

    func testExcludedLinesLeaveTranscriptAndSectionsWithMarksInPlace() {
        // 标记在被去掉的句子上（1）和它后面的句子上（3）
        let v = dictationValues(excluded: [1, 2], marks: [1: [601], 3: [1801]])
        XCTAssertEqual(NoteTemplate.render("{{transcript}}", v), """
        [00:00] 大家好。

        [30:00] ⚑ [30:01] 下周五发布。

        [40:00] 散会。
        """)
        // 只有语音输入的那段连标题也没有
        XCTAssertEqual(NoteTemplate.render("{{segments}}", v), """
        ### 15:11–15:31 开场

        [00:00] 大家好。

        ### 15:41–16:01 发布

        [30:00] ⚑ [30:01] 下周五发布。

        [40:00] 散会。
        """)
    }

    func testSectionWithOnlyExcludedAndEmptyLinesGetsNoHeading() {
        var v = dictationValues(excluded: [0])
        v.lines[1].text = ""
        XCTAssertFalse(NoteTemplate.render("{{segments}}", v).contains("开场"))
        // 没有去掉句子的段和以前一样：整段是语气词时标题还在
        v.excluded = []
        v.lines[0].text = ""
        XCTAssertTrue(NoteTemplate.render("{{segments}}", v).contains("开场"))
    }

    func testOneSectionLeftAfterExclusionIsThePlainTranscript() {
        let v = dictationValues(excluded: [0, 1, 2])
        XCTAssertEqual(NoteTemplate.render("{{segments}}", v), "[30:00] 下周五发布。\n\n[40:00] 散会。")
        XCTAssertEqual(NoteTemplate.render("{{segments}}", dictationValues(excluded: [0, 1, 2, 3, 4])), "")
    }

    func testLoggedDictationStaysOutOnDeviceAndCloudTranscripts() {
        let log = VoiceTypingLog(intervals: [.init(start: start.addingTimeInterval(601), end: start.addingTimeInterval(604))])
        let spans = (0..<5).map { (start: Double($0) * 600, end: Double($0) * 600 + 5) }
        let device = log.voiceTypingLines(source: .heart, spans: spans, recordingStart: start)
        let cloud = VoiceTypingLog.excludedCloudLines(spans, windows: log.dictationWindows(
            recordingStart: start, recordingEnd: start.addingTimeInterval(3000), duration: 3000, syncedAt: nil))
        for excluded in [device, cloud] {
            let md = NoteTemplate.render(NoteTemplate.defaultTemplate, dictationValues(excluded: excluded))
            XCTAssertFalse(md.contains("帮我回邮件。"))
            for kept in ["大家好。", "删掉这一行。", "下周五发布。", "散会。"] { XCTAssertTrue(md.contains(kept)) }
        }
    }
}
