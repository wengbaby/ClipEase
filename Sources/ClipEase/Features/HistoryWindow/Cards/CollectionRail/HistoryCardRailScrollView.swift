import AppKit
import QuartzCore

final class HistoryCardRailScrollView: NSScrollView {
    private(set) var pendingWheelTargetX: CGFloat?
    private var wheelAnimationGeneration: UInt64 = 0

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configureAppearance()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configureAppearance()
    }

    override var hasHorizontalScroller: Bool {
        get { false }
        set { super.hasHorizontalScroller = false }
    }

    override var hasVerticalScroller: Bool {
        get { false }
        set { super.hasVerticalScroller = false }
    }

    private func configureAppearance() {
        drawsBackground = false
        backgroundColor = .clear
        autohidesScrollers = true
        super.hasHorizontalScroller = false
        super.hasVerticalScroller = false
        horizontalScroller?.isHidden = true
        horizontalScroller?.alphaValue = 0
        verticalScroller?.isHidden = true
        verticalScroller?.alphaValue = 0
        horizontalScrollElasticity = .automatic
        verticalScrollElasticity = .none
        contentView.drawsBackground = false
        contentView.backgroundColor = .clear
        contentView.postsBoundsChangedNotifications = true
    }

    override func tile() {
        super.hasHorizontalScroller = false
        super.hasVerticalScroller = false
        super.tile()
        horizontalScroller?.isHidden = true
        horizontalScroller?.alphaValue = 0
        verticalScroller?.isHidden = true
        verticalScroller?.alphaValue = 0
    }

    func cancelWheelAnimation() {
        pendingWheelTargetX = nil
        wheelAnimationGeneration &+= 1
    }

    static func applyHorizontalWheelDelta(
        scrollingDeltaY: CGFloat,
        hasPreciseScrollingDeltas: Bool,
        in scrollView: NSScrollView,
        allowsSmoothStepAnimation: Bool,
        pendingTargetX: inout CGFloat?,
        animationGeneration: inout UInt64,
        onSaveTargetOffset: ((CGFloat) -> Void)? = nil,
        onStepCompleted: (@MainActor (UInt64) -> Void)? = nil
    ) {
        let clipView = scrollView.contentView
        let documentWidth = scrollView.documentView?.bounds.width ?? 0
        let maxX = max(documentWidth - clipView.bounds.width, 0)
        let multiplier: CGFloat = hasPreciseScrollingDeltas ? 1.8 : 18.0
        let delta = -scrollingDeltaY * multiplier
        let wheelDuration = HistoryMotionSpec.current.wheelScrollDuration

        if !hasPreciseScrollingDeltas, allowsSmoothStepAnimation, wheelDuration > 0 {
            let baseX = pendingTargetX ?? clipView.bounds.minX
            let nextX = min(max(baseX + delta, 0), maxX)
            pendingTargetX = nextX
            animationGeneration &+= 1
            let generation = animationGeneration
            onSaveTargetOffset?(nextX)
            NSAnimationContext.runAnimationGroup { context in
                context.duration = wheelDuration
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                clipView.animator().setBoundsOrigin(NSPoint(x: nextX, y: clipView.bounds.minY))
            } completionHandler: { [weak scrollView, weak clipView] in
                MainActor.assumeIsolated {
                    if let scrollView, let clipView {
                        scrollView.reflectScrolledClipView(clipView)
                    }
                    onStepCompleted?(generation)
                }
            }
        } else {
            pendingTargetX = nil
            animationGeneration &+= 1
            let nextX = min(max(clipView.bounds.minX + delta, 0), maxX)
            onSaveTargetOffset?(nextX)
            clipView.scroll(to: NSPoint(x: nextX, y: clipView.bounds.minY))
            scrollView.reflectScrolledClipView(clipView)
        }
    }

    override func scrollWheel(with event: NSEvent) {
        guard abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX) else {
            cancelWheelAnimation()
            super.scrollWheel(with: event)
            return
        }

        Self.applyHorizontalWheelDelta(
            scrollingDeltaY: event.scrollingDeltaY,
            hasPreciseScrollingDeltas: event.hasPreciseScrollingDeltas,
            in: self,
            allowsSmoothStepAnimation: true,
            pendingTargetX: &pendingWheelTargetX,
            animationGeneration: &wheelAnimationGeneration,
            onSaveTargetOffset: { HistoryScrollCoordinator.shared.saveOffset($0) },
            onStepCompleted: { [weak self] generation in
                guard let self, self.wheelAnimationGeneration == generation else {
                    return
                }
                self.pendingWheelTargetX = nil
            }
        )
    }
}
