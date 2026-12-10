// SPDX-License-Identifier: Apache-2.0

import AppKit
import OpenBeanLibrary
import OpenBeanVoice
import SwiftUI

// MARK: - 设置页 →「心力模式」一类（心力模式页右上角的齿轮也打开这里）
//
// 总开关 + 心力模式下各项的选择。心力模式关着时最上面是「设置心力模式…」（走介绍，最后一步才打开），下面各项灰掉；
// 开着时是开关，关掉后心力模式页回到「已关闭」的空状态。
// 「一天从几点开始」和「通用」里的是同一个设置（settings.dayStartHour）。

struct HeartSettings: View {
    @Bindable var settings: Settings
    let notes: NoteService
    let nav: Navigator

    @Environment(\.openWindow) private var openWindow

    private var on: Bool { settings.heartMode }

    var body: some View {
        SettingsForm(nav: nav) {
            Section {
                if on {
                    Toggle(isOn: $settings.heartMode) { label }
                } else {
                    LabeledContent {
                        Button("Set up Heart mode…") {
                            openWindow(id: "heart-intro")
                            bringToFront("heart-intro")
                        }
                    } label: { label }
                }
                LLMServiceStatusRow(settings: settings) { nav.open(SettingsRoute(.summaries)) }
            }

            Group {
                Section {
                    DayStartPicker(settings: settings)
                    LabeledContent {
                        TextField("Diary folder", text: $settings.diaryFolder, prompt: Text("Diary"))
                            .labelsHidden().frame(maxWidth: 180)
                    } label: {
                        Text("Diary folder")
                        if notes.diary.diaryFolderInvalid {
                            Text("Must stay inside the notes folder or one level above it; using the default for now.")
                                .foregroundStyle(.orange)
                        } else if notes.notesFolder == nil {
                            Text("Choose a notes folder in Settings to also save each day's diary as a Markdown file. Until then it's shown in Today.")
                        } else {
                            Text("Relative to the notes folder, for example Diary or ../Journal")
                        }
                    }
                    Toggle(isOn: $settings.heartRecordingNotes) {
                        Text("Also write a note for each recording")
                        Text("Off: only the diary is written. Notes already saved stay as they are.")
                    }
                } header: {
                    Text("Each day")
                }

                Section {
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Syncs over Bluetooth when the recorder goes back in its case near this Mac.")
                            Text("Always on in Heart mode")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    } icon: {
                        Image(systemName: "arrow.triangle.2.circlepath").foregroundStyle(.secondary)
                    }
                    Toggle(isOn: $settings.heartDeleteFromRecorder) {
                        Text("Delete the recording from the recorder after it's synced and transcribed")
                        Text("Deleted recordings can't be recovered. A recording is only deleted when the copy on this Mac is complete and checked against the recorder.")
                    }
                } header: {
                    Text("Sync")
                }

                Section {
                    Picker(selection: $settings.heartAudioRetention) {
                        Text("Delete after transcription").tag(AudioRetention.afterTranscription)
                        Text("Keep for 7 days").tag(AudioRetention.sevenDays)
                        Text("Keep").tag(AudioRetention.forever)
                    } label: {
                        Text("Audio on this Mac")
                        Text("Transcripts, summaries and the diary are kept. Applies to recordings synced in Heart mode.")
                    }
                    .onChange(of: settings.heartAudioRetention) { _, r in
                        Log.write("心力模式：本机音频保留改为 \(r.rawValue)")
                        notes.library?.applyAudioRetention()
                    }
                    Toggle(isOn: $settings.heartAgentTranscripts) {
                        Text("Let agents (MCP) read the transcripts of Heart mode recordings")
                        Text("Off: agents get the diary and conversation summaries, not the words.")
                    }
                } header: {
                    Text("Privacy")
                }

                if let speakers = notes.library?.speakers { MyVoiceSection(speakers: speakers) }
            }
            .disabled(!on)
        }
    }

    @ViewBuilder private var label: some View {
        Text("Heart mode")
        Text("Wear your recorder all day. When it goes back in its case, OpenBean syncs the day, splits it into conversations and writes today's diary and to-dos.")
    }
}

/// 「一天从几点开始」（设置页的「通用」和「心力模式」共用这一个设置）
struct DayStartPicker: View {
    @Bindable var settings: Settings
    var body: some View {
        Picker(selection: $settings.dayStartHour) {
            ForEach(0..<7) { h in
                Text(Calendar.current.date(bySettingHour: h, minute: 0, second: 0, of: Date())!
                    .formatted(date: .omitted, time: .shortened)).tag(h)
            }
        } label: {
            Text("A day starts at")
            Text("With 4:00 AM, a conversation at 2 AM still counts as the day before.")
        }
    }
}

