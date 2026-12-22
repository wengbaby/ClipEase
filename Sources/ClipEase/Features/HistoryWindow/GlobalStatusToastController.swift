import AppKit
import SwiftUI

@MainActor
private final class GlobalStatusToastViewModel: ObservableObject {
    @Published var text: String = ""
    @Published var pulseToken: UInt64 = 0
}

@MainActor
final class GlobalStatusToastController {
    static let shared = GlobalStatusToastController()

    private let toastDurationNanoseconds: UInt64 = 1_200_000_000
    private let toastSize = NSSize(width: 200, height: 200)
    private let fallbackHistoryPanelHeight: CGFloat = 360
    private let viewModel = GlobalStatusToastViewModel()
    private var panel: NSPanel?
    private var hostingView: NSHostingView<GlobalStatusToastView>?
    private var dismissTask: Task<Void, Never>?
    private var generation: UInt64 = 0
    private var isShowing = false
    private var isFadingOut = false
    private var lastHistoryWindowFrame: NSRect?
    private weak var lastHistoryWindowScreen: NSScreen?

    private init() {}

    var hostingViewIdentityForTesting: ObjectIdentifier? {
        hostingView.map(ObjectIdentifier.init)
    }

    var isShowingForTesting: Bool {
        isShowing
    }

    var currentOpacityForTesting: Float? {
        panel?.contentView?.layer?.opacity
    }

    func updateHistoryWindowFrame(_ frame: NSRect, screen: NSScreen?) {
        lastHistoryWindowFrame = frame
        lastHistoryWindowScreen = screen
    }

    func show(_ text: String, relativeTo parentWindow: NSWindow?) {
        generation &+= 1
        let currentGeneration = generation
        dismissTask?.cancel()
        dismissTask = nil

        let panel = panel ?? makePanel()
        self.panel = panel
        let spec = HistoryMotionSpec.current

        if let parentWindow,
           isHistoryWindow(parentWindow),
           parentWindow.isVisible {
            updateHistoryWindowFrame(parentWindow.frame, screen: parentWindow.screen)
        }

        let targetFrame = frame(relativeTo: parentWindow)
        if panel.frame != targetFrame {
            panel.setFrame(targetFrame, display: true)
        }

        let isAlreadyVisibleAndSteady = panel.isVisible && isShowing && !isFadingOut
        viewModel.text = text

        if isAlreadyVisibleAndSteady {
            // 连续触发时不重建视图、不把透明度归零，原地平滑更新文案并续期，消除黑闪。
            viewModel.pulseToken &+= 1
            panel.alphaValue = 1
            if let layer = panel.contentView?.layer {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                layer.opacity = 1
                CATransaction.commit()
            }
            panel.orderFrontRegardless()
        } else {
            panel.alphaValue = 1
            panel.contentView?.wantsLayer = true
            panel.orderFrontRegardless()

            if let layer = panel.contentView?.layer {
                HistoryMotionLayerAnimator.setAnchorPoint(CGPoint(x: 0.5, y: 0.5), on: layer)
                let startTransform: CATransform3D
                let startOpacity: Float
                if isFadingOut {
                    startTransform = HistoryMotionLayerAnimator.currentTransform(of: layer)
                    startOpacity = HistoryMotionLayerAnimator.currentOpacity(of: layer)
                } else {
                    startTransform = HistoryMotionLayerAnimator.makeTransform(
                        scale: spec.toastEnterScale,
                        translateY: spec.toastEnterOffsetY
                    )
                    startOpacity = 0
                }
                HistoryMotionLayerAnimator.animateTransformAndOpacity(
                    on: layer,
                    fromTransform: startTransform,
                    toTransform: CATransform3DIdentity,
                    fromOpacity: startOpacity,
                    toOpacity: 1,
                    duration: spec.toastEnterDuration,
                    curve: .easeOutExpo,
                    spring: spec.toastEnterSpring,
                    opacityDuration: min(spec.toastEnterDuration, 0.12),
                    keyPrefix: "toast.enter"
                )
            }
            isShowing = true
            isFadingOut = false
        }

        dismissTask = Task { @MainActor [weak self, weak panel] in
            try? await Task.sleep(nanoseconds: self?.toastDurationNanoseconds ?? 1_200_000_000)
            guard let self,
                  !Task.isCancelled,
                  self.generation == currentGeneration,
                  let panel else {
                return
            }

            let exitSpec = HistoryMotionSpec.current
            self.isFadingOut = true
            if let layer = panel.contentView?.layer {
                let startTransform = HistoryMotionLayerAnimator.currentTransform(of: layer)
                let startOpacity = HistoryMotionLayerAnimator.currentOpacity(of: layer)
                let exitTransform = HistoryMotionLayerAnimator.makeTransform(scale: exitSpec.toastExitScale)
                HistoryMotionLayerAnimator.animateTransformAndOpacity(
                    on: layer,
                    fromTransform: startTransform,
                    toTransform: exitTransform,
                    fromOpacity: startOpacity,
                    toOpacity: 0,
                    duration: exitSpec.toastExitDuration,
                    curve: .easeInPreviewExit,
                    keyPrefix: "toast.exit"
                ) { [weak self, weak panel] in
                    guard let self,
                          self.generation == currentGeneration else {
                        return
                    }
                    self.isShowing = false
                    self.isFadingOut = false
                    panel?.orderOut(nil)
                    if let layer = panel?.contentView?.layer {
                        HistoryMotionLayerAnimator.resetLayer(layer, restoreCenterAnchor: true)
                    }
                }
            } else {
                self.isShowing = false
                self.isFadingOut = false
                panel.orderOut(nil)
            }
        }
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: toastSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.isMovable = false
        panel.hasShadow = false
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.ignoresMouseEvents = true
        let hosting = NSHostingView(rootView: GlobalStatusToastView(viewModel: viewModel))
        hosting.wantsLayer = true
        hosting.layer?.backgroundColor = NSColor.clear.cgColor
        panel.contentView = hosting
        self.hostingView = hosting
        return panel
    }

