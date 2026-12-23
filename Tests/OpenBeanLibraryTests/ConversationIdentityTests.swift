// SPDX-License-Identifier: Apache-2.0

import XCTest
@testable import OpenBeanLibrary

final class ConversationIdentityTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_797_586_500)
    private let title = ConversationEdits(title: Stamped("Tax return", at: Date(timeIntervalSince1970: 1_797_600_000), by: "mac"))

    /// Each talk is a run of 8-second sentences. More than five minutes of silence between two talks cuts them apart.
    private func talk(_ start: Double, _ count: Int, _ word: String = "tax") -> [ConversationFile.Line] {
        (0..<count).map { .init(start: start + Double($0) * 10, end: start + Double($0) * 10 + 8, text: "\(word) \($0)") }
    }

    private func build(_ lines: [ConversationFile.Line], previous: ConversationFile? = nil,
                       params: Segmenter.Params = .standard) -> ConversationFile {
        ConversationFile.build(lines, recordingStart: t0, wallApprox: false, params: params, previous: previous)
    }

    private func edited(_ lines: [ConversationFile.Line], at i: Int) -> ConversationFile {
        var f = build(lines)
        f.segments[i].summary = ConversationSummary(title: "Old title")
        f.segments[i].edits = title
        return f
    }

    func testFileWithoutUIDsReadsUIDFromIndex() throws {
        let json = #"{"version":1,"segments":[{"index":0,"from":0,"to":2},{"index":1,"from":2,"to":4}]}"#
        let f = try JSONDecoder().decode(ConversationFile.self, from: Data(json.utf8))
        XCTAssertEqual(f.segments.map(\.uid), [0, 1])
        XCTAssertEqual(f.nextUID, 2)
    }

    func testWordListFixKeepsUIDAndEditsButNotTheSummary() {
        let old = edited(talk(0, 6) + talk(1000, 6), at: 1)
        var lines = talk(0, 6) + talk(1000, 6)
        lines[8].text = "Priya"
        let new = build(lines, previous: old)
        XCTAssertEqual(new.segments.map(\.uid), [0, 1])
        XCTAssertEqual(new.segments[1].edits, title)
        XCTAssertNil(new.segments[1].summary)
    }

    /// Another speech model hears the first talk as noise and times the second one a little differently.
    func testNewTranscriptionKeepsUIDOfTheConversationAtTheSameTime() {
        let old = edited(talk(0, 6) + talk(1000, 6), at: 1)
        let new = build(talk(1003, 5, "steuer"), previous: old)
        XCTAssertEqual(new.segments.map(\.index), [0])
        XCTAssertEqual(new.segments.map(\.uid), [1])
        XCTAssertEqual(new.segments[0].edits, title)
    }

    func testMergeKeepsTheLongerConversationAndSplitNeverReusesANumber() {
        let lines = talk(0, 4) + talk(400, 12)
        let split = Segmenter.Params(hardGap: 300)
        let merged = Segmenter.Params(hardGap: 600)
        let two = edited(lines, at: 1)
        XCTAssertEqual(two.segments.map(\.uid), [0, 1])

        let one = build(lines, previous: two, params: merged)
        XCTAssertEqual(one.segments.map(\.uid), [1])
        XCTAssertEqual(one.segments[0].edits, title)

        let again = build(lines, previous: one, params: split)
        XCTAssertEqual(again.segments.map(\.uid), [2, 1])
        XCTAssertNil(again.segments[0].edits)
        XCTAssertEqual(again.segments[1].edits, title)
    }

    func testNumberStaysUsedAfterItsConversationIsGone() throws {
        let gone = build(talk(0, 6), previous: build(talk(0, 6) + talk(1000, 6)))
        let stored = try JSONDecoder().decode(ConversationFile.self, from: gone.encoded())
        XCTAssertEqual(build(talk(0, 6) + talk(1000, 6), previous: stored).segments.map(\.uid), [0, 2])
    }

    func testEditsAndUIDSurviveTheFile() throws {
        let f = edited(talk(0, 6) + talk(1000, 6), at: 1)
        XCTAssertEqual(try JSONDecoder().decode(ConversationFile.self, from: f.encoded()), f)
    }

    // MARK: Matching

    func testMatchNeedsMoreThanHalfOfTheShorterOne() {
        XCTAssertEqual(ConversationMatching.match([50...150], to: [0...100]), [:])
        XCTAssertEqual(ConversationMatching.match([49...149], to: [0...100]), [0: 0])
        XCTAssertEqual(ConversationMatching.match([0...1000], to: [990...1009]), [0: 0])
    }

    func testEachOldConversationIsPassedOnOnceToItsBestMatch() {
        XCTAssertEqual(ConversationMatching.match([0...40, 40...100], to: [0...100]), [1: 0])
        XCTAssertEqual(ConversationMatching.match([0...100], to: [0...40, 40...100]), [0: 1])
        XCTAssertEqual(ConversationMatching.match([0...50, 50...100], to: [0...100]), [0: 0], "a tie goes to the earlier one")
    }

    func testOneMomentLongConversationMatchesItself() {
        XCTAssertEqual(ConversationMatching.match([5...5], to: [5...5]), [0: 0])
    }
}
