// SPDX-License-Identifier: Apache-2.0

import Foundation

// MARK: - 下载被打断以后怎么接着下（纯值，测试见 TransferRecoveryTests）
//
// 录音豆没有「停止传输」命令：请求一个文件后它一直发到文件末尾，主机不收也照发（PROTOCOL.md）。
// iOS 上下载常被打断（App 被挂起、进程被系统结束后在后台重新拉起），而系统会把蓝牙连接原样交还，
// 所以新进程连上时录音豆往往还在发上一次请求的数据。这时马上发新请求：续传回来的片号对不上，
// 再从头要就得到文件头 err=4（设备忙）。真机日志：2026-11-15 06:39:42、06:50:49。
//
// 做法：发新请求前先等录音豆安静下来（StreamQuiet）；等一会儿还在发就断开一次（PROTOCOL.md：断开能让实时流停下，
// 普通传输是否也停在真机上还没确认），还在发就继续等到它发完，等太久这次先不下、稍后再试。
// 被打断、设备忙、片号对不上都不算数据坏了：已经收好的连续前缀留着（keepsPartial，Mac 和 iOS 都按这条）。
// 等录音豆安静（StreamQuiet）只在 iOS 上做；Mac 合盖睡眠、连接断开后靠自动同步的退避接着下（ResumeScope）。

public enum StreamQuiet {
    /// 连着这么多秒没有没人在收的分片，就当录音豆停了
    public static let quietWindow: Double = 3
    /// 等了这么久还在发：断开重连一次
    public static let relinkAfter: Double = 8
    /// 最多等多久（一个长文件剩下的部分按 40 KB/s 发完要十几分钟）；再久这次就不下了，稍后再试
    public static let maxWait: Double = 20 * 60
    /// 最近断开过（这么多秒内）就不再断开，只等
    public static let relinkCooldown: Double = 5 * 60

    public enum Step: Equatable, Sendable {
        /// 安静了，可以发请求
        case proceed
        /// 还在发（或还没听够），再等等
        case wait
        /// 断开重连一次，让录音豆停下
        case relink
        /// 等太久了：这次不下，稍后再试
        case giveUp
    }

    /// `sinceLastStray`：离上次收到没人在收的分片过了多少秒（没收到过为 nil）；`listened`：已经听了多少秒；
    /// `sinceRelink`：离上次为这事断开过了多少秒（没断开过为 nil）
    public static func next(sinceLastStray: Double?, listened: Double, sinceRelink: Double?) -> Step {
        // 听够一个窗口、期间没有分片：录音豆没在发
        let quietFor = min(sinceLastStray ?? .infinity, listened)
        if quietFor >= quietWindow { return .proceed }
        if listened >= maxWait { return .giveUp }
        let streaming = sinceLastStray.map { $0 < quietWindow } ?? false
        let relinkedRecently = sinceRelink.map { $0 < relinkCooldown } ?? false
        if streaming, listened >= relinkAfter, !relinkedRecently { return .relink }
        return .wait
    }
}

public enum TransferRecovery {
    /// 这次没下完时临时文件（download.part）要不要留着。只有拿到的数据本身不能用（解不开、不像 Opus）才删；
    /// 设备报错（err=4 设备忙）、头是别的文件、续传首片对不上、各种中断：都是录音豆还在忙或连接的事，已收的前缀照样有效
    public static func keepsPartial(stop: DownloadStop, verdict: DownloadCheck.Verdict) -> Bool {
        guard case .rejected = verdict else { return true }
        switch stop {
        case .deviceError, .wrongFile, .resumeMismatch, .disconnected, .clockJump, .cancelled, .idle: return true
        case .done, .reachedExpected, .writeFailed: return false
        }
    }

    /// 停下的原因是不是「录音豆可能还在发」：下一次请求前要先等它安静
    public static func needsQuiet(_ stop: DownloadStop) -> Bool {
        switch stop {
        case .done, .reachedExpected, .disconnected: return false
        case .idle, .clockJump, .cancelled, .wrongFile, .deviceError, .writeFailed, .resumeMismatch: return true
        }
    }

    /// 同一个文件在这一轮同步里最多试几次（中间先等录音豆安静）
    public static let attemptsPerFile = 2
}

/// 下载停在半路以后，自动同步接着下哪些（Mac 和 iOS 共用）
public enum ResumeScope: Equatable, Sendable {
    /// 自动同步开着：录音豆上所有还没下载的
    case all
    /// 自动同步关着：只接着下用户亲手要下载、还没下完的这几条
    case only([UInt32])

