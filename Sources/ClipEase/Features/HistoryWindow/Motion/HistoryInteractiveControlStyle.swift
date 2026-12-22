import SwiftUI

enum HistoryInteractiveControlVariant: Sendable {
    case railControl
    case previewIcon
    case previewBadge
    case previewFileRow
}

struct HistoryInteractiveControlButtonStyle: ButtonStyle {
    let variant: HistoryInteractiveControlVariant

    func makeBody(configuration: Configuration) -> some View {
        HistoryInteractiveControlButtonBody(
            configuration: configuration,
            variant: variant
        )
    }
}

private struct HistoryInteractiveControlButtonBody: View {
    let configuration: HistoryInteractiveControlButtonStyle.Configuration
    let variant: HistoryInteractiveControlVariant
    @ObservedObject private var appearanceSettings = AppearanceSettings.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    var body: some View {
        let spec = HistoryMotionSpec.resolve(
            style: appearanceSettings.motionStyle,
            reduceMotion: reduceMotion
        )
        let pressScale: CGFloat = {
            guard spec.allowsSpatialMotion else { return 1 }
            switch variant {
            case .previewFileRow:
                return CGFloat(min(1, spec.buttonPressScale + 0.02))
            case .railControl, .previewIcon, .previewBadge:
                return CGFloat(spec.buttonPressScale)
            }
        }()
        let hoverScale: CGFloat = {
            guard spec.allowsSpatialMotion else { return 1 }
            switch variant {
            case .previewFileRow:
                return 1
            case .railControl, .previewIcon, .previewBadge:
                return CGFloat(spec.buttonHoverScale)
            }
        }()

        configuration.label
            .scaleEffect(configuration.isPressed ? pressScale : (isHovered ? hoverScale : 1), anchor: .center)
            .overlay {
                hoverOverlay
            }
            .onHover { hovering in
                isHovered = hovering
            }
            .animation(.easeOut(duration: spec.buttonHoverDuration), value: isHovered)
            .animation(
                configuration.isPressed
                    ? .easeOut(duration: spec.buttonPressDownDuration)
                    : spec.buttonPressReleaseAnimation,
                value: configuration.isPressed
            )
    }

    @ViewBuilder
    private var hoverOverlay: some View {
        switch variant {
        case .railControl:
            EmptyView()
        case .previewIcon:
            Circle()
                .fill(Color.white.opacity(configuration.isPressed ? 0.14 : (isHovered ? 0.08 : 0)))
                .allowsHitTesting(false)
        case .previewBadge:
            Capsule()
                .fill(Color.primary.opacity(configuration.isPressed ? 0.14 : (isHovered ? 0.08 : 0)))
                .allowsHitTesting(false)
        case .previewFileRow:
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color.white.opacity(configuration.isPressed ? 0.10 : (isHovered ? 0.06 : 0)))
                .allowsHitTesting(false)
        }
    }
}

extension View {
    func historyInteractiveControlStyle(_ variant: HistoryInteractiveControlVariant = .railControl) -> some View {
        buttonStyle(HistoryInteractiveControlButtonStyle(variant: variant))
    }
}
