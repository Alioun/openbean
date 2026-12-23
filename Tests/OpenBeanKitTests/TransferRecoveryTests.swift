// SPDX-License-Identifier: Apache-2.0

@testable import OpenBeanKit
import XCTest

/// iOS 后台下载被打断以后的处理（真机日志 2026-11-15：挂起被当成 Mac 睡眠、新请求时录音豆还在发旧数据、err=4 删了临时文件）
final class TransferRecoveryTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("openbean-rec-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    private let f = RecordingFile(id: 1_778_656_172, endTime: nil, durationMs: 300 * 20)

    /// spool 里先有 0…119
    private func spoolWithPrefix() throws -> FrameSpool {
        let url = dir.appendingPathComponent("download.part")
        let old = try FrameSpool(url: url, keepExisting: false)
        for q in 0..<120 { old.put(seq: UInt32(q), frame: FakeDevice.plain(seq: UInt32(q))) }
        old.close()
        return try FrameSpool(url: url, keepExisting: true)
    }

    /// 录音豆还在发上一次请求的数据：不管请求什么，回来的都是从 `from` 起的片（文件头照常，或 err=4）
    private func staleStream(_ dev: FakeDevice, _ ch: FakeChannel, from: Int, error: UInt8 = 0,
                             requests: DownloadTests.Box<[UInt32]>) -> (UInt32) async throws -> Void {
        { offset in
            requests.value.append(offset)
            var packets = [try dev.head(fileId: self.f.id, slices: 300, error: error)]
            for start in stride(from: from, to: 300, by: 10) { packets.append(try dev.slices((start..<min(start + 10, 300)).map(UInt32.init))) }
            ch.play(count: packets.count) { packets[$0] }
        }
    }

    // MARK: 片号对不上

    func testBackgroundSafeMismatchKeepsPrefixAndDoesNotAskFromStart() async throws {
        let dev = try FakeDevice()
        let sp = try spoolWithPrefix()
        let ch = FakeChannel()
        let reqs = DownloadTests.Box<[UInt32]>([])
        var logs: [String] = []
        let r = try await Downloader.runResuming(channel: ch, crypto: dev.crypto, file: f, spool: sp, idle: 0.3, tick: 0.02,
                                                 doneGrace: 0.1, behavior: .backgroundSafe,
                                                 request: staleStream(dev, ch, from: 180, requests: reqs),
                                                 log: { logs.append($0) }, progress: { _ in })
        XCTAssertEqual(reqs.value, [120 * 166], "不马上从 0 再要（录音豆还在发，只会得到 err=4）")
        XCTAssertEqual(r.stop, .resumeMismatch)
        XCTAssertEqual(r.newFrames, 0)
        XCTAssertEqual(sp.received.ranges, [0...119], "已经连续收好的前缀不丢")
        XCTAssertTrue(TransferRecovery.keepsPartial(stop: r.stop, verdict: r.check.verdict))
        XCTAssertTrue(TransferRecovery.needsQuiet(r.stop))
    }

    func testStandardBehaviourStillFallsBackToStart() async throws {
        // Mac 不变：续传首片不对就马上从 0 再要
        let dev = try FakeDevice()
        let sp = try spoolWithPrefix()
        let ch = FakeChannel()
        let reqs = DownloadTests.Box<[UInt32]>([])
        _ = try await Downloader.runResuming(channel: ch, crypto: dev.crypto, file: f, spool: sp, idle: 0.3, tick: 0.02,
                                             doneGrace: 0.1, request: staleStream(dev, ch, from: 180, requests: reqs),
                                             progress: { _ in })
        XCTAssertEqual(reqs.value, [120 * 166, 0])
    }

    func testStrictStartIgnoresTheOldStreamOnAFromStartRequest() async throws {
        let dev = try FakeDevice()
        let sp = try FrameSpool(url: dir.appendingPathComponent("download.part"), keepExisting: false)
        let ch = FakeChannel()
        let reqs = DownloadTests.Box<[UInt32]>([])
        let r = try await Downloader.runResuming(channel: ch, crypto: dev.crypto, file: f, spool: sp, idle: 0.3, tick: 0.02,
                                                 doneGrace: 0.1, behavior: .backgroundSafe,
                                                 request: staleStream(dev, ch, from: 200, requests: reqs), progress: { _ in })
        XCTAssertEqual(r.stop, .resumeMismatch)
        XCTAssertEqual(sp.count, 0, "从头请求时回来的不是第 0 片：上一次的数据，一片不写")
    }

    // MARK: err=4

    func testDeviceBusyHeadWritesNothingAndKeepsThePartial() async throws {
        let dev = try FakeDevice()
        let sp = try spoolWithPrefix()
        let ch = FakeChannel()
        let reqs = DownloadTests.Box<[UInt32]>([])
        // 从头请求（标准行为，不查第一片）：设备回 err=4 的头，后面紧跟着上一次请求的片
        let r = try await Downloader.run(channel: ch, crypto: dev.crypto, file: f, spool: sp, idle: 0.3, tick: 0.02,
                                         request: { try await self.staleStream(dev, ch, from: 200, error: 4, requests: reqs)(0) },
                                         progress: { _ in })
        XCTAssertEqual(r.stop, .deviceError)
        XCTAssertEqual(r.newFrames, 0, "err=4 后面的片一片不写（真机日志里别的文件的片曾写进了这个文件）")
        XCTAssertEqual(sp.received.ranges, [0...119])
        guard case .rejected = r.check.verdict else { return XCTFail("\(r.check.verdict)") }
        XCTAssertTrue(TransferRecovery.keepsPartial(stop: r.stop, verdict: r.check.verdict), "设备忙不算数据坏了")
    }

    // MARK: 挂起

    func testSuspendableDownloadDoesNotStopOnAClockGap() async throws {
        let dev = try FakeDevice()
        // 没有结束包：下载循环要多检查几次才会停（收够以后等 doneGrace）
        let packets = try dev.packets(fileId: f.id, slices: 300, perPacket: 10, done: false)
        func run(_ b: DownloadBehavior) async throws -> DownloadResult {
            let ch = FakeChannel()
            let sp = try FrameSpool(url: dir.appendingPathComponent("\(UUID().uuidString).part"), keepExisting: false)
            // clockJump 设得极小：每一次检查都算「隔了很久」
            return try await Downloader.run(channel: ch, crypto: dev.crypto, file: f, spool: sp, idle: 0.5, tick: 0.02,
                                            clockJump: 0.000_1, doneGrace: 0.1, behavior: b,
                                            request: { ch.play(count: packets.count) { packets[$0] } }, progress: { _ in })
        }
        let mac = try await run(.standard)
        XCTAssertEqual(mac.stop, .clockJump, "Mac 不变：隔太久按睡眠停")
        let phone = try await run(.backgroundSafe)
        XCTAssertEqual(phone.stop, .reachedExpected, "iOS：被挂起不是断开，接着收")
        XCTAssertEqual(phone.check.verdict, .complete)
    }

    func testSuspensionThreshold() {
        XCTAssertFalse(DownloadBehavior.wasSuspended(gap: 0.6, tick: 0.5))
        XCTAssertTrue(DownloadBehavior.wasSuspended(gap: 2.5, tick: 0.5))
        XCTAssertTrue(DownloadBehavior.wasSuspended(gap: 170, tick: 0.5))
    }

    // MARK: 等录音豆安静

    func testQuietDeviceProceedsAfterOneWindow() {
        XCTAssertEqual(StreamQuiet.next(sinceLastStray: nil, listened: 1, sinceRelink: nil), .wait, "刚连上：先听一会儿")
        XCTAssertEqual(StreamQuiet.next(sinceLastStray: nil, listened: StreamQuiet.quietWindow, sinceRelink: nil), .proceed)
        XCTAssertEqual(StreamQuiet.next(sinceLastStray: 600, listened: 3.5, sinceRelink: nil), .proceed, "很久以前收到过：不算在发")
    }

    func testStreamingDeviceWaitsThenRelinksOnce() {
        XCTAssertEqual(StreamQuiet.next(sinceLastStray: 0.1, listened: 4, sinceRelink: nil), .wait)
        XCTAssertEqual(StreamQuiet.next(sinceLastStray: 0.1, listened: StreamQuiet.relinkAfter, sinceRelink: nil), .relink)
        // 刚为这事断开过（重连后还在发：断开没让它停）：不再断，等它发完
        XCTAssertEqual(StreamQuiet.next(sinceLastStray: 0.1, listened: StreamQuiet.relinkAfter, sinceRelink: 30), .wait)
        XCTAssertEqual(StreamQuiet.next(sinceLastStray: 0.1, listened: 600, sinceRelink: 30), .wait)
        XCTAssertEqual(StreamQuiet.next(sinceLastStray: 4, listened: 600, sinceRelink: 30), .proceed, "发完了")
        XCTAssertEqual(StreamQuiet.next(sinceLastStray: 0.1, listened: StreamQuiet.maxWait, sinceRelink: 30), .giveUp)
        // 冷却过了可以再断一次
        XCTAssertEqual(StreamQuiet.next(sinceLastStray: 0.1, listened: 9, sinceRelink: StreamQuiet.relinkCooldown + 1), .relink)
    }

    func testOnlyBadDataDeletesThePartial() {
        let bad = DownloadCheck.Verdict.rejected("解出来的不像 Opus")
        XCTAssertFalse(TransferRecovery.keepsPartial(stop: .done, verdict: bad))
        XCTAssertFalse(TransferRecovery.keepsPartial(stop: .reachedExpected, verdict: bad))
        for stop: DownloadStop in [.deviceError, .wrongFile, .resumeMismatch, .disconnected, .clockJump, .cancelled, .idle] {
            XCTAssertTrue(TransferRecovery.keepsPartial(stop: stop, verdict: .rejected("x")), "\(stop)")
        }
        XCTAssertTrue(TransferRecovery.keepsPartial(stop: .done, verdict: .incomplete("x")))
        XCTAssertFalse(TransferRecovery.needsQuiet(.done))
        XCTAssertFalse(TransferRecovery.needsQuiet(.disconnected), "断开了录音豆自己就停了")
    }

    // MARK: Mac 合盖睡眠、断开以后

    /// Mac 睡过：这次停在第 120 片，按中断算，临时文件留着。醒来重连后录音豆先回 err=4（还在忙），
    /// 收过的照样留着（以前 Mac 在这里删了临时文件，长录音只能从头下）。再下一次带 offset 从第 120 片接着下完，前面的不重收
    func testMacSleepThenBusyRecorderResumesFromSavedFrames() async throws {
        let dev = try FakeDevice()
        let url = dir.appendingPathComponent("download.part")
        let ch = FakeChannel()
        var sp = try FrameSpool(url: url, keepExisting: false)
        // 头 + 12 包（每包 10 片）之后 Mac 睡了：连接看着还在，两次检查之间隔了很久
        let before = Array(try dev.packets(fileId: f.id, slices: 300, perPacket: 10, done: false).prefix(13))
        let slept = DownloadTests.Box(false)
        let asleep = try await Downloader.runResuming(channel: ch, crypto: dev.crypto, file: f, spool: sp, idle: 5, tick: 0.02,
                                                      clockJump: 0.3, doneGrace: 0.1,
                                                      request: { _ in ch.play(count: before.count) { before[$0] } },
                                                      progress: { p in
            if !slept.value, p.received >= 120 * OggOpus.frameSize {
                slept.value = true
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
        })
        XCTAssertEqual(asleep.stop, .clockJump)
        XCTAssertTrue(asleep.stop.isInterruption)
        guard case .incomplete = asleep.check.verdict else { return XCTFail("\(asleep.check.verdict)") }
        XCTAssertTrue(TransferRecovery.keepsPartial(stop: asleep.stop, verdict: asleep.check.verdict))
        sp.close()

        // 醒来重连：录音豆还在发上一次请求的数据，回 err=4
        sp = try FrameSpool(url: url, keepExisting: true)
        let busyReqs = DownloadTests.Box<[UInt32]>([])
        let busy = try await Downloader.runResuming(channel: ch, crypto: dev.crypto, file: f, spool: sp, idle: 0.3, tick: 0.02,
                                                    doneGrace: 0.1,
                                                    request: staleStream(dev, ch, from: 200, error: 4, requests: busyReqs),
                                                    progress: { _ in })
        XCTAssertEqual(busyReqs.value.first, 120 * 166, "带 offset 续传")
        XCTAssertTrue([DownloadStop.deviceError, .resumeMismatch].contains(busy.stop), "\(busy.stop)")
        XCTAssertEqual(sp.received.ranges, [0...119], "忙的时候一片不写，收过的也不丢")
        XCTAssertTrue(TransferRecovery.keepsPartial(stop: busy.stop, verdict: busy.check.verdict))
        XCTAssertFalse(busy.check.verdict.isUsable)
        sp.close()

        // 再试一次：录音豆安静了，从第 120 片接着发完
        sp = try FrameSpool(url: url, keepExisting: true)
        let offsets = DownloadTests.Box<[UInt32]>([])
        let done = try await Downloader.runResuming(channel: ch, crypto: dev.crypto, file: f, spool: sp, idle: 0.3, tick: 0.02,
                                                    doneGrace: 0.1,
                                                    request: { offset in
            offsets.value.append(offset)
            var packets = [try dev.head(fileId: self.f.id, slices: 300)]
            for start in stride(from: Int(offset / 166), to: 300, by: 10) {
                packets.append(try dev.slices((start..<min(start + 10, 300)).map(UInt32.init)))
            }
            packets.append(FakeDevice.done(fileId: self.f.id))
            ch.play(count: packets.count) { packets[$0] }
        }, progress: { _ in })
        XCTAssertEqual(offsets.value, [120 * 166])
        XCTAssertEqual(done.stop, .done)
        XCTAssertEqual(done.check.verdict, .complete)
        XCTAssertEqual(done.newFrames, 180)
        XCTAssertEqual(done.received.ranges, [0...299])
    }

    func testWifiDisconnectBeforeHeaderPreservesBluetoothProgress() async throws {
        let dev = try FakeDevice()
        let ch = FakeChannel()
        let sp = try spoolWithPrefix()
        defer { sp.close() }
        let stale = RecordingFile(id: f.id, endTime: nil, durationMs: 120 * 20)
        let updates = DownloadTests.Box<[DownloadProgress]>([])
        let result = try await Downloader.run(channel: ch, crypto: dev.crypto, file: stale, spool: sp,
            idle: 0.3, tick: 0.02, doneGrace: 0.1, request: {
                ch.play(count: 1, disconnectAfter: 0) { _ in FakeDevice.done(fileId: self.f.id) }
            }, progress: { updates.value.append($0) })
        XCTAssertEqual(result.stop, .disconnected)
        XCTAssertTrue(updates.value.isEmpty)
        XCTAssertEqual(sp.count, 120)
    }

    func testFullSizeResumeHeaderKeepsProgressAtTheFinalFrameWhileAwaitingConfirmation() async throws {
        let dev = try FakeDevice()
        let sp = try spoolWithPrefix()
        defer { sp.close() }
        let ch = FakeChannel()
        let updates = DownloadTests.Box<[DownloadProgress]>([])
        let result = try await Downloader.runResuming(channel: ch, crypto: dev.crypto, file: f, spool: sp,
            idle: 0.5, tick: 0.02, doneGrace: 0.1,
            request: staleStream(dev, ch, from: 120, requests: DownloadTests.Box([])),
            progress: { updates.value.append($0) })
        let progress = try XCTUnwrap(updates.value.last)
        XCTAssertEqual(progress.expected, 300 * OggOpus.frameSize)
        XCTAssertEqual(progress.received, progress.expected)
        XCTAssertEqual(result.stop, .reachedExpected)
        XCTAssertFalse(result.check.verdict.isUsable, "Without the end packet the resumed size remains ambiguous.")
    }

    func testInterruptedResumeProgressUsesTheSameTotalAsTheCompletionCheck() async throws {
        let dev = try FakeDevice()
        let ch = FakeChannel()
        let sp = try spoolWithPrefix()
        defer { sp.close() }
        let stale = RecordingFile(id: f.id, endTime: nil, durationMs: 220 * 20)
        var packets = [try dev.head(fileId: f.id, slices: 180)]
        for start in stride(from: 120, to: 210, by: 10) {
            packets.append(try dev.slices((start..<(start + 10)).map(UInt32.init)))
        }
        let updates = DownloadTests.Box<[DownloadProgress]>([])
        let result = try await Downloader.runResuming(channel: ch, crypto: dev.crypto, file: stale, spool: sp,
            idle: 0.3, tick: 0.02, doneGrace: 0.1, request: { _ in
                ch.play(count: packets.count + 1, disconnectAfter: packets.count) { packets[$0] }
            }, progress: { updates.value.append($0) })
        XCTAssertEqual(result.stop, .disconnected)
        XCTAssertFalse(result.check.verdict.isUsable)
        let progress = try XCTUnwrap(updates.value.last)
        XCTAssertEqual(progress.expected, result.check.expectedFrames * OggOpus.frameSize)
        XCTAssertEqual(Double(progress.received) / Double(progress.expected), 0.7, accuracy: 0.001)
    }

    /// 列表时长比文件头短（列表是早先读的）：收到 0…119、没有结束包就断了。
    /// 以前取和收到的最接近的列表口径，算成完整存下来，后半段就没了
    func testCutOffDownloadIsNotCompleteWhenTheListIsShort() {
        let head = FileHead(frame: FakeDevice.frame(id: 0x07, payload: u32le(9) + u32le(300 * 166)
                                                    + [UInt8](repeating: 0, count: 78) + [0, 0]).raw)!
        func check(done: Bool) -> DownloadCheck.Result {
            DownloadCheck.evaluate(requestedId: 9, head: head, decrypted: true, received: SeqRanges([0...119]),
                                   gotDone: done, listFrames: 120, tocConsistency: 1)
        }
        let cut = check(done: false)
        guard case .incomplete = cut.verdict else { return XCTFail("\(cut.verdict)") }
        XCTAssertEqual(cut.expectedFrames, 300)
        XCTAssertEqual(cut.missing, 180)
        // 有结束包：录音豆说发完了，照原来的规则取最接近的口径
        XCTAssertEqual(check(done: true).verdict, .complete)
    }

    func testResumeScopeFollowsAutoSyncAndWhatTheUserAskedFor() {
        XCTAssertEqual(ResumeScope.after(autoSync: true, requested: []), .all)
        XCTAssertEqual(ResumeScope.after(autoSync: true, requested: [7]), .all)
        XCTAssertNil(ResumeScope.all.ids, "全部")
        // 自动同步关着：只接着下用户点过的那几条，不顺带下别的
        XCTAssertEqual(ResumeScope.after(autoSync: false, requested: [9, 7]), .only([7, 9]))
        XCTAssertEqual(ResumeScope.after(autoSync: false, requested: [9, 7])?.ids, [7, 9])
        XCTAssertNil(ResumeScope.after(autoSync: false, requested: []), "没人要：不接着下")
    }

    // MARK: 每条录音的进度

    func testWifiHandoffKeepsTheWholePercentOfSavedFrames() {
        var board = TransferBoard()
        for (fraction, percent) in [(179400.0 / 180000, 99), (0.29, 29), (0.57, 57), (0.58, 58), (1, 100)] {
            board.receive(1, fraction: fraction, secondsLeft: 3, route: .bluetooth)
            board.receive(1, fraction: 0, secondsLeft: nil, route: .wifi)
            board.endBatch()
            XCTAssertEqual(board.transfer(1)?.wholePercent, percent)
        }
    }

    func testVoiceTypingEndsWhileTheRecorderIsBusy() {
        var board = TransferBoard()
        board.receive(1, fraction: 0.6, secondsLeft: 122, route: .bluetooth)
        board.pauseForVoiceTyping()
        board.endBatch()
        board.voiceTypingEnded()
        XCTAssertEqual(board.transfer(1), RecordingTransfer(fraction: 0.6, route: .bluetooth, phase: .interrupted))
        board.beginBatch([2, 3])
        board.receive(2, fraction: 0.29, secondsLeft: 60, route: .bluetooth)
        XCTAssertEqual(board.remaining, [2, 3])
        board.finish(2)
        XCTAssertEqual(board.remaining, [3])
        board.endBatch()
        XCTAssertTrue(board.remaining.isEmpty)
    }

    func testWaitingOnlyIncludesTheCurrentBatchAndWifiKeepsTheSavedPrefix() {
        var board = TransferBoard()
        board.beginBatch([1, 2])
        board.receive(1, fraction: 0.4, secondsLeft: 90, route: .bluetooth)
        XCTAssertEqual(board.waiting, [2])
        board.endBatch()
        XCTAssertTrue(board.waiting.isEmpty)
        board.beginBatch([1, 3])
        board.receive(1, fraction: 0, secondsLeft: nil, route: .wifi)
        XCTAssertEqual(board.waiting, [3])
        board.endBatch()
        XCTAssertEqual(board.transfer(1), RecordingTransfer(fraction: 0.4, route: .wifi, phase: .interrupted))
        XCTAssertTrue(board.waiting.isEmpty)
    }

    func testTransferBoardTracksEachRecordingOnItsOwn() {
        var b = TransferBoard()
        b.receive(1, fraction: 0.4, secondsLeft: 600, route: .bluetooth)
        XCTAssertEqual(b.transfer(1), RecordingTransfer(fraction: 0.4, route: .bluetooth, phase: .receiving(secondsLeft: 600)))
        XCTAssertNil(b.transfer(2), "别的录音不显示进度")

        // 让给语音输入：记着停在 40%
        b.pauseForVoiceTyping()
        XCTAssertNil(b.liveID)
        XCTAssertEqual(b.transfer(1), RecordingTransfer(fraction: 0.4, route: .bluetooth, phase: .pausedForVoiceTyping))

        // 下另一条（Wi‑Fi）：停着的那条不变
        b.receive(2, fraction: 0.1, secondsLeft: nil, route: .wifi)
        XCTAssertEqual(b.transfer(1)?.phase, .pausedForVoiceTyping)
        XCTAssertEqual(b.transfer(2)?.route, .wifi)

        // 换回第一条：第二条停在了半路
        b.receive(1, fraction: 0.5, secondsLeft: 300, route: .bluetooth)
        XCTAssertEqual(b.transfer(2), RecordingTransfer(fraction: 0.1, route: .wifi, phase: .interrupted))

        // 这一轮停了（断开、睡眠）：进度留着，不再算在收
        b.interrupt()
        XCTAssertNil(b.liveID)
        XCTAssertEqual(b.transfer(1), RecordingTransfer(fraction: 0.5, route: .bluetooth, phase: .interrupted))

        // 存下来了；录音豆上没了的也去掉
        b.finish(1)
        XCTAssertNil(b.transfer(1))
        b.keep(only: [])
        XCTAssertNil(b.transfer(2))
        XCTAssertEqual(RecordingTransfer(fraction: 1.7, route: .bluetooth, phase: .interrupted).fraction, 1)
    }
}