/// 写摘要和日记的大模型通不通（大模型服务；选了 Claude Code、Codex 时它找不找得到、登没登录；选了经 MCP 的 agent 时有没有 agent 接着）：
/// 出现时探测一次。不通时日记和段摘要等它恢复后补上。openSettings 有值时多一个按钮，打开设置页的「AI 和 agent」
struct LLMServiceStatusRow: View {
    @Bindable var settings: Settings
    var openSettings: (() -> Void)?
    @State private var status: Polisher.Status?
    @State private var cliStatus: CLIStatus?
    @State private var checking = false

    private var url: URL? { URL(string: settings.polishEndpoint) }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            if checking {
                ProgressView().controlSize(.small)
                if let cli = settings.llmChoice.cli {
                    Text("Checking \(cli.name)…").foregroundStyle(.secondary)
                } else {
                    Text("Checking the LLM server…").foregroundStyle(.secondary)
                }
            } else if let cli = settings.llmChoice.cli, let cliStatus {
                Circle().fill(cliStatus.isReady ? Color.green : .orange).frame(width: 8, height: 8)
                VStack(alignment: .leading, spacing: 2) {
                    switch cliStatus {
                    case let .ready(model):
                        Text("\(cli.name) is ready")
                        if let model {
                            Text(verbatim: model).font(.caption).foregroundStyle(.secondary)
                        }
                    case .notInstalled:
                        Text("\(cli.name) isn't installed")
                        Text(CLIText.problem(cli, cliStatus)).font(.caption).foregroundStyle(.secondary)
                    case .notLoggedIn:
                        Text("\(cli.name) isn't signed in")
                        Text("Run \(cli.command) once in Terminal to sign in. Recordings are still synced and transcribed; the diary and conversation summaries are written once it works.")
                            .font(.caption).foregroundStyle(.secondary)
                    case let .failed(why):
                        Text("\(cli.name) didn't answer")
                        Text(verbatim: why).font(.caption).foregroundStyle(.secondary).lineLimit(3).textSelection(.enabled)
                    }
                }
            } else if settings.llmChoice == .agent, let status {
                // 选了经 MCP 的 agent：看有没有 agent 接着（openbean-mcp 的心跳）
                Circle().fill(status == .ok ? Color.green : .orange).frame(width: 8, height: 8)
                VStack(alignment: .leading, spacing: 2) {
                    if status == .ok {
                        Text("Your agent is connected")
                    } else {
                        Text("No agent is connected")
                        Group {
                            if settings.agentActions {
                                Text("Recordings are still synced and transcribed; the diary and conversation summaries are written while your agent serves OpenBean's requests.")
                            } else {
                                Text("Turn on \"Let agents save summaries and start a sync\" in Settings → AI & agents.")
                            }
                        }
                        .font(.caption).foregroundStyle(.secondary)
                    }
                }
            } else if settings.llmChoice.cli == nil, let status {
                Circle().fill(status == .ok ? Color.green : .orange).frame(width: 8, height: 8)
                VStack(alignment: .leading, spacing: 2) {
                    switch status {
                    case .ok:
                        Text("LLM server connected")
                        if let u = url, !Polisher.isLocal(u), let host = u.host {
                            Text("Conversation text is sent to \(host) for the diary and summaries.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    case .unauthorized:
                        Text("The LLM server rejected the API key")
                        Text("The diary and conversation summaries are written once it works again.")
                            .font(.caption).foregroundStyle(.secondary)
                    case .unreachable:
                        Text("The LLM server is not reachable")
                        Text("Recordings are still synced and transcribed; the diary and conversation summaries are written once the server is back.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            Spacer()
            if !checking, needsAttention {
                Button("Check again") { Task { await check(force: true) } }
            }
            if let openSettings {
                Button("AI & agents settings…", action: openSettings).buttonStyle(.link)
            }
        }
        .task(id: settings.polishEndpoint + settings.llmChoiceStored) { await check(force: false) }
    }

    private var needsAttention: Bool {
        if settings.llmChoice.cli != nil { return cliStatus.map { !$0.isReady } ?? false }
        return status != nil && status != .ok
    }

    private func check(force: Bool) async {
        #if DEMO || DEBUG
        if Flavor.isFake { // 演示版、预览不连任何服务、不跑命令行
            status = DemoState.llmReachable ? .ok : .unreachable("connection refused")
            cliStatus = DemoState.llmReachable ? .ready(model: nil) : .notLoggedIn
            return
        }
        #endif
        checking = false
        if let backend = settings.llmBackend as? CLIBackend {
            checking = true
            let s = await backend.status(force: force)
            // 等的时候换了选项：这次的结果不是现在选的那个的，不写
            guard !Task.isCancelled, settings.llmChoice.cli == backend.cli else { return }
            cliStatus = s
            checking = false
            return
        }
        if settings.llmChoice == .agent {
            status = await settings.llmBackend?.check() ?? .unreachable("agent actions off")
            return
        }
        guard let url else { status = .unreachable(String(localized: "invalid address")); return }
        checking = true
        status = await Polisher.check(url, apiKey: settings.polishAPIKey)
        checking = false
    }
}
