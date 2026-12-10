// SPDX-License-Identifier: Apache-2.0

import OpenBeanKit
import OpenBeanLibrary
import SwiftUI

struct DeviceView: View {
    let device: DeviceController
    let dictation: Dictation
    let library: LibraryStore
    @State private var confirmForget = false
    /// 清理以前留在录音豆上的语音输入文件：确认框里列的条目，和删完的结果
    @State private var leftover: [Recording] = []
    @State private var confirmLeftover = false
    @State private var leftoverResult: String?

    var body: some View {
        Form {
            Section {
                HStack(spacing: 14) {
                    BeanBadge(size: 44, color: device.isReady ? .accentColor : .secondary.opacity(0.5))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(device.deviceName).font(.title3.weight(.semibold))
                        Text(RecorderStatus.line(device, library)).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if let i = device.info { recordButton(i) }
                }
            }

            if case .failed = device.state {
                let p = device.problem ?? .other
                Section {
                    Label {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(p.title).font(.headline)
                            Text(p.advice).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                    } icon: {
                        Image(systemName: p.symbol).foregroundStyle(.orange)
                    }
                    if let s = p.settings {
                        Button(s.label) { NSWorkspace.shared.open(s.url) }
                    }
                }
            }

            if let i = device.info {
                Section("Battery") {
                    LabeledContent("Recorder", value: battery(device.battery ?? i.micBattery, charging: i.micCharging))
                    LabeledContent("Charging case", value: battery(i.caseBattery, charging: i.caseCharging))
                }
                Section("Storage") {
                    let used = Double(Int(i.totalKB) - Int(i.freeKB)), total = Double(max(i.totalKB, 1))
                    ProgressView(value: used / total) {
                        Text("\(bytes(used)) of \(bytes(total)) used")
                    }
                    // 以前留在录音豆上的语音输入文件（从没下载到这台 Mac）
                    if !library.leftoverDictationFiles.isEmpty {
                        Button("Delete voice-typing files…") {
                            Task {
                                // 先读一遍设备列表，确认框里的条数和时长用最新的
                                await library.refreshDeviceList()
                                leftover = library.leftoverDictationFiles
                                confirmLeftover = !leftover.isEmpty
                            }
                        }
                        .disabled(!library.recorderIdle)
                    }
                }
                Section("About this recorder") {
                    LabeledContent("Firmware", value: i.firmware)
                    LabeledContent("Case firmware", value: i.caseFirmware)
                    LabeledContent("Wi‑Fi firmware", value: i.wifiFirmware)
                    LabeledContent("Serial number", value: i.serial)
                }
            }

            // 同步、清理的设置在设置页的这一类里
            Section {
                LabeledContent("Automatic sync and deleting from the recorder") {
                    Button("Recorder settings…") { AppModel.shared.nav.open(SettingsRoute(.recorder)) }
                }
                Button("Forget this recorder…", role: .destructive) { confirmForget = true }
            } footer: {
                Text("OpenBean never pairs, unbinds, resets or updates the recorder.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        // 打开这页时读一次设备信息，录音按钮按真实的录音状态显示
        .task { await device.refreshInfo() }
        .confirmationDialog("Forget this recorder?", isPresented: $confirmForget) {
            Button("Forget", role: .destructive) { device.forget() }
            Button("Cancel", role: .cancel) {}
                .keyboardShortcut(.defaultAction)
        } message: {
            Text("OpenBean disconnects and searches again. Nothing on the recorder changes.")
        }
        .confirmationDialog(leftoverTitle, isPresented: $confirmLeftover) {
            Button("Delete from recorder", role: .destructive) {
                let ids = leftover.map(\.id)
                Task {
                    let r = await library.deleteLeftoverDictation(ids)
                    leftoverResult = String(localized: "Deleted \(r.deleted), failed \(r.failed).")
                }
            }
            Button("Cancel", role: .cancel) {}
                .keyboardShortcut(.defaultAction)
        } message: {
            Text("These files were never downloaded to this Mac. Some may have been continued by later voice typing, so they can be longer than one dictation. This cannot be undone.")
        }
        .alert("Voice-typing files", isPresented: Binding(
            get: { leftoverResult != nil }, set: { if !$0 { leftoverResult = nil } }
        )) {
            Button("OK") { leftoverResult = nil }
        } message: {
            Text(leftoverResult ?? "")
        }
    }

    /// 一个按钮，跟着录音状态变；按完读一次设备信息，按钮上的字马上对得上
    @ViewBuilder private func recordButton(_ i: DeviceInfo) -> some View {
        Group {
            if i.recording == true {
                Button("Stop recording") {
                    Task { await device.stopRecording(); await device.refreshInfo() }
                }
            } else {
                Button("Start recording") {
                    dictation.ignoreNextStart = true
                    Task { await device.startRecording(); await device.refreshInfo() }
                }
                .help("Records on the recorder without voice typing, for meetings and notes. Sync it to Recordings afterwards.")
            }
        }
        .buttonStyle(.borderedProminent)
        .disabled(!device.isReady)
    }

    private var leftoverTitle: String {
        let total = leftover.reduce(0) { $0 + $1.duration }
        return String(localized: "Delete \(leftover.count) voice-typing files (\(LibraryStore.clock(total)) in total) from the recorder?")
    }

    private func battery(_ v: Int?, charging: Bool) -> String {
        let pct = v.map { "\($0)%" } ?? "—"
        return charging ? String(localized: "\(pct), charging") : pct
    }

    private func bytes(_ kb: Double) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(kb * 1024), countStyle: .file)
    }
}
