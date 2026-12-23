// SPDX-License-Identifier: Apache-2.0

import SwiftUI

/// The one limit on how many to-dos a conversation's summary and a day list
struct TodoCapPicker: View {
    @Bindable var settings: Settings

    var body: some View {
        Picker("To-dos per conversation and day", selection: $settings.todoCap) {
            Text("No limit").tag(Int?.none)
            ForEach([3, 5, 10, 20], id: \.self) { Text("Up to \($0)").tag(Int?.some($0)) }
        }
    }
}
