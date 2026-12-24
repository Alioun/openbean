// SPDX-License-Identifier: Apache-2.0

import OpenBeanLibrary
@testable import OpenBeanVoice
import XCTest

/// Answers every request and keeps what it was sent
private final class RecordingBackend: LLMBackend, @unchecked Sendable {
    let sendsTextOffDevice: Bool
    private let lock = NSLock()
    private var kept: [LLMRequest] = []
    var requests: [LLMRequest] { lock.withLock { kept } }
    /// Everything that went out: prompts, texts and the ids and choices in the reply's shape
    var sent: String { requests.map { "\($0.system)\n\($0.user)\n\(String(describing: $0.shape))" }.joined(separator: "\n") }

    init(offDevice: Bool) { sendsTextOffDevice = offDevice }

    let modelName = "recorder", defaultTimeout: TimeInterval = 5, promptOverhead = 0, tokenEstimateSlack = 1.0
    var preferredMaxOutput: Int? { nil }
    func check() async -> LLMService.Status { .ok }
    func contextLength() async -> Int? { nil }
    func open(timeout: TimeInterval) -> any LLMChannel { Channel(owner: self) }

    struct Channel: LLMChannel {
        let owner: RecordingBackend
        func complete(_ r: LLMRequest) async throws -> LLMReply {
            owner.lock.withLock { owner.kept.append(r) }
            return LLMReply(text: #"""
            {"title":"Shop","summary":"They planned the shop.","kind":"conversation","label":"work","key_points":["The shop opens in May"],
             "decisions":[],"todos":[],"action_items":[],"overview":"The shop was planned.",
             "highlights":[{"text":"The shop opens in May","refs":["S1"]}]}
            """#, finishReason: "stop")
        }
    }
}

/// No word of a private conversation reaches a model outside the device, on any way from conversations to a request.
/// Every private text here carries the word "zebra".
final class PrivateContentTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_797_000_000)
    private let cloud = RecordingBackend(offDevice: true), local = RecordingBackend(offDevice: false)

    /// Conversation 0 is about the shop, 1 is private, 2 is about the garden. Sentence 6 of the private one was dictated.
    private let lines: [ConversationFile.Line] = {
        let texts = ["The coffee shop needs a new counter before it opens in May, so we have to call the carpenter this week.",
                     "I will ask the carpenter for a quote and send it to Priya by Wednesday, then we can decide together.",
                     "The rent for the shop is two thousand a month and the contract runs for five years from the first of May.",
                     "The zebra clinic called about the results, and doctor Zebrawitz wants to see me again on Monday morning.",
                     "Please don't tell anyone about the zebra results yet, not even the family, until I have talked to the doctor.",
                     "I will book the zebra appointment tomorrow, and I will take the day off so that nobody at work asks about it.",
                     "Dictated zebra note.",
                     "The tomatoes in the garden need more water in July, and the fence at the back should be painted this summer."]
        let starts: [Double] = [0, 12, 24, 1000, 1012, 1024, 1036, 3000]
        return zip(starts, texts).map { .init(start: $0, end: $0 + 10, text: $1) }
    }()

    private func file(_ change: (inout ConversationFile) -> Void = { _ in }) -> ConversationFile {
        var f = ConversationFile.build(lines, recordingStart: t0, wallApprox: false, voiceTyping: [6])
        XCTAssertEqual(f.segments.count, 3)
        for i in f.segments.indices {
            f.segments[i].kind = "conversation"
            let word = i == 1 ? "zebra" : i == 0 ? "shop" : "garden"
            f.segments[i].summary = ConversationSummary(title: "The \(word)", summary: "They talked about the \(word).",
                                                        keyPoints: ["A fact about the \(word)"], decisions: ["Settled the \(word)"],
                                                        todos: ["Call about the \(word)"], people: ["Mr \(word)"], things: ["\(word) house"])
        }
        f.segments[1].label = AppliedLabel(.private, source: .manual, at: t0, by: "mac")
        change(&f)
        return f
    }

    private func gated(_ backend: RecordingBackend) -> GatedSummarizer { GatedSummarizer(Summarizer(backend: backend)) }
    private var timed: [TimedLine] { lines.map { TimedLine(start: $0.start, text: $0.text) } }

    private func assertNothingPrivate(_ line: UInt = #line) {
        XCTAssertFalse(cloud.sent.lowercased().contains("zebra"), "private words went out: \(cloud.sent)", line: line)
    }

    private func assertRefused(_ line: UInt = #line, _ work: () async throws -> Void) async {
        do {
            try await work()
            XCTFail("not refused", line: line)
        } catch { XCTAssertEqual(error as? ModelGate.Refusal, ModelGate.Refusal(), "\(error)", line: line) }
    }

    // MARK: One conversation

    func testAPrivateConversationGoesOnlyToALocalModel() async throws {
        let f = file()
        await assertRefused { _ = try await self.gated(self.cloud).summarize(f.segments[1], transcript: self.timed) }
        XCTAssertEqual(cloud.requests.count, 0)
        for i in [0, 2] { _ = try? await gated(cloud).summarize(f.segments[i], transcript: timed) }
        assertNothingPrivate()

        let r = try await gated(local).summarize(f.segments[1], transcript: timed)
        XCTAssertNotNil(r.summary)
        XCTAssertTrue(local.sent.contains("zebra clinic"))
    }

    func testTheUserCanAllowOneSummary() async throws {
        let c = file().segments[1]
        let r = try await gated(cloud).summarize(c, transcript: timed, anyway: SummaryPermission(c, of: 1, by: cloud))
        XCTAssertNotNil(r.summary)
        XCTAssertTrue(cloud.sent.contains("zebra clinic"))
        XCTAssertFalse(cloud.sent.contains("Dictated"))
    }

    func testAPermissionEndsWhenTheConversationChanges() async throws {
        let f = file()
        let allowed = SummaryPermission(f.segments[1], of: 1, by: cloud)
        var grown = f.segments[1]
        grown.hash = "another text"
        for c in [grown, file { $0.segments[0].label = $0.segments[1].label }.segments[0]] {
            await assertRefused { _ = try await self.gated(self.cloud).summarize(c, transcript: self.timed, anyway: allowed) }
        }
        XCTAssertEqual(cloud.requests.count, 0)
        let r = try await gated(local).summarize(grown, transcript: timed, anyway: allowed)
        XCTAssertNotNil(r.summary, "a model on the device needs no permission")
    }

    func testAPermissionEndsWhenTheServiceOrItsModelChanges() throws {
        let c = file().segments[1]
        func server(_ host: String, _ model: String) throws -> LLMService {
            LLMService(endpoint: try XCTUnwrap(URL(string: "https://\(host)/v1")), model: model)
        }
        let allowed = SummaryPermission(c, of: 1, by: try server("a.example", "small"))
        XCTAssertTrue(allowed.covers(c, by: try server("a.example", "small")))
        XCTAssertFalse(allowed.covers(c, by: try server("a.example", "large")))
        XCTAssertFalse(allowed.covers(c, by: try server("b.example", "small")))
        XCTAssertFalse(allowed.covers(c, by: cloud))
    }

    func testAnAgentThatOnlyNowNamesItsModelIsStillTheChosenOne() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let c = file().segments[1], agent = AgentBridge(library: folder)
        let lastModel = AgentBridge.ModelBox.shared(for: agent.queue.folder)
        let before = SummaryPermission(c, of: 1, by: agent)
        lastModel.value = "model-a"
        XCTAssertTrue(before.covers(c, by: agent))
        let after = SummaryPermission(c, of: 1, by: agent)
        lastModel.value = "model-b"
        XCTAssertFalse(after.covers(c, by: agent))
    }

    func testAnUnreadableLabelCountsAsPrivate() async throws {
        let f = file { $0.segments[1].label = .unreadable }
        await assertRefused { _ = try await self.gated(self.cloud).summarize(f.segments[1], transcript: self.timed) }
    }

    // MARK: A whole recording

    func testARecordingSummaryLeavesPrivateSentencesOut() async throws {
        let (_, leftOut) = try await gated(cloud).summarize(lines, skipping: [6], file: file())
        XCTAssertEqual(leftOut, [1000...1034])
        XCTAssertTrue(cloud.sent.contains("carpenter"))
        XCTAssertTrue(cloud.sent.contains("tomatoes"))
        assertNothingPrivate()

        let whole = try await gated(local).summarize(lines, skipping: [6], file: file())
        XCTAssertNil(whole.leftOut)
        XCTAssertTrue(local.sent.contains("zebra clinic"))
    }

    func testARecordingWhoseLabelsDontFitIsNotSent() async throws {
        var other = lines
        other[0].text = "Changed after the cut"
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("segments.json")
        try Data("{ broken".utf8).write(to: url)
        for (transcript, f) in [(other, file()), (lines, ConversationFile.load(url)), (Array(lines[3...5]), file())] {
            await assertRefused { _ = try await self.gated(self.cloud).summarize(transcript, skipping: [], file: f) }
        }
        XCTAssertEqual(cloud.requests.count, 0)
    }

    func testARecordingWithoutPrivateLabelsIsSentAsBefore() async throws {
        let f = file { $0.segments[1].label = AppliedLabel(.work, source: .summarizer, at: self.t0, by: "m") }
        let before = RecordingBackend(offDevice: true)
        _ = try await Summarizer(backend: before).summarize(timed)
        for file in [f, nil] {
            let backend = RecordingBackend(offDevice: true)
            let r = try await gated(backend).summarize(lines, skipping: [], file: file)
            XCTAssertNil(r.leftOut)
            XCTAssertEqual(backend.sent, before.sent)
        }
    }

    // MARK: The merged summary

    func testTheMergedSummaryLeavesPrivateConversationsOut() async throws {
        let texts = lines.map(\.text)
        let (_, leftOut) = try await gated(cloud).merge(file(), transcript: texts)
        XCTAssertEqual(leftOut, [1000...1034])
        XCTAssertEqual(cloud.requests.count, 1)
        XCTAssertTrue(cloud.sent.contains("garden"))
        assertNothingPrivate()

        _ = try await gated(local).merge(file(), transcript: texts)
        XCTAssertTrue(local.sent.contains("the zebra"))
    }

    /// The recording was transcribed again without the private speech. What any model writes now is free of it.
    func testSummariesAfterThePrivateSpeechIsGoneSaySo() async throws {
        let rest = Array(lines[0..<3] + lines[7...])
        var f = ConversationFile.build(rest, recordingStart: t0, wallApprox: false, previous: file())
        for i in f.segments.indices { f.segments[i].summary = ConversationSummary(title: "Part \(i)", summary: "They talked.") }
        XCTAssertEqual(f.segments.count, 2)
        for backend in [cloud, local] {
            let leftOut = try await gated(backend).summarize(rest, skipping: [], file: f).leftOut
            XCTAssertEqual(leftOut, [1000...1034])
            let merged = try await gated(backend).merge(f, transcript: rest.map(\.text)).leftOut
            XCTAssertEqual(merged, [1000...1034])
        }
        // The speech is back, but the conversations aren't cut again yet
        let early = try await gated(local).summarize(lines, skipping: [], file: f).leftOut
        XCTAssertNil(early)
    }

    func testAnOnlySummaryIsTakenOverWithoutARequest() async throws {
        let only = file { $0.segments = [$0.segments[1]] }
        let r = try await gated(cloud).merge(only, transcript: lines.map(\.text))
        XCTAssertEqual(r.summary.title, "The zebra")
        XCTAssertNil(r.leftOut, "it isn't free of private content")
        // The user allowed a summary of one of two private conversations
        let two = file {
            $0.segments = Array($0.segments[0...1])
            $0.segments[0].label = $0.segments[1].label
            $0.segments[0].summary = nil
        }
        let one = try await gated(cloud).merge(two, transcript: lines.map(\.text))
        XCTAssertEqual(one.summary.title, "The zebra")
        XCTAssertEqual(one.leftOut, [two.segments[0].span])
        XCTAssertFalse(two.isFreeOfPrivate(leavingOut: one.leftOut))
        XCTAssertEqual(cloud.requests.count, 0)
        let hidden = file { for i in $0.segments.indices { $0.segments[i].label = $0.segments[1].label } }
        await assertRefused { _ = try await self.gated(self.cloud).merge(hidden, transcript: self.lines.map(\.text)) }
        XCTAssertEqual(cloud.requests.count, 0)
    }

    // MARK: The diary

    private func inputs(_ f: ConversationFile, chars: Int = 400) -> [DiaryWriter.Input] {
        f.segments.map {
            .init(ref: ConversationRef(recording: 1, uid: $0.uid), wallStart: $0.wallStart, wallEnd: $0.wallEnd, kind: $0.kind,
                  summary: $0.summary, chars: chars, marks: $0.isPrivate ? ["Marked zebra words"] : [])
        }
    }

    func testTheDiaryGetsNoPrivateContentAndOpenBeanAddsItsLines() async throws {
        let hidden = ConversationRef(recording: 1, uid: 1)
        let (out, leftOut) = try await gated(cloud).diary(inputs(file()), private: [hidden], languageSample: "zebra zebra")
        XCTAssertEqual(leftOut, [hidden])
        XCTAssertTrue(cloud.sent.contains("garden"))
        assertNothingPrivate()
        let d = try XCTUnwrap(out.diary)
        XCTAssertEqual(d.overview, "The shop was planned.")
        XCTAssertEqual(d.highlights.filter { $0.refs == [hidden] }.map(\.text), ["A fact about the zebra"])
        XCTAssertEqual(d.decisions.filter { $0.refs == [hidden] }.map(\.text), ["Settled the zebra"])
        XCTAssertEqual(d.people.first { $0.name == "Mr zebra" }?.refs, [hidden])
        XCTAssertEqual(d.things.map(\.name), ["shop house", "zebra house", "garden house"])

        _ = try await gated(local).diary(inputs(file()), private: [hidden], languageSample: "")
        XCTAssertTrue(local.sent.contains("Marked zebra words"))
    }

    func testADayWithOnlyPrivateConversationsNeedsNoModel() async throws {
        let f = file { for i in $0.segments.indices { $0.segments[i].label = $0.segments[1].label } }
        let all = Set(inputs(f).map(\.ref))
        let (out, _) = try await gated(cloud).diary(inputs(f), private: all, languageSample: "")
        XCTAssertEqual(cloud.requests.count, 0)
        XCTAssertEqual(out.status, .diary)
        XCTAssertNil(out.diary?.overview)
        XCTAssertEqual(out.diary?.highlights.count, 3)
        let brief = try await gated(cloud).diary(inputs(f, chars: 10), private: all, languageSample: "")
        XCTAssertEqual(brief.output.status, .brief)
        XCTAssertNil(brief.output.diary)
    }

    func testADayWithoutPrivateConversationsIsSentAsBefore() async throws {
        let before = RecordingBackend(offDevice: true)
        _ = try await DiaryWriter(Summarizer(backend: before)).write(inputs(file()), languageSample: "words")
        let r = try await gated(cloud).diary(inputs(file()), private: [], languageSample: "words")
        XCTAssertNil(r.leftOut)
        XCTAssertEqual(cloud.sent, before.sent)
    }

    // MARK: Known to-dos

    /// The request that carries to-dos is built from `TodoStore.candidates` and `GatedSummarizer`, as the app does it.
    func testNoPrivateTodoIsOfferedToAnotherConversation() async throws {
        let library = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: library.appendingPathComponent("1"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: library) }
        let f = file()
        try f.encoded().write(to: library.appendingPathComponent("1/segments.json"))
        let store = TodoStore(library: library)
        for (uid, text) in [(0, "Call the carpenter"), (1, "Call the zebra clinic")] {
            try store.reconcile([TodoReport(text: text)], from: .init(place: .conversation(ConversationRef(recording: 1, uid: uid)),
                                                                      at: t0 + Double(uid) * 1000, conversations: [0, 1, 2]))
        }
        let later = TodoMatching.Source(place: .conversation(ConversationRef(recording: 1, uid: 2)), at: t0 + 3000, conversations: [0, 1, 2])
        let summarizer = gated(cloud)
        var long = f.segments[0]
        long.uid = 2
        _ = try await summarizer.summarize(long, transcript: timed, known: store.candidates(for: later, isPrivate: true, gate: summarizer.gate))
        XCTAssertTrue(cloud.sent.contains("Call the carpenter"))
        assertNothingPrivate()
        for isPrivate in [false, true] {
            _ = try await gated(local).summarize(long, transcript: timed,
                                                 known: store.candidates(for: later, isPrivate: isPrivate, gate: gated(local).gate))
            XCTAssertFalse(local.sent.contains("Call the zebra clinic"), "its summary could repeat it, and the user can make it public later")
        }
        let again = TodoMatching.Source(place: .conversation(ConversationRef(recording: 1, uid: 1)), at: t0 + 1000, conversations: [0, 1, 2])
        _ = try await gated(local).summarize(long, transcript: timed,
                                             known: store.candidates(for: again, isPrivate: true, gate: gated(local).gate))
        XCTAssertTrue(local.sent.contains("Call the zebra clinic"), "its own")
    }

    // MARK: Taking a request back

    /// The app cancels the running request when the user marks one of its conversations private.
    func testACancelledRequestSendsNothingMore() async throws {
        let f = file(), transcript = timed, summarizer = gated(cloud)
        let task = Task {
            while !Task.isCancelled { await Task.yield() }
            return try await summarizer.summarize(f.segments[0], transcript: transcript)
        }
        task.cancel()
        do { _ = try await task.value; XCTFail("it went out") } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
        XCTAssertEqual(cloud.requests.count, 0)
    }

    func testAFewWordsNeedNoModel() async throws {
        let short = [ConversationFile.Line(start: 0, end: 2, text: "Yes, sure.")]
        var c = ConversationFile.build(short, recordingStart: t0, wallApprox: false).segments[0]
        c.label = AppliedLabel(.private, source: .manual, at: t0, by: "mac")
        let words = short.map { TimedLine(start: $0.start, text: $0.text) }
        XCTAssertFalse(gated(cloud).needsRequest(c, transcript: words))
        let r = try await gated(cloud).summarize(c, transcript: words)
        XCTAssertEqual(r.kind, "fragment")
        XCTAssertEqual(cloud.requests.count, 0)
    }

    // MARK: Which backends count

    func testEveryBackendSaysWhetherItIsLocal() throws {
        func off(_ b: any LLMBackend) -> Bool { GatedSummarizer(Summarizer(backend: b)).gate.sendsTextOffDevice }
        XCTAssertTrue(off(LLMService(endpoint: URL(string: "https://api.example.com/v1")!)))
        XCTAssertFalse(off(LLMService(endpoint: URL(string: "http://127.0.0.1:8080/v1")!)))
        XCTAssertFalse(off(LLMService(endpoint: URL(string: "http://192.168.1.20:8080/v1")!)))
        XCTAssertTrue(off(AgentBridge(library: FileManager.default.temporaryDirectory)))
        XCTAssertTrue(off(CLIBackend(.claudeCode)))
        XCTAssertTrue(off(CLIBackend(.codex)))
        XCTAssertFalse(off(OnDeviceLLM()))
    }
}

/// The question about work or personal, asked in the summary's own request
final class LabelGuessTests: XCTestCase {
    private let lines = (0..<6).map { TimedLine(start: Double($0) * 10, text: "We have to finish the counter of the coffee shop before May.") }

    private func guess(_ field: String, budget: Int = Summarizer.defaultBudget) async throws -> (ConversationLabel?, [[String: Any]]) {
        let stub = try StubServer { _ in #"{"title":"Counter","summary":"They planned the counter.","kind":"conversation"\#(field)}"# }
        defer { stub.stop() }
        let r = try await ConversationSummarizer(Summarizer(service: LLMService(endpoint: stub.url), budget: budget, timeout: 10)).summarize(lines)
        return (r.label, stub.requests)
    }

    func testOnlyAClearAnswerMeansWork() async throws {
        for (field, label) in [(#","label":"work""#, ConversationLabel.work), (#","label":"Work""#, .work), (#","label":"personal""#, .personal),
                               (#","label":"private""#, .personal), (#","label":"unsure""#, .personal), ("", .personal), (#","label":3"#, .personal)] {
            let (got, requests) = try await guess(field)
            XCTAssertEqual(got, label, field)
            XCTAssertEqual(requests.count, 1)
        }
    }

    func testEveryPromptAsksAndNoneOffersPrivate() {
        for cap in [nil, 3] {
            let prompts = [ConversationSummarizer.segmentPrompt(cap), ConversationSummarizer.partPrompt(cap), ConversationSummarizer.mergePrompt(cap)]
                + [WearerVoice.you, .neutral].flatMap {
                    [ConversationSummarizer.labelledSegmentPrompt($0, cap), ConversationSummarizer.labelledPartPrompt($0, cap),
                     ConversationSummarizer.labelledMergePrompt($0, cap)]
                }
            for p in prompts {
                XCTAssertEqual(p.components(separatedBy: "- label: ").count, 2)
                XCTAssertTrue(p.contains(#""label": "personal""#))
                XCTAssertFalse(p.contains("private"))
            }
        }
    }

    func testAFragmentHasNoGuess() async throws {
        let r = try await ConversationSummarizer(Summarizer(service: LLMService(endpoint: URL(string: "http://127.0.0.1:1")!)))
            .summarize([TimedLine(start: 0, text: "Hello.")])
        XCTAssertNil(r.label)
    }

    func testTheMergeOfALongConversationSeesEachPartsGuess() {
        var p = ConversationSummarizer.Parsed()
        p.label = .work
        XCTAssertTrue(ConversationSummarizer.render(p, index: 1).contains("\nLabel: work"))
    }
}
