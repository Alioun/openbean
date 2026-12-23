// SPDX-License-Identifier: Apache-2.0

@testable import OpenBeanLibrary
import XCTest

final class TodoMatchingTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_797_586_500)
    private let day: TimeInterval = 86_400

    private func id(_ n: Int) -> TodoID { TodoID(String(format: "ob-%06d", n))! }
    private func place(_ recording: UInt32, _ uid: Int) -> TodoPlace { .conversation(ConversationRef(recording: recording, uid: uid)) }

    private func source(_ place: TodoPlace, _ at: Date? = nil, live: Set<Int> = [0, 1, 2]) -> TodoMatching.Source {
        .init(place: place, at: at ?? t0, conversations: live)
    }

    private func todo(_ n: Int, _ text: String, _ place: TodoPlace, _ at: Date? = nil, position: Int = 0) -> Todo {
        Todo(id: id(n), TodoReport(text: text), at: TodoMention(place: place, at: at ?? t0, position: position))
    }

    /// Applies the decision to `todos` with ids from 900 on
    private func reconcile(_ reports: [TodoReport], _ source: TodoMatching.Source, _ todos: [Todo]) -> [TodoID: Todo] {
        var all = Dictionary(uniqueKeysWithValues: todos.map { ($0.id, $0) }), next = 899
        let change = TodoMatching.reconcile(reports, from: source, todos: all, now: t0 + 30 * day) {
            next += 1
            return self.id(next)
        }
        for t in change.saved { all[t.id] = t }
        for gone in change.removed { all[gone] = nil }
        return all
    }

    // MARK: The same conversation again

    func testRewordedReportOfAnUntouchedTodoRewordsTheRecord() {
        let old = todo(1, "Send the quote to Prya by Friday", place(1, 0))
        let all = reconcile([.init(text: "Send the quote to Priya by Friday", owner: "Tom")], source(place(1, 0)), [old])
        XCTAssertEqual(all.count, 1)
        XCTAssertEqual(all[id(1)]?.text.value, "Send the quote to Priya by Friday")
        XCTAssertEqual(all[id(1)]?.owner, "Tom")
    }

    func testReturnedIDMatchesADifferentWording() {
        let old = todo(1, "Book the dentist", place(1, 0))
        let all = reconcile([.init(id: id(1), text: "Call for a teeth check-up")], source(place(1, 0)), [old])
        XCTAssertEqual(all.mapValues(\.text.value), [id(1): "Call for a teeth check-up"])
    }

    func testUserEditSurvivesANewSummary() {
        var old = todo(1, "Book the dentist", place(1, 0))
        old.text = Stamped("Book Dr. Weber", at: t0 + 60, by: "mac")
        old.due = Stamped(CalendarDay("2026-12-20"), at: t0 + 60, by: "mac")
        let all = reconcile([.init(id: id(1), text: "Book the dentist", due: CalendarDay("2026-12-24"))], source(place(1, 0)), [old])
        XCTAssertEqual(all[id(1)]?.text.value, "Book Dr. Weber")
        XCTAssertEqual(all[id(1)]?.due.value, CalendarDay("2026-12-20"))
    }

    func testUnreportedTodoGoesAwayOnlyWhenNobodyNeedsIt() {
        let untouched = todo(1, "Water the plants", place(1, 0))
        var ticked = todo(2, "Pay the rent", place(1, 0), position: 1)
        ticked.setStatus(.done, at: t0 + 60, by: "mac")
        var shared = todo(3, "Order new filters", place(1, 0), position: 2)
        shared.add(TodoMention(place: place(2, 0), at: t0 + day, position: 0))
        let all = reconcile([.init(text: "Call the landlord")], source(place(1, 0)), [untouched, ticked, shared])
        XCTAssertNil(all[id(1)])
        XCTAssertEqual(all[id(2)]?.mention(in: place(1, 0))?.position, 1)
        XCTAssertEqual(all[id(3)]?.mentions.map(\.place), [place(2, 0)])
        XCTAssertEqual(all[id(3)]?.origin, .said(place(2, 0)))
        XCTAssertEqual(all[id(900)]?.mention(in: place(1, 0))?.position, 0)
    }

    func testSimilarTodoOfALiveConversationStaysItsOwn() {
        let other = todo(1, "Send the quote to Priya", place(1, 1))
        let all = reconcile([.init(text: "Send the quote to Priya by Friday")], source(place(1, 0)), [other])
        XCTAssertEqual(all.count, 2)
    }

    /// Conversation 0 was cut in two after its to-do was ticked, and both halves list it.
    func testASplitKeepsOneRecordAndItsTick() {
        var old = todo(1, "Call Sam", place(1, 0))
        old.setStatus(.done, at: t0 + 9000, by: "mac")
        let first = reconcile([.init(text: "Call Sam.")], source(place(1, 0), live: [0, 1]), [old])
        let both = reconcile([.init(text: "Call Sam.")], source(place(1, 1), t0 + 600, live: [0, 1]), Array(first.values))
        XCTAssertEqual(both.mapValues(\.status), [id(1): .done])
        XCTAssertEqual(both[id(1)]?.text.value, "Call Sam")
        XCTAssertEqual(both[id(1)]?.mentions.map(\.place), [place(1, 0), place(1, 1)])
        XCTAssertEqual(TodoMatching.candidates(for: source(place(1, 1), t0 + 600, live: [0, 1]), in: [old]).map(\.id), [id(1)],
                       "the model may point to it too")
    }

    // MARK: Owners and numbers

    func testAnotherPersonsTodoIsNeverTheSame() {
        var mine = todo(1, "Call Sam", place(1, 0)), alex = todo(2, "Call Sam", place(1, 0), position: 1)
        mine.mine = true
        (alex.mine, alex.owner) = (false, "Alex")
        // From another conversation, by text and by id
        for id in [nil, id(1)] {
            let all = reconcile([.init(id: id, text: "Call Sam", mine: false, owner: "Alex")], source(place(2, 0), t0 + day), [mine])
            XCTAssertEqual(all.count, 2)
            XCTAssertEqual(all[self.id(1)], mine)
        }
        XCTAssertEqual(reconcile([.init(text: "Call Sam", mine: false)], source(place(2, 0), t0 + day), [mine]).count, 2)
        XCTAssertEqual(reconcile([.init(text: "Call Sam", mine: false, owner: "Bob")], source(place(2, 0), t0 + day), [alex]).count, 2)
        // The same conversation again, in another order
        mine.setStatus(.done, at: t0 + 60, by: "mac")
        let again = reconcile([.init(text: "Call Sam", mine: false, owner: "alex"), .init(text: "Call Sam", mine: true)], source(place(1, 0)), [mine, alex])
        XCTAssertEqual(again.mapValues(\.status), [id(1): .done, id(2): .open])
        XCTAssertEqual(again.mapValues(\.mine), [id(1): true, id(2): false])
    }

    func testAnUnknownOwnerIsFilledInButNeverMixed() {
        let old = todo(1, "Call Sam", place(1, 0))
        let named = reconcile([.init(text: "Call Sam", mine: false, owner: "Alex")], source(place(2, 0), t0 + day), [old])
        XCTAssertEqual(named.mapValues(\.owner), [id(1): "Alex"])
        XCTAssertEqual(named[id(1)]?.mine, false)
        // The same place says it is somebody else's, but the user ticked it: it keeps what it says
        var ticked = old
        ticked.mine = true
        ticked.setStatus(.done, at: t0 + 60, by: "mac")
        let corrected = reconcile([.init(id: id(1), text: "Call Sam", mine: false, owner: "Alex")], source(place(1, 0)), [ticked])
        XCTAssertEqual(corrected.count, 1)
        XCTAssertEqual(corrected[id(1)]?.mine, true)
        XCTAssertNil(corrected[id(1)]?.owner)
    }

    func testOtherNumbersMakeAnotherTodo() {
        var old = todo(1, "Pay invoice 101", place(1, 0))
        old.setStatus(.done, at: t0 + 60, by: "mac")
        let all = reconcile([.init(text: "Pay invoice 102")], source(place(1, 0)), [old])
        XCTAssertEqual(all.mapValues(\.text.value), [id(1): "Pay invoice 101", id(900): "Pay invoice 102"])
        XCTAssertEqual(all[id(900)]?.status, .open)
    }

    // MARK: Another conversation

    func testSecondMentionOfAnOpenTodoAddsAMentionNotARecord() {
        let old = todo(1, "Send the quote to Priya", place(1, 0))
        for report in [TodoReport(id: id(1), text: "The quote for Priya, now with shipping", due: CalendarDay("2026-12-22")),
                       TodoReport(text: "send the quote to Priya", due: CalendarDay("2026-12-22"))] {
            let all = reconcile([report], source(place(2, 0), t0 + 3 * day), [old])
            XCTAssertEqual(all.count, 1)
            XCTAssertEqual(all[id(1)]?.mentions.map(\.place), [place(1, 0), place(2, 0)])
            XCTAssertEqual(all[id(1)]?.origin, .said(place(1, 0)))
            XCTAssertEqual(all[id(1)]?.text.value, "Send the quote to Priya", "a mention elsewhere doesn't reword it")
            XCTAssertEqual(all[id(1)]?.due.value, CalendarDay("2026-12-22"), "the day said last counts")
        }
    }

    func testMentionWithoutADayKeepsTheDay() {
        var old = todo(1, "Send the quote to Priya", place(1, 0))
        old.due.value = CalendarDay("2026-12-20")
        let all = reconcile([.init(id: id(1), text: "Send the quote")], source(place(2, 0), t0 + day), [old])
        XCTAssertEqual(all[id(1)]?.due.value, CalendarDay("2026-12-20"))
    }

    func testDoneTodoSaidAgainElsewhereIsANewOne() {
        var old = todo(1, "Pay the rent", place(1, 0))
        old.setStatus(.done, at: t0 + 60, by: "mac")
        let all = reconcile([.init(text: "Pay the rent")], source(place(2, 0), t0 + day), [old])
        XCTAssertEqual(all.count, 2)
        XCTAssertEqual(all[id(900)]?.status, .open)
    }

    /// Recordings download shortest first, so an earlier one is often summarized later.
    func testAnEarlierMentionFoundLaterIsTheSameTodo() {
        let later = todo(1, "Send the quote to Priya", place(2, 0), t0 + 3 * day)
        let report = TodoReport(text: "Send the quote to Priya", due: CalendarDay("2026-12-22"))
        let all = reconcile([report], source(place(1, 0)), [later])
        XCTAssertEqual(all.count, 1)
        XCTAssertEqual(all[id(1)]?.mentions.map(\.place), [place(1, 0), place(2, 0)])
        XCTAssertEqual(all[id(1)]?.origin, .said(place(1, 0)), "it began in the earlier one")
        XCTAssertEqual(all[id(1)]?.due.value, CalendarDay("2026-12-22"), "the later one named no day")
        XCTAssertTrue(TodoMatching.candidates(for: source(place(1, 0)), in: [later]).isEmpty, "the model only sees earlier ones")
        // Not after the window, and not when the later one names another day
        XCTAssertEqual(reconcile([report], source(place(1, 0), t0 - 12 * day), [later]).count, 2)
        var dated = later
        dated.due.value = CalendarDay("2026-12-24")
        XCTAssertEqual(reconcile([report], source(place(1, 0)), [dated])[id(1)]?.due.value, CalendarDay("2026-12-24"))
    }

    func testUnknownIDMakesANewTodo() {
        let all = reconcile([.init(id: id(77), text: "Buy stamps", mine: true)], source(place(1, 0)), [])
        XCTAssertEqual(Array(all.keys), [id(900)])
        XCTAssertEqual(all[id(900)]?.mine, true)
        XCTAssertEqual(all[id(900)]?.history, [Stamped(.open, at: t0, by: Todo.summary)])
    }

    func testOneRecordTakesOneReport() {
        let old = todo(1, "Buy stamps", place(1, 0))
        let all = reconcile([.init(id: id(1), text: "Buy stamps"), .init(id: id(1), text: "Post the letter")], source(place(1, 0)), [old])
        XCTAssertEqual(all.mapValues(\.text.value), [id(1): "Buy stamps", id(900): "Post the letter"])
    }

    // MARK: Candidates

    func testCandidatesAreOwnOnesThenOpenOnesOfTwoWeeksNewestFirst() {
        var done = todo(4, "Done elsewhere", place(6, 0), t0 - day)
        done.setStatus(.done, at: t0, by: "mac")
        let todos = [todo(1, "Old", place(2, 0), t0 - 13 * day), todo(2, "Newer", place(3, 0), t0 - day),
                     todo(3, "Too old", place(4, 0), t0 - 15 * day), done, todo(5, "Later", place(7, 0), t0 + day),
                     todo(6, "Own second", place(1, 0), position: 1), todo(7, "Own first", place(1, 0))]
        XCTAssertEqual(TodoMatching.candidates(for: source(place(1, 0)), in: todos).map(\.id), [7, 6, 2, 1].map(id))
    }

    func testOldTodoMentionedLatelyIsACandidateAgain() {
        var old = todo(1, "Renew the passport", place(2, 0), t0 - 40 * day)
        old.add(TodoMention(place: place(3, 0), at: t0 - 2 * day, position: 0))
        XCTAssertEqual(TodoMatching.candidates(for: source(place(1, 0)), in: [old]).map(\.id), [id(1)])
    }

    // MARK: Lost conversations and deleted recordings

    func testDroppingLostConversationsKeepsWhatTheUserTouched() {
        let untouched = todo(1, "Water the plants", place(1, 1))
        var ticked = todo(2, "Pay the rent", place(1, 1))
        ticked.setStatus(.done, at: t0, by: "mac")
        var moved = todo(3, "Order filters", place(1, 1))
        moved.add(TodoMention(place: place(1, 0), at: t0, position: 0))
        let live = todo(4, "Buy stamps", place(1, 0))
        let change = TodoMatching.dropLostConversations(of: 1, conversations: [0], todos: [untouched, ticked, moved, live])
        XCTAssertEqual(change.removed, [id(1)])
        XCTAssertEqual(change.saved.map(\.id), [id(3)])
        XCTAssertEqual(change.saved.first?.mentions.map(\.place), [place(1, 0)])
    }

    func testForgettingARecordingKeepsTodosOthersMention() {
        var shared = todo(1, "Order filters", place(1, 0))
        shared.add(TodoMention(place: place(2, 0), at: t0 + day, position: 0))
        var synced = todo(2, "Pay the rent", place(1, 0))
        synced.apps = ["reminders": TodoAppCopy(item: "x", list: nil, text: "Pay the rent", status: .open, due: nil)]
        let change = TodoMatching.forget(1, todos: [shared, synced, todo(3, "Buy stamps", .recording(1)), todo(4, "Other", place(2, 0))])
        XCTAssertEqual(change.removed, [id(3)])
        XCTAssertEqual(change.saved.map(\.id), [id(1), id(2)])
        XCTAssertEqual(change.saved[0].origin, .said(place(2, 0)))
    }
}
