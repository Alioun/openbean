// SPDX-License-Identifier: Apache-2.0

import OpenBeanLibrary
import SwiftUI

/// Says once, above a list of to-dos, why some of them can't be ticked. Empty when all of them can.
struct PausedTodosNote: View {
    let todos: [ListedTodo]

    var body: some View {
        if todos.doneCount == nil {
            Label {
                Text("Ticking is paused for the to-dos with a dot, because OpenBean couldn't read some of its saved files. It tries again each time it starts.")
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "pause.circle")
            }
            .font(.callout).foregroundStyle(.secondary)
        }
    }
}

/// Stands where the checkbox of a to-do would be when it can't be ticked
struct PausedTodoDot: View {
    var body: some View {
        Image(systemName: "circle.fill").font(.system(size: 6)).foregroundStyle(.secondary)
            .accessibilityLabel(Text("Ticking is paused"))
    }
}
