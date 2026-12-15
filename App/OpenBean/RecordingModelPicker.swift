// SPDX-License-Identifier: Apache-2.0

import OpenBeanVoice
import SwiftUI

struct RecordingModelPicker: View {
    let settings: Settings
    @State private var checking = false
    @State private var pendingProvider: String?
    @State private var failure: String?

    var body: some View {
        Picker("Recording model", selection: Binding(
            get: { settings.astraProvider != nil },
            set: { useAstra in
                failure = nil
                if useAstra { checking = true }
                else { settings.astraProvider = nil }
            }
        )) {
            Text("On this Mac (\(SentenceRecognizer.recordingModel(in: AppPaths.models).rawValue))").tag(false)
            Text("GPT-6.3 Astra via Codex").tag(true)
        }
        .disabled(checking || Flavor.isFake)
        .task(id: checking) {
            guard checking else { return }
            defer { checking = false }
            do {
                let provider = try await CodexAudioTranscriber.configuredProvider()
                try Task.checkCancellation()
                pendingProvider = provider
            } catch {
                if !Task.isCancelled { failure = CloudTranscriptionError.message(for: error) }
            }
        }
        .alert("Send new recordings to GPT-6.3 Astra?", isPresented: Binding(
            get: { pendingProvider != nil }, set: { if !$0 { pendingProvider = nil } }
        ), presenting: pendingProvider) { provider in
            Button("Cancel", role: .cancel) {}
            Button("Use Astra") {
                if settings.autoTranscribe { settings.astraProvider = provider }
            }
        } message: { provider in
            Text("OpenBean will send each new recording to your Codex provider (\(provider)), including dictation captured in Heart mode. This uses your plan and may incur charges. API Zero Data Retention does not apply. The provider may retain audio and text.")
        }
        if checking {
            Text("Checking Codex audio support…").font(.callout)
        } else if let failure {
            Label(failure, systemImage: "exclamationmark.triangle")
                .font(.callout).fixedSize(horizontal: false, vertical: true)
        } else if let provider = settings.astraProvider {
            Text("Your Codex provider (\(provider)) receives full recordings, including dictation captured in Heart mode. Live voice typing stays local. Summaries and the diary skip logged dictation.")
                .font(.callout).fixedSize(horizontal: false, vertical: true)
        }
    }
}
