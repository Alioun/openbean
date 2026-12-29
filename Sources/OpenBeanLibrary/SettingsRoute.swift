// SPDX-License-Identifier: Apache-2.0

import Foundation

// MARK: - 设置在主窗口里的位置
//
// 所有设置都在侧栏底部的「设置」页：工具栏上分成几类（通用、录音豆、心力模式、语音输入、AI 和 agent），
// 一类一个表单。一个位置 = 一类，加上可选的一组（滚到那一组）。
// 0.5 以前设置是一个独立窗口，分 heart / voice / polish / library / agent / about 几页（models 是 about 更早的名字）；
// openbean://settings/<名字> 的老链接照样能用：这里把名字换成新的位置。纯值，方便测试。

/// 设置页的几类（工具栏上从左到右）
public enum SettingsCategory: String, Sendable, Hashable, CaseIterable {
    case general, recorder, heart, voiceTyping, ai
}

/// 设置页里可以直接翻到的一组（ScrollViewReader 的 id）；每一组只属于一类
public enum SettingsAnchor: String, Sendable, Hashable, CaseIterable {
    case library, notes, vault, about
    case recorderSync
    case cleanUp
    case summaries, llmServer, agents

    public var category: SettingsCategory {
        switch self {
        case .library, .notes, .vault, .about: return .general
        case .recorderSync: return .recorder
        case .cleanUp: return .voiceTyping
        case .summaries, .llmServer, .agents: return .ai
        }
    }
}

public struct SettingsRoute: Sendable, Hashable {
    public let category: SettingsCategory
    /// nil = 这一类的开头
    public let anchor: SettingsAnchor?

    public init(_ category: SettingsCategory) {
        self.category = category
        anchor = nil
    }

    public init(_ anchor: SettingsAnchor) {
        category = anchor.category
        self.anchor = anchor
    }

    /// 链接里的名字（openbean://settings/<名字>）；空 = 设置页的开头。不认识的名字 = nil
    public init?(link: String) {
        switch link.lowercased() {
        case "", "general": self.init(.general)
        case "heart": self.init(.heart)
        case "voice", "dictation", "voice-typing": self.init(.voiceTyping)
        case "polish", "clean-up", "cleanup": self.init(.cleanUp)
        case "recorder": self.init(.recorder)
        case "sync": self.init(.recorderSync)
        case "library": self.init(.library)
        case "notes": self.init(.notes)
        case "vault": self.init(.vault)
        case "ai": self.init(.ai)
        case "summaries": self.init(.summaries)
        case "llm": self.init(.llmServer)
        case "agent", "agents", "mcp": self.init(.agents)
        case "about", "models", "updates": self.init(.about)
        default: return nil
        }
    }
}
