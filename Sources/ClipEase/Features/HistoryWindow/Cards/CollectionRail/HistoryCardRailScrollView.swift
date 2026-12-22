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

    override func scrollWheel(with event: NSEvent) {
        guard abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX) else {
            cancelWheelAnimation()
            super.scrollWheel(with: event)
            return
        }

        let clipView = contentView
        let documentWidth = documentView?.bounds.width ?? 0
        let maxX = max(documentWidth - clipView.bounds.width, 0)
        let multiplier: CGFloat = event.hasPreciseScrollingDeltas ? 1.8 : 18.0
        let delta = -event.scrollingDeltaY * multiplier

        if !event.hasPreciseScrollingDeltas {
            let baseX = pendingWheelTargetX ?? clipView.bounds.minX
            let nextX = min(max(baseX + delta, 0), maxX)
            pendingWheelTargetX = nextX
            wheelAnimationGeneration &+= 1
            let generation = wheelAnimationGeneration
            HistoryScrollCoordinator.shared.saveOffset(nextX)
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.12
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                clipView.animator().setBoundsOrigin(NSPoint(x: nextX, y: clipView.bounds.minY))
            } completionHandler: { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.wheelAnimationGeneration == generation else {
                        return
                    }
                    self.pendingWheelTargetX = nil
                    self.reflectScrolledClipView(self.contentView)
                }
            }
        } else {
            cancelWheelAnimation()
            let nextX = min(max(clipView.bounds.minX + delta, 0), maxX)
            clipView.scroll(to: NSPoint(x: nextX, y: clipView.bounds.minY))
            reflectScrolledClipView(clipView)
        }
    }
}
