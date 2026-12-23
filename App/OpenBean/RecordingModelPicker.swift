// SPDX-License-Identifier: Apache-2.0

import OpenBeanVoice
import SwiftUI

struct RecordingModelPicker: View {
    let settings: Settings
    let cloud: CloudQueue
    @State private var checking = false
    @State private var pending: CloudIdentity?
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
                let identity = try await CodexAudioTranscriber.configuredIdentity()
                try Task.checkCancellation()
                pending = identity
            } catch {
                if !Task.isCancelled { failure = CloudTranscriptionError.message(for: error) }
            }
        }
        .alert("Send new recordings to GPT-6.3 Astra?", isPresented: Binding(
            get: { pending != nil }, set: { if !$0 { pending = nil } }
        ), presenting: pending) { identity in
            Button("Cancel", role: .cancel) {}
            if identity.gatewayURL != nil, let provider = identity.codexProvider {
                Button("Confirm each batch") { select(.codex(provider)) }
                Button("Trust gateway for sync") { select(identity) }
            } else {
                Button("Use Astra") { select(identity) }
            }
        } message: { identity in
            let provider = identity.codexProvider ?? ""
            let disclosure = String(localized: "After each sync, OpenBean sends new recordings to your Codex provider (\(provider)), including dictation captured in Heart mode. This uses your plan and may incur charges. API Zero Data Retention does not apply. The provider may retain audio and text.")
            let choice = identity.gatewayURL.map {
                String(localized: "Trust \($0) to send new recordings automatically? OpenBean checks the provider and address before each upload. It can't detect account changes behind the gateway.")
            } ?? behavior(identity)
            Text(verbatim: [disclosure, CloudTranscriptionSheet.retryDisclosure, choice].joined(separator: "\n\n"))
        }
        if checking {
            Text("Checking Codex audio support…").font(.callout)
        } else if let failure {
            Label(failure, systemImage: "exclamationmark.triangle")
                .font(.callout).fixedSize(horizontal: false, vertical: true)
        } else if let provider = settings.astraProvider {
            VStack(alignment: .leading, spacing: 4) {
                Text("Your Codex provider (\(provider)) receives full recordings, including dictation captured in Heart mode. Live voice typing stays local. Summaries and the diary skip logged dictation.")
                Text(behavior(settings.astraIdentity))
            }
            .font(.callout).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func select(_ identity: CloudIdentity) {
        guard settings.autoTranscribe, let provider = identity.codexProvider else { return }
        settings.astraProvider = provider
        settings.astraIdentity = identity
        cloud.approve(identity)
    }

    private func behavior(_ identity: CloudIdentity?) -> String {
        if let gateway = identity?.gatewayURL {
            String(localized: "New recordings go to \(gateway) automatically. OpenBean checks the provider and address, but can't detect account changes behind the gateway.")
        } else if identity == nil {
            String(localized: "Choose On this Mac, then choose Astra again to check the account. Until then, confirm each batch in the cloud queue.")
        } else if identity?.isVerified == true {
            String(localized: "New recordings join the cloud queue after each sync and start on their own while Codex stays signed in to this account. With another account they wait until you choose Continue.")
        } else {
            String(localized: "Codex doesn't report which account is signed in, so each sync's new recordings wait in the cloud queue until you choose Continue.")
        }
    }
}
