// SPDX-License-Identifier: Apache-2.0

@testable import OpenBeanLibrary
import XCTest

/// App 的 StoredSummary（App/Shared/Notes.swift）和 RecordingSummary（OpenBeanVoice）的 Codable 形状，照抄一份。
/// 两边任一改了字段名或类型，下面的解码就会失败，而不是让 App 悄悄读不出 agent 写的摘要
private struct AppStoredSummary: Codable {
    struct RecordingSummary: Codable {
        var title: String
        var summary: String
        var keyPoints: [String]
        var actionItems: [String]
    }
    var summary: RecordingSummary
    var createdAt: Date
    var model: String
    var appliedTitle: String?
}

final class SummaryWriterTests: XCTestCase {
    private var fake: FakeLibrary!
    private var lib: RecordingLibrary { RecordingLibrary(folder: fake.folder) }
    private let t0 = Date(timeIntervalSince1970: 1_794_467_493)
    private let now = Date(timeIntervalSinceReferenceDate: 820_000_000)

    override func setUpWithError() throws {
        fake = try FakeLibrary()
        try fake.writeJSON("index.json", [FakeLibrary.entry(1, start: t0), FakeLibrary.entry(2, start: t0, transcribed: false),
                                          FakeLibrary.entry(3, start: t0, dictation: true)])
        try fake.writeJSON("transcript.json", [["start": 0.0, "end": 2.0, "text": "下周五发布。"]], id: 1)
        try fake.writeJSON("transcript.json", [["start": 0.0, "end": 2.0, "text": "语音输入"]], id: 3)
    }
    override func tearDown() { fake.remove() }

    private func save(_ id: UInt32, title: String = "发布计划", replace: Bool = false) throws -> LibrarySummary {
        try lib.saveSummary(id, title: title, summary: " 定在下周五。\n", keyPoints: ["下周五", "  "], actionItems: ["写文档"],
                            model: "agent: claude-code", replace: replace, now: now)
    }

    func testRoundTripsThroughTheReader() throws {
        let saved = try save(1)
        let read = try XCTUnwrap(lib.summary(1).value)
        XCTAssertEqual(read, saved)
        XCTAssertEqual(read, LibrarySummary(title: "发布计划", summary: "定在下周五。", keyPoints: ["下周五"], actionItems: ["写文档"],
                                            model: "agent: claude-code", createdAt: now))
        XCTAssertTrue(lib.hasSummary(1))
    }

    func testDecodesAsTheAppsStoredSummary() throws {
        try save(1)
        let data = try Data(contentsOf: fake.folder.appendingPathComponent("1/summary.json"))
        let s = try JSONDecoder().decode(AppStoredSummary.self, from: data)
        XCTAssertEqual(s.summary.title, "发布计划")
        XCTAssertEqual(s.summary.keyPoints, ["下周五"])
        XCTAssertEqual(s.createdAt, now)
        XCTAssertEqual(s.model, "agent: claude-code")
        XCTAssertNil(s.appliedTitle)
    }

    func testRefusesUnknownDictationAndUntranscribed() {
        XCTAssertThrowsError(try save(99)) { XCTAssertEqual($0 as? RecordingLibrary.SummaryWriteError, .unknownRecording(99)) }
        XCTAssertThrowsError(try save(3)) { XCTAssertEqual($0 as? RecordingLibrary.SummaryWriteError, .unknownRecording(3)) }
        XCTAssertThrowsError(try save(2)) { XCTAssertEqual($0 as? RecordingLibrary.SummaryWriteError, .noTranscript(2)) }
        XCTAssertThrowsError(try save(1, title: "  ")) { XCTAssertEqual($0 as? RecordingLibrary.SummaryWriteError, .empty("title")) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: fake.folder.appendingPathComponent("2/summary.json").path))
    }

    func testReplaceOnlyWhenAskedAndKeepsAppliedTitle() throws {
        try fake.writeJSON("summary.json", FakeLibrary.summary(title: "旧标题", summary: "旧摘要"), id: 1)
        XCTAssertThrowsError(try save(1)) { XCTAssertEqual($0 as? RecordingLibrary.SummaryWriteError, .exists(1)) }
        XCTAssertEqual(lib.summary(1).value?.title, "旧标题")

        try save(1, title: "新标题", replace: true)
        let data = try Data(contentsOf: fake.folder.appendingPathComponent("1/summary.json"))
        let s = try JSONDecoder().decode(AppStoredSummary.self, from: data)
        XCTAssertEqual(s.summary.title, "新标题")
        // 旧摘要填过的标题：App 据此判断现在的标题可以换成新的
        XCTAssertEqual(s.appliedTitle, "旧标题")
    }
}
