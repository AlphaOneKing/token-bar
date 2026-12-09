import SwiftUI

/// The status item: the selected agent's monochrome glyph (a template
/// image, so it follows the menu bar's light or dark look) plus the chosen
/// number.
struct MenuBarLabel: View {
    let model: AppModel

    var body: some View {
        let text = model.menuBarText
        HStack(spacing: 3) {
            Image(nsImage: MonoGlyphStore.menuBarImage(for: AgentIconKind(model.selection)))
            if !text.isEmpty {
                Text(text).monospacedDigit()
            }
        }
    }
}
