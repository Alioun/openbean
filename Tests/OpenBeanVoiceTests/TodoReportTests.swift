// SPDX-License-Identifier: Apache-2.0

import OpenBeanLibrary
@testable import OpenBeanVoice
import XCTest

private func text(_ body: [String: Any], _ role: String) -> String {
    (body["messages"] as? [[String: Any]])?.first { $0["role"] as? String == role }?["content"] as? String ?? ""
}

/// What the conversation summary says about to-dos: which one it is, whose it is and when it is due.
final class TodoReportTests: XCTestCase {
    private let friday = CalendarDay("2026-12-18")!
    private let lines = [
        "Priya, I will send you the quote for the coffee bags by Wednesday.",
        "Great. And Tom should book the meeting room for the workshop in January.",
        "Yes, Tom said he would do it. I also need to renew my passport some day.",
        "Good idea. Then let us talk about the numbers again next week, after the quote is out.",
    ].enumerated().map { TimedLine(start: Double($0.offset) * 10, text: $0.element) }

    private func known(_ id: String, _ text: String) -> Todo {
        Todo(id: TodoID(id)!, TodoReport(text: text),
             at: TodoMention(place: .conversation(ConversationRef(recording: 1, uid: 0)), at: Date(timeIntervalSince1970: 1_797_000_000), position: 0))
    }

