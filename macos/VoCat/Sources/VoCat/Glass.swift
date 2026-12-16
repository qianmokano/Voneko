import SwiftUI

// Liquid Glass on macOS 26+, system materials on macOS 15.
//
// Glass is for the floating control layer (status chips, action buttons, the
// summary bar). Content cards stay opaque-ish so text over them keeps its
// contrast; that matches Apple's guidance not to stack glass on glass.

extension View {
    /// Floating glass capsule/rounded shape for chips and compact controls.
    @ViewBuilder
    func vocatGlass(cornerRadius: CGFloat = 12, tint: Color? = nil) -> some View {
        if #available(macOS 26, *) {
            glassEffect(tint.map { .regular.tint($0.opacity(0.35)) } ?? .regular, in: .rect(cornerRadius: cornerRadius))
        } else {
            background {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(.regularMaterial)
                    .overlay {
                        if let tint {
                            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).fill(tint.opacity(0.15))
                        }
                    }
            }
        }
    }

    /// Content card: grouped background with a hairline edge.
    func vocatCard(cornerRadius: CGFloat = 14, padding inset: CGFloat = 16) -> some View {
        padding(inset)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(.background.secondary)
                    .overlay {
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .strokeBorder(.separator.opacity(0.6), lineWidth: 0.5)
                    }
            }
    }

    @ViewBuilder
    func vocatButton(prominent: Bool = false) -> some View {
        if #available(macOS 26, *) {
            if prominent { buttonStyle(.glassProminent) } else { buttonStyle(.glass) }
        } else {
            if prominent { buttonStyle(.borderedProminent) } else { buttonStyle(.bordered) }
        }
    }
}

/// Groups neighbouring glass shapes so they blend and morph together on 26+.
struct GlassGroup<Content: View>: View {
    var spacing: CGFloat = 8
    @ViewBuilder var content: Content

    var body: some View {
        if #available(macOS 26, *) {
            GlassEffectContainer(spacing: spacing) { content }
        } else {
            content
        }
    }
}
