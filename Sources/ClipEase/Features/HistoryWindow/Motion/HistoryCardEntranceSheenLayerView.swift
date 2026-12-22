import AppKit
import QuartzCore
import SwiftUI

struct HistoryCardEntranceSheenLayerView: NSViewRepresentable {
    let startTime: CFTimeInterval?
    let duration: CFTimeInterval

    func makeNSView(context: Context) -> SheenHostView {
        let view = SheenHostView()
        view.configure(startTime: startTime, duration: duration)
        return view
    }

    func updateNSView(_ nsView: SheenHostView, context: Context) {
        nsView.configure(startTime: startTime, duration: duration)
    }

    final class SheenHostView: NSView {
        private let gradientLayer = CAGradientLayer()
        private var activeStartTime: CFTimeInterval?
        private var lastAnimationKey = "history.card.entranceSheen"

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            setupLayer()
        }

        required init?(coder: NSCoder) {
            super.init(coder: coder)
            setupLayer()
        }

        override func hitTest(_ point: NSPoint) -> NSView? {
            nil
        }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            gradientLayer.frame = bounds.insetBy(dx: -bounds.width * 0.25, dy: -bounds.height * 0.15)
            CATransaction.commit()
        }

        private func setupLayer() {
            wantsLayer = true
            layer?.masksToBounds = true
            layer?.backgroundColor = NSColor.clear.cgColor

            gradientLayer.colors = [
                NSColor.white.withAlphaComponent(0).cgColor,
                NSColor.white.withAlphaComponent(0).cgColor,
                NSColor.white.withAlphaComponent(0.46).cgColor,
                NSColor.white.withAlphaComponent(0).cgColor,
                NSColor.white.withAlphaComponent(0).cgColor
            ]
            gradientLayer.locations = [-0.6, -0.35, -0.15, 0.05, 0.3]
            gradientLayer.startPoint = CGPoint(x: 0, y: 0.15)
            gradientLayer.endPoint = CGPoint(x: 1, y: 0.85)
            gradientLayer.opacity = 0
            layer?.addSublayer(gradientLayer)
        }

        func configure(startTime: CFTimeInterval?, duration: CFTimeInterval) {
            guard let startTime, duration > 0 else {
                stopAnimation()
                return
            }

            if activeStartTime == startTime {
                return
            }
            activeStartTime = startTime

            let elapsed = max(0, Date().timeIntervalSinceReferenceDate - startTime)
            let remaining = duration - elapsed
            guard remaining > 0.03 else {
                stopAnimation()
                return
            }

            let progress = CGFloat(min(1, max(0, elapsed / duration)))
            let startLocations: [NSNumber] = [-0.6, -0.35, -0.15, 0.05, 0.3].map {
                NSNumber(value: Double($0 + progress * 1.45))
            }
            let endLocations: [NSNumber] = [0.85, 1.1, 1.3, 1.5, 1.75]

            CATransaction.begin()
            CATransaction.setDisableActions(true)
            gradientLayer.removeAllAnimations()
            gradientLayer.opacity = 0
            gradientLayer.locations = endLocations
            CATransaction.commit()

            let locationsAnim = CABasicAnimation(keyPath: "locations")
            locationsAnim.fromValue = startLocations
            locationsAnim.toValue = endLocations
            locationsAnim.duration = remaining
            locationsAnim.timingFunction = HistoryMotionCurve.easeOutCrisp.timingFunction

            let opacityAnim = CAKeyframeAnimation(keyPath: "opacity")
            opacityAnim.values = [0.0, 1.0, 1.0, 0.0]
            opacityAnim.keyTimes = [0.0, 0.16, 0.78, 1.0]
            opacityAnim.duration = remaining

            let group = CAAnimationGroup()
            group.animations = [locationsAnim, opacityAnim]
            group.duration = remaining
            group.isRemovedOnCompletion = true

            CATransaction.begin()
            CATransaction.setCompletionBlock { [weak self] in
                Task { @MainActor in
                    guard let self, self.activeStartTime == startTime else { return }
                    self.gradientLayer.opacity = 0
                }
            }
            gradientLayer.add(group, forKey: lastAnimationKey)
            CATransaction.commit()
        }

        private func stopAnimation() {
            activeStartTime = nil
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            gradientLayer.removeAllAnimations()
            gradientLayer.opacity = 0
            CATransaction.commit()
        }
    }
}
