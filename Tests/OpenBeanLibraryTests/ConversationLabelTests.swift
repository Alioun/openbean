// SPDX-License-Identifier: Apache-2.0

@testable import OpenBeanLibrary
import XCTest

final class ConversationLabelTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_797_586_500)
    private func label(_ value: ConversationLabel, _ source: LabelSource = .manual, after s: Double = 0, by: String = "mac") -> AppliedLabel {
        AppliedLabel(value, source: source, at: t0 + s, by: by)
    }

    /// Each talk is a run of 8-second sentences.
    private func talk(_ start: Double, _ count: Int, _ word: String = "tax") -> [ConversationFile.Line] {
        (0..<count).map { .init(start: start + Double($0) * 10, end: start + Double($0) * 10 + 8, text: "\(word) \($0)") }
    }

    private func build(_ lines: [ConversationFile.Line], previous: ConversationFile? = nil, hardGap: Double = 300) -> ConversationFile {
        ConversationFile.build(lines, recordingStart: t0, wallApprox: false, params: Segmenter.Params(hardGap: hardGap), previous: previous)
    }

    // MARK: Who wins

    func testLatestManualLabelWinsThenRulesThenTheSummarizer() {
        let guess = label(.work, .summarizer), rule = label(.private, .rule("Doctor")), mine = label(.personal)
        XCTAssertEqual(AppliedLabel.resolve(nil, guess), guess)
        XCTAssertEqual(AppliedLabel.resolve(guess, rule), rule)
        XCTAssertEqual(AppliedLabel.resolve(rule, mine), mine)
        XCTAssertEqual(AppliedLabel.resolve(mine, label(.work, .summarizer, after: 99)), mine)
        XCTAssertEqual(AppliedLabel.resolve(mine, label(.work, .rule("Office"), after: 99)), mine)
        XCTAssertEqual(AppliedLabel.resolve(rule, label(.work, .summarizer, after: 99)), rule)
        let later = label(.private, after: 10, by: "vault")
        XCTAssertEqual(AppliedLabel.resolve(mine, later), later)
        XCTAssertEqual(AppliedLabel.resolve(later, mine), later, "an older manual label arrives late")
        let again = label(.personal, .summarizer, after: 5)
        XCTAssertEqual(AppliedLabel.resolve(guess, again), again)
    }

    // MARK: On disk

    func testLabelSurvivesTheFile() throws {
        var f = build(talk(0, 6) + talk(1000, 6) + talk(2000, 6))
        f.segments[0].label = label(.private)
        f.segments[1].label = label(.work, .rule("Office"))
        f.segments[1].sentOffDevice = true
        let back = try JSONDecoder().decode(ConversationFile.self, from: f.encoded())
        XCTAssertEqual(back, f)
        XCTAssertNil(back.segments[2].label)
        XCTAssertFalse(back.segments[2].isPrivate)
    }

    func testOldFileHasNoPrivateConversation() throws {
        let json = #"{"version":1,"segments":[{"index":0,"from":0,"to":2}]}"#
        let f = try JSONDecoder().decode(ConversationFile.self, from: Data(json.utf8))
        XCTAssertNil(f.segments[0].label)
        XCTAssertFalse(f.holdsPrivate)
        XCTAssertTrue(f.privateLines(in: talk(0, 2)).isEmpty)
    }

    func testUnreadableLabelCountsAsPrivateUntilTheUserSetsOne() throws {
        let time = #""start":0,"end":9,"wallStart":"2026-11-12T01:00:00Z","wallEnd":"2026-11-12T01:00:09Z""#
        for broken in [#""secret""#, #"{"value":"hush","source":"manual"}"#, #"{"value":"work","source":"moon"}"#, "7", "null"] {
            let json = #"{"version":1,"segments":[{"index":0,"from":0,"to":2,"# + time + #","label":"# + broken + "}]}"
            let f = try JSONDecoder().decode(ConversationFile.self, from: Data(json.utf8))
            XCTAssertEqual(f.segments[0].label, .unreadable, broken)
            XCTAssertTrue(f.holdsPrivate)
            XCTAssertTrue(AppliedLabel.resolve(f.segments[0].label, label(.work, .summarizer)).value == .private)
            XCTAssertEqual(AppliedLabel.resolve(f.segments[0].label, label(.work)).value, .work)
        }
    }

    func testDamagedFileCountsAsPrivate() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("segments.json")
        XCTAssertNil(ConversationFile.load(url), "never cut")

        let lines = talk(0, 6) + talk(1000, 6)
        var good = build(lines)
        good.segments[1].label = label(.work)
        try good.encoded().write(to: url)
        XCTAssertEqual(ConversationFile.load(url), good)

        try Data("{ cut off".utf8).write(to: url)
        let broken = try XCTUnwrap(ConversationFile.load(url))
        XCTAssertEqual(broken.damage, .broken)
        XCTAssertEqual(broken.privateLines(in: lines), Set(lines.indices))
        XCTAssertTrue(build(lines, previous: broken).segments.allSatisfy(\.isPrivate))

        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: good.encoded()) as? [String: Any])
        var segments = try XCTUnwrap(json["segments"] as? [[String: Any]])
        segments[0]["to"] = "x"
        json["segments"] = segments
        try JSONSerialization.data(withJSONObject: json).write(to: url)
        let partly = try XCTUnwrap(ConversationFile.load(url))
        XCTAssertEqual(partly.damage, .broken)
        XCTAssertTrue(partly.isPrivate(uid: 0))
        XCTAssertFalse(partly.isCurrent(transcriptHash: good.transcriptHash, params: good.params))
        XCTAssertEqual(build(lines, previous: partly).segments.map(\.label), [.unreadable, label(.work)])

        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: url.path)
        XCTAssertEqual(ConversationFile.load(url)?.damage, .unreadable)
    }

    /// Privacy goes by time, so a private conversation without a readable one must not pass for a sound file.
    func testAPrivateConversationWithoutAReadableTimeDamagesTheFile() throws {
        let lines = talk(0, 6) + talk(1000, 6)
        var good = build(lines)
        good.segments[1].label = label(.private)
        let whole = try XCTUnwrap(JSONSerialization.jsonObject(with: good.encoded()) as? [String: Any])
        func read(_ part: Int, _ change: (inout [String: Any]) -> Void) throws -> ConversationFile {
            var json = whole, segments = try XCTUnwrap(json["segments"] as? [[String: Any]])
            change(&segments[part])
            json["segments"] = segments
            return try JSONDecoder().decode(ConversationFile.self, from: JSONSerialization.data(withJSONObject: json))
        }
        // The word list changed a word, so the cut can't tell the conversation by its text
        var corrected = lines
        corrected[8].text += "!"
        for key in ["start", "end", "wallStart", "wallEnd"] {
            for value in ["x", nil] as [String?] {
                let f = try read(1) { $0[key] = value }
                XCTAssertEqual(f.damage, .broken, key)
                XCTAssertEqual(f.privateLines(in: lines), Set(lines.indices), key)
                XCTAssertTrue(build(corrected, previous: f).segments[1].isPrivate, key)
                XCTAssertNil(try read(0) { $0[key] = value }.damage, "a public conversation without a \(key)")
            }
        }
        XCTAssertEqual(try read(1) { $0["end"] = 1 }.damage, .broken, "it ends before it starts")
    }

    /// Without them, dictated words at a private time would look public, and words that were sent as if they stayed here.
    func testAFieldAboutTheWholeRecordingThatCantBeReadDamagesTheFile() throws {
        let lines = talk(0, 6) + talk(1000, 6)
        var good = build(lines)
        good.segments[1].label = label(.private)
        let whole = try XCTUnwrap(JSONSerialization.jsonObject(with: good.encoded()) as? [String: Any])
        func read(_ change: [String: Any]) throws -> ConversationFile {
            try JSONDecoder().decode(ConversationFile.self, from: JSONSerialization.data(withJSONObject: whole.merging(change) { $1 }))
        }
        XCTAssertNil(try read(["voiceTyping": [6], "uploaded": true, "sentTimes": [[0, 58]]]).damage)
        for (key, value) in ["voiceTyping": [6, "x"], "uploaded": "x", "sentTimes": [[0, "x"]], "unheard": "x"] as [String: Any] {
            for value in [value, NSNull()] {
                let f = try read([key: value])
                XCTAssertEqual(f.damage, .broken, "\(key): \(value)")
                XCTAssertEqual(f.privateLines(in: lines), Set(lines.indices), "\(key): \(value)")
            }
        }
    }

    // MARK: A new cut

    private func labelled(_ lines: [ConversationFile.Line], _ labels: [AppliedLabel?]) -> ConversationFile {
        var f = build(lines)
        XCTAssertEqual(f.segments.count, labels.count)
        for (i, l) in labels.enumerated() { f.segments[i].label = l }
        return f
    }

    func testAnUnchangedOrRewordedConversationKeepsItsLabel() {
        let old = labelled(talk(0, 6) + talk(1000, 6), [label(.work), label(.private)])
        XCTAssertEqual(build(talk(0, 6) + talk(1000, 6), previous: old).segments.map(\.label), old.segments.map(\.label))
        XCTAssertEqual(build(talk(0, 6) + talk(1003, 5, "steuer"), previous: old).segments.map(\.label), old.segments.map(\.label))
    }

    func testMergeWithAPrivateConversationIsPrivateAlsoWhenTheOtherOneIsLongerAndLabelledLater() {
        let lines = talk(0, 4) + talk(400, 12)
        let old = labelled(lines, [label(.private), label(.work, after: 50)])
        let one = build(lines, previous: old, hardGap: 600)
        XCTAssertEqual(one.segments.map(\.uid), [1])
        XCTAssertEqual(one.segments[0].label, label(.private))
    }

    func testEveryPartOfASplitPrivateConversationIsPrivate() {
        let lines = talk(0, 4) + talk(400, 12)
        var one = build(lines, hardGap: 600)
        one.segments[0].label = label(.private)
        one.segments[0].sentOffDevice = true
        let two = build(lines, previous: one)
        XCTAssertEqual(two.segments.map(\.label), [label(.private), label(.private)])
        XCTAssertEqual(two.segments.map(\.sentOffDevice), [true, true])
    }

    /// Only a summary from an older version leaves it open whether its conversation was sent.
    func testASummaryKeepsWhetherItsVersionKnewWhatWasSent() throws {
        let lines = talk(0, 6)
        var old = build(lines)
        old.segments[0].kind = "conversation"
        old.segments[0].knowsSent = true
        let saved = try JSONDecoder().decode(ConversationFile.self, from: old.encoded())
        XCTAssertEqual(build(lines, previous: saved).segments[0].knowsSent, true)
        XCTAssertNil(build(talk(0, 6, "steuer"), previous: saved).segments[0].knowsSent, "the summary went with the old words")
    }

    /// The cloud service got the whole recording and heard only its beginning.
    func testAnUploadCountsForSpeechOnlyALaterTranscriptFinds() throws {
        let all = talk(0, 4) + talk(400, 4)
        let cloud = ConversationFile.build(Array(all[0..<4]), recordingStart: Date(), wallApprox: false, uploaded: true)
        let saved = try JSONDecoder().decode(ConversationFile.self, from: cloud.encoded())
        let local = ConversationFile.build(all, recordingStart: Date(), wallApprox: false, previous: saved)
        XCTAssertEqual(local.segments.count, 2)
        XCTAssertTrue(local.uploaded)
        XCTAssertFalse(ConversationFile.build(all, recordingStart: Date(), wallApprox: false).uploaded)
        // The cloud service heard nothing at all, or failed
        var uncut = ConversationFile.withoutCut()
        uncut.uploaded = true
        XCTAssertTrue(ConversationFile.build(all, recordingStart: Date(), wallApprox: false, previous: uncut).uploaded)
    }

    /// The conversations may have been cut anew since the request was made, or not at all yet.
    func testWhatWasSentCountsByItsTime() throws {
        let lines = talk(0, 6) + talk(1000, 6) + talk(2000, 6)
        var file = build(lines)
        let second = file.segments[1].span
        XCTAssertTrue(file.noteSent([second]))
        XCTAssertFalse(file.noteSent([second]), "nothing new to save")
        XCTAssertEqual(file.segments.map(\.sentOffDevice), [nil, true, nil])

        var uncut = ConversationFile.withoutCut()
        XCTAssertTrue(uncut.noteSent([0...1100]))
        XCTAssertFalse(uncut.noteSent([0...1100]))
        XCTAssertFalse(uncut.hasCut)
        let saved = try JSONDecoder().decode(ConversationFile.self, from: uncut.encoded())
        XCTAssertEqual(build(lines, previous: saved).segments.map(\.sentOffDevice), [true, true, nil])
    }

    func testAConversationThatOnlyTouchesAPrivateOneStaysAsItWas() {
        XCTAssertFalse(ConversationMatching.shareTime(0, 10, 10, 20))
        XCTAssertTrue(ConversationMatching.shareTime(0, 10.01, 10, 20))
        XCTAssertTrue(ConversationMatching.shareTime(10, 10, 5, 20))
        XCTAssertFalse(ConversationMatching.shareTime(30, 30, 5, 20))
    }

    // MARK: Speech that goes missing

    func testAPrivateConversationWithoutSpeechComesBackPrivate() throws {
        let shop = talk(0, 6), clinic = talk(1000, 6)
        var old = labelled(shop + clinic, [label(.work), label(.private)])
        old.segments[1].sentOffDevice = true
        let silent = try JSONDecoder().decode(ConversationFile.self, from: build(shop, previous: old).encoded())
        XCTAssertEqual(silent.segments.map(\.label), [label(.work)])
        XCTAssertTrue(silent.holdsPrivate)
        XCTAssertTrue(silent.isPrivate(uid: 1))
        XCTAssertFalse(silent.isFreeOfPrivate(leavingOut: nil), "an older summary may hold its words")
        XCTAssertTrue(silent.privateLines(in: shop).isEmpty, "none of the lines left is private")

        // Also after another transcription without the speech, and after one with no speech at all
        for between in [build(shop + talk(500, 3), previous: silent), build([], previous: silent)] {
            var back = build(shop + talk(1003, 5, "steuer"), previous: between)
            XCTAssertEqual(back.segments.last?.uid, 1)
            XCTAssertEqual(back.segments.last?.label, label(.private))
            XCTAssertEqual(back.segments.last?.sentOffDevice, true)

            XCTAssertTrue(back.setLabel(1, .personal, at: t0 + 9, by: "mac"))
            XCTAssertFalse(back.holdsPrivate, "the conversation has the label now, so the user's change holds")
            XCTAssertFalse(build(shop + clinic, previous: back).holdsPrivate)
        }
    }

    func testAPrivateConversationWithoutSpeechKeepsNoTextAndABrokenOneCounts() throws {
        let shop = talk(0, 6)
        var old = labelled(shop + talk(1000, 6), [nil, label(.private)])
        XCTAssertFalse(String(decoding: try old.encoded(), as: UTF8.self).contains("unheard"), "files without one stay as they were")
        old.segments[1].summary = ConversationSummary(title: "Clinic")
        let f = build(shop, previous: old)
        XCTAssertNil(f.unheard.first?.summary)
        let json = String(decoding: try f.encoded(), as: UTF8.self)
        XCTAssertFalse(json.contains("Clinic"))
        let broken = try JSONDecoder().decode(ConversationFile.self, from: Data(json.replacingOccurrences(of: #""unheard":[{"#, with: #""unheard":[7,{"#).utf8))
        XCTAssertEqual(broken.damage, .broken)
    }

    func testEveryPieceOfReturningSpeechIsPrivate() {
        let lines = talk(0, 4) + talk(400, 12)
        var one = build(lines, hardGap: 600)
        one.segments[0].label = label(.private)
        let two = build(lines, previous: build([], previous: one, hardGap: 600))
        XCTAssertEqual(two.segments.map(\.label), [label(.private), label(.private)])
    }

    /// Every sentence at a private conversation's time turns out to be dictated, so the public conversation before it holds them.
    func testDictatedLinesAtAPrivateTimeStayPrivate() {
        let lines = talk(0, 6) + talk(1000, 6)
        let old = labelled(lines, [nil, label(.private)])
        let new = ConversationFile.build(lines, recordingStart: t0, wallApprox: false, params: Segmenter.Params(hardGap: 300), previous: old,
                                         voiceTyping: Set(6..<12))
        XCTAssertEqual(new.segments.count, 1)
        XCTAssertEqual(new.privateLines(in: lines), Set(6..<12))
    }

    // MARK: Private time never shrinks by itself

    private func speech(_ starts: [Double]) -> [ConversationFile.Line] {
        starts.map { .init(start: $0, end: $0 + 10, text: "at \($0)") }
    }

    /// One private conversation with speech at 0, 100 and 200 s, and a public one at 1000 s
    private func clinicAndShop() -> ConversationFile { labelled(speech([0, 100, 200, 1000]), [label(.private), label(.work)]) }

    /// Later transcripts cut at shorter pauses, so each run of speech becomes a conversation of its own.
    private func recut(_ starts: [Double], previous: ConversationFile) -> ConversationFile {
        build(speech(starts), previous: previous, hardGap: 50)
    }

    /// The recording stays on the recorder, so its folder comes back with the next download.
    func testPrivateTimeOutlivesTheLocalCopy() throws {
        let fm = FileManager.default, folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let url = folder.appendingPathComponent("segments.json")
        defer { try? fm.removeItem(at: folder) }
        func delete(_ content: Data, onRecorder: Bool = true, uploaded: Bool = false) throws -> ConversationFile? {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            for name in ["segments.json", "transcript.json"] { try content.write(to: folder.appendingPathComponent(name)) }
            try ConversationFile.removeRecording(folder, keepingPrivateTimeFrom: onRecorder ? t0 : nil, uploaded: uploaded)
            XCTAssertFalse(fm.fileExists(atPath: folder.appendingPathComponent("transcript.json").path))
            return ConversationFile.load(url)
        }
        var old = recut([0, 200, 1000], previous: clinicAndShop())
        XCTAssertFalse(old.unheard.isEmpty)
        old.segments[0].summary = ConversationSummary(title: "Biopsy", summary: "Biopsy")
        old.segments[0].edits = ConversationEdits(title: Stamped("Biopsy", at: t0, by: "mac"))

        let left = try XCTUnwrap(try delete(old.encoded()))
        XCTAssertTrue(left.holdsPrivate)
        XCTAssertNil(left.damage)
        XCTAssertFalse(try String(contentsOf: url, encoding: .utf8).contains("Biopsy"))
        let back = recut([0, 100, 200, 1000], previous: left)
        XCTAssertEqual(back.segments.map(\.isPrivate), [true, true, true, false])
        XCTAssertEqual(back.segments[3].uid, old.segments.first { !$0.isPrivate }?.uid, "its note and an old day point at the old number")

        XCTAssertNil(try delete(old.encoded(), onRecorder: false))
        XCTAssertFalse(fm.fileExists(atPath: folder.path))
        XCTAssertEqual(try delete(labelled(speech([0, 1000]), [label(.work), nil]).encoded())?.holdsPrivate, false)
        XCTAssertNil(try delete(labelled(speech([0, 1000]), [label(.work), nil]).encoded(), onRecorder: false))
        XCTAssertFalse(fm.fileExists(atPath: folder.path))
        XCTAssertEqual(try delete(Data(#"{"segments":"Biopsy"}"#.utf8))?.holdsPrivate, true)
        XCTAssertFalse(try String(contentsOf: url, encoding: .utf8).contains("Biopsy"))

        // What left the device stays out there, also when nothing was private at the time
        var sent = labelled(speech([0, 100, 1000]), [label(.work), nil])
        sent.segments[1].sentOffDevice = true
        let silent = recut([], previous: sent)
        for file in [sent, silent, recut([], previous: silent)] {
            let left = try XCTUnwrap(try delete(file.encoded()))
            XCTAssertFalse(left.holdsPrivate)
            XCTAssertFalse(left.hasCut)
            let again = try XCTUnwrap(try delete(left.encoded()), "a second deletion before the next transcript")
            XCTAssertEqual(recut([0, 100, 1000], previous: again).segments.map(\.sentOffDevice), [nil, nil, true])
        }
        sent.segments[1].sentOffDevice = nil
        sent.uploaded = true
        XCTAssertTrue(recut([0], previous: try XCTUnwrap(try delete(sent.encoded()))).uploaded)
        XCTAssertNil(try delete(sent.encoded(), onRecorder: false))
        // Older versions kept an upload only in the transcript, and the labels may be damaged
        for content in [labelled(speech([0]), [nil]).encoded, { Data("{".utf8) }] {
            XCTAssertTrue(recut([0], previous: try XCTUnwrap(try delete(content(), uploaded: true))).uploaded)
            XCTAssertNil(try delete(content(), onRecorder: false, uploaded: true))
        }

        // The note is still in the user's folder, and OpenBean must find it when the user marks a conversation private later
        let note = folder.appendingPathComponent("note.json")
        for file in [old, labelled(speech([0, 1000]), [nil, nil])] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data("note".utf8).write(to: note)
            XCTAssertEqual(try delete(file.encoded())?.holdsPrivate, file.holdsPrivate)
            XCTAssertEqual(try String(contentsOf: note, encoding: .utf8), "note")
        }
        _ = try delete(old.encoded(), onRecorder: false)
        XCTAssertFalse(fm.fileExists(atPath: folder.path))
    }

    /// Its notes in the user's folder are under these numbers.
    func testAConversationKeepsItsNumberOverADeletedLocalCopy() throws {
        let fm = FileManager.default, folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let url = folder.appendingPathComponent("segments.json")
        defer { try? fm.removeItem(at: folder) }
        func delete(_ file: ConversationFile) throws -> ConversationFile {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            try file.encoded().write(to: url)
            try ConversationFile.removeRecording(folder, keepingPrivateTimeFrom: t0)
            return try XCTUnwrap(ConversationFile.load(url))
        }
        let first = labelled(speech([0, 1000, 2000]), [nil, label(.work), nil])
        XCTAssertEqual(first.segments.map(\.uid), [0, 1, 2])
        for isUploaded in [false, true] {
            var file = first
            file.uploaded = isUploaded
            let left = try delete(delete(file))
            XCTAssertTrue(left.segments.isEmpty)
            let back = build(speech([0, 1000, 2000]), previous: left)
            XCTAssertEqual(back.segments.map(\.uid), [0, 1, 2])
            XCTAssertEqual(back.segments.map(\.label), first.segments.map(\.label))
            // The other transcript lacks the first conversation and has one more later.
            let other = build(speech([1000, 2000, 3000]), previous: build([], previous: left))
            XCTAssertEqual(other.segments.map(\.uid), [1, 2, 3])
            XCTAssertEqual(build(speech([0, 1000, 2000, 3000]), previous: other).segments.map(\.uid), [0, 1, 2, 3])
        }
    }

    /// The first conversation still has its note.
    func testANumberIsNeverReusedAfterATranscriptWithoutSpeech() throws {
        let fm = FileManager.default, folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let url = folder.appendingPathComponent("segments.json")
        defer { try? fm.removeItem(at: folder) }
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let silent = build([], previous: build(speech([0]), previous: nil))
        XCTAssertTrue(silent.segments.isEmpty)
        try silent.encoded().write(to: url)
        try ConversationFile.removeRecording(folder, keepingPrivateTimeFrom: t0)
        XCTAssertEqual(build(speech([1000]), previous: ConversationFile.load(url)).segments.map(\.uid), [1])
    }

    /// Older versions kept an upload only in the transcript, which goes before `segments.json`.
    func testADeletionThatStopsHalfwayKeepsTheUpload() throws {
        let fm = FileManager.default, folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let locked = folder.appendingPathComponent("locked"), url = folder.appendingPathComponent("segments.json")
        try fm.createDirectory(at: locked, withIntermediateDirectories: true)
        try Data().write(to: locked.appendingPathComponent("file"))
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked.path)
        defer {
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path)
            try? fm.removeItem(at: folder)
        }
        for content in [try clinicAndShop().encoded(), Data("{".utf8), nil] {
            try? fm.removeItem(at: url)
            try content?.write(to: url)
            let before = ConversationFile.load(url)
            XCTAssertThrowsError(try ConversationFile.removeRecording(folder, keepingPrivateTimeFrom: t0, uploaded: true))
            let left = try XCTUnwrap(ConversationFile.load(url))
            XCTAssertTrue(left.uploaded)
            XCTAssertEqual(left.segments, before?.segments ?? [])
            XCTAssertEqual(left.damage, before?.damage)
        }
    }

    /// The labels go last, so that a deletion that stops halfway can't make a private conversation public.
    func testADeletionThatStopsHalfwayKeepsTheLabels() throws {
        let fm = FileManager.default, labels = try clinicAndShop().encoded()
        // The file system decides which file goes first, by its name
        for name in "abcdefgh".map({ "locked-\($0)" }) {
            for start in [t0, nil] {
                let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString), locked = folder.appendingPathComponent(name)
                try fm.createDirectory(at: locked, withIntermediateDirectories: true)
                try Data().write(to: locked.appendingPathComponent("file"))
                try labels.write(to: folder.appendingPathComponent("segments.json"))
                try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked.path)
                defer {
                    try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path)
                    try? fm.removeItem(at: folder)
                }
                XCTAssertThrowsError(try ConversationFile.removeRecording(folder, keepingPrivateTimeFrom: start))
                XCTAssertEqual(try? Data(contentsOf: folder.appendingPathComponent("segments.json")), labels, name)
            }
        }
    }

    /// A transcript without speech says nothing about what the lost labels were.
    func testLabelsThatWereLostStayLostUntilThereIsSpeech() throws {
        let lost = try JSONDecoder().decode(ConversationFile.self, from: Data(#"{"segments":7}"#.utf8))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        var f = build([], previous: lost)
        for _ in 0..<2 {
            XCTAssertTrue(f.holdsPrivate)
            try f.encoded().write(to: url)
            f = build([], previous: try XCTUnwrap(ConversationFile.load(url)))
        }
        XCTAssertEqual(build(talk(0, 6), previous: f).segments.map(\.isPrivate), [true])
        XCTAssertFalse(build([]).holdsPrivate)
    }

    /// One damaged entry next to a private one that can still be read
    func testThePrivateTimesLeftInADamagedFileStayKnown() throws {
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: clinicAndShop().encoded()) as? [String: Any])
        json["segments"] = try XCTUnwrap(json["segments"] as? [Any]) + [7]
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let url = folder.appendingPathComponent("segments.json")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: json).write(to: url)
        try ConversationFile.removeRecording(folder, keepingPrivateTimeFrom: t0)
        let deleted = try XCTUnwrap(ConversationFile.load(url))
        XCTAssertEqual(deleted.damage, .broken)

        try build([], previous: deleted).encoded().write(to: url)
        let silent = try XCTUnwrap(ConversationFile.load(url))
        XCTAssertEqual(silent.damage, .broken)
        let later = build(speech([3000]), previous: silent)
        XCTAssertNil(later.damage)
        XCTAssertEqual(build(speech([0, 3000]), previous: later).segments.map(\.isPrivate), [true, true])
    }

    /// Every sequence of three transcripts that each heard some of the private speech, then one that heard all of it
    func testPrivateSpeechStaysPrivateOverEverySequenceOfTranscripts() {
        let heard: [[Double]] = [[], [0], [100], [200], [0, 100], [0, 200], [100, 200], [0, 100, 200]]
        for a in heard {
            for b in heard {
                for c in heard {
                    var f = clinicAndShop()
                    let shop = f.segments[1].uid
                    for starts in [a, b, c, [0, 100, 200]] {
                        f = recut(starts + [1000], previous: f)
                        XCTAssertEqual(f.segments.map(\.isPrivate), starts.map { _ in true } + [false], "\(a) \(b) \(c)")
                        XCTAssertEqual(f.segments.last?.uid, shop, "it never shared time with the private one")
                        XCTAssertEqual(Set(f.segments.map(\.uid)).count, f.segments.count, "\(a) \(b) \(c)")
                        XCTAssertTrue(f.holdsPrivate)
                    }
                }
            }
        }
    }

    func testOnlyTheUsersChangeEndsPrivateTime() throws {
        var f = recut([0, 200, 1000], previous: clinicAndShop())
        let first = f.segments[0].uid, last = f.segments[1].uid, shop = f.segments[2].uid
        XCTAssertTrue(f.setLabel(shop, .personal, by: "mac"))
        XCTAssertTrue(f.setLabel(last, .private, by: "mac"))
        XCTAssertTrue(recut([100, 1000], previous: f).segments[0].isPrivate, "neither change is about that time")

        XCTAssertTrue(f.setLabel(first, .personal, by: "mac"))
        XCTAssertEqual(f.segments.map(\.isPrivate), [false, true, false])
        f = recut([0, 100, 200, 1000], previous: recut([1000], previous: f))
        XCTAssertEqual(f.segments.map(\.isPrivate), [false, false, true, false], "the piece at 200 s is a conversation of its own")

        XCTAssertTrue(f.setLabel(last, .work, by: "mac"))
        XCTAssertFalse(recut([0, 100, 200, 1000], previous: recut([], previous: f)).holdsPrivate)
        XCTAssertFalse(f.setLabel(99, .work, by: "mac"))
    }

    /// The private conversation is part of another one now, so that one's label decides about the rest of its time too.
    func testTheConversationThatTookAPrivateOneOverReleasesTheRestOfItsTime() {
        let old = labelled(talk(0, 4) + talk(400, 12), [label(.private), nil])
        var one = build(talk(10, 3) + talk(400, 12), previous: old, hardGap: 600)
        XCTAssertEqual(one.segments.map(\.uid), [1])
        XCTAssertTrue(one.segments[0].isPrivate)
        XCTAssertTrue(build(talk(0, 1) + talk(400, 12), previous: one).segments[0].isPrivate)
        XCTAssertTrue(one.setLabel(1, .personal, by: "mac"))
        XCTAssertFalse(one.holdsPrivate)
    }

    private func recut(_ spans: [ClosedRange<Double>], previous: ConversationFile?) -> ConversationFile {
        build(spans.map { .init(start: $0.lowerBound, end: $0.upperBound, text: "from \($0.lowerBound)") }, previous: previous, hardGap: 120)
    }

    /// The first second of private speech stays behind while its conversation goes into a second one, and that into a third.
    func testKeptTimeFollowsItsConversationThroughEveryMerge() {
        let heard: [ClosedRange<Double>] = [0...60, 190...600, 1000...2600]
        var f = recut(heard, previous: nil)
        XCTAssertTrue(f.setLabel(0, .private, by: "mac"))
        f = recut([1...65, 190...600, 1000...2600], previous: f)
        XCTAssertEqual(f.unheard.map(\.uid), [0])
        for (merged, owner) in [([1...71, 190...600, 1000...2600], 1), ([1...71, 190...890, 1000...2600], 2)] as [([ClosedRange<Double>], Int)] {
            f = recut(merged, previous: f)
            XCTAssertEqual(f.segments.first?.uid, owner)
            XCTAssertEqual(f.unheard.map(\.uid), [owner])
            var released = f
            XCTAssertTrue(released.setLabel(owner, .personal, by: "mac"))
            XCTAssertFalse(released.holdsPrivate)
            XCTAssertFalse(recut(heard, previous: released).holdsPrivate, "a later transcript begins at zero again")
        }
    }

    /// Every sequence of four cuts. No kept time names a conversation that is gone while another one took over any of its time.
    func testKeptTimeAlwaysBelongsToAConversationTheUserCanSee() {
        let transcripts: [[ClosedRange<Double>]] = [
            [], [0...60, 190...600], [1...65, 190...600], [1...71, 190...600], [30...71, 190...300], [190...600],
            [1...20, 190...600, 700...2000], [40...71, 180...600, 700...2000], [500...2000],
        ]
        var start = recut(transcripts[1], previous: nil)
        XCTAssertTrue(start.setLabel(0, .private, by: "mac"))
        func check(_ f: ConversationFile, _ path: [Int]) {
            guard path.count < 4 else { return }
            for (i, spans) in transcripts.enumerated() {
                let next = recut(spans, previous: f), path = path + [i], shown = Set(next.segments.map(\.uid))
                for kept in next.unheard where !shown.contains(kept.uid) {
                    let former = (f.segments + f.unheard).filter { $0.uid == kept.uid }.map(\.span)
                    XCTAssertFalse(former.isEmpty, "\(path)")
                    XCTAssertFalse(next.segments.contains { $0.sharesTime(with: former) }, "\(path): \(kept.span) of \(kept.uid)")
                }
                XCTAssertTrue(next.unheard.allSatisfy { k in next.segments.allSatisfy { $0.uid != k.uid || $0.isPrivate } }, "\(path)")
                check(next, path)
            }
        }
        check(start, [])
    }

    /// The first sentences of the private conversation turn out to be dictated, so the public one before it holds them.
    func testTheFirstLinesOfAPrivateConversationStayPrivateWhenTheyAreDictated() {
        let lines = talk(0, 6) + talk(1000, 6)
        func dictating(_ dictated: Range<Int>, previous: ConversationFile) -> ConversationFile {
            ConversationFile.build(lines, recordingStart: t0, wallApprox: false, params: Segmenter.Params(hardGap: 300), previous: previous,
                                   voiceTyping: Set(dictated))
        }
        var f = dictating(6..<8, previous: labelled(lines, [nil, label(.private)]))
        XCTAssertEqual(f.segments.map(\.lines), [0..<8, 8..<12])
        XCTAssertEqual(f.privateLines(in: lines), Set(6..<12))
        f = dictating(6..<8, previous: dictating(6..<12, previous: f))
        XCTAssertEqual(f.privateLines(in: lines), Set(6..<12))
        XCTAssertEqual(build(talk(0, 6) + talk(1000, 2), previous: f).segments.map(\.isPrivate), [false, true])
        XCTAssertTrue(f.setLabel(1, .personal, by: "mac"))
        XCTAssertTrue(f.privateLines(in: lines).isEmpty)
    }

    // MARK: Older day files

    func testADayEntryIsPrivateWhenItsTimeWentToAPrivateConversation() {
        let one = build(talk(0, 6) + talk(400, 6) + talk(2000, 6), hardGap: 600)
        XCTAssertEqual(one.segments.count, 2)
        var f = build(talk(0, 6) + talk(400, 6) + talk(2000, 6), previous: one)
        XCTAssertEqual(f.segments.count, 3)
        func entry(_ c: Conversation, uid: Int? = nil) -> DayConversation {
            DayConversation(ref: ConversationRef(recording: 1, uid: uid ?? c.uid), wallStart: c.wallStart, wallEnd: c.wallEnd, hash: c.hash)
        }
        let whole = entry(one.segments[0])
        XCTAssertFalse(f.isPrivate(whole))
        // `whole` names the piece that kept its uid. The other piece is the private one.
        let kept = f.segments.firstIndex { $0.uid == whole.ref.uid }!
        f.segments[1 - kept].label = label(.private)
        XCTAssertTrue(f.isPrivate(whole))
        XCTAssertFalse(f.isPrivate(entry(f.segments[kept])), "written after the cut")
        XCTAssertFalse(f.isPrivate(entry(f.segments[2])))
        XCTAssertTrue(f.isPrivate(entry(f.segments[1 - kept])))
        XCTAssertTrue(f.isPrivate(entry(f.segments[2], uid: whole.ref.uid)), "its time is another conversation's")
        XCTAssertTrue(f.isPrivate(entry(f.segments[2], uid: 9)), "nobody knows which conversation that was")
    }

    /// A sentence moves by a few seconds from one transcription to the next, so times alone don't show where it went.
    func testADayEntryIsPrivateWhenItsLastSentenceMovedToAPrivateConversation() throws {
        let first = talk(0, 10), said = "The test is positive."
        let old = build(first + [.init(start: 215, end: 221, text: said)], hardGap: 120)
        var f = build(first + [.init(start: 221, end: 224, text: said)], previous: old, hardGap: 120)
        XCTAssertEqual([old.segments.count, f.segments.count], [1, 2])
        func entry(_ c: Conversation, hash: String?) throws -> DayConversation {
            let e = DayConversation(ref: ConversationRef(recording: 1, uid: old.segments[0].uid), wallStart: c.wallStart, wallEnd: c.wallEnd, hash: hash)
            return try JSONDecoder().decode(DayConversation.self, from: JSONEncoder().encode(e))
        }
        let before = try entry(old.segments[0], hash: old.segments[0].hash)
        XCTAssertFalse(f.isPrivate(before))
        f.segments[1].label = label(.private)
        XCTAssertTrue(f.isPrivate(before))
        XCTAssertTrue(f.isPrivate(try entry(old.segments[0], hash: nil)), "an older file")
        XCTAssertFalse(f.isPrivate(try entry(f.segments[0], hash: f.segments[0].hash)), "written after the cut")
        XCTAssertFalse(f.isPrivate(try entry(f.segments[0], hash: "x")), "other words, far from anything private")

        // One talk cut only for its length: the private part follows at once
        f.segments[1].wallStart = f.segments[0].wallEnd
        XCTAssertFalse(f.isPrivate(try entry(f.segments[0], hash: f.segments[0].hash)))
        for hash in [nil, "x", ""] { XCTAssertTrue(f.isPrivate(try entry(f.segments[0], hash: hash))) }
        f.segments[0].hash = ""
        XCTAssertTrue(f.isPrivate(try entry(f.segments[0], hash: "")), "a hash that couldn't be read is no match")
    }

    /// The pause before a sentence grows a little in a new transcription, so the sentence becomes a conversation of its own.
    func testASentenceThatMovedOutOfAPrivateConversationStaysPrivate() throws {
        let first = talk(0, 10), said = "The test is positive.", later = talk(338, 6)
        func moved(_ after: [ConversationFile.Line], _ previous: ConversationFile) -> [Bool] { build(after, previous: previous, hardGap: 120).segments.map(\.isPrivate) }
        var old = build(first + [.init(start: 217, end: 218, text: said)] + later, hardGap: 120)
        XCTAssertEqual(old.segments.count, 2)
        old.segments[0].label = label(.private)
        old.segments[0].sentOffDevice = true
        let alone = first + [.init(start: 218.1, end: 219.1, text: said)] + talk(340, 6)
        XCTAssertEqual(moved(alone, old), [true, true, false])
        XCTAssertEqual(build(alone, previous: old, hardGap: 120).segments.map { $0.sentOffDevice == true }, [true, true, false])
        XCTAssertEqual(moved(first + [.init(start: 219, end: 221, text: said)] + later, old), [true, true], "it joined the next conversation")

        // One talk cut only for its length: the next conversation follows at once
        let long = Segmenter.Params(maxLength: 60), lines = talk(0, 10)
        var cut = ConversationFile.build(lines, recordingStart: t0, wallApprox: false, params: long)
        cut.segments[0].label = label(.private)
        func again(_ lines: [ConversationFile.Line]) -> [Bool] {
            ConversationFile.build(lines, recordingStart: t0, wallApprox: false, params: long, previous: cut).segments.map(\.isPrivate)
        }
        XCTAssertGreaterThan(cut.segments.count, 1)
        cut = try JSONDecoder().decode(ConversationFile.self, from: cut.encoded())
        XCTAssertEqual(again(lines), cut.segments.map(\.isPrivate), "the same transcript")
        XCTAssertEqual(again(talk(0, 10, "VAT")), cut.segments.map(\.isPrivate), "other words at the same times")

        // The last private sentence moved to the start of the next conversation, which still begins and ends where it did.
        let k = cut.segments[1].from, start = lines[k].start
        let slipped = Array(lines[..<(k - 1)]) + [.init(start: start, end: start + 2, text: said), .init(start: start + 2, end: lines[k].end, text: lines[k].text)]
            + lines[(k + 1)...]
        let new = ConversationFile.build(slipped, recordingStart: t0, wallApprox: false, params: long, previous: cut)
        XCTAssertEqual(new.segments[1].span, cut.segments[1].span)
        XCTAssertEqual(new.segments[1].from, k - 1)
        XCTAssertTrue(new.segments[1].isPrivate)

        // It moved into the first line there, so every conversation keeps its line numbers, its start and its end.
        var merged = lines
        merged[k].text = "\(said) \(lines[k].text)"
        merged[k].end += 1
        let same = ConversationFile.build(merged, recordingStart: t0, wallApprox: false, params: long, previous: cut)
        XCTAssertEqual(same.segments.map(\.lines), cut.segments.map(\.lines))
        XCTAssertEqual(same.segments.map(\.span), cut.segments.map(\.span))
        XCTAssertTrue(same.segments[1].isPrivate)

        // The private part changed, and the rest is the same to the word.
        XCTAssertEqual(again([.init(start: 0, end: 8, text: said)] + lines[1...]), cut.segments.map(\.isPrivate))
    }

    /// A new transcription moved the first private sentence into the voice typing before it, so it counts as dictated.
    func testAPrivateSentenceThatMovedIntoVoiceTypingStaysPrivate() {
        let before = talk(0, 6) + [.init(start: 700, end: 705, text: "note one"), .init(start: 990, end: 998, text: "note two")]
        func cut(_ lines: [ConversationFile.Line], dictated: Set<Int>, _ previous: ConversationFile? = nil) -> ConversationFile {
            .build(lines, recordingStart: t0, wallApprox: false, params: .init(hardGap: 300), previous: previous, voiceTyping: dictated)
        }
        var old = cut(before + talk(1000, 6), dictated: [6, 7])
        XCTAssertEqual(old.segments.count, 2)
        old.segments[1].label = label(.private)
        let after = before + [.init(start: 998.1, end: 999.1, text: "The test is positive.")] + talk(1010, 5)
        let new = cut(after, dictated: [6, 7, 8], old)
        XCTAssertEqual(new.segments.map(\.isPrivate), [false, true])
        XCTAssertEqual(new.privateLines(in: after), Set(7..<14), "the dictation long before it stays public")
    }

    // MARK: Lines

    func testPrivateLinesAreWholeRecordingWhenTheCutIsFromAnotherTranscript() {
        let lines = talk(0, 6) + talk(1000, 6)
        let f = labelled(lines, [nil, label(.private)])
        XCTAssertEqual(f.privateLines(in: lines), Set(6..<12))
        XCTAssertEqual(ModelGate(sendsTextOffDevice: true).withheld(lines, file: f), Set(6..<12))
        XCTAssertTrue(ModelGate(sendsTextOffDevice: false).withheld(lines, file: f).isEmpty)
        XCTAssertTrue(ModelGate.mcpClient.withheld(lines, file: nil).isEmpty)
        let other = talk(0, 6) + talk(1000, 7)
        XCTAssertEqual(f.privateLines(in: other), Set(0..<13))
        XCTAssertTrue(labelled(lines, [nil, label(.work)]).privateLines(in: other).isEmpty)
    }

    func testLineNumbersThatDontFitTheTranscriptWithholdAllOfIt() {
        let lines = talk(0, 6)
        let silent = build(lines, previous: labelled(lines + talk(1000, 6), [nil, label(.private)]))
        XCTAssertTrue(silent.privateLines(in: lines).isEmpty)
        for change: (inout ConversationFile) -> Void in [{ $0.voiceTyping = [99] }, { $0.voiceTyping = [-1] }, { $0.segments[0].to = 99 }] {
            var f = silent
            change(&f)
            XCTAssertEqual(f.privateLines(in: lines), Set(lines.indices))
        }
    }

    func testTextIsFreeOfPrivateOnlyWhenItLeftOutEveryConversationThatIsPrivateNow() {
        var f = labelled(talk(0, 6) + talk(1000, 6), [nil, nil])
        let clinic = f.segments[1].span
        XCTAssertTrue(f.isFreeOfPrivate(leavingOut: nil))
        f.segments[1].label = label(.private)
        XCTAssertFalse(f.isFreeOfPrivate(leavingOut: nil))
        XCTAssertTrue(f.isFreeOfPrivate(leavingOut: [clinic]))
        XCTAssertFalse(f.isFreeOfPrivate(leavingOut: [1010...1058]), "the conversation covers more now")
        f.segments[0].label = label(.private)
        XCTAssertFalse(f.isFreeOfPrivate(leavingOut: [clinic]))
    }

    func testASummaryLeftOutEveryConversationThatSharesTimeWithWhatItLeftOut() {
        let f = labelled(talk(0, 6) + talk(1000, 6), [nil, nil])
        XCTAssertTrue(f.segments[1].sharesTime(with: [1010...1012]))
        XCTAssertFalse(f.segments[0].sharesTime(with: [1010...1012]))
        XCTAssertFalse(f.segments[1].sharesTime(with: nil))
    }
}
