// SPDX-License-Identifier: Apache-2.0

import OpenBeanLibrary
import SwiftUI

// MARK: - 心力模式页（侧栏第一项）
//
// 开着：今天的内容（标题「今天」、日期、前后翻天），右上角齿轮打开设置页的「心力模式」一类。
// 关着：一个空状态和「设置心力模式…」按钮（打开心力模式介绍，走完才开）；其他页面照普通模式工作。
// 两种模式下打开主窗口都落在这一页。打开心力模式只走介绍的最后一步；设置页里最上面的开关只用来关。

struct HeartPage: View {
    let model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let settings = model.settings, nav = model.nav
        Group {
            if !settings.heartMode {
                HeartOffView {
                    openWindow(id: "heart-intro")
                    bringToFront("heart-intro")
                }
                .navigationTitle("Heart mode")
            } else {
                TodayView(model: model)
            }
        }
        .toolbar {
            if settings.heartMode {
                ToolbarItem(placement: .primaryAction) {
                    ModuleSettingsButton(nav: nav, category: .heart, help: Text("Heart mode settings"))
                }
            }
        }
        .onChange(of: settings.heartMode) { _, now in
            Log.write(now ? "打开心力模式" : "关闭心力模式")
            if now {
                nav.day = nil
                model.library.notes.diary.catchUp()
            }
        }
    }
}

/// 心力模式关着时整页一个空状态；按钮打开心力模式介绍
struct HeartOffView: View {
    let setUp: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label("Heart mode is off", systemImage: "heart")
        } description: {
            Text("Wear it all day, put it back in its case, and it's sorted into today's record automatically. Recording and voice typing work as usual.")
        } actions: {
            Button("Set up Heart mode…", action: setUp)
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
        }
    }
}

/// 「今天」标题旁的小标识：心力模式开着
struct HeartOnBadge: View {
    var body: some View {
        Label("Heart mode on", systemImage: "heart.fill")
            .font(.caption.weight(.medium))
            .foregroundStyle(Color.accentColor)
            .padding(.horizontal, 8).padding(.vertical, 2)
            .background(Capsule().fill(Color.accentColor.opacity(0.12)))
    }
}

/// 模块页工具栏右上角的齿轮：打开设置页里这个模块的那一类
struct ModuleSettingsButton: View {
    let nav: Navigator
    let category: SettingsCategory
    let help: Text

    var body: some View {
        Button { nav.open(SettingsRoute(category)) } label: {
            Label("Settings", systemImage: "gearshape")
        }
        .help(help)
    }
}

// MARK: - 语音输入页：语音输入的记录（设置在设置页的「语音输入」一类）

struct DictationPage: View {
    let model: AppModel

    var body: some View {
        let nav = model.nav
        DictationHistoryView(log: model.log, settings: model.settings, library: model.library) {
            nav.open(SettingsRoute(.voiceTyping))
        }
        .navigationTitle("Voice typing")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                ModuleSettingsButton(nav: nav, category: .voiceTyping, help: Text("Voice typing settings"))
            }
        }
    }
}

// MARK: - 设置页翻到指定的一组

/// 设置页里可以翻到的一组：出现时如果导航指定了它，就滚过去
struct ScrollToSettingsAnchor: ViewModifier {
    let nav: Navigator
    let proxy: ScrollViewProxy

    func body(content: Content) -> some View {
        content.onChange(of: nav.settingsAnchor, initial: true) { _, anchor in
            guard let anchor else { return }
            // 等这一页排好版再滚
            DispatchQueue.main.async {
                withAnimation { proxy.scrollTo(anchor, anchor: .top) }
                nav.settingsAnchor = nil
            }
        }
    }
}
