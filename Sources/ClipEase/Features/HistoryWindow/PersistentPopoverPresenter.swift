import SwiftUI
import AppKit

struct PersistentPopoverPresenter<Content: View>: NSViewRepresentable {
    @Binding var isPresented: Bool
    let arrowEdge: Edge
    let onDismiss: () -> Void
    @ViewBuilder var content: () -> Content

    func makeNSView(context: Context) -> AnchorView {
        let view = AnchorView()
        view.onFrameChange = { [weak coordinator = context.coordinator] in
            coordinator?.reposition()
        }
        context.coordinator.anchorView = view
        context.coordinator.isPresented = isPresented
        context.coordinator.arrowEdge = arrowEdge
        context.coordinator.onDismiss = onDismiss
        context.coordinator.updateContent(content())
        context.coordinator.updatePresentation()
        return view
    }

    func updateNSView(_ nsView: AnchorView, context: Context) {
        nsView.onFrameChange = { [weak coordinator = context.coordinator] in
            coordinator?.reposition()
        }
        context.coordinator.anchorView = nsView
        context.coordinator.isPresented = isPresented
        context.coordinator.arrowEdge = arrowEdge
        context.coordinator.onDismiss = onDismiss
        context.coordinator.updateContent(content())
        context.coordinator.updatePresentation()
    }

    static func dismantleNSView(_ nsView: AnchorView, coordinator: Coordinator) {
        coordinator.close(callDismiss: false)
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(isPresented: $isPresented)
    }

    final class AnchorView: NSView {
        var onFrameChange: (() -> Void)?

        override func hitTest(_ point: NSPoint) -> NSView? {
            nil
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            notifyFrameChangeSoon()
        }

        override func setFrameOrigin(_ newOrigin: NSPoint) {
            super.setFrameOrigin(newOrigin)
            notifyFrameChangeSoon()
        }

        override func setFrameSize(_ newSize: NSSize) {
            super.setFrameSize(newSize)
            notifyFrameChangeSoon()
        }

        private func notifyFrameChangeSoon() {
            DispatchQueue.main.async { [weak self] in
                self?.onFrameChange?()
            }
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSPopoverDelegate {
        private let isPresentedBinding: Binding<Bool>
        weak var anchorView: AnchorView?
        var isPresented = false
        var arrowEdge: Edge = .bottom
        var onDismiss: () -> Void = {}
        private var popover: NSPopover?
        private var hostingController: NSHostingController<Content>?
        private var isInitialShowScheduled = false

        init(isPresented: Binding<Bool>) {
            self.isPresentedBinding = isPresented
        }

        func updateContent(_ content: Content) {
            if let hostingController {
                hostingController.rootView = content
            } else {
                hostingController = NSHostingController(rootView: content)
            }
        }

        func updatePresentation() {
            if isPresented {
                show()
            } else {
                isInitialShowScheduled = false
                close(callDismiss: false)
            }
        }

        func show() {
            guard let anchorView,
                  anchorView.window != nil,
                  let hostingController else {
                DispatchQueue.main.async { [weak self] in
                    self?.updatePresentation()
                }
                return
            }

            let popover = popover ?? makePopover(hostingController: hostingController)
            if self.popover == nil {
                self.popover = popover
            }

            if PersistentPopoverInitialShowPolicy.shouldScheduleDeferredInitialShow(
                isPresented: isPresented,
                isPopoverShown: popover.isShown,
                isShowScheduled: isInitialShowScheduled
            ) {
                isInitialShowScheduled = true
                DispatchQueue.main.async { [weak self] in
                    guard let self else {
                        return
                    }

                    self.isInitialShowScheduled = false
                    self.showNow(popover)
                }
                return
            }

            showNow(popover)
        }

        private func showNow(_ popover: NSPopover) {
            guard isPresented else {
                return
            }

            guard !popover.isShown else {
                return
            }

            guard let anchorView,
                  anchorView.window != nil else {
                return
            }

            prepareContentSize(for: popover)
            popover.animates = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            popover.show(
                relativeTo: anchorView.bounds,
                of: anchorView,
                preferredEdge: nsRectEdge(for: arrowEdge)
            )
            lastAnchoredBounds = anchorView.bounds
            scheduleRepositionIfNeeded()
        }

        private var lastAnchoredBounds: NSRect = .zero

        func reposition() {
            guard isPresented,
                  let popover,
                  popover.isShown,
                  let anchorView,
                  anchorView.window != nil else {
                return
            }

            let sizeChanged = prepareContentSize(for: popover)
            let boundsChanged = Self.shouldReposition(
                previousBounds: lastAnchoredBounds,
                currentBounds: anchorView.bounds,
                sizeChanged: sizeChanged
            )
            guard boundsChanged else {
                return
            }
            lastAnchoredBounds = anchorView.bounds
            popover.show(
                relativeTo: anchorView.bounds,
                of: anchorView,
                preferredEdge: nsRectEdge(for: arrowEdge)
            )
        }

        static func shouldReposition(
            previousBounds: NSRect,
            currentBounds: NSRect,
            sizeChanged: Bool,
            tolerance: CGFloat = 1
        ) -> Bool {
            if sizeChanged {
                return true
            }
            return abs(previousBounds.origin.x - currentBounds.origin.x) > tolerance
                || abs(previousBounds.origin.y - currentBounds.origin.y) > tolerance
                || abs(previousBounds.size.width - currentBounds.size.width) > tolerance
                || abs(previousBounds.size.height - currentBounds.size.height) > tolerance
        }

        private func scheduleRepositionIfNeeded() {
            DispatchQueue.main.async { [weak self] in
                self?.reposition()
            }
        }

        func close(callDismiss: Bool) {
            guard let popover else {
                isInitialShowScheduled = false
                return
            }

            isInitialShowScheduled = false
            if popover.isShown {
                popover.performClose(nil)
            }
            self.popover = nil
            if callDismiss {
                isPresentedBinding.wrappedValue = false
                onDismiss()
            }
        }

        func popoverDidClose(_ notification: Notification) {
            popover = nil
            guard isPresentedBinding.wrappedValue else {
                return
            }

            isPresentedBinding.wrappedValue = false
            onDismiss()
        }

        private func makePopover(hostingController: NSHostingController<Content>) -> NSPopover {
            let popover = NSPopover()
            popover.behavior = .applicationDefined
            popover.animates = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            popover.contentViewController = hostingController
            popover.delegate = self
            return popover
        }

        @discardableResult
        private func prepareContentSize(for popover: NSPopover) -> Bool {
            guard let hostingController = popover.contentViewController as? NSHostingController<Content> else {
                return false
            }

            hostingController.view.layoutSubtreeIfNeeded()
            let measuredSize = hostingController.view.fittingSize
            guard PersistentPopoverContentSizePolicy.shouldApply(measuredSize) else {
                return false
            }

            let changed = abs(popover.contentSize.width - measuredSize.width) > 1
                || abs(popover.contentSize.height - measuredSize.height) > 1
            if changed {
                popover.contentSize = measuredSize
            }
            return changed
        }

        private func nsRectEdge(for edge: Edge) -> NSRectEdge {
            switch edge {
            case .top:
                .maxY
            case .bottom:
                .minY
            case .leading:
                .minX
            case .trailing:
                .maxX
            }
        }

    }
}
