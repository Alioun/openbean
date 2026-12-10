// SPDX-License-Identifier: Apache-2.0

import SwiftUI

// MARK: - 设备的叫法

/// iOS 版：心力模式开着时界面上把设备叫「心力豆」（Heart bean），关着叫「录音豆」（recorder）。Mac 版一直叫录音豆。
/// 中文目录里是两个键：英文原文分别写 Heart bean 和 recorder。带插值的句子在调用处成对写 String(localized:)
enum DeviceWord {
    static func title(heart: Bool) -> LocalizedStringKey { pick(heart, "Heart bean", "Recorder") }
    static func showDetails(heart: Bool) -> LocalizedStringKey { pick(heart, "Show Heart bean details", "Show recorder details") }
    /// 两种叫法里挑一个（参数写字面量，两个都进字符串目录）
    static func pick(_ heart: Bool, _ heartKey: LocalizedStringKey, _ normalKey: LocalizedStringKey) -> LocalizedStringKey {
        heart ? heartKey : normalKey
    }
}

/// App/Shared 里只在 iOS 上用的心力豆说法（Mac 版在共用代码里直接写录音豆）
enum HeartBeanText {
    static var cleanUp: String { String(localized: "Clean up Heart bean") }
    static var deviceBusy: String { String(localized: "Waiting until the Heart bean is free") }
    static var learningVoice: String {
        String(localized: "It needs long Heart mode recordings from two different days, with the Heart bean clipped on.")
    }
    static func deleted(_ n: Int) -> String { String(localized: "Deleted \(n) recordings from the Heart bean.") }
    static func kept(_ n: Int) -> String {
        String(localized: "\(n) stayed on the Heart bean because they couldn't be checked against the copy on this iPhone.")
    }
    static func deletedCount(_ n: Int) -> String { String(localized: "\(n) deleted from the Heart bean") }
    static func connectionDropped(heart: Bool) -> String {
        heart ? String(localized: "The connection dropped. Sync continues when the Heart bean reconnects.")
              : String(localized: "The connection dropped. Sync continues when the recorder reconnects.")
    }
    static func stillSending(heart: Bool) -> String {
        heart ? String(localized: "The Heart bean is still busy sending. Sync continues shortly from where it stopped.")
              : String(localized: "The recorder is still busy sending. Sync continues shortly from where it stopped.")
    }
}
