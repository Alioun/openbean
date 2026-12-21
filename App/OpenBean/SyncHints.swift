// SPDX-License-Identifier: Apache-2.0

import SwiftUI
import OpenBeanKit

/// 蓝牙要下很久（20 分钟以上）时提示可以改用 Wi‑Fi。只提示、不自动：Wi‑Fi 下载时 Mac 会断网几分钟。
/// 放在「今天」顶上的设备一行和工具栏同步按钮的详情里。
struct WifiSuggestion: View {
    let device: DeviceController
    let library: LibraryStore
    @State private var confirm: [UInt32]?

    private var downloading: Bool { if case .downloading = library.sync { return true } else { return false } }
    private var bluetoothSeconds: Double? { downloading ? library.syncSecondsLeft : library.pendingSyncSeconds }

    var body: some View {
        if device.isReady, device.activity != .dictating, SyncPolicy.suggestWifi(bluetoothSeconds: bluetoothSeconds),
           let wifiSeconds = library.pendingWifiSeconds {
            VStack(alignment: .leading, spacing: 4) {
                Text("Over Wi‑Fi it takes about \(SyncStatus.phrase(wifiSeconds)), but your Mac is offline meanwhile.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Button(downloading ? "Switch to Wi‑Fi…" : "Download over Wi‑Fi…") { confirm = library.wifiTargets }
                    .controlSize(.small)
            }
            .confirmationDialog("Download over Wi‑Fi?", isPresented: Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } }),
                                presenting: confirm) { ids in
                Button("Download over Wi‑Fi") { Task { await library.switchToWifi(ids: ids) } }
            } message: { _ in
                Text("Your Mac joins the recorder's own Wi‑Fi and is offline for a few minutes, then reconnects to your usual network. What Bluetooth has already received is kept.")
            }
        }
    }
}
