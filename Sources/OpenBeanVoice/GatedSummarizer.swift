// SPDX-License-Identifier: Apache-2.0

import Foundation
import OpenBeanLibrary

/// The one way from the user's conversations to a model. The app builds no request from them around it.
///
/// A model outside the device gets no private content. What it writes says at which times private conversations it never
/// saw were (`leftOut`), so that a reader outside the device can tell whether the text is safe for it.
public struct GatedSummarizer: Sendable {
    let base: Summarizer
    public let gate: ModelGate

    public init(_ base: Summarizer) {
        self.base = base
        gate = ModelGate(sendsTextOffDevice: base.backend.sendsTextOffDevice)
    }

    /// Summarizes one conversation. `transcript` holds the whole recording's sentences, while `marked`, `wearer` and
    /// `other` count within the conversation's `spokenLines`.
    ///
    /// Throws `ModelGate.Refusal` for a private conversation, unless the user allowed this one summary (`anyway`).
    public func summarize(_ c: Conversation, transcript: [TimedLine], marked: Set<Int> = [], wearer: Set<Int>? = nil,
                          other: Set<Int> = [], todoCap: Int? = nil, day: CalendarDay? = nil, known: [Todo] = [],
                          anyway: SummaryPermission? = nil) async throws -> ConversationSummarizer.Result {
        guard admits(c, anyway: anyway) || !needsRequest(c, transcript: transcript) else { throw ModelGate.Refusal() }
        return try await ConversationSummarizer(base, todoCap: todoCap)
            .summarize(spoken(c, transcript), marked: marked, wearer: wearer, other: other, day: day, known: known)
    }

    /// Whether the model may read this conversation, by its label or by the user's permission
    public func admits(_ c: Conversation, anyway: SummaryPermission?) -> Bool {
        gate.admits(c) || anyway?.covers(c, by: base.backend) == true
    }

    /// The known to-dos that fit into the request for a conversation's summary. The others aren't sent.
    public func offered(_ known: [Todo]) -> [Todo] { ConversationSummarizer.fitting(known, budget: base.budget / 4) }

    /// Whether a summary of this conversation takes a model. A few words are called a fragment without one.
    public func needsRequest(_ c: Conversation, transcript: [TimedLine]) -> Bool {
        !ConversationSummarizer.isFragment(spoken(c, transcript))
    }

    private func spoken(_ c: Conversation, _ transcript: [TimedLine]) -> [TimedLine] {
        c.spokenLines.filter { transcript.indices.contains($0) }.map { transcript[$0] }
    }

    /// Summarizes a recording from its transcript. `skipped` are the sentences dictated into other apps.
    ///
    /// Throws `ModelGate.Refusal` when nothing but private sentences is left.
    public func summarize(_ transcript: [ConversationFile.Line], skipping skipped: Set<Int>, file: ConversationFile?,
                          progress: (@Sendable (Double) -> Void)? = nil) async throws -> (summary: RecordingSummary, leftOut: [ClosedRange<Double>]?) {
        let withheld = gate.withheld(transcript, file: file)
        let spoken = transcript.indices.filter { !skipped.contains($0) }
        let lines = spoken.filter { !withheld.contains($0) }.map { TimedLine(start: transcript[$0].start, text: transcript[$0].text) }
        if lines.isEmpty, !spoken.isEmpty { throw ModelGate.Refusal() }
        let summary = try await base.summarize(lines, progress: progress)
        // A cut of another transcript can't tell what this one holds
        let fits = file?.transcriptHash == ConversationFile.fingerprint(transcript)
        return (summary, fits ? gate.leftOut(of: file) : nil)
    }

    /// Merges the summaries of a recording's conversations into one. A single summary is taken over without a request.
    ///
    /// Throws `ModelGate.Refusal` when the model may see none of them.
    public func merge(_ file: ConversationFile, transcript: [String]) async throws -> (summary: RecordingSummary, leftOut: [ClosedRange<Double>]?) {
        let hidden = file.segments.filter { !gate.admits($0) }
        let open = file.segments.filter { gate.admits($0) && $0.summary != nil }
        if open.isEmpty, !hidden.isEmpty {
            let own = hidden.compactMap(\.summary)
            if own.count == 1 {
                var others = file
                others.segments.removeAll { $0.summary != nil }
                return (RecordingSummary(own[0]), gate.leftOut(of: others))
            }
            throw own.isEmpty && hidden.allSatisfy { $0.kind != nil } ? Summarizer.Failure.tooShort : ModelGate.Refusal() as any Error
        }
        guard !open.isEmpty else { throw Summarizer.Failure.tooShort }
        let sample = open.flatMap { $0.spokenLines.filter { transcript.indices.contains($0) } }.map { transcript[$0] }.joined().prefix(4000)
        let summary = try await base.merge(open.compactMap(\.summary).map(RecordingSummary.init), languageSample: String(sample)).0
        return (summary, gate.leftOut(of: file))
    }

    /// Writes a day's diary. The lines about private conversations come from their finished summaries, without a model.
    /// `languageSample` tells which language to write in and is never sent.
    public func diary(_ inputs: [DiaryWriter.Input], private hidden: Set<ConversationRef>,
                      languageSample: String) async throws -> (output: DiaryWriter.Output, leftOut: [ConversationRef]?) {
        let writer = DiaryWriter(base)
        let kept = inputs.filter { gate.admits(isPrivate: hidden.contains($0.ref)) }
        guard kept.count < inputs.count else { return (try await writer.write(inputs, languageSample: languageSample), nil) }
        var out = try await writer.write(kept, languageSample: languageSample)
        if !DiaryWriter.isBrief(inputs) {
            out.status = .diary
            out.diary = Self.adding(inputs.filter { hidden.contains($0.ref) }, to: out.diary ?? Diary(), of: inputs)
        }
        return (out, hidden.intersection(inputs.map(\.ref)).sorted())
    }

    private static func adding(_ hidden: [DiaryWriter.Input], to diary: Diary, of all: [DiaryWriter.Input]) -> Diary {
        var d = diary
        for i in DiaryWriter.usable(hidden) {
            guard let s = i.summary else { continue }
            let line = s.keyPoints.first ?? s.summary
            if !line.isEmpty { d.highlights.append(DiaryItem(text: line, refs: [i.ref], mine: s.speaker(ofKeyPoint: 0).flatMap(\.isMe))) }
            d.decisions += s.decisions.filter { text in !s.todos.contains { TextSimilarity.similar($0, text) } }
                .map { DiaryItem(text: $0, refs: [i.ref]) }
        }
        let use = DiaryWriter.usable(all)
        d.people = Array(DiaryWriter.names(use) { $0.people }.prefix(DiaryWriter.maxPeople))
        d.things = Array(DiaryWriter.names(use) { $0.things }.prefix(DiaryWriter.maxThings))
        return d
    }
}

private extension Speaker {
    var isMe: Bool? {
        switch self {
        case .me: return true
        case .other: return false
        case .unknown: return nil
        }
    }
}

public extension RecordingSummary {
    /// A recording with one conversation has that conversation's summary
    init(_ s: ConversationSummary) {
        self.init(title: s.title, summary: s.summary, keyPoints: s.keyPoints, actionItems: s.todos)
    }
}