    /// 都没有（自动同步关着、用户也没要过）返回 nil：不接着下
    public static func after(autoSync: Bool, requested: [UInt32]) -> ResumeScope? {
        if autoSync { return .all }
        return requested.isEmpty ? nil : .only(requested.sorted())
    }

    /// 交给同步的范围（nil = 全部）
    public var ids: [UInt32]? {
        if case let .only(ids) = self { return ids }
        return nil
    }
}

/// 一条录音这会儿在传输里的样子（列表行、详情页用；整体进度另有同步状态）
public struct RecordingTransfer: Equatable, Sendable {
    public enum Route: Equatable, Sendable { case bluetooth, wifi }
    public enum Phase: Equatable, Sendable {
        /// 正在收；`secondsLeft`：这一条估计还要多久（不知道为 nil）
        case receiving(secondsLeft: Double?)
        /// 让给了语音输入，听写结束后接着下
        case pausedForVoiceTyping
        /// 停在半路（连接断了、Mac 睡过、录音豆忙、没收完）：收过的片留在临时文件里
        case interrupted
    }

    /// 0…1，包括之前几次收下的
    public var fraction: Double
    public var route: Route
    public var phase: Phase

    /// Wi-Fi 刚接手时可能沿用蓝牙的精确进度。两种通道都只显示已完成的整数百分比。
    public var wholePercent: Int { Int((fraction * 100).nextUp) }

    public init(fraction: Double, route: Route, phase: Phase) {
        self.fraction = min(max(fraction, 0), 1)
        self.route = route
        self.phase = phase
    }
}

/// 每条录音的传输状态。同一时刻最多一条在收（蓝牙和 Wi‑Fi 不同时跑）；停在半路的记着停在哪儿，
/// 直到它重新开始、存下来，或者不再是要下载的
public struct TransferBoard: Equatable, Sendable {
    public private(set) var liveID: UInt32?
    public private(set) var waiting: Set<UInt32> = []
    /// 切换到 Wi-Fi 时只接着下当前文件和这一轮还在排队的文件。
    public var remaining: Set<UInt32> {
        guard let liveID else { return waiting }
        return waiting.union([liveID])
    }
    private var entries: [UInt32: RecordingTransfer] = [:]

    public init() {}

    public func transfer(_ id: UInt32) -> RecordingTransfer? { entries[id] }

    public mutating func beginBatch(_ ids: [UInt32]) { waiting = Set(ids) }

    public mutating func endBatch() {
        interrupt()
        waiting.removeAll()
    }

    /// 开始或接着收 `id`。另一条还标着在收时，它停在了半路
    public mutating func receive(_ id: UInt32, fraction: Double, secondsLeft: Double?, route: RecordingTransfer.Route) {
        if let live = liveID, live != id { interrupt() }
        waiting.remove(id)
        liveID = id
        // Wi‑Fi 在收到首个进度包前先报 0，不要清掉蓝牙已收的进度。
        let progress = fraction == 0 ? entries[id]?.fraction ?? 0 : fraction
        entries[id] = RecordingTransfer(fraction: progress, route: route, phase: .receiving(secondsLeft: secondsLeft))
    }

    /// 正在收的那条让给语音输入
    public mutating func pauseForVoiceTyping() { hold(.pausedForVoiceTyping) }

    public mutating func voiceTypingEnded() {
        for (id, entry) in entries where entry.phase == .pausedForVoiceTyping {
            entries[id]?.phase = .interrupted
        }
    }

    /// 正在收的那条停在了半路（这一轮同步结束、换文件、换通道）
    public mutating func interrupt() { hold(.interrupted) }

    /// 存下来了，或收过的不能用、删掉了：不再显示进度
    public mutating func finish(_ id: UInt32) {
        entries[id] = nil
        waiting.remove(id)
        if liveID == id { liveID = nil }
    }

    /// 只留还要下载的（别处下完了、录音豆上删了的去掉）
    public mutating func keep(only pending: Set<UInt32>) {
        waiting.formIntersection(pending)
        entries = entries.filter { pending.contains($0.key) }
        if let live = liveID, !pending.contains(live) { liveID = nil }
    }

    private mutating func hold(_ phase: RecordingTransfer.Phase) {
        guard let id = liveID else { return }
        liveID = nil
        entries[id]?.phase = phase
    }
}
