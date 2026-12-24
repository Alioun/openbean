// SPDX-License-Identifier: Apache-2.0

@testable import OpenBeanLibrary
@testable import OpenBeanMCP
import XCTest

/// Plays random sessions of an agent while the user changes labels. Every conversation has a word that nothing else has, so an
/// answer shows what it told. Some recordings get their transcript later. The agent saves summaries with every word it knows. The variable FIRST picks other histories.
final class AgentSessionHistoryTests: XCTestCase {
    private struct Dice: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
        mutating func one(in n: Int) -> Bool { Int.random(in: 0..<n, using: &self) == 0 }
    }

    private struct Place: Hashable { var id: UInt32, uid: Int }
    private let ids: [UInt32] = [5001, 5002, 5003]
    private var places: [Place] { ids.flatMap { id in (0..<3).map { Place(id: id, uid: $0) } } }
    private func word(_ p: Place) -> String { "qx\(p.id % 10)\(["a", "b", "c"][p.uid])z" }

    func testAnAgentLearnsAndSavesNothingPrivate() throws {
        let first = ProcessInfo.processInfo.environment["FIRST"].flatMap(UInt64.init) ?? 0
        for seed in first..<first + 40 {
            try play(seed)
            if (testRun?.totalFailureCount ?? 0) > 0 { return }
        }
    }

    private func play(_ seed: UInt64) throws {
        var dice = Dice(state: seed)
        let fx = try Fixture()
        defer { fx.remove() }
        let location = LibraryLocation(folder: fx.folder, flavor: .release)
        let zone = dice.one(in: 2) ? Fixture.tz : TimeZone(identifier: "America/Los_Angeles")!
        let heartAllowed = dice.one(in: 2)
        func session() -> LibraryTools {
            LibraryTools(location: location, timeZone: zone, dayStartHour: 4, now: { Fixture.now }, heartTranscriptsAllowed: { heartAllowed },
                         agentActionsAllowed: { true })
        }

        // The library
        var cuts: [UInt32: ConversationFile] = [:]
        /// Recordings whose transcript is still to come
        var waiting = Set(ids.filter { _ in dice.one(in: 4) })
        func saveIndex() throws {
            try fx.writeJSON("index.json", ids.enumerated().map { i, id in
                var e = Fixture.entry(id, start: Fixture.t0 + Double(i) * 40_000, seconds: 1810, transcribed: !waiting.contains(id))
                if i == 2 { e["source"] = "heart" }
                return e
            })
        }
        let store = TodoStore(library: fx.folder)
        var tasks: [String: Set<UInt32>] = [:], owners: [String: String] = [:]
        for (i, id) in ids.enumerated() {
            let lines = (0..<3).map { c in
                ConversationFile.Line(start: Double(c) * 900, end: Double(c) * 900 + 5, text: "Talk about \(word(Place(id: id, uid: c))).")
            }
            var cut = ConversationFile.build(lines, recordingStart: Fixture.t0 + Double(i) * 40_000, wallApprox: false)
            XCTAssertEqual(cut.segments.map(\.uid), [0, 1, 2])
            for c in cut.segments.indices {
                cut.segments[c].kind = "conversation"
                cut.segments[c].label = AppliedLabel(dice.one(in: 3) ? .private : .personal, source: .manual, at: Fixture.t0, by: "mac")
                if !dice.one(in: 4) { cut.segments[c].summary = ConversationSummary(title: "Talk", summary: "On \(word(Place(id: id, uid: c))).") }
            }
            cuts[id] = cut
        }
        func transcribe(_ id: UInt32) throws {
            let cut = try XCTUnwrap(cuts[id])
            waiting.remove(id)
            try saveIndex()
            try fx.writeJSON("transcript.json", cut.segments.map { ["start": $0.start, "end": $0.end, "text": "Talk about \(word(Place(id: id, uid: $0.uid)))."] as [String: Any] }, id: id)
            try fx.write("segments.json", String(decoding: try cut.encoded(), as: UTF8.self), id: id)
            for c in cut.segments.indices where !dice.one(in: 3) {
                let task = "Send form \(["kilo", "lima", "mike"][Int.random(in: 0..<3, using: &dice)])"
                let owner = tasks[task] == nil ? word(Place(id: id, uid: c)) : nil
                try store.reconcile([TodoReport(text: task, owner: owner)], from: .init(cut.segments[c], of: id, in: cut))
                if let owner { owners[owner] = task }
                tasks[task, default: []].insert(id)
            }
            if !dice.one(in: 3) {
                let told = cut.segments.filter { !$0.isPrivate }.map { word(Place(id: id, uid: $0.uid)) }
                try fx.writeJSON("summary.json", ["summary": ["title": "Talk", "summary": told.joined(separator: " "), "keyPoints": [], "actionItems": []],
                                                  "model": "m", "createdAt": 816_161_000.0,
                                                  "leftOut": cut.segments.filter(\.isPrivate).map { [$0.start, $0.end] }] as [String: Any], id: id)
            }
        }
        try saveIndex()
        for id in ids where !waiting.contains(id) { try transcribe(id) }
        for date in ["2026-11-12", "2026-11-13"] where !dice.one(in: 4) {
            let refs = places.filter { ($0.id == 5003) == (date == "2026-11-13") }
            let seen = refs.filter { cuts[$0.id]?.segments[$0.uid].isPrivate == false }
            func ref(_ p: Place) -> ConversationRef { ConversationRef(recording: p.id, uid: p.uid) }
            var diary = Diary(people: seen.filter { _ in dice.one(in: 2) }.map { DiaryName(name: word($0), refs: [ref($0)]) })
            if !dice.one(in: 3) { diary.overview = "All of " + seen.map(word).joined(separator: " ") }
            // Items that the app found on the device, also about conversations the model left out
            if dice.one(in: 3) { diary.highlights = refs.filter { _ in dice.one(in: 3) }.map { DiaryItem(text: word($0), refs: [ref($0)]) } }
            if dice.one(in: 3) { diary.decisions = refs.filter { _ in dice.one(in: 3) }.map { DiaryItem(text: word($0), refs: [ref($0)]) } }
            if dice.one(in: 3) { diary.things = refs.filter { _ in dice.one(in: 3) }.map { DiaryName(name: word($0), refs: [ref($0)]) } }
            let day = DayFile(date: date, timeZone: "Asia/Shanghai", dayStartHour: 4, signature: "s", status: .diary,
                              conversations: refs.compactMap { p in cuts[p.id].map { $0.segments[p.uid] }.map {
                                  DayConversation(ref: ref(p), wallStart: $0.wallStart, wallEnd: $0.wallEnd, hash: $0.hash) } },
                              diary: dice.one(in: 5) ? nil : diary, model: "m", createdAt: Fixture.now,
                              leftOut: refs.filter { !seen.contains($0) }.map(ref))
            try FileManager.default.createDirectory(at: DayFile.folder(library: fx.folder, date: date), withIntermediateDirectories: true)
            try day.encoded().write(to: DayFile.url(library: fx.folder, date: date))
        }

        let agent = session()
        var known = Set<Place>()
        /// Conversations that were open while an answer told of their recording
        var wasOpen = Set<Place>()
        /// Conversations whose words an answer kept back, since the agent last read their whole recording
        var kept = Set<Place>()
        var met = Set<UInt32>()
        var log: [String] = []
        func isPrivate(_ p: Place) -> Bool { cuts[p.id]?.segments[p.uid].isPrivate == true }
        func isUnheard(_ p: Place) -> Bool {
            guard let c = cuts[p.id]?.segments[p.uid] else { return false }
            return c.isPrivate || p.id == 5003 && !heartAllowed && c.summary == nil
        }
        func text(_ r: ToolResult) -> String { r.text + String(describing: r.structured) }

        for _ in 0..<20 {
            if let id = waiting.min(), dice.one(in: 6) {
                try transcribe(id)
                log.append("\(id) transcribed")
            }
            let p = places.randomElement(using: &dice)!, id: JSON = .int(Int(p.id))
            var call: (String, [String: JSON]), asked: String?
            switch Int.random(in: 0..<12, using: &dice) {
            case 0...3:
                let label = isPrivate(p) ? ConversationLabel.personal : .private
                XCTAssertTrue(cuts[p.id]?.setLabel(p.uid, label, by: "mac") == true)
                if !waiting.contains(p.id) {
                    try fx.write("segments.json", String(decoding: try XCTUnwrap(cuts[p.id]).encoded(), as: UTF8.self), id: p.id)
                }
                log.append("\(word(p)) \(isPrivate(p) ? "private" : "open")")
                continue
            case 4: call = ("list_recordings", ["limit": .int(Int.random(in: 1...3, using: &dice))])
            case 5: asked = word(p); call = (dice.one(in: 2) ? "list_recordings" : "search_recordings", ["query": .string(word(p))])
            case 6: call = ("search_recordings", ["query": .string(["kilo", "lima", "mike"].randomElement(using: &dice)!)])
            case 7: call = ("get_recording", ["id": id])
            case 8: call = ("get_transcript", dice.one(in: 2) ? ["id": id] : ["id": id, "conversation": .int(p.uid)])
            case 9: call = ("day_overview", ["date": .string(["2026-11-12", "2026-11-13"].randomElement(using: &dice)!)])
            default: call = ("save_summary", ["id": id, "title": "Notes", "replace": true,
                                              "summary": .string("Saved " + known.filter { $0.id == p.id }.map(word).sorted().joined(separator: " "))])
            }
            let answer = try XCTUnwrap(agent.call(call.0, arguments: call.1))
            log.append("\(call.0) \(call.1)\(answer.isError ? " failed" : "")")
            let story = "seed \(seed)\n" + log.joined(separator: "\n")

            if call.0 != "save_summary", !answer.isError {
                // The answer repeats the query, which tells nothing by itself. A hit does.
                let isHit = asked != nil && (answer.structured?["total"]?.number ?? 0) > 0
                let told = places.filter { asked == word($0) ? isHit : text(answer).contains(word($0)) }
                XCTAssertEqual(told.filter(isPrivate).map(word), [], story)
                known.formUnion(told)
                // A to-do tells of every recording that mentions it, also when only its owner matched
                let hit = isHit ? asked.flatMap { owners[$0] } : nil
                let ofTasks = tasks.filter { $0.key == hit || text(answer).contains($0.key) }.flatMap(\.value)
                let now = Set(told.map(\.id) + ofTasks + ids.filter { text(answer).contains("\($0)") })
                met.formUnion(now)
                // Without a transcript nothing is labelled yet, so nobody can tell what the answer kept back
                wasOpen.formUnion(places.filter { now.contains($0.id) && (!isPrivate($0) || waiting.contains($0.id)) })
                // Where the words are hidden, the answer has every conversation's summary, whichever one the agent asked for
                if call.0 == "get_transcript", call.1["conversation"] == nil || p.id == 5003 && !heartAllowed { kept = kept.filter { $0.id != p.id } }
                kept.formUnion(places.filter { text(answer).contains("\($0.id)") && !waiting.contains($0.id) && isUnheard($0) })
            }
            for p in places where isPrivate(p) {
                let span = try XCTUnwrap(cuts[p.id]?.segments[p.uid].span), leftOut = agent.leftOut[p.id]
                if known.contains(p) { XCTAssertFalse(leftOut?.contains(span) ?? false, "\(word(p)) is known. \(story)") }
                if let leftOut, !wasOpen.contains(p) { XCTAssertTrue(leftOut.contains(span), "\(word(p)) was never told of. \(story)") }
            }
            for p in known { XCTAssertNotNil(agent.leftOut[p.id], "\(word(p)) is known. \(story)") }
            for id in ids where !met.contains(id) { XCTAssertNil(agent.leftOut[id], "\(id) was never told of. \(story)") }

            guard call.0 == "save_summary" else { continue }
            if !answer.isError {
                let mayLack = RecordingLibrary(folder: fx.folder).summary(p.id).value?.mayLack ?? []
                let lost = places.filter { $0.id == p.id && (isUnheard($0) || kept.contains($0)) && !mayLack.contains(cuts[$0.id]!.segments[$0.uid].span) }
                XCTAssertEqual(lost.map(word), [], "The summary may lack these. \(story)")
            }
            let reader = session()
            for id in ids {
                let read = text(try XCTUnwrap(reader.call("get_recording", arguments: ["id": .int(Int(id))])))
                XCTAssertEqual(places.filter { isPrivate($0) && read.contains(word($0)) }.map(word), [], "A new agent reads it. \(story)")
            }
        }
    }
}