    private func frame(relativeTo parentWindow: NSWindow?) -> NSRect {
        if let parentWindow,
           isHistoryWindow(parentWindow),
           parentWindow.isVisible {
            updateHistoryWindowFrame(parentWindow.frame, screen: parentWindow.screen)
        }

        if let parentFrame = lastHistoryWindowFrame {
            return frame(overHistoryFrame: parentFrame, screen: lastHistoryWindowScreen ?? parentWindow?.screen)
        }

        let fallbackScreen = parentWindow?.screen ?? NSScreen.clipeaseScreenContainingMouse ?? NSScreen.main
        return frame(overHistoryFrame: fallbackHistoryFrame(for: fallbackScreen), screen: fallbackScreen)
    }

    private func frame(overHistoryFrame historyFrame: NSRect, screen: NSScreen?) -> NSRect {
        let visibleFrame = screenVisibleFrame(for: screen)
        let origin = NSPoint(
            x: historyFrame.midX - toastSize.width / 2,
            y: min(historyFrame.maxY + 14, visibleFrame.maxY - toastSize.height - 8)
        )
        return NSRect(origin: origin, size: toastSize)
    }

    private func fallbackHistoryFrame(for screen: NSScreen?) -> NSRect {
        let screenFrame = screen?.frame ?? NSScreen.main?.frame ?? NSRect(x: 0, y: 0, width: 800, height: 600)
        return NSRect(
            x: screenFrame.minX,
            y: screenFrame.minY,
            width: screenFrame.width,
            height: fallbackHistoryPanelHeight
        )
    }

    private func screenVisibleFrame(for screen: NSScreen?) -> NSRect {
        screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 800, height: 600)
    }

    private func isHistoryWindow(_ window: NSWindow) -> Bool {
        window is HistoryPanel
    }
}

private struct GlobalStatusToastView: View {
    @ObservedObject var viewModel: GlobalStatusToastViewModel

    private var text: String {
        viewModel.text
    }

    var body: some View {
        VStack(spacing: 22) {
            Image(systemName: statusIconName)
                .font(.system(size: 70, weight: .regular))
                .foregroundStyle(.primary.opacity(0.82))
                .frame(height: 82)

            Text(text)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.primary.opacity(0.88))
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .minimumScaleFactor(0.72)
                .frame(width: 160, height: 36)
        }
        .padding(.top, 34)
        .frame(width: 200, height: 200, alignment: .top)
        .background { toastSurface }
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .animation(.easeOut(duration: 0.10), value: viewModel.pulseToken)
    }

    @ViewBuilder
    private var toastSurface: some View {
#if compiler(>=6.2)
        if #available(macOS 26.0, *),
           AppearanceSettings.shared.usesLiquidGlass,
           !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
            Color.clear
                .glassEffect(.regular, in: .rect(cornerRadius: 18))
        } else {
            SystemHUDVisualEffect()
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
#else
        SystemHUDVisualEffect()
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
#endif
    }

    private var statusIconName: String {
        let lowercaseText = text.lowercased()
        if text.contains("失败") || text.contains("无法") || text.contains("未找到") || text.contains("请授权")
            || lowercaseText.contains("failed") || lowercaseText.contains("unable")
            || lowercaseText.contains("not found") || lowercaseText.contains("authorization") {
            return "exclamationmark.circle.fill"
        }

        if text.contains("暂停") || lowercaseText.contains("pause") {
            return "pause.circle.fill"
        }

        return "checkmark.circle.fill"
    }
}

private struct SystemHUDVisualEffect: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active
        view.isEmphasized = false
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active
        view.isEmphasized = false
    }
}
