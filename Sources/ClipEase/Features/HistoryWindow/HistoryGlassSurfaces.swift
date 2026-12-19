import AppKit
import SwiftUI

struct AdaptiveGlassPanelBackground: View {
    let plan: HistoryGlassRenderPlan

    var body: some View {
#if compiler(>=6.2)
        if #available(macOS 26.0, *), plan.path == .native {
            NativeHistoryGlassPanelBackground(plan: plan)
        } else {
            CompatibilityHistoryGlassPanelBackground(plan: plan)
        }
#else
        CompatibilityHistoryGlassPanelBackground(plan: plan)
#endif
    }
}

private struct CompatibilityHistoryGlassPanelBackground: View {
    let plan: HistoryGlassRenderPlan

    var body: some View {
        ZStack {
            if plan.usesBackdropEffect {
                VisualEffectView(material: .hudWindow, blendingMode: .behindWindow)
            }

            if plan.materialTheme != .liquidGlass, plan.path != .opaque {
                plan.materialTheme.gradient
                    .opacity(plan.windowEffectOpacity * 0.55)
            }

            if plan.path == .opaque {
                HistoryGlassSurfaceFill(tokens: plan.tokens)
            }
        }
        .ignoresSafeArea()
    }
}

#if compiler(>=6.2)
@available(macOS 26.0, *)
private struct NativeHistoryGlassPanelBackground: View {
    let plan: HistoryGlassRenderPlan

    var body: some View {
        // 原生路径由 HistoryWindowController 的 NSGlassEffectView 承载，
        // .liquidGlass 默认主题保持零伪渐变蒙版，与系统原生液态玻璃完全一致。
        if plan.materialTheme == .liquidGlass {
            Color.clear
                .ignoresSafeArea()
        } else {
            plan.materialTheme.gradient
                .opacity(plan.windowEffectOpacity * 0.35)
                .ignoresSafeArea()
        }
    }
}
#endif

struct AdaptiveGlassCardSurface: View {
    let visualState: HistoryCardVisualState

    var body: some View {
        if visualState.cardStyle == .liquidGlass {
            semanticCardSurface
        } else {
            themedCardSurface
        }
    }

    private var semanticCardSurface: some View {
        let isDark = visualState.environment.isDarkMode
        let baseOpacity = max(0.72, min(0.96, visualState.environment.cardEffectOpacity))
        let fillColor = isDark
            ? Color(nsColor: .controlBackgroundColor).opacity(baseOpacity)
            : Color(nsColor: .textBackgroundColor).opacity(baseOpacity)

        return RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(fillColor)
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(
                        isDark ? Color.white.opacity(0.14) : Color.black.opacity(0.08),
                        lineWidth: 0.75
                    )
            }
    }

    private var themedCardSurface: some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(visualState.cardStyle.materialTheme.gradient)
            .opacity(visualState.environment.cardEffectOpacity)
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(
                        boundaryColor,
                        lineWidth: visualState.renderPlan.tokens.boundaryWidth
                    )
            }
    }

    private var boundaryColor: Color {
        if visualState.cardStyle == .deepSpace { return .cyan.opacity(0.9) }
        if visualState.cardStyle == .holographic || visualState.cardStyle == .prism { return .white.opacity(0.95) }
        return HistoryGlassSurfaceFillColor.boundaryColor(for: visualState.renderPlan.tokens)
    }
}

extension View {
    @ViewBuilder
    func historyToolbarGlassControl(
        plan: HistoryGlassRenderPlan,
        isSelected: Bool,
        tintColor: Color? = nil,
        idleFillOpacity: Double = HistoryGlassToolbarControlPolicy.style.idleFillOpacity,
        fallbackCornerRadius: CGFloat = 7
    ) -> some View {
#if compiler(>=6.2)
        if #available(macOS 26.0, *), plan.path == .native {
            if isSelected, let tintColor {
                self.glassEffect(.regular.tint(tintColor).interactive(), in: .capsule)
            } else {
                self.glassEffect(.regular.interactive(), in: .capsule)
            }
        } else {
            self
                .background(
                    isSelected && tintColor != nil
                        ? tintColor!
                        : Color.primary.opacity(idleFillOpacity)
                )
                .clipShape(RoundedRectangle(cornerRadius: fallbackCornerRadius, style: .continuous))
        }
#else
        self
            .background(
                isSelected && tintColor != nil
                    ? tintColor!
                    : Color.primary.opacity(idleFillOpacity)
            )
            .clipShape(RoundedRectangle(cornerRadius: fallbackCornerRadius, style: .continuous))
#endif
    }
}

private struct HistoryGlassSurfaceFill: View {
    let tokens: HistoryGlassTokens

    var body: some View {
        HistoryGlassSurfaceFillColor.color(for: tokens)
            .opacity(tokens.surfaceOpacity)
    }
}

private enum HistoryGlassSurfaceFillColor {
    static func color(for tokens: HistoryGlassTokens) -> Color {
        switch tokens.surfaceTone {
        case .panel, .opaqueSystem:
            Color(nsColor: .windowBackgroundColor)
        case .controls:
            Color.white.opacity(0.26)
        case .card:
            Color.white.opacity(0.30)
        case .selectedCard:
            Color(red: 0.36, green: 0.67, blue: 1.0).opacity(0.30)
        }
    }

    static func boundaryColor(for tokens: HistoryGlassTokens) -> Color {
        switch tokens.boundaryTone {
        case .neutral:
            Color.white.opacity(0.42)
        case .selected:
            Color(red: 0.18, green: 0.55, blue: 1.0).opacity(0.92)
        case .keyboardFocus:
            Color(red: 0.08, green: 0.38, blue: 0.90)
        case .highContrast:
            Color.primary
        }
    }
}