    private func summarize(_ todos: String, cap: Int? = nil, known: [Todo] = []) async throws -> (ConversationSummarizer.Result, [String: Any]) {
        let stub = try StubServer { _ in #"{"title":"Quote","summary":"They talked about a quote.","kind":"conversation","todos":\#(todos)}"# }
        defer { stub.stop() }
        let r = try await ConversationSummarizer(Summarizer(service: LLMService(endpoint: stub.url), timeout: 10), todoCap: cap)
            .summarize(lines, day: friday, known: known)
        return (r, stub.requests[0])
    }

    func testReplyGivesAKnownTodoOrANewOneWithOwnerAndDate() async throws {
        let quote = known("ob-aaaaaa", "Send Priya the quote")
        let (r, request) = try await summarize(#"""
        [{"id":"ob-aaaaaa","text":"Send Priya the quote by Wednesday","owner":"","due":"2026-12-23"},
         {"id":"new","text":"Book the meeting room","owner":"Tom","due":""},
         {"id":"ob-zzzzzz","text":"Renew the passport","owner":"Maria","due":"some day"}]
        """#, known: [quote])
        XCTAssertEqual(r.todos, [
            TodoReport(id: quote.id, text: "Send Priya the quote by Wednesday", due: CalendarDay("2026-12-23")),
            TodoReport(text: "Book the meeting room", owner: "Tom"),
            TodoReport(text: "Renew the passport"), // an unknown id is a new to-do, Maria was never named, "some day" is no date
        ])
        XCTAssertEqual(r.summary?.todos, ["Send Priya the quote by Wednesday", "Book the meeting room (Tom)", "Renew the passport"])
        let user = text(request, "user")
        XCTAssertTrue(user.contains("ob-aaaaaa: Send Priya the quote\n"))
        XCTAssertTrue(user.contains("took place on Friday 2026-12-18"))
        XCTAssertTrue(user.contains("Wednesday 2026-12-23"))
    }

    func testPlainStringsStillWork() async throws {
        let (r, request) = try await summarize(#"["Send Priya the quote by Wednesday", "none"]"#)
        XCTAssertEqual(r.todos, [TodoReport(text: "Send Priya the quote by Wednesday")])
        XCTAssertFalse(text(request, "user").contains("already noted"))
    }

    func testDifferentTodosWithAlikeWordsAllStay() async throws {
        let ids = ["ob-aaaaaa", "ob-bbbbbb"], known = [known(ids[0], "Send Priya the quote"), known(ids[1], "Send Priya the quote again")]
        let (byID, _) = try await summarize(#"""
        [{"id":"ob-aaaaaa","text":"Send Priya the quote"},{"id":"ob-bbbbbb","text":"Send Priya the quote again"},{"id":"new","text":"Send Priya the quote!"}]
        """#, known: known)
        XCTAssertEqual(byID.todos.map(\.id?.rawValue), ids)
        let (byNumber, _) = try await summarize(#"["Pay invoice 101 for the coffee bags", "Pay invoice 102 for the coffee bags"]"#)
        XCTAssertEqual(byNumber.todos.count, 2)
        let (byOwner, _) = try await summarize(#"""
        [{"text":"Book the meeting room"},{"text":"Book the meeting room","owner":"Tom"},{"text":"Book the meeting room","owner":"Priya"}]
        """#)
        XCTAssertEqual(byOwner.todos.map(\.owner), ["Tom", "Priya"])
    }

    /// The same words in both lists are one to-do, unless the other list names who has to do it.
    func testTheWearersTodoIsNotAnotherPersons() async throws {
        for (owner, count) in [("", 1), ("Tom", 2)] {
            let stub = try StubServer { _ in
                #"{"title":"t","summary":"s","my_todos":["Send Priya the quote"],"todos":[{"text":"Send Priya the quote","owner":"\#(owner)"}]}"#
            }
            defer { stub.stop() }
            let r = try await ConversationSummarizer(Summarizer(service: LLMService(endpoint: stub.url), timeout: 10))
                .summarize(lines, wearer: [0, 2, 3], other: [1], day: friday)
            XCTAssertEqual(r.todos.count, count)
            XCTAssertEqual(r.todos.first?.mine, true)
        }
    }

    func testDatesThatCannotBeRightAreDropped() async throws {
        let (r, _) = try await summarize(#"""
        [{"text":"Send the quote","due":"2026-02-30"},{"text":"Book the room","due":"2023-12-20"},{"text":"Renew the passport","due":"2026-12-18"}]
        """#)
        XCTAssertEqual(r.todos.map(\.due), [nil, nil, friday])
    }

    func testAKnownTodoTheConversationNeverMentionsIsNotTakenOver() async throws {
        let (r, _) = try await summarize(#"[{"id":"ob-bbbbbb","text":"Water the garden plants"},{"id":"new","text":"Book the meeting room"}]"#,
                                         known: [known("ob-bbbbbb", "Water the garden plants")])
        XCTAssertEqual(r.todos.map(\.text), ["Book the meeting room"])
    }

    func testTheLimitIsInThePromptOnlyWhenItIsSet() async throws {
        let four = #"["Send the quote","Book the room","Renew the passport","Call Priya"]"#
        let (all, open) = try await summarize(four)
        XCTAssertEqual(all.todos.count, 4)
        XCTAssertTrue(text(open, "system").contains("- todos: concrete actions"))
        let (three, limited) = try await summarize(four, cap: 3)
        XCTAssertEqual(three.todos.map(\.text), ["Send the quote", "Book the room", "Renew the passport"])
        XCTAssertTrue(text(limited, "system").contains("- todos: at most 3 concrete actions"))
        for cap in [nil, 3] {
            for prompt in [ConversationSummarizer.mergePrompt(cap), ConversationSummarizer.labelledSegmentPrompt(.you, cap),
                           ConversationSummarizer.labelledMergePrompt(.neutral, cap)] {
                XCTAssertEqual(prompt.contains("at most 3 concrete") || prompt.contains("deduplicated; at most 3"), cap != nil)
                XCTAssertFalse(prompt.contains("at most 2"))
            }
        }
    }

    // MARK: Fitting the context

    func testASmallContextDropsTheOldestTodosFirst() async throws {
        let ids = ["ob-aaaaaa", "ob-bbbbbb", "ob-cccccc", "ob-dddddd", "ob-eeeeee", "ob-ffffff"]
        let todos = ids.map { known($0, "A to-do that takes about twenty tokens to write down in full") }
        var offered: [Int] = []
        for budget in [24_000, 400] {
            let stub = try StubServer { _ in #"{"title":"t","summary":"s"}"# }
            defer { stub.stop() }
            let summarizer = Summarizer(service: LLMService(endpoint: stub.url), budget: budget, timeout: 10)
            _ = try await ConversationSummarizer(summarizer).summarize(lines, day: friday, known: todos)
            XCTAssertEqual(stub.requests.count, 1)
            let user = text(stub.requests[0], "user"), kept = ids.filter { user.contains($0) }
            XCTAssertEqual(kept, Array(ids.prefix(kept.count)), "the newest come first and stay")
            XCTAssertTrue(user.contains(lines[3].text), "the transcript is never cut")
            XCTAssertEqual(GatedSummarizer(summarizer).offered(todos).map(\.id.rawValue), kept, "the app marks only these as sent")
            offered.append(kept.count)
        }
        XCTAssertEqual(offered[0], 6)
        XCTAssertTrue((1...5).contains(offered[1]), "\(offered[1])")
    }

    func testOnlyTheRequestThatSeesTheWholeConversationGetsTheKnownTodos() async throws {
        let stub = try StubServer { body in
            text(body, "user").contains("Part summaries")
                ? #"{"title":"t","summary":"s","todos":[{"id":"ob-aaaaaa","text":"Send the quote","due":"2026-12-23"}]}"#
                : #"{"title":"t","summary":"s","todos":[{"text":"Send the quote","owner":"Tom","due":"2026-12-23"}]}"#
        }
        defer { stub.stop() }
        let long = (0..<60).map { TimedLine(start: Double($0) * 10, text: "\($0) " + lines[$0 % lines.count].text) }
        let r = try await ConversationSummarizer(Summarizer(service: LLMService(endpoint: stub.url), budget: 600, timeout: 10))
            .summarize(long, day: friday, known: [known("ob-aaaaaa", "Send the quote")])
        XCTAssertEqual(r.todos, [TodoReport(id: TodoID("ob-aaaaaa"), text: "Send the quote", due: CalendarDay("2026-12-23"))])
        let withList = stub.requests.filter { text($0, "user").contains("already noted") }
        XCTAssertEqual(withList.count, 1)
        XCTAssertTrue(text(withList[0], "user").contains("- Send the quote (owner: Tom, due: 2026-12-23)"))
    }

    func testWearerTodosKeepTheirDateAndSayWhoseTheyAre() async throws {
        let stub = try StubServer { _ in
            #"{"title":"t","summary":"s","my_todos":[{"text":"Send Priya the quote","due":"2026-12-23"}],"todos":[{"text":"Book the meeting room","owner":"Tom"}]}"#
        }
        defer { stub.stop() }
        let r = try await ConversationSummarizer(Summarizer(service: LLMService(endpoint: stub.url), timeout: 10))
            .summarize(lines, wearer: [0, 2, 3], other: [1], day: friday)
        XCTAssertEqual(r.todos, [TodoReport(text: "Send Priya the quote", mine: true, due: CalendarDay("2026-12-23")),
                                 TodoReport(text: "Book the meeting room", mine: false, owner: "Tom")])
        XCTAssertEqual(r.summary?.mine, [0])
    }

    func testCalendarDayFollowsTheTimeZone() {
        let late = Date(timeIntervalSince1970: 1_798_153_200) // 2026-12-24T23:00Z
        XCTAssertEqual(CalendarDay(late, in: .gmt), CalendarDay("2026-12-24"))
        XCTAssertEqual(CalendarDay(late, in: TimeZone(identifier: "Europe/Berlin")!), CalendarDay("2026-12-25"))
        XCTAssertEqual(CalendarDay("2026-12-30")?.adding(3), CalendarDay("2027-01-02"))
        XCTAssertEqual(CalendarDay("2024-02-29")?.weekday, "Thursday")
    }
}
