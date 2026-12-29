// SPDX-License-Identifier: Apache-2.0

import OpenBeanLibrary
import OpenBeanVoice
import Carbon.HIToolbox
import SwiftUI

// 所有设置都在侧栏底部的「设置」页（SettingsPage）：工具栏上的分段选择分成通用、录音豆、心力模式、语音输入、
// AI 和 agent 五类，一类一个表单。模块页右上角的齿轮打开这里对应的一类。
// 位置（哪一类、翻到哪一组）由 SettingsRoute 描述，老链接 openbean://settings/<名字> 也换成它。

// MARK: - 设置页

struct SettingsPage: View {
    let model: AppModel

    var body: some View {
        @Bindable var nav = model.nav
        let settings = model.settings
        Group {
            switch nav.settingsCategory {
            case .general: GeneralSettings(model: model)
            case .recorder: SettingsForm(nav: nav) { RecorderSettingsSections(settings: settings, nav: nav) }
            case .heart: HeartSettings(settings: settings, notes: model.library.notes, nav: nav)
            case .voiceTyping: VoiceTypingSettings(settings: settings, nav: nav)
            case .ai: AISettings(settings: settings, nav: nav)
            }
        }
        .navigationTitle("Settings")
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("Settings category", selection: $nav.settingsCategory) {
                    ForEach(SettingsCategory.allCases, id: \.self) { c in
                        Text(c.title).tag(c)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
        }
    }
}

extension SettingsCategory {
    /// 工具栏上的名字
    var title: LocalizedStringKey {
        switch self {
        case .general: return "General"
        case .recorder: return "Recorder"
        case .heart: return "Heart mode"
        case .voiceTyping: return "Voice typing"
        case .ai: return "AI & agents"
        }
    }
}

/// 设置页的一类：一个表单。导航指定了其中一组就滚过去
struct SettingsForm<Content: View>: View {
    let nav: Navigator
    let content: Content

    init(nav: Navigator, @ViewBuilder content: () -> Content) {
        self.nav = nav
        self.content = content()
    }

    var body: some View {
        ScrollViewReader { proxy in
            Form { content }
                .formStyle(.grouped)
                .modifier(ScrollToSettingsAnchor(nav: nav, proxy: proxy))
        }
    }
}

// MARK: - 语音输入

struct VoiceTypingSettings: View {
    @Bindable var settings: Settings
    let nav: Navigator

