import SwiftUI

/// The shadow belongs to the background so icons and labels stay sharp.
struct RelayButtonStyle: ButtonStyle {
    var selected = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        let dark = scheme == .dark
        let surface = dark ? Color(white: 0.21) : Color.white
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        let pressed = configuration.isPressed
        return configuration.label
            .fontWeight(selected ? .semibold : .regular)
            .foregroundStyle(configuration.role == .destructive ? Color.red : (selected ? Color.accentColor : .primary))
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(minHeight: 40)
            .background {
                shape.fill(surface)
                    .overlay(shape.fill(Color.accentColor.opacity(selected ? 0.11 : 0)))
                    .shadow(color: .black.opacity(dark ? 0.20 : 0.075),
                            radius: pressed ? 2 : 6, x: 0, y: pressed ? 0 : 2)
            }
            .contentShape(shape)
            .opacity(enabled ? (pressed ? 0.78 : 1) : 0.45)
            .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
