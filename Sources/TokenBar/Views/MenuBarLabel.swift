import SwiftUI

/// The status item: the selected agent's symbol plus the chosen number.
struct MenuBarLabel: View {
    let model: AppModel

    var body: some View {
        let text = model.menuBarText
        HStack(spacing: 3) {
            Image(systemName: model.menuBarSymbol)
            if !text.isEmpty {
                Text(text).monospacedDigit()
            }
        }
    }
}