    var body: some View {
        SettingsForm(nav: nav) {
            VoiceSettingsSections(settings: settings)
            Section {
                Toggle(isOn: $settings.polishEnabled) {
                    Text("Clean up each sentence with an LLM")
                    Text("Removes filler words, fixes likely homophones using your word list and keeps your wording.")
                }
                LabeledContent("Clean-up uses the LLM server") {
                    Button("LLM server settings…") { nav.open(SettingsRoute(.llmServer)) }
                }
            } header: {
                Text("Clean-up")
            }
            .id(SettingsAnchor.cleanUp)
            Section {
                Button("Edit personal word list…") {
                    _ = AppPaths.readGlossary()
                    NSWorkspace.shared.open(AppPaths.glossary)
                }
                .buttonStyle(.link)
            } header: {
                Text("Personal word list")
            } footer: {
                Text("One term per line: names, product names, jargon. OpenBean fixes same-sounding names and spelling to these without an LLM, in voice typing and in library transcripts (where only terms of three or more characters are fixed by sound); clean-up prefers them too. For a word it keeps mishearing, add what it hears after an equals sign: Claude Code = cloud code, 克劳德 code")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

/// 触发、输出、停顿
private struct VoiceSettingsSections: View {
    @Bindable var settings: Settings
    @State private var trusted = Typist.trusted
    private let tick = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        Section("Trigger") {
            // 分段按钮按文字宽度靠右；直接给 Picker 加 fixedSize 会让整行收缩、按钮浮在中间
            LabeledContent("Recorder button") {
                Picker("Recorder button", selection: $settings.buttonDictates) {
                    Text("Voice typing").tag(true)
                    Text("Record only").tag(false)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
            Picker("Keyboard shortcut", selection: $settings.hotkey) {
                ForEach(Hotkey.Preset.allCases) { Text($0.label).tag($0) }
            }
            if settings.hotkey == .custom { ShortcutRecorder(settings: settings) }
            Toggle(isOn: $settings.readySound) {
                Text("Play a sound when it's ready to listen")
                Text("A soft tick when the bar turns into a microphone")
            }
        }

        Section("Output") {
            Toggle(isOn: $settings.typeIntoApp) {
                Text("Type into the active app")
                Text("Needs Accessibility permission. When off, the text is copied to the clipboard.")
            }
            if settings.typeIntoApp {
                HStack(spacing: 8) {
                    Circle().fill(trusted ? Color.green : .orange).frame(width: 8, height: 8)
                    Text(trusted ? "Accessibility permission granted" : "Needs Accessibility permission")
                        .foregroundStyle(trusted ? .secondary : .primary)
                    Spacer()
                    Button("Open System Settings") { Typist.requestTrust(); Typist.openAccessibilitySettings() }
                        .buttonStyle(.link)
                }
            }
            Toggle(isOn: $settings.keepHistory) {
                Text("Keep voice typing history on this Mac")
                Text("Shown on the Voice typing page and in Today")
            }
        }
        .onReceive(tick) { _ in trusted = Typist.trusted }

        Section {
            SliderRow(title: "End a phrase after a pause of", value: $settings.sentencePause, range: 0.4...1.5)
            SliderRow(title: "New paragraph after a pause of", value: $settings.paragraphGap, range: 1.0...5.0)
            PauseTimeline(phrase: settings.sentencePause, paragraph: settings.paragraphGap)
        } header: {
            Text("Pauses and layout")
        } footer: {
            Text("A too-short phrase pause chops sentences and hurts accuracy. Restart OpenBean after changing it.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// 停顿时间轴：多久定稿、哪段算逗号、哪段算句号、多久换段
private struct PauseTimeline: View {
    let phrase: Double
    let paragraph: Double

    var body: some View {
        let comma = 0.3
        let period = max(paragraph - phrase - comma, 0.2)
        let tail = 0.8
        GeometryReader { geo in
            let total = phrase + comma + period + tail
            let w = geo.size.width / total
            HStack(spacing: 0) {
                segment(Text("\(phrase, specifier: "%.1f") s · phrase"), width: phrase * w, color: Color(red: 0.478, green: 0.525, blue: 0.722))
                segment(Text("comma"), width: comma * w, color: Color(red: 0.616, green: 0.667, blue: 1))
                segment(Text("full stop"), width: period * w, color: Color(red: 0.725, green: 0.769, blue: 0.925))
                segment(Text("\(paragraph, specifier: "%.1f") s · new paragraph"), width: tail * w, color: .accentColor, emphasis: true)
            }
        }
        .frame(height: 30)
        .accessibilityElement(children: .combine)
    }

    private func segment(_ label: Text, width: CGFloat, color: Color, emphasis: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Rectangle().fill(color).frame(height: 3)
            label.font(.caption2).foregroundStyle(emphasis ? Color.accentColor : .secondary)
                .lineLimit(1).fixedSize()
        }
        .frame(width: width, alignment: .leading)
    }
}

struct SliderRow: View {
    let title: LocalizedStringKey
    @Binding var value: Double
    let range: ClosedRange<Double>
    var body: some View {
        LabeledContent(title) {
            HStack {
                Slider(value: $value, in: range, step: 0.1).frame(width: 180)
                Text("\(value, specifier: "%.1f") s").monospacedDigit().frame(width: 44, alignment: .trailing)
            }
        }
    }
}

// MARK: - AI 和 agent：摘要和日记用哪个大模型、大模型服务、给 agent 用（MCP）

struct AISettings: View {
    @Bindable var settings: Settings
    let nav: Navigator

    var body: some View {
        SettingsForm(nav: nav) {
            SummariesSection(settings: settings)
                .id(SettingsAnchor.summaries)
            LLMServerSection(settings: settings)
                .id(SettingsAnchor.llmServer)
            AgentSettingsSection(settings: settings)
                .id(SettingsAnchor.agents)
        }
    }
}

/// 摘要、段摘要和日记用哪个大模型：大模型服务、用户装的 Claude Code 或 Codex，或者进阶的经 MCP 的 agent。润色总是用大模型服务
private struct SummariesSection: View {
    @Bindable var settings: Settings
    /// 用户的 shell 里装了哪些命令行（没查完时不标「未安装」）
    @State private var installed: Set<AgentCLI>?

    var body: some View {
        Section {
            Toggle(isOn: $settings.summarizeRecordings) {
                Text("Summarise recordings after transcription")
                Text("Title, summary, key points and to-dos. Skipped while the model chosen below isn't available.")
            }
            TodoCapPicker(settings: settings)
            Picker(selection: $settings.llmChoiceStored) {
                Text("LLM server").tag(LLMChoice.service.rawValue)
                cliOption(.claudeCode).tag(LLMChoice.claudeCode.rawValue)
                cliOption(.codex).tag(LLMChoice.codex.rawValue)
                Text("Agent over MCP (advanced)").tag(LLMChoice.agent.rawValue)
            } label: {
                Text("Write summaries and the diary with")
                Text("Clean-up always uses the LLM server.")
            }
            if settings.llmChoice.cli != nil {
                Label {
                    Text(settings.llmDisclosure.sentence)
                } icon: {
                    Image(systemName: "icloud").foregroundStyle(.orange)
                }
                .font(.callout)
                LLMServiceStatusRow(settings: settings)
            } else if settings.llmChoice == .agent && !settings.agentActions {
                // 选了 agent 却没允许它写摘要：就地打开，不让人去别处找那个开关
                LabeledContent {
                    Button("Allow agents") { settings.agentActions = true }
                } label: {
                    Label("Agents aren't allowed to save summaries yet, so nothing is summarized.",
                          systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                }
            } else if settings.llmChoice == .agent {
                Text("Your agent writes them while it serves OpenBean's requests through the openbean MCP server, for example with its write_heart_diary prompt. Transcripts go to the agent and the model behind it. Without an agent, recordings are still synced and transcribed, and the rest is written once an agent is back.")
                    .font(.callout).foregroundStyle(.secondary)
                // 选了 agent：这一行看有没有 agent 接着。选了服务器时，状态在下面「大模型服务」那组里，这里不重复
                LLMServiceStatusRow(settings: settings)
            }
        } header: {
            Text("Summaries and diary")
        }
        .task {
            #if DEMO || DEBUG
            if Flavor.isFake { installed = Set(AgentCLI.allCases); return } // 演示版、预览不跑命令行
            #endif
            installed = await CLIBackend.installed()
            // 「再查一次」或一次调用发现装上了（或卸掉了）：选项旁的「未安装」跟着变
            for await _ in NotificationCenter.default.notifications(named: CLIStatusBoard.installedChanged) {
                installed = await CLIBackend.installed()
            }
        }
    }

    private func cliOption(_ cli: AgentCLI) -> Text {
        installed.map { !$0.contains(cli) } == true ? Text("\(cli.name) (not installed)") : Text(verbatim: cli.name)
    }
}

/// 大模型服务（OpenAI 兼容）：润色总是用它，摘要和日记选了它时用它
private struct LLMServerSection: View {
    @Bindable var settings: Settings
    @State private var status: Polisher.Status?
    @State private var checking = false

    private var url: URL? { URL(string: settings.polishEndpoint) }
    private var isCloud: Bool { url.map { !Polisher.isLocal($0) } ?? false }

    var body: some View {
        Section {
            TextField("Server address", text: $settings.polishEndpoint, prompt: Text("http://127.0.0.1:8092"))
            SecureField("API key", text: $settings.polishAPIKey, prompt: Text("Only needed for cloud services"))
            TextField("Model name", text: $settings.polishModel)
            HStack(spacing: 8) {
                if checking {
                    ProgressView().controlSize(.small)
                } else if let status {
                    Circle().fill(status == .ok ? Color.green : .orange).frame(width: 8, height: 8)
                    statusText(status).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer()
                Button("Check connection") { Task { await check() } }
            }
            if isCloud, let host = url?.host {
                Label {
                    Text("\(host) receives each sentence for clean-up and transcripts for summaries and the diary. These features only send text.")
                } icon: {
                    Image(systemName: "icloud").foregroundStyle(.orange)
                }
                .font(.callout)
            }
        } header: {
            Text("LLM server")
        } footer: {
            Text("Any OpenAI-compatible server works: llama.cpp (llama-server), Ollama or LM Studio on this Mac, or cloud services such as DeepSeek, Qwen, Kimi and OpenAI. The API key is kept in your keychain. Clean-up in voice typing always uses this server. Summaries and the diary use it when it's chosen above.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .task { await check() }
        .onChange(of: settings.polishEndpoint) { status = nil }
        .onChange(of: settings.polishAPIKey) { status = nil }
    }

    private func statusText(_ s: Polisher.Status) -> Text {
        switch s {
        case .ok: return Text("Connected")
        case .unauthorized: return Text("Connected, but the API key was rejected")
        case let .unreachable(why): return Text("Not reachable: \(why)")
        }
    }

    private func check() async {
        #if DEMO || DEBUG
        if Flavor.isFake { status = .ok; return } // 演示版、预览不连任何服务
        #endif
        guard let url else { status = .unreachable(String(localized: "invalid address")); return }
        checking = true
        status = await Polisher.check(url, apiKey: settings.polishAPIKey)
        checking = false
    }
}

// MARK: - 录音豆：同步、从设备删除

struct RecorderSettingsSections: View {
    @Bindable var settings: Settings
    let nav: Navigator

    var body: some View {
        Section {
            // 心力模式下固定自动同步：开关锁住、显示为开（关掉心力模式后回到用户自己的选择）
            Toggle(isOn: settings.mode.autoSyncLocked ? .constant(true) : $settings.autoSync) {
                Text("Sync new recordings automatically")
                if settings.mode.autoSyncLocked {
                    Text("Always on in Heart mode")
                } else {
                    Text("Over Bluetooth, when the recorder connects or goes back in its case")
                }
            }
            .disabled(settings.mode.autoSyncLocked)
        } header: {
            Text("Sync")
        } footer: {
            Text("Large recordings can be fetched over the recorder's own Wi‑Fi: OpenBean offers it in the toolbar while a long sync is running.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .id(SettingsAnchor.recorderSync)

        Section("Deleting from the device") {
            Toggle(isOn: $settings.deleteDictationAudio) {
                Text("Delete voice-typing audio from the recorder")
                Text("Only files OpenBean created for voice typing are deleted. Deleted audio can't be recovered.")
            }
            if settings.heartMode {
                // 心力模式的「同步后从录音豆删除」在心力模式那一类里
                LabeledContent {
                    Button("Heart mode settings…") { nav.open(SettingsRoute(.heart)) }
                } label: {
                    Text(settings.heartDeleteFromRecorder ? "Recordings are deleted from the recorder after they're synced"
                                                          : "Recordings stay on the recorder after they're synced")
                    Text("Set in Heart mode.")
                }
            }
        }
    }
}

// MARK: - 通用：录音库、笔记和日记、语音模型、更新和关于

private struct GeneralSettings: View {
    let model: AppModel

    var body: some View {
        @Bindable var settings = model.settings
        SettingsForm(nav: model.nav) {
            Section {
                Toggle(isOn: $settings.autoTranscribe) {
                    Text("Transcribe recordings after download")
                }
                if settings.autoTranscribe { RecordingModelPicker(settings: settings, cloud: model.library.cloud) }
                Toggle(isOn: $settings.cleanTranscripts) {
                    Text("Clean up filler words in transcripts")
                    Text("Hides filler words, stutters and repeats when you read, copy or export a transcript. The original text is kept; switch between Clean and Original above a transcript.")
                }
                LabeledContent("Recordings folder") {
                    Button("Show in Finder") { NSWorkspace.shared.open(AppPaths.library) }
                }
                // 和心力模式那一类里的是同一个设置
                DayStartPicker(settings: settings)
            } header: {
                Text("Recordings")
            } footer: {
                Text("The day start is used to group recordings and voice typing by day.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .id(SettingsAnchor.library)
            NoteSettingsSections(settings: settings, notes: model.library.notes, nav: model.nav)
            VaultSettingsSection(settings: settings, vault: model.library.notes.vault)
            Section("Speech models") {
                ModelStatusRow(models: model.models)
            }
            .id(SettingsAnchor.about)
            AboutSection(updater: model.updater)
        }
    }
}

/// 版本、更新、源代码、日志
private struct AboutSection: View {
    @Bindable var updater: Updater

    private var version: String {
        let info = Bundle.main.infoDictionary ?? [:]
        let short = info["CFBundleShortVersionString"] as? String ?? ""
        let build = info["CFBundleVersion"] as? String ?? ""
        return build.isEmpty ? short : "\(short) (\(build))"
    }

    var body: some View {
        Section("OpenBean") {
            LabeledContent("Version") {
                HStack {
                    Text(version).textSelection(.enabled)
                    Button("Check now") { updater.check() }
                        .disabled(!updater.canCheck)
                }
            }
            Toggle("Automatically check for updates", isOn: $updater.automaticallyChecks)
                .disabled(!updater.isAvailable)
            HStack(spacing: 16) {
                Link("Source code and protocol notes", destination: URL(string: "https://github.com/Alioun/openbean")!)
                Button("Open log") { NSWorkspace.shared.open(AppPaths.log) }
                    .buttonStyle(.link)
            }
            // 菜单栏图标左键直接打开主窗口，菜单要右键才出来：这里也放一个退出，不知道右键的人也能退出
            LabeledContent {
                Button("Quit OpenBean") { NSApp.terminate(nil) }
            } label: {
                Text("OpenBean keeps running in the menu bar after you close this window. Right-click its icon for the menu.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
    }
}

struct ModelStatusRow: View {
    let models: ModelStore
    var body: some View {
        HStack {
            switch models.state {
            case .checking:
                ProgressView().controlSize(.small); Text("Checking…")
            case .missing:
                Label("Not downloaded (about 240 MB)", systemImage: "arrow.down.circle")
                Spacer()
                Button("Download") { Task { await models.download() } }
            case let .downloading(p):
                ProgressView(value: p) { Text("Downloading speech models… \(Int(p * 100))%") }
            case .ready:
                // 「正常」统一画法：绿色的图标，文字照常
                Label {
                    Text("SenseVoice and voice activity models are ready")
                } icon: {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                }
            case let .failed(e):
                Label(e, systemImage: "xmark.octagon").foregroundStyle(.red)
                Spacer()
                Button("Retry") { Task { await models.download() } }
            }
        }
    }
}

/// 录一个自定义快捷键：点按钮后按下组合键；Esc 取消。录的时候先停掉现有快捷键，免得它被触发
struct ShortcutRecorder: View {
    @Bindable var settings: Settings
    @State private var recording = false
    @State private var monitor: Any?
    @State private var hint: String?

    var body: some View {
        LabeledContent {
            HStack(spacing: 8) {
                if let hint { Text(hint).font(.caption).foregroundStyle(.secondary) }
                Button(recording ? String(localized: "Press the shortcut…")
                                 : (settings.hotkeyCustom?.label ?? String(localized: "Record shortcut"))) {
                    recording ? stop() : start()
                }
            }
        } label: {
            Text("Custom shortcut")
            Text("Click, then press the keys. Use ⌘, ⌥ or ⌃ with a key, or an F key on its own. Esc cancels.")
        }
        .onDisappear { stop() }
    }

    private func start() {
        recording = true
        hint = nil
        Hotkey.shared.register(nil)
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            if Int(e.keyCode) == kVK_Escape { stop(); return nil }
            guard let combo = Hotkey.Combo(event: e) else {
                hint = String(localized: "Add ⌘, ⌥ or ⌃")
                return nil
            }
            // 先试着注册：被系统或别的 App 占用就不保存
            if Hotkey.shared.register((combo.code, combo.mods)) {
                settings.hotkeyCustom = combo
                stop()
            } else {
                hint = String(localized: "\(combo.label) is taken by another app")
            }
            return nil
        }
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        guard recording else { return }
        recording = false
        Hotkey.shared.register(settings.hotkeyKey)
    }
}
