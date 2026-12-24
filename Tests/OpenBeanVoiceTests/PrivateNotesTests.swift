// SPDX-License-Identifier: Apache-2.0

import OpenBeanLibrary
@testable import OpenBeanVoice
import XCTest

/// Notes follow the Standard routing
final class PrivateNotesTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_797_000_000)
    private let utc = TimeZone(identifier: "UTC")!
    private let notice = NoteTemplate.PrivateNotice(transcript: "Kept back.", noSummary: "No summary.")
    private let lines: [ConversationFile.Line] = [(0, "The shop opens in May"), (1000, "The zebra clinic called"), (1012, "Tell nobody"),
                                                  (3000, "The tomatoes need water")].map { .init(start: $0.0, end: $0.0 + 10, text: $0.1) }

    private func file(private uids: Set<Int> = [1], summary: Bool = true) -> ConversationFile {
        var f = ConversationFile.build(lines, recordingStart: t0, wallApprox: false)
        XCTAssertEqual(f.segments.count, 3)
        for i in f.segments.indices {
            if uids.contains(f.segments[i].uid) { f.segments[i].label = AppliedLabel(.private, source: .manual, at: t0, by: "mac") }
            guard summary || f.segments[i].label == nil else { continue }
            f.segments[i].kind = "conversation"
            f.segments[i].summary = ConversationSummary(title: "Title \(i)", summary: "")
        }
        return f
    }

    private func note(_ f: ConversationFile?, _ lines: [ConversationFile.Line]? = nil, marks: [Int: [Double]] = [:],
                      template: String = "{{segments}}\n=====\n{{transcript}}") -> String {
        let lines = lines ?? self.lines
        let (sections, excluded) = NoteTemplate.sections(file: f, lines: lines, start: t0, end: t0 + 3010,
                                                             unsummarized: Set(f?.segments.filter { $0.kind == nil }.map(\.uid) ?? []), notice: notice)
        return NoteTemplate.render(template, NoteTemplate.Values(
            title: "t", start: t0, duration: 3010, recordingID: 1, summary: nil,
            lines: lines.map { TimedLine(start: $0.start, text: $0.text) }, timeZone: utc, sections: sections, marks: marks, excluded: excluded))
    }

    func testARecordingNoteLeavesOutThePrivateTranscriptAndSaysSo() {
        let md = note(file(), marks: [1: [1003]])
        XCTAssertFalse(md.contains("zebra"))
        XCTAssertFalse(md.contains("nobody"))
        XCTAssertFalse(md.contains("⚑"))
        XCTAssertEqual(md.components(separatedBy: "Kept back.").count, 3, "once with headings and once without")
        XCTAssertTrue(md.contains("Title 1\n\nKept back.\n\n###"), md)
        XCTAssertTrue(md.contains("The shop opens in May\n\nKept back.\n\n[50:00]"), md)
        XCTAssertFalse(md.contains("No summary."))
        XCTAssertTrue(note(file(summary: false)).contains("Kept back. No summary."))
    }

    func testANoteOfOnePrivateConversationSaysSoWithoutAHeading() {
        let one = Array(lines[1...2])
        var f = ConversationFile.build(one, recordingStart: t0, wallApprox: false)
        f.segments[0].label = AppliedLabel(.private, source: .manual, at: t0, by: "mac")
        XCTAssertEqual(note(f, one, template: "{{segments}}"), "Kept back. No summary.")
    }

    func testWithoutPrivateLabelsTheNoteIsWhole() {
        let md = note(file(private: []))
        for l in lines { XCTAssertEqual(md.components(separatedBy: l.text).count, 3) }
        XCTAssertFalse(md.contains("Kept back."))
        XCTAssertTrue(note(nil).contains("zebra"), "a recording that was never cut has no labels")
    }

    func testANoteWhoseLabelsDontFitHoldsNoTranscript() {
        var other = lines
        other[0].text = "Changed after the cut"
        XCTAssertEqual(note(file(), other, template: "{{segments}}"), "Kept back.")
    }

    /// The first sentence of the private conversation was dictated, so the public one before it holds it.
    func testADictatedLineAtAPrivateTimeHidesOnlyItself() {
        let f = ConversationFile.build(lines, recordingStart: t0, wallApprox: false, previous: file(), voiceTyping: [1])
        XCTAssertEqual(f.segments.map(\.lines), [0..<2, 2..<3, 3..<4])
        let md = note(f)
        XCTAssertFalse(md.contains("zebra"))
        XCTAssertFalse(md.contains("nobody"))
        for kept in [lines[0], lines[3]] { XCTAssertEqual(md.components(separatedBy: kept.text).count, 3, md) }
    }

    // MARK: The diary note

    private func diary(marked: [ConversationRef: ConversationLabel] = [:], share: Double? = nil, kind: String? = "conversation",
                       quote: String = "The zebra clinic called", from marks: ConversationRef? = nil) -> String {
        let a = ConversationRef(recording: 1, uid: 0), b = ConversationRef(recording: 1, uid: 1)
        func conversation(_ r: ConversationRef, _ title: String, _ kind: String?, _ share: Double?) -> DayConversation {
            DayConversation(ref: r, wallStart: t0 + Double(r.uid) * 1000, wallEnd: t0 + Double(r.uid) * 1000 + 60, kind: kind,
                            title: kind == nil ? nil : title, summary: kind == nil ? nil : "About \(title).", wearerShare: share)
        }
        let day = DayFile(date: "2026-12-11", timeZone: "UTC", dayStartHour: 4, signature: "x", status: .diary,
                          conversations: [conversation(a, "Shop", "conversation", 0.5), conversation(b, "Clinic", kind, share)],
                          diary: Diary(overview: "A day.", highlights: [DiaryItem(text: "The clinic called", refs: [b])],
                                       decisions: [DiaryItem(text: "Go on Monday", refs: [b])],
                                       todos: [DiaryItem(text: "Call the carpenter", refs: [a, b]), DiaryItem(text: "Book the day off", refs: [b])],
                                       people: [DiaryName(name: "Priya", refs: [a, b]), DiaryName(name: "Doctor", refs: [b])]),
                          model: "m", createdAt: t0,
                          marks: [DiaryMark(ref: marks ?? b, at: 1003, wall: t0 + 1003, quote: [quote])])
        return DiaryNote.render(.init(day: day, recordedSeconds: 60, recordings: [1], timeZone: utc, marked: marked) { "x\($0.uid)" })
    }

    func testTheDiaryNoteLeavesOutQuotesFromPrivateConversations() {
        let b = ConversationRef(recording: 1, uid: 1)
        XCTAssertTrue(diary().contains("> The zebra clinic called"))
        let md = diary(marked: [b: .private])
        XCTAssertFalse(md.contains("zebra"))
        XCTAssertTrue(md.contains("## Marked"), "the moment itself stays")
        for kept in ["The clinic called", "Go on Monday", "Book the day off", "Doctor", "About Clinic."] { XCTAssertTrue(md.contains(kept), kept) }
        XCTAssertFalse(md.contains("No summary was written."))
        XCTAssertTrue(diary(marked: [b: .private], kind: nil).contains("No summary was written."))
        XCTAssertFalse(diary(kind: nil).contains("No summary was written."))
        XCTAssertFalse(diary(from: .init(recording: 1, uid: 2)).contains("zebra"), "the day doesn't have this conversation, so nobody knows its label")
    }

    func testAnOverheardConversationAddsNoTodosOrPeople() {
        let md = diary(share: 0)
        XCTAssertFalse(md.contains("Book the day off"))
        XCTAssertFalse(md.contains("Doctor"))
        XCTAssertTrue(md.contains("Call the carpenter"), "another conversation has it too")
        XCTAssertTrue(md.contains("**People**: Priya ([14:40](x0))"), md)
        XCTAssertTrue(md.contains("About Clinic."))
    }

    // MARK: Edited notes

    private func quotes(_ texts: [String], at start: Double = 1000) -> [NoteRules.Quote] { texts.map { .init(TimedLine(start: start, text: $0)) } }

    private func holdsQuote(_ note: String, now: String, private own: [NoteRules.Quote], others: [NoteRules.Quote],
                            times: [ClosedRange<Double>] = []) -> Bool {
        NoteRules.holds(note: note, now: now, private: own, others: others, privateTimes: times)
    }

    func testFindsAnEditedNoteThatStillQuotesAPrivateConversation() {
        let own = ["The zebra clinic called about the results", "Yes, sure"], others = ["See you tomorrow then"]
        func holds(_ note: String, _ own: [String]) -> Bool { holdsQuote( note, now: "", private: quotes(own), others: quotes(others, at: 60)) }
        XCTAssertTrue(holds("My thoughts\n[16:40] The zebra clinic called about the results\n", own))
        XCTAssertTrue(holds("The zebra clinic called about the results, she said", own))
        XCTAssertFalse(holds("My thoughts. Yes, sure.", own), "a short line inside a sentence proves nothing")
        XCTAssertFalse(holds("My thoughts. Yes, sure.", ["Yes, sure"]), "also when the conversation has only short ones")
        XCTAssertTrue(holds("Yes, sure", ["Yes, sure"]))
        XCTAssertFalse(holds("See you tomorrow then", own + others), "said outside the private conversation too")
        XCTAssertFalse(holds("[01:00] See you tomorrow then", ["tomorrow"]), "part of a public line")
        XCTAssertTrue(holds("诊所打电话来了。", ["诊所打电话来了"]))
        XCTAssertFalse(holds("anything", ["", " "]))
    }

    func testFindsAShortPrivateLineByItsTime() {
        let own: [TimedLine] = [.init(start: 1000, text: "HIV positive"), .init(start: 1010, text: "Yes"),
                                .init(start: 1020, text: "The zebra clinic called about the results")]
        let others: [TimedLine] = [.init(start: 60, text: "Yes"), .init(start: 1010, text: "No")]
        /// The user kept one line of the note that OpenBean wrote
        func holds(_ l: TimedLine, marks: [Double]? = nil) -> Bool {
            let md = NoteTemplate.render("{{transcript}}", NoteTemplate.Values(title: "t", start: t0, duration: 3010, recordingID: 1, summary: nil, lines: [l],
                                                                               timeZone: utc, marks: marks.map { [0: $0] } ?? [:]))
            return holdsQuote( "My thoughts\n- \(md) (ask again)\n", now: "", private: own.map { .init($0) }, others: others.map { .init($0) })
        }
        XCTAssertTrue(holds(own[0]))
        XCTAssertTrue(holds(own[0], marks: [1001, 1004]))
        XCTAssertTrue(holds(own[1]))
        XCTAssertFalse(holds(others[0]), "the same words at a public time")
        XCTAssertFalse(holds(others[1]))
        XCTAssertFalse(holdsQuote( "[16:40] Yes", now: "", private: quotes(["Yes"]), others: quotes(["Yes, sure"])), "two lines of one second")
    }

    func testFindsAShortMarkedQuoteOfADiaryNote() {
        func mark(_ at: Double, _ quote: String, uid: Int = 1) -> DiaryMark {
            DiaryMark(ref: ConversationRef(recording: 1, uid: uid), at: at, wall: t0 + at, quote: [quote])
        }
        func holds(_ note: String, _ own: String, others: [DiaryMark] = []) -> Bool {
            holdsQuote( note, now: "", private: quotes(["The zebra clinic called about the results"]) + [.init(mark(1003, own), timeZone: utc)],
                            others: others.map { .init($0, timeZone: utc) })
        }
        XCTAssertTrue(holds(diary(quote: "HIV positive"), "HIV positive"))
        XCTAssertTrue(holds("Later\n> HIV positive\n", "HIV positive"), "the user took its time out")
        XCTAssertTrue(holds(diary(quote: "Yes"), "Yes", others: [mark(5, "Yes", uid: 0)]))
        XCTAssertFalse(holds(diary(quote: "Yes"), "No", others: [mark(1003, "Yes", uid: 0)]))
        XCTAssertFalse(holds("- **14:40** · [Shop](x0)\n  > Yes\n", "Yes", others: [mark(5, "Yes", uid: 0)]), "the same words at a public time")
        XCTAssertFalse(holds(diary(marked: [ConversationRef(recording: 1, uid: 1): .private], quote: "HIV positive"), "HIV positive"))
    }

    /// A mark quotes the lines around it too, and a later cut can make only one of them private.
    func testFindsAShortPrivateSentenceInsideAMarkedQuote() {
        func holds(_ row: String, others: [String]) -> Bool {
            holdsQuote("- **14:40** · [Shop](x0)\n  > \(row)\n", now: "", private: quotes(["HIV positive."]), others: quotes(others, at: 990))
        }
        XCTAssertTrue(holds("Call me. HIV positive.", others: ["Call me."]))
        XCTAssertTrue(holds("HIV positive. Call me.", others: ["Call me."]))
        XCTAssertFalse(holds("Call me. HIV positive.", others: ["Call me.", "He said HIV positive."]), "said outside the private conversation too")
        XCTAssertFalse(holds("Call me. Not HIV positive.x", others: ["Call me."]), "part of another word")
        XCTAssertTrue(holdsQuote("> Ask JoAnn. Ann.\n", now: "", private: quotes(["Ann."]), others: quotes(["Ask JoAnn."], at: 990)), "another name")
    }

    /// The mark stayed public, the sentence after it became private, and the new transcription worded it differently.
    func testFindsAnOldQuoteOfAPublicMark() {
        func holds(_ row: String) -> Bool {
            let mark = DiaryMark(ref: ConversationRef(recording: 1, uid: 0), at: 1003, wall: t0 + 1003, quote: ["Call me.", "Bring the plans."])
            return holdsQuote("Mine\n- **14:56** · [Shop](x0)\n  > \(row)\n", now: "", private: quotes(["I tested positive for HIV."], at: 1130),
                              others: [.init(mark, timeZone: utc)])
        }
        XCTAssertTrue(holds("Call me. HIV positive."))
        for said in ["Call me. Bring the plans.", "Call me."] { XCTAssertFalse(holds(said), said) }
    }

    func testFindsALineThatANewTranscriptionMovedAndReworded() {
        func holds(_ row: String) -> Bool { holdsQuote("Mine\n\(row)\n", now: "", private: quotes(["My biopsy was positive!"], at: 1001), others: [], times: [1001...1005]) }
        XCTAssertTrue(holds("[16:40] My biopsy was positive."))
        XCTAssertFalse(holds("[16:01] See you tomorrow."), "a public line that is gone")
    }

    /// OpenBean's own words are no quote, in a note it wrote or in what the user left of one.
    func testOpenBeansOwnWordsAreNoQuote() {
        let english = NoteTemplate.PrivateNotice(transcript: "The transcript stays in OpenBean, because this conversation is private.",
                                                 noSummary: "No summary was written, because a private conversation is only summarised by a model on your own devices.")
        let chinese = NoteTemplate.PrivateNotice(transcript: "这段对话是私密的，转写留在 OpenBean 里。", noSummary: "没有写摘要：私密的对话只由你自己设备上的模型摘要。")
        let german = NoteTemplate.PrivateNotice(transcript: "Diese Unterhaltung ist privat.", noSummary: "Nein, hier steht keine Zusammenfassung.")
        for (said, notice) in [("No", english), ("Nein", german), ("没有", chinese), ("只由你自己设备上的模型摘要", chinese)] {
            let now = "# t\n\n- [ ] 明天上午去诊所\n\n\(notice.transcript) \(notice.noSummary)\n"
            for note in [now, now + "\nMy own words\n"] {
                XCTAssertFalse(holdsQuote( note, now: now, private: quotes([said, "明天上午去诊所"]), others: []), said)
            }
            // The note OpenBean couldn't rewrite, and what the user may have made of it
            for old in ["[16:40] \(said)", "[16:40] ⚑ [16:41] \(said)", "[16:40] Speaker 1 · \(said)", "> \(said)", "  \(said)  "] {
                XCTAssertTrue(holdsQuote( "# t\n\n\(old)\n", now: now, private: quotes([said]), others: []), old)
            }
        }
    }

    /// A summary may repeat a private sentence. The transcript line the user kept is still a quote.
    func testASentenceInTheSummaryAllowsNoSecondCopy() {
        let said = "The zebra clinic called about the results", now = "# t\n\n\(said)\n"
        XCTAssertFalse(holdsQuote( now, now: now, private: quotes([said]), others: []))
        XCTAssertTrue(holdsQuote( now + "\n\(said)\n", now: now, private: quotes([said]), others: []))
    }

    /// A note keeps the wording of the settings it was written with.
    func testFindsALineInEveryWording() {
        var line = TranscriptSegment(start: 1000, end: 1004, text: "Um, the the zebra clinic called")
        line.raw = "Um, the the sebra clinic called"
        line.sound = "laughs"
        let own = NoteRules.Quote.all(line)
        let cleaned = TranscriptCleaner.clean(line.text)
        XCTAssertNotEqual(cleaned, line.text)
        for words in [line.text, line.raw!, cleaned, TranscriptCleaner.clean(line.raw!)] {
            for said in [words, line.annotatedText(words), "Speaker 1 · \(line.annotatedText(words))"] {
                XCTAssertTrue(holdsQuote( "Mine\n[16:40] \(said)\n", now: "", private: own, others: []), said)
            }
            XCTAssertTrue(holdsQuote( "She said: \(words)!", now: "", private: own, others: []), words)
        }
    }

    /// The note quotes an earlier transcription, and the new one changed every word.
    func testFindsAPrivateLineWhoseWordsChangedByItsTime() {
        let own = quotes(["Der Zebraarzt rief an"], at: 1000), others = quotes(["The shop opens in May"], at: 60)
        let now = "# t\n\n[01:00] The shop opens in May\n\nKept back.\n"
        func holds(_ row: String, at times: [ClosedRange<Double>] = [999.6...1012.4, 3700...3720]) -> Bool {
            holdsQuote(now + "\n\(row)\n", now: now, private: own, others: others + quotes(["Tell her"], at: 1005), times: times)
        }
        for row in ["[16:40] The zebra", "- [16:52] The zebra", "> [16:41] ⚑ [16:42] The zebra", "[16:43] Speaker 1 · The zebra", "[1:01:50] The zebra",
                    "[16:10] The zebra", "[17:22] The zebra"] {
            XCTAssertTrue(holds(row), row)
        }
        for row in ["[16:09] The zebra", "[17:23] The zebra", "[01:00] The shop closes in May", "[16:45] Tell him", "[16:40]", "[16:40](x1) The zebra",
                    "Ask at [16:40] again", "[x] The zebra", "[16:40:10:10] The zebra"] {
            XCTAssertFalse(holds(row), row)
        }
        XCTAssertFalse(holdsQuote(now, now: now, private: own, others: others, times: [0...4000]), "OpenBean writes that row today")
        XCTAssertTrue(holds("[59:00] The zebra", at: [0...Double.infinity]), "labels that can't be read")
    }

    func testFindsAMarkedQuoteWhoseWordsChangedByItsTime() {
        let b = ConversationRef(recording: 1, uid: 1)
        func mark(_ uid: Int) -> NoteRules.Quote {
            .init(DiaryMark(ref: .init(recording: 1, uid: uid), at: 1003, wall: t0 + 1003, quote: ["Der Zebraarzt rief an"]), timeZone: utc)
        }
        let now = diary(marked: [b: .private])
        XCTAssertTrue(holdsQuote(diary(quote: "The zebra"), now: now, private: [mark(1)], others: []))
        XCTAssertFalse(holdsQuote(now + "\nMy own words\n", now: now, private: [mark(1)], others: []))
        XCTAssertTrue(holdsQuote(diary(quote: "The zebra"), now: now, private: [mark(1)], others: [mark(0)]), "a public mark that quotes something else today")
        XCTAssertFalse(holdsQuote(diary(quote: "Der Zebraarzt rief an"), now: now, private: [mark(1)], others: [mark(0)]), "what a public mark of the same minute says")
    }

    func testForgetsAnEarlierNoteOnlyWhenItsFolderIsThereWithoutIt() throws {
        let fm = FileManager.default, dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        let kept = dir.appendingPathComponent("kept.md").path, current = dir.appendingPathComponent("current.md").path
        for path in [kept, current] { try Data().write(to: URL(fileURLWithPath: path)) }
        let removed = dir.appendingPathComponent("removed.md").path, onAnotherDrive = dir.appendingPathComponent("drive/note.md").path
        XCTAssertEqual(NoteRules.earlier([current, kept, removed, onAnotherDrive], besides: current), [kept, onAnotherDrive])
    }
}
