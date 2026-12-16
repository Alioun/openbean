// SPDX-License-Identifier: Apache-2.0

@testable import OpenBeanLibrary
import XCTest

final class VoiceTypingTests: XCTestCase {
    /// 录音 id 1794629301 = 开始时刻（Unix 秒）
    let start = Date(timeIntervalSince1970: 1_794_629_301)

    func at(_ s: Double) -> Date { start.addingTimeInterval(s) }

    func testStoreRoundTripAndAppendSorts() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = VoiceTypingLog.url(library: dir)
        XCTAssertEqual(VoiceTypingLog.read(url).intervals, [])
        try VoiceTypingLog.append(.init(start: at(100), end: at(110)), to: url)
        try VoiceTypingLog.append(.init(start: at(20), end: at(30)), to: url)
        let l = VoiceTypingLog.read(url)
        XCTAssertEqual(l.intervals.map(\.start), [at(20), at(100)])
        XCTAssertEqual(l.version, VoiceTypingLog.currentVersion)
    }

    func testReadIsLenient() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = VoiceTypingLog.url(library: dir)
        try Data(#"{"intervals":[{"start":"2026-11-13T10:00:00Z","end":"2026-11-13T10:00:05Z"},{"start":"junk"},{}],"extra":1}"#.utf8).write(to: url)
        XCTAssertEqual(VoiceTypingLog.read(url).intervals.count, 1)
        try Data("not json".utf8).write(to: url)
        XCTAssertEqual(VoiceTypingLog.read(url).intervals, [])
    }

    func testEndBeforeStartIsClamped() {
        XCTAssertEqual(VoiceTypingLog.Interval(start: at(10), end: at(5)).end, at(10))
    }

    func testDictationWindowsIncludeClockDriftAndMergeOverlaps() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertEqual(VoiceTypingLog.readForCloud(url)?.intervals, [])
        for (a, b) in [(-20, -5), (150, 151), (-1, 1), (152, 155)] {
            try VoiceTypingLog.append(.init(start: at(Double(a)), end: at(Double(b))), to: url)
        }
        let log = try XCTUnwrap(VoiceTypingLog.readForCloud(url))
        let windows = log.dictationWindows(recordingStart: start, recordingEnd: at(180), duration: 180, syncedAt: nil)
        XCTAssertEqual(windows, [0..<3, 148..<157])
        let spans: [(Double, Double)] = [(0, 3), (3, 90), (90, 148), (148, 157), (157, 170)]
        XCTAssertEqual(VoiceTypingLog.excludedCloudLines(spans, windows: windows), [0, 3])
        XCTAssertEqual(VoiceTypingLog.excludedCloudLines([(148, 148), (157, 157)], windows: windows), [0])
    }

    func testPausedRecordingExcludesEveryPossibleDictationPosition() {
        let log = VoiceTypingLog(intervals: [.init(start: at(20), end: at(24))])
        let windows = log.dictationWindows(recordingStart: start, recordingEnd: at(40), duration: 30, syncedAt: at(80))
        XCTAssertEqual(windows, [8..<26])
        let clips: [(Double, Double)] = [(0, 8), (8, 18), (18, 26), (26, 30)]
        XCTAssertEqual(VoiceTypingLog.excludedCloudLines(clips, windows: windows), [1, 2])
        XCTAssertEqual(VoiceTypingLog.excludedCloudLines([(0, 18), (18, 30)], windows: windows), [0, 1])
        XCTAssertEqual(VoiceTypingLog.excludedCloudLines([(10, 14), (20, 24), (28, 29)], windows: windows), [0, 1])
        XCTAssertEqual(log.dictationWindows(recordingStart: start, recordingEnd: nil, duration: 30, syncedAt: at(42)), [6..<26])
        XCTAssertEqual(log.dictationWindows(recordingStart: start, recordingEnd: nil, duration: 30, syncedAt: nil), [0..<26])
    }

    func testCorruptLogCannotAuthorizeCloudSummaryInput() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        for data in ["", "{}", #"{"version":1,"intervals":[{}]}"#, #"{"version":2,"intervals":[]}"#,
                     #"{"version":1,"intervals":[{"start":"2026-01-02T00:00:00Z","end":"2026-01-01T00:00:00Z"}]}"#] {
            try Data(data.utf8).write(to: url)
            XCTAssertNil(VoiceTypingLog.readForCloud(url))
        }
    }

    func testLinesInsideIntervalAreSkipped() {
        let log = VoiceTypingLog(intervals: [.init(start: at(60), end: at(70))])
        let spans: [(start: Double, end: Double)] = [
            (10, 14),     // 0 早得多
            (55, 57.5),   // 1 放宽 1.5 秒后只碰到边：重叠不到一半
            (59, 62),     // 2 跨进开始：大半在里面
            (63, 68),     // 3 完全在里面
            (69, 72),     // 4 跨出结束（加上放宽）：大半在里面
            (71, 76),     // 5 只有一小截在放宽范围里
            (65, 65),     // 6 零长度、在里面
            (90, 95),     // 7 之后
        ]
        XCTAssertEqual(log.voiceTypingLines(spans, recordingStart: start), [2, 3, 4, 6])
    }

    func testOnlyHeartRecordingsAreFiltered() {
        let log = VoiceTypingLog(intervals: [.init(start: at(0), end: at(100))])
        let spans: [(start: Double, end: Double)] = [(10, 20)]
        XCTAssertEqual(log.voiceTypingLines(source: .heart, spans: spans, recordingStart: start), [0])
        XCTAssertEqual(log.voiceTypingLines(source: .normal, spans: spans, recordingStart: start), [])
    }

    func testShortDictationExcludesTheEntireGroupAndNeverAppearsInDiaryQuotes() {
        let log = VoiceTypingLog(intervals: [.init(start: at(17), end: at(22))])
        let groups = [L(start: 0, end: 5, text: "Before"), L(start: 5, end: 35, text: "Includes dictation"),
                      L(start: 35, end: 40, text: "After")]
        let spans = groups.map { (start: $0.start, end: $0.end) }
        XCTAssertEqual(log.voiceTypingLines(spans, recordingStart: start), [])
        let windows = log.dictationWindows(recordingStart: start, recordingEnd: at(40), duration: 40, syncedAt: nil)
        let skip = VoiceTypingLog.excludedCloudLines(spans, windows: windows)
        XCTAssertEqual(skip, [1])
        let file = ConversationFile.build(groups, recordingStart: start, wallApprox: false,
                                          marks: [2, 18, 38], voiceTyping: skip)
        XCTAssertEqual(file.segments.flatMap(\.spokenLines), [0, 2])
        let marks = DiaryMark.collect(recording: 1, recordingStart: start, conversations: file.segments,
                                      spans: spans, texts: groups.map(\.text))
        XCTAssertEqual(marks.map(\.quote), [["Before"], [], ["After"]])
    }

    func testEmptyLogSkipsNothing() {
        XCTAssertEqual(VoiceTypingLog().voiceTypingLines([(0, 1)], recordingStart: start), [])
    }

    // MARK: 切段

    typealias L = ConversationFile.Line

    /// 两场谈话（中间停了 10 分钟），第一场里插了一段语音输入
    var lines: [L] {
        [L(start: 0, end: 5, text: "a"), L(start: 6, end: 10, text: "b"),
         L(start: 11, end: 14, text: "dictated 1"), L(start: 15, end: 18, text: "dictated 2"),
         L(start: 19, end: 22, text: "c"),
         L(start: 700, end: 705, text: "d"), L(start: 706, end: 710, text: "e")]
    }

    func testNoVoiceTypingIsUnchanged() {
        let a = ConversationFile.build(lines, recordingStart: start, wallApprox: false)
        let b = ConversationFile.build(lines, recordingStart: start, wallApprox: false, voiceTyping: [])
        XCTAssertEqual(a, b)
        XCTAssertEqual(a.voiceTyping, [])
        XCTAssertTrue(a.segments.allSatisfy { $0.voiceTyping.isEmpty })
    }

    func testVoiceTypingLinesAreLeftOutOfSegments() {
        let plain = ConversationFile.build(lines, recordingStart: start, wallApprox: false)
        let f = ConversationFile.build(lines, recordingStart: start, wallApprox: false, voiceTyping: [2, 3])
        XCTAssertEqual(f.voiceTyping, [2, 3])
        XCTAssertEqual(f.segments.count, 2)
        // 段仍然首尾相接、盖住整份转写（详情页靠这个分节）
        XCTAssertEqual(f.segments.first?.from, 0)
        XCTAssertEqual(f.segments.last?.to, lines.count)
        XCTAssertEqual(f.segments[0].to, f.segments[1].from)
        XCTAssertEqual(f.segments[0].voiceTyping, [2, 3])
        XCTAssertEqual(f.segments[0].spokenLines, [0, 1, 4])
        XCTAssertEqual(f.segments[1].spokenLines, [5, 6])
        // 段的指纹只看说的话：变了，段摘要会重写
        XCTAssertNotEqual(f.segments[0].hash, plain.segments[0].hash)
        XCTAssertEqual(f.segments[0].hash, ConversationFile.fingerprint([lines[0], lines[1], lines[4]]))
        XCTAssertEqual(f.segments[1].hash, plain.segments[1].hash)
        // 文件仍对得上转写，但语音输入句子变了就算过时
        let h = ConversationFile.fingerprint(lines)
        XCTAssertTrue(f.isCurrent(transcriptHash: h, voiceTyping: [2, 3]))
        XCTAssertFalse(f.isCurrent(transcriptHash: h))
        XCTAssertFalse(plain.isCurrent(transcriptHash: h, voiceTyping: [2]))
    }

    func testVoiceTypingAtEdgesStillCoversTranscript() {
        // 开头和两场之间的句子是语音输入：开头的归第一段，中间的归前一段
        let f = ConversationFile.build(lines, recordingStart: start, wallApprox: false, voiceTyping: [0, 4])
        XCTAssertEqual(f.segments.map(\.from), [0, 5])
        XCTAssertEqual(f.segments.map(\.to), [5, 7])
        XCTAssertEqual(f.segments[0].voiceTyping, [0, 4])
        // 段的起止按说的话算
        XCTAssertEqual(f.segments[0].start, 6)
        XCTAssertEqual(f.segments[0].end, 18)
    }

    func testAllVoiceTypingGivesNoSegments() {
        let f = ConversationFile.build(lines, recordingStart: start, wallApprox: false, voiceTyping: Set(0..<7))
        XCTAssertEqual(f.segments, [])
    }

    func testVoiceTypingRoundTripsAndIsOmittedWhenEmpty() throws {
        let f = ConversationFile.build(lines, recordingStart: start, wallApprox: false, voiceTyping: [2, 3])
        let d = try f.encoded()
        XCTAssertEqual(try JSONDecoder().decode(ConversationFile.self, from: d), f)
        let plain = try ConversationFile.build(lines, recordingStart: start, wallApprox: false).encoded()
        XCTAssertFalse(String(decoding: plain, as: UTF8.self).contains("voiceTyping"))
    }
}
