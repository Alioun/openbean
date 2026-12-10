// SPDX-License-Identifier: Apache-2.0

import Foundation
import OpenBeanKit

/// 给人看的出错说法：一句出了什么事，一句怎么办。原始错误只写日志，界面上不出现
enum ErrorText {
    /// 连接断了（蓝牙超时、断开）：同步和删除都这么说
    private static func dropped(_ error: Error) -> Bool {
        switch error as? LinkError {
        case .timeout?, .disconnected?: return true
        default: return false
        }
    }

    /// 读录音豆上的文件列表失败
    static func listing(_ error: Error) -> String {
        dropped(error)
            ? String(localized: "The connection dropped. Sync continues when the recorder reconnects.")
            : String(localized: "Couldn't read the list of recordings on the recorder. Try Sync again.")
    }

    /// 下载一条录音失败
    static func download(_ error: Error) -> String {
        dropped(error)
            ? String(localized: "The connection dropped. Sync continues when the recorder reconnects.")
            : String(localized: "A recording couldn't be downloaded. Try Sync again.")
    }

    /// 从录音豆删除失败（录音页的提示框、清理语音输入文件）
    static func delete(_ error: Error) -> String {
        if dropped(error) { return String(localized: "The connection dropped. Try again when the recorder reconnects.") }
        switch error as? DeleteError {
        case let .refused(r)?:
            switch r {
            case .busy: return String(localized: "The recorder is busy with a sync or voice typing. Try again when it's done.")
            case .recording: return String(localized: "The recorder is recording. Try again after it stops.")
            case .notOnRecorder: return String(localized: "This recording is no longer on the recorder.")
            case .notDownloaded: return String(localized: "This recording isn't fully on this Mac yet. Sync it first.")
            case .localAudioMissing, .emptyRecording, .durationMismatch:
                return String(localized: "The copy on this Mac doesn't match the recorder, so the recording stays on the recorder.")
            }
        case .rejected?, .stillPresent?:
            return String(localized: "The recorder didn't delete the recording. Try again in a moment.")
        case .othersMissing?:
            return String(localized: "Other recordings also went missing from the recorder. Sync to see what's still on it.")
        case nil:
            return String(localized: "Couldn't delete from the recorder. Try again in a moment.")
        }
    }

    /// 语音模型下载失败
    static var modelDownload: String {
        String(localized: "The download stopped. Check the internet connection and try again.")
    }
}
