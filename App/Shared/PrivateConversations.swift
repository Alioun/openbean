// SPDX-License-Identifier: Apache-2.0

import Foundation
import OpenBeanLibrary
import OpenBeanVoice

/// Labels as the user sets them, and what follows from a private one: requests stop, notes are written again.
extension NoteService {
    /// The user's label for a conversation. Returns false when it couldn't be saved, and then nothing changes.
    func setLabel(_ ref: ConversationRef, _ label: ConversationLabel) -> Bool {
        guard let library else { return false }
        let wasPrivate = library.conversations.isPrivate(ref)
        guard library.conversations.setLabel(ref, label, by: settings.deviceID) else {
            Log.write("标签没改成 \(ref)：这段不在了，或 segments.json 读不出来、写不进去")
            return false
        }
        vault.changed(ref.recording)
        let isPrivate = label == .private
        guard isPrivate != wasPrivate else { return true }
        Log.write("对话 \(ref) \(isPrivate ? "标成私密" : "不再私密")，重写笔记")
        if isPrivate { library.stopCloudUpload(ref.recording) }
        rewriteNotes(touching: ref.recording)
        return true
    }

    /// Writes the notes that OpenBean wrote about this recording and the user hasn't edited again, as the labels are now
    func rewriteNotes(touching id: UInt32) {
        writeNote(id, mode: .refresh)
        diary.rewriteNotes(touching: id)
    }

    /// Whether a conversation's text already went to a cloud service, as far as this device knows
    func wasSent(_ c: Conversation, of id: UInt32) -> Bool {
        if c.sentOffDevice == true || library?.conversations.file(id)?.uploaded == true { return true }
        // Older versions kept an upload only in the transcript
        if library?.transcript(id).contains(where: { $0.cloudTranscribed == true }) == true { return true }
        // Summaries from before OpenBean kept track name only their model. A few words were no request then either.
        guard let backend, backend.sendsTextOffDevice, c.kind == nil || c.summary != nil else { return false }
        if c.knowsSent != true, c.summaryModel == backend.modelName { return true }
        return !leavesOut(c, id) && untrackedModel(id) == backend.modelName
    }

    /// No summary covers this conversation
    func lacksSummary(_ c: Conversation, of id: UInt32) -> Bool {
        c.kind == nil && leavesOut(c, id)
    }

    /// A private conversation without a summary, while the chosen model runs outside the device
    func canSummarizeAnyway(_ c: Conversation, of id: UInt32) -> Bool {
        c.isPrivate && lacksSummary(c, of: id) && backend?.sendsTextOffDevice == true
    }

    /// Every conversation of this recording is private and waits for a model on the device or for the user's permission
    func waitsForPermission(_ id: UInt32) -> Bool {
        let spoken = library?.conversations.conversations(id).filter { $0.kind == nil } ?? []
        return !spoken.isEmpty && spoken.allSatisfy { canSummarizeAnyway($0, of: id) }
    }

    /// The user allows one summary of this private conversation, by the service chosen now. Later ones leave it out again.
    func summarizeAnyway(_ ref: ConversationRef) {
        let id = ref.recording
        guard summarizing[id] == nil, let backend, let c = library?.conversations.conversation(ref) else { return }
        let allowed = SummaryPermission(c, of: id, by: backend)
        begin(id)
        enqueue { [weak self] in
            guard let self else { return }
            await self.runAnyway(allowed)
            self.rewriteNotes(touching: id)
            self.vault.changed(id)
        }
    }

    /// The notes OpenBean wrote that still quote a private conversation of this recording: the user edited them, they are in
    /// a folder it no longer writes to, or it couldn't rewrite them. Also the transcripts that may have private speech.
    func notesQuotingPrivate(_ id: UInt32) -> [URL] {
        guard let library, let r = library.recordings.first(where: { $0.id == id }), let file = library.conversations.file(id),
              file.holdsPrivate else { return [] }
        let segments = library.transcript(id)
        let hidden = file.privateLines(in: segments.map { .init(start: $0.start, end: $0.end, text: $0.text) })
        func quotes(private wanted: Bool) -> [NoteRules.Quote] {
            let lines = segments.indices.filter { hidden.contains($0) == wanted }.flatMap { NoteRules.Quote.all(segments[$0]) }
            // Marks quote the text with its filler words, whatever the setting is
            let marks = [segments.map(\.text), segments.map { $0.raw ?? $0.text }].flatMap { wording in
                DiaryMark.collect(recording: id, recordingStart: r.start, conversations: file.segments.filter { $0.isPrivate == wanted },
                                  spans: segments.map { ($0.start, $0.end) }, texts: segments.map(\.text), wording: wording)
            }
            return lines + marks.map { .init($0) }
        }
        let own = quotes(private: true), others = quotes(private: false)
        var seen = Set<String>()
        let now = noteText(r, in: library)
        let written = notePaths(id).map { (path: $0, now: now) } + diary.writtenNotes(touching: id)
        return written.filter { seen.insert($0.path).inserted }.filter {
            guard let text = try? String(contentsOfFile: $0.path, encoding: .utf8) else { return false }
            return NoteRules.holds(note: text, now: $0.now, private: own, others: others,
                                   privateTimes: file.privateSpans ?? [0...Double.infinity])
        }.map { URL(fileURLWithPath: $0.path) } + vault.transcriptsLeft(of: id)
    }
}
