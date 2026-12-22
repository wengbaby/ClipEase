import AppKit
import QuartzCore
import SwiftUI

@MainActor
final class HistoryPreviewWindowController {
    private let clipboardWriter: ClipboardWriteCoordinator
    private var panel: NSPanel?
    nonisolated(unsafe) private var outsideClickMonitor: Any?
    nonisolated(unsafe) private var localOutsideClickMonitor: Any?
    nonisolated(unsafe) private var escapeKeyMonitor: Any?
    nonisolated(unsafe) private var detachedEscapeKeyMonitor: Any?
    private var contentLoadTask: Task<Void, Never>?
    private var contentConfiguration: PreviewContentConfiguration?
    private var isContentReady = false
    private var attachedAnimationAnchorX: CGFloat = 0.5
    private var attachedAnimationGeneration: UInt64 = 0
    private var isAttachedClosing = false
    private var detachedPanels: [ObjectIdentifier: NSPanel] = [:]
    private var isInteractingInsidePreview = false
    private weak var parentWindow: NSWindow?
    var onKeyStateChange: ((Bool) -> Void)?
    private let arrowHeight: CGFloat = 14
    private let arrowGap: CGFloat = 18
    private let horizontalMargin: CGFloat = 12
    private let defaultPreviewSize = CGSize(width: 620, height: 370)
    private let detachedPreviewMinimumSize = CGSize(width: 390, height: 260)
    // Keeps tiny or 1px-edge images operable without returning to the old 220pt fixed image window.
    private let imagePreviewMinimumContentSize = CGSize(width: 180, height: 140)
    private let deferredContentLoadDelay: UInt64 = 50_000_000

    private var currentMotionSpec: HistoryMotionSpec {
        HistoryMotionSpec.current
    }

    var hasActiveAttachedLayerAnimationForTesting: Bool {
        guard let keys = panel?.contentView?.layer?.animationKeys() else {
            return false
        }
        return !keys.isEmpty
    }

    init(clipboardWriter: ClipboardWriteCoordinator) {
        self.clipboardWriter = clipboardWriter
    }

    deinit {
        if let outsideClickMonitor {
            NSEvent.removeMonitor(outsideClickMonitor)
        }
        if let localOutsideClickMonitor {
            NSEvent.removeMonitor(localOutsideClickMonitor)
        }
        if let escapeKeyMonitor {
            NSEvent.removeMonitor(escapeKeyMonitor)
        }
        if let detachedEscapeKeyMonitor {
            NSEvent.removeMonitor(detachedEscapeKeyMonitor)
        }
    }

    var frame: CGRect? {
        panel?.frame
    }

    var isVisible: Bool {
        isAttachedVisible || detachedPanels.values.contains { $0.isVisible }
    }

    var isAttachedVisible: Bool {
        panel?.isVisible == true
    }

    func applyAppearance(_ appearance: NSAppearance?) {
        panel?.appearance = appearance
        detachedPanels.values.forEach { $0.appearance = appearance }
    }

    var isRecordingSuppressionActive: Bool {
        if panel?.isVisible == true {
            return true
        }

        return detachedPanels.values.contains { $0.isVisible && $0.isKeyWindow }
    }

    static func effectiveOCRMatch(for item: ClipboardItem) -> ClipboardOCRMatch? {
        guard !item.ocrText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !item.ocrEmails.isEmpty
            || !item.ocrPhoneNumbers.isEmpty
            || !item.ocrURLs.isEmpty else {
            return nil
        }
        return ClipboardOCRMatch(
            text: item.ocrText,
            emails: item.ocrEmails,
            phoneNumbers: item.ocrPhoneNumbers,
            urls: item.ocrURLs,
            textRegions: item.ocrTextRegions
        )
    }

    func updateOCRIfShowing(
        item: ClipboardItem,
        ocrOutcome: ClipboardOCRExecutionOutcome? = nil,
        onRetryOCR: (() -> Void)? = nil
    ) {
        guard let panel,
              panel.isVisible,
              !isAttachedClosing,
              let configuration = contentConfiguration,
              configuration.item.id == item.id else {
            return
        }
        let nextOCRResult = Self.effectiveOCRMatch(for: item)
        guard configuration.ocrResult != nextOCRResult
            || configuration.item.ocrStatus != item.ocrStatus
            || configuration.ocrOutcome != ocrOutcome else {
            return
        }
        let nextScreenFrame = panel.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? panel.frame
        let nextSize = previewSize(
            for: item,
            screenFrame: nextScreenFrame,
            ocrResult: nextOCRResult,
            ocrOutcome: ocrOutcome
        )
        let anchorScreenPoint = CGPoint(
            x: panel.frame.minX + configuration.arrowX,
            y: panel.frame.minY - arrowGap
        )
        let placement = HistoryPreviewPlacementPolicy.placement(
            anchorScreenPoint: anchorScreenPoint,
            screenFrame: nextScreenFrame,
            size: nextSize
        )
        let updatedConfiguration = configuration.withOCR(
            item: item,
            ocrResult: nextOCRResult,
            ocrOutcome: ocrOutcome,
            onRetryOCR: onRetryOCR ?? configuration.onRetryOCR,
            arrowX: placement.arrowX,
            size: nextSize
        )
        contentConfiguration = updatedConfiguration
        if nextSize != configuration.size {
            applyAttachedPanelFrame(placement.frame, animated: true)
        }
        renderPreviewContent(panel: panel)
    }

    @discardableResult
    func show(
        item: ClipboardItem,
        parentWindow: NSWindow,
        anchorScreenPoint: CGPoint,
        screenFrame: CGRect,
        onCopy: @escaping () -> Void,
        onOpen: @escaping () -> Void,
        onReveal: @escaping () -> Void,
        onCopyURL: @escaping () -> Void,
        onCopyMarkdown: @escaping () -> Void,
        onCopyPath: @escaping () -> Void,
        onCopyRGB: @escaping () -> Void,
        onClose: @escaping () -> Void,
        onDetach: @escaping () -> Void,
        ocrOutcome: ClipboardOCRExecutionOutcome? = nil,
        onRetryOCR: (() -> Void)? = nil
    ) -> Bool {
        let ocrResult = Self.effectiveOCRMatch(for: item)
        let size = previewSize(
            for: item,
            screenFrame: screenFrame,
            ocrResult: ocrResult,
            ocrOutcome: ocrOutcome
        )
        let placement = HistoryPreviewPlacementPolicy.placement(
            anchorScreenPoint: anchorScreenPoint,
            screenFrame: screenFrame,
            size: size
        )
        let attachedFrame = placement.frame
        let arrowX = placement.arrowX

        let panel = panel ?? makePanel()
        let isAlreadyVisible = panel.isVisible
        let frame = attachedFrame
        attachedAnimationAnchorX = min(max(arrowX / max(size.width, 1), 0.08), 0.92)
        if isAlreadyVisible,
           !isAttachedClosing,
           isContentReady,
           let existing = contentConfiguration,
           existing.item.id == item.id {
            contentConfiguration = PreviewContentConfiguration(
                item: item,
                ocrResult: ocrResult,
                ocrOutcome: ocrOutcome,
                arrowX: arrowX,
                size: size,
                onCopy: onCopy,
                onOpen: onOpen,
                onReveal: onReveal,
                onCopyURL: onCopyURL,
                onCopyMarkdown: onCopyMarkdown,
                onCopyPath: onCopyPath,
                onCopyRGB: onCopyRGB,
                onClose: onClose,
                onDetach: onDetach,
                onRetryOCR: onRetryOCR
            )
            self.parentWindow = parentWindow
            applyAttachedPanelFrame(frame, animated: true)
            renderPreviewContent(panel: panel)
            return panel.isVisible
        }
        self.panel = panel
        self.parentWindow = parentWindow
        contentLoadTask?.cancel()
        let shouldLoadImmediately = item.type == .text || item.type == .color || item.type == .file
        isContentReady = shouldLoadImmediately
        contentConfiguration = PreviewContentConfiguration(
            item: item,
            ocrResult: ocrResult,
            ocrOutcome: ocrOutcome,
            arrowX: arrowX,
            size: size,
            onCopy: onCopy,
            onOpen: onOpen,
            onReveal: onReveal,
            onCopyURL: onCopyURL,
            onCopyMarkdown: onCopyMarkdown,
            onCopyPath: onCopyPath,
            onCopyRGB: onCopyRGB,
            onClose: onClose,
            onDetach: onDetach,
            onRetryOCR: onRetryOCR
        )
        configureAttachedPanel(panel)
        detachPanelFromParent(panel)

        let wasClosing = isAttachedClosing
        let interruptedTransform: CATransform3D? = wasClosing
            ? panel.contentView?.layer.map(HistoryMotionLayerAnimator.currentTransform(of:))
            : nil
        let interruptedOpacity: Float? = wasClosing
            ? panel.contentView?.layer.map(HistoryMotionLayerAnimator.currentOpacity(of:))
            : nil

        let shouldAnimateOpen = !isAlreadyVisible || wasClosing
        if shouldAnimateOpen {
            panel.setFrame(frame, display: true, animate: false)
        } else {
            applyAttachedPanelFrame(frame, animated: true)
        }
        renderPreviewContent(panel: panel)
        (panel as? HistoryPreviewPanel)?.onEscape = { [weak self] in
            guard self?.panel === panel else {
                return
            }

            onClose()
        }

        attachedAnimationGeneration &+= 1
        let animationGeneration = attachedAnimationGeneration
        isAttachedClosing = false

        if !shouldAnimateOpen {
            panel.orderFrontRegardless()
            (panel as? HistoryPreviewPanel)?.onKeyStateChange?(false)
            if !shouldLoadImmediately {
                scheduleContentLoad(
                    panel: panel,
                    item: item,
                    ocrResult: ocrResult,
                    arrowX: arrowX,
                    size: size,
                    delay: deferredContentLoadDelay
                )
            }
        } else {
            let spec = currentMotionSpec
            let prepared = prepareContentBloomLayer(
                panel,
                anchorX: arrowX,
                spec: spec,
                interruptedTransform: interruptedTransform,
                interruptedOpacity: interruptedOpacity
            )
            panel.orderFrontRegardless()
            animatePanelOpen(
                panel,
                spec: spec,
                fromTransform: prepared.transform,
                fromOpacity: prepared.opacity,
                animationGeneration: animationGeneration
            )
            (panel as? HistoryPreviewPanel)?.onKeyStateChange?(false)
            if !shouldLoadImmediately {
                scheduleContentLoad(
                    panel: panel,
                    item: item,
                    ocrResult: ocrResult,
                    arrowX: arrowX,
                    size: size,
                    delay: deferredContentLoadDelay
                )
            }
        }

        return panel.isVisible
    }

    private func applyAttachedPanelFrame(_ targetFrame: CGRect, animated: Bool) {
        guard let panel else {
            return
        }
        let delta = abs(panel.frame.minX - targetFrame.minX)
            + abs(panel.frame.minY - targetFrame.minY)
            + abs(panel.frame.width - targetFrame.width)
            + abs(panel.frame.height - targetFrame.height)
        guard delta > 0.5 else {
            return
        }
        let spec = currentMotionSpec
        guard animated, spec.previewRepositionDuration > 0 else {
            panel.setFrame(targetFrame, display: true, animate: false)
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = spec.previewRepositionDuration
            context.timingFunction = spec.previewRepositionCurve.timingFunction
            panel.animator().setFrame(targetFrame, display: true)
        }
    }

    private func animatePanelOpen(
        _ panel: NSPanel,
        spec: HistoryMotionSpec,
        fromTransform: CATransform3D,
        fromOpacity: Float,
        animationGeneration: UInt64
    ) {
        guard let layer = panel.contentView?.layer else {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = spec.previewOpenDuration
                panel.contentView?.animator().alphaValue = 1
            }
            return
        }

        HistoryMotionLayerAnimator.animateTransformAndOpacity(
            on: layer,
            fromTransform: fromTransform,
            toTransform: CATransform3DIdentity,
            fromOpacity: fromOpacity,
            toOpacity: 1,
            duration: spec.previewOpenDuration,
            curve: spec.previewOpenCurve,
            spring: spec.previewOpenSpring,
            opacityDuration: min(spec.previewOpenDuration, 0.14),
            keyPrefix: "preview.bloomOpen"
        ) { [weak self, weak panel] in
            guard let self,
                  self.attachedAnimationGeneration == animationGeneration else {
                return
            }
            self.resetContentBloomLayer(panel)
        }
    }

    private func prepareContentBloomLayer(
        _ panel: NSPanel,
        anchorX: CGFloat,
        spec: HistoryMotionSpec,
        interruptedTransform: CATransform3D?,
        interruptedOpacity: Float?
    ) -> (transform: CATransform3D, opacity: Float) {
        let fallbackTransform = HistoryMotionLayerAnimator.makeTransform(
            scale: spec.previewOpenInitialScale,
            translateY: spec.previewOpenInitialOffsetY
        )
        guard let contentView = panel.contentView else {
            return (interruptedTransform ?? fallbackTransform, interruptedOpacity ?? 0)
        }

        contentView.wantsLayer = true
        contentView.alphaValue = 1
        guard let layer = contentView.layer else {
            return (interruptedTransform ?? fallbackTransform, interruptedOpacity ?? 0)
        }

        let width = max(contentView.bounds.width, panel.frame.width, 1)
        let normalizedAnchorX = min(max(anchorX / width, 0.08), 0.92)
        HistoryMotionLayerAnimator.setAnchorPoint(CGPoint(x: normalizedAnchorX, y: 0), on: layer)

        let startTransform = interruptedTransform ?? fallbackTransform
        let startOpacity = interruptedOpacity ?? 0
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.removeAllAnimations()
        layer.opacity = startOpacity
        layer.transform = startTransform
        CATransaction.commit()
        return (startTransform, startOpacity)
    }

    private func resetContentBloomLayer(_ panel: NSPanel?) {
        guard let contentView = panel?.contentView else {
            return
        }

        contentView.alphaValue = 1
        if let layer = contentView.layer {
            HistoryMotionLayerAnimator.resetLayer(layer, restoreCenterAnchor: true)
        }
    }

    func close() {
        close(allowDetached: false)
    }

    static func releaseHostedContent(from panel: NSPanel?) {
        guard let panel else {
            return
        }
        panel.contentView = NSView()
        panel.contentView?.alphaValue = 1
    }

    func close(allowDetached: Bool) {
        let parentWindow = parentWindow
        removeOutsideClickMonitor()
        removeEscapeKeyMonitor()
        contentLoadTask?.cancel()
        contentLoadTask = nil
        contentConfiguration = nil
        isContentReady = false
        (panel as? HistoryPreviewPanel)?.onKeyStateChange?(false)
        (panel as? HistoryPreviewPanel)?.onEscape = nil
        guard let panel, panel.isVisible else {
            isAttachedClosing = false
            panel?.orderOut(nil)
            Self.releaseHostedContent(from: panel)
            parentWindow?.makeKey()
            return
        }
        if isAttachedClosing {
            return
        }

        attachedAnimationGeneration &+= 1
        let animationGeneration = attachedAnimationGeneration
        isAttachedClosing = true
        let spec = currentMotionSpec

        let finishClose: @MainActor () -> Void = { [weak self, weak panel] in
            guard let self,
                  self.attachedAnimationGeneration == animationGeneration else {
                return
            }
            self.isAttachedClosing = false
            if let contentView = panel?.contentView {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                contentView.layer?.removeAllAnimations()
                contentView.layer?.opacity = 0
                CATransaction.commit()
                contentView.alphaValue = 0
            }
            panel?.orderOut(nil)
            Self.releaseHostedContent(from: panel)
            parentWindow?.makeKey()
        }

        if let contentView = panel.contentView {
            contentView.wantsLayer = true
            if let layer = contentView.layer {
                let startTransform = HistoryMotionLayerAnimator.currentTransform(of: layer)
                let startOpacity = HistoryMotionLayerAnimator.currentOpacity(of: layer)
                HistoryMotionLayerAnimator.setAnchorPoint(CGPoint(x: attachedAnimationAnchorX, y: 0), on: layer)
                let endTransform = HistoryMotionLayerAnimator.makeTransform(
                    scale: spec.previewCloseTargetScale,
                    translateY: spec.previewCloseTargetOffsetY
                )
                HistoryMotionLayerAnimator.animateTransformAndOpacity(
                    on: layer,
                    fromTransform: startTransform,
                    toTransform: endTransform,
                    fromOpacity: startOpacity,
                    toOpacity: 0,
                    duration: spec.previewCloseDuration,
                    curve: spec.previewCloseCurve,
                    keyPrefix: "preview.bloomClose",
                    completion: finishClose
                )
                return
            }
        }

        finishClose()
    }

    func move(anchorScreenPoint: CGPoint, screenFrame: CGRect) {
        guard let panel, panel.isVisible, !isAttachedClosing else {
            return
        }

        let size = CGSize(width: panel.frame.width, height: max(1, panel.frame.height - arrowHeight))
        let placement = HistoryPreviewPlacementPolicy.placement(
            anchorScreenPoint: anchorScreenPoint,
            screenFrame: screenFrame,
            size: size
        )
        let frame = placement.frame
        let shouldUpdateArrow = updateAttachedArrowXIfNeeded(placement.arrowX)

        guard shouldUpdateArrow ||
              abs(panel.frame.minX - frame.minX) > 0.5 ||
              abs(panel.frame.minY - frame.minY) > 0.5 else {
            return
        }

        panel.setFrame(frame, display: true, animate: false)
        if shouldUpdateArrow {
            renderPreviewContent(panel: panel)
        }
    }

    func contains(screenPoint: CGPoint) -> Bool {
        guard let panel, panel.isVisible else {
            return false
        }

        return panel.frame.contains(screenPoint)
    }

    func installOutsideClickMonitor(onOutsideClick: @escaping @MainActor () -> Void) {
        removeOutsideClickMonitor()
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .leftMouseUp, .rightMouseUp]) { [weak self] event in
            Task { @MainActor in
                guard let self else {
                    return
                }

                if self.isInteractingInsidePreview {
                    if event.type == .leftMouseUp || event.type == .rightMouseUp {
                        self.isInteractingInsidePreview = false
                    }
                    return
                }

                guard self.contains(screenPoint: NSEvent.mouseLocation) == false else {
                    self.isInteractingInsidePreview = true
                    return
                }
                onOutsideClick()
            }
        }
        localOutsideClickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .leftMouseUp, .rightMouseUp]) { [weak self] event in
            if self?.contains(screenPoint: NSEvent.mouseLocation) == true {
                if (event.type == .leftMouseDown || event.type == .rightMouseDown),
                   let panel = self?.panel {
                    self?.isInteractingInsidePreview = true
                    panel.makeKeyAndOrderFront(nil)
                    (panel as? HistoryPreviewPanel)?.onKeyStateChange?(true)
                } else if event.type == .leftMouseUp || event.type == .rightMouseUp {
                    self?.isInteractingInsidePreview = false
                }
                return event
            }
            if self?.isInteractingInsidePreview == true {
                if event.type == .leftMouseUp || event.type == .rightMouseUp {
                    self?.isInteractingInsidePreview = false
                }
                return event
            }
            onOutsideClick()
            return event
        }
    }

    func installEscapeKeyMonitor(onEscape: @escaping @MainActor () -> Void) {
        removeEscapeKeyMonitor()
        escapeKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self,
                  event.keyCode == KeyCode.escape,
                  self.panel?.isKeyWindow == true,
                  self.panel?.isVisible == true else {
                return event
            }

            onEscape()
            return nil
        }
    }

    private func makePanel() -> NSPanel {
        let panel = HistoryPreviewPanel(
            contentRect: .zero,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        panel.isReleasedWhenClosed = false
        panel.appearance = AppearanceSettings.shared.windowAppearance
        panel.hidesOnDeactivate = false
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.onKeyStateChange = { [weak self] isKey in
            self?.onKeyStateChange?(isKey)
        }
        configureAttachedPanel(panel)
        return panel
    }

    private func configureAttachedPanel(_ panel: NSPanel) {
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.hasShadow = false
        panel.isMovable = false
        panel.minSize = .zero
        panel.animationBehavior = .none
        (panel as? HistoryPreviewPanel)?.isDetachedPreview = false
    }

    private func configureDetachedPanel(_ panel: NSPanel) {
        detachPanelFromParent(panel)
        parentWindow = nil
        panel.level = .normal
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.hasShadow = true
        panel.isMovable = true
        panel.isMovableByWindowBackground = true
        panel.minSize = detachedPreviewMinimumSize
        panel.animationBehavior = .default
        (panel as? HistoryPreviewPanel)?.isDetachedPreview = true
    }

    private func detachPanelFromParent(_ panel: NSPanel) {
        panel.parent?.removeChildWindow(panel)
    }

    private func renderPreviewContent(panel: NSPanel) {
        guard let configuration = contentConfiguration else {
            return
        }

        renderPreviewContent(
            panel: panel,
            configuration: configuration,
            isContentReady: isContentReady,
            showsArrow: true,
            onClose: { configuration.onClose() },
            onDetachDrag: { [weak self] in
                guard let self else {
                    return nil
                }
                if self.detachedPanels[ObjectIdentifier(panel)] === panel {
                    return self.dragDetachedPreview(panel)
                }
                return self.detachCurrentPreview()
            }
        )
    }

    private func updateAttachedArrowXIfNeeded(_ arrowX: CGFloat) -> Bool {
        guard let configuration = contentConfiguration,
              abs(configuration.arrowX - arrowX) > 0.5 else {
            return false
        }

        contentConfiguration = configuration.withArrowX(arrowX)
        return true
    }

    private func renderPreviewContent(
        panel: NSPanel,
        configuration: PreviewContentConfiguration,
        isContentReady: Bool,
        showsArrow: Bool,
        onClose: @escaping () -> Void,
        onDetachDrag: @escaping () -> PreviewHeaderDragCompletion?
    ) {
        let rootView = HistoryPreviewPopoverView(
            item: configuration.item,
            ocrResult: configuration.ocrResult,
            arrowX: configuration.arrowX,
            size: configuration.size,
            showsArrow: showsArrow,
            isContentReady: isContentReady,
            onClose: onClose,
            onCopy: configuration.onCopy,
            onOpen: configuration.onOpen,
            onReveal: configuration.onReveal,
            onCopyURL: configuration.onCopyURL,
            onCopyMarkdown: configuration.onCopyMarkdown,
            onCopyPath: configuration.onCopyPath,
            onCopyRGB: configuration.onCopyRGB,
            onDetachDrag: onDetachDrag,
            clipboardWriter: clipboardWriter,
            ocrStatus: configuration.item.ocrStatus,
            ocrOutcome: configuration.ocrOutcome,
            onRetryOCR: configuration.onRetryOCR
        )
        if let hostingView = panel.contentView as? NSHostingView<HistoryPreviewPopoverView> {
            hostingView.rootView = rootView
        } else {
            panel.contentView = NSHostingView(rootView: rootView)
        }
    }

    private func scheduleContentLoad(
        panel: NSPanel,
        item: ClipboardItem,
        ocrResult: ClipboardOCRMatch?,
        arrowX: CGFloat,
        size: CGSize,
        delay: UInt64
    ) {
        contentLoadTask?.cancel()
        contentLoadTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: delay)
            guard !Task.isCancelled, panel.isVisible else {
                return
            }
            guard self.panel === panel,
                  self.contentConfiguration?.item.id == item.id,
                  self.contentConfiguration?.arrowX == arrowX,
                  self.contentConfiguration?.size == size,
                  self.contentConfiguration?.ocrResult == ocrResult else {
                return
            }

            self.isContentReady = true
            self.renderPreviewContent(panel: panel)
        }
    }

    private func detachCurrentPreview() -> PreviewHeaderDragCompletion? {
        guard let panel,
              panel.isVisible,
              let configuration = contentConfiguration else {
            return nil
        }

        removeOutsideClickMonitor()
        removeEscapeKeyMonitor()
        contentLoadTask?.cancel()
        contentLoadTask = nil
        contentConfiguration = nil
        isContentReady = false
        parentWindow = nil
        return { [weak self, weak panel] initialMouseDownEvent, firstDragEvent in
            guard let panel else {
                return
            }
            self?.prepareDetachedPreviewContent(panel: panel, configuration: configuration)
            self?.dragPanelManually(
                panel,
                initialMouseDownEvent: initialMouseDownEvent,
                firstDragEvent: firstDragEvent
            )
            self?.completeInitialDetachedPreviewDrag(panel: panel, configuration: configuration)
        }
    }

    private func prepareDetachedPreviewContent(panel: NSPanel, configuration: PreviewContentConfiguration) {
        renderPreviewContent(
            panel: panel,
            configuration: configuration,
            isContentReady: true,
            showsArrow: false,
            onClose: { [weak self, weak panel] in
                guard let panel else {
                    return
                }
                self?.closeDetachedPreview(panel)
            },
            onDetachDrag: { [weak self, weak panel] in
                guard let panel else {
                    return nil
                }
                return self?.dragDetachedPreview(panel)
            }
        )
        panel.setFrame(
            HistoryPreviewDetachedFramePolicy.frame(
                for: configuration.size,
                keepingTopEdgeFrom: panel.frame
            ),
            display: true,
            animate: false
        )
    }

    private func completeInitialDetachedPreviewDrag(panel: NSPanel, configuration: PreviewContentConfiguration) {
        guard panel.isVisible else {
            return
        }

        self.panel = nil
        configureDetachedPanel(panel)
        let panelID = ObjectIdentifier(panel)
        detachedPanels[panelID] = panel
        installDetachedEscapeKeyMonitorIfNeeded()
        (panel as? HistoryPreviewPanel)?.onEscape = { [weak self, weak panel] in
            guard let panel else {
                return
            }
            self?.closeDetachedPreview(panel)
        }
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        configuration.onDetach()
    }

    private func dragDetachedPreview(_ panel: NSPanel) -> PreviewHeaderDragCompletion {
        { [weak self, weak panel] initialMouseDownEvent, firstDragEvent in
            guard let panel = panel as? HistoryPreviewPanel,
                  panel.isVisible else {
                return
            }

            self?.dragPanelManually(
                panel,
                initialMouseDownEvent: initialMouseDownEvent,
                firstDragEvent: firstDragEvent
            )
        }
    }

    private func dragPanelManually(
        _ panel: NSPanel,
        initialMouseDownEvent: NSEvent,
        firstDragEvent: NSEvent
    ) {
        let initialMouseScreenPoint = panel.convertPoint(toScreen: initialMouseDownEvent.locationInWindow)
        let initialFrameOrigin = panel.frame.origin

        panel.isMovable = true
        panel.isMovableByWindowBackground = true
        panel.makeKeyAndOrderFront(nil)

        func movePanelToCurrentMouse() {
            let currentMousePoint = NSEvent.mouseLocation
            let nextOrigin = NSPoint(
                x: initialFrameOrigin.x + currentMousePoint.x - initialMouseScreenPoint.x,
                y: initialFrameOrigin.y + currentMousePoint.y - initialMouseScreenPoint.y
            )
            panel.setFrameOrigin(nextOrigin)
        }

        movePanelToCurrentMouse()
        while true {
            guard let event = NSApp.nextEvent(
                matching: [.leftMouseDragged, .leftMouseUp],
                until: .distantFuture,
                inMode: .eventTracking,
                dequeue: true
            ) else {
                continue
            }

            if event.type == .leftMouseUp {
                break
            }

            if event.type == .leftMouseDragged {
                movePanelToCurrentMouse()
            }
        }
    }

    func closeDetachedPreview(_ detachedPanel: NSPanel) {
        let panelID = ObjectIdentifier(detachedPanel)
        detachedPanels.removeValue(forKey: panelID)
        removeDetachedEscapeKeyMonitorIfNeeded()
        (detachedPanel as? HistoryPreviewPanel)?.onKeyStateChange?(false)
        (detachedPanel as? HistoryPreviewPanel)?.onEscape = nil
        let spec = currentMotionSpec

        let finalizeDetachedClose: @MainActor () -> Void = { [weak detachedPanel] in
            guard let detachedPanel else {
                return
            }
            if let contentView = detachedPanel.contentView {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                contentView.layer?.removeAllAnimations()
                contentView.layer?.opacity = 0
                CATransaction.commit()
                contentView.alphaValue = 0
            }
            detachedPanel.orderOut(nil)
            detachedPanel.alphaValue = 1
            Self.releaseHostedContent(from: detachedPanel)
        }

        if let contentView = detachedPanel.contentView {
            contentView.wantsLayer = true
            if let layer = contentView.layer {
                HistoryMotionLayerAnimator.setAnchorPoint(CGPoint(x: 0.5, y: 0.5), on: layer)
                let endTransform = HistoryMotionLayerAnimator.makeTransform(scale: spec.detachedPreviewCloseScale)
                HistoryMotionLayerAnimator.animateTransformAndOpacity(
                    on: layer,
                    fromTransform: HistoryMotionLayerAnimator.currentTransform(of: layer),
                    toTransform: endTransform,
                    fromOpacity: HistoryMotionLayerAnimator.currentOpacity(of: layer),
                    toOpacity: 0,
                    duration: spec.detachedPreviewCloseDuration,
                    curve: .easeInPreviewExit,
                    keyPrefix: "preview.detachedClose",
                    completion: finalizeDetachedClose
                )
                return
            }
        }

        NSAnimationContext.runAnimationGroup { context in
            context.duration = spec.detachedPreviewCloseDuration
            context.timingFunction = HistoryMotionCurve.easeInPreviewExit.timingFunction
            detachedPanel.animator().alphaValue = 0
        } completionHandler: {
            Task { @MainActor in
                finalizeDetachedClose()
            }
        }
    }

    private func detachedFrame(for size: CGSize, keepingTopEdgeFrom frame: CGRect) -> CGRect {
        let proposedFrame = CGRect(
            x: frame.minX,
            y: frame.maxY - size.height,
            width: size.width,
            height: size.height
        )
        let visibleFrame = bestScreen(for: proposedFrame)?.visibleFrame ?? NSScreen.main?.visibleFrame ?? proposedFrame
        return clampedWindowFrame(proposedFrame, to: visibleFrame)
    }

    private func clampedWindowFrame(_ frame: CGRect, to visibleFrame: CGRect) -> CGRect {
        let width = min(frame.width, visibleFrame.width)
        let height = min(frame.height, visibleFrame.height)
        let x = min(max(frame.minX, visibleFrame.minX), visibleFrame.maxX - width)
        let y = min(max(frame.minY, visibleFrame.minY), visibleFrame.maxY - height)
        return CGRect(x: x, y: y, width: width, height: height)
    }

    private func bestScreen(for frame: CGRect) -> NSScreen? {
        NSScreen.screens.max { lhs, rhs in
            lhs.visibleFrame.intersection(frame).area < rhs.visibleFrame.intersection(frame).area
        }
    }

    private func removeOutsideClickMonitor() {
        if let outsideClickMonitor {
            NSEvent.removeMonitor(outsideClickMonitor)
            self.outsideClickMonitor = nil
        }
        if let localOutsideClickMonitor {
            NSEvent.removeMonitor(localOutsideClickMonitor)
            self.localOutsideClickMonitor = nil
        }
    }

    private func removeEscapeKeyMonitor() {
        if let escapeKeyMonitor {
            NSEvent.removeMonitor(escapeKeyMonitor)
            self.escapeKeyMonitor = nil
        }
    }

    private func installDetachedEscapeKeyMonitorIfNeeded() {
        guard detachedEscapeKeyMonitor == nil else {
            return
        }

        detachedEscapeKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self,
                  event.keyCode == KeyCode.escape,
                  let detachedPanel = self.detachedPanel(for: event) else {
                return event
            }

            self.closeDetachedPreview(detachedPanel)
            return nil
        }
    }

    private func removeDetachedEscapeKeyMonitorIfNeeded() {
        guard detachedPanels.isEmpty,
              let detachedEscapeKeyMonitor else {
            return
        }

        NSEvent.removeMonitor(detachedEscapeKeyMonitor)
        self.detachedEscapeKeyMonitor = nil
    }

    private func detachedPanel(for event: NSEvent) -> NSPanel? {
        if let eventPanel = event.window as? NSPanel,
           detachedPanels[ObjectIdentifier(eventPanel)] != nil {
            return eventPanel
        }

        if let keyPanel = NSApp.keyWindow as? NSPanel,
           detachedPanels[ObjectIdentifier(keyPanel)] != nil {
            return keyPanel
        }

        return nil
    }

    private func previewSize(
        for item: ClipboardItem,
        screenFrame: CGRect,
        ocrResult: ClipboardOCRMatch?,
        ocrOutcome: ClipboardOCRExecutionOutcome?
    ) -> CGSize {
        let contentLimit = contentSizeLimit(for: screenFrame)
        let chromeHeight = PreviewOCRChromeMetrics.totalChromeHeight(
            item: item,
            ocrResult: ocrResult,
            ocrStatus: item.ocrStatus,
            ocrOutcome: ocrOutcome
        )
        let maxWindowSize = CGSize(
            width: min(contentLimit.width, screenFrame.width - horizontalMargin * 2),
            height: min(contentLimit.height + chromeHeight, screenFrame.height - 130)
        )

        switch item.type {
        case .image:
            return imagePreviewSize(for: item, maxWindowSize: maxWindowSize, chromeHeight: chromeHeight)
        case .link:
            return CGSize(
                width: max(390, maxWindowSize.width),
                height: max(260, maxWindowSize.height)
            )
        case .text:
            let measuredTextSize = estimatedTextSize(for: item.text, wrappingWidth: maxWindowSize.width - 32)
            return CGSize(
                width: min(maxWindowSize.width, max(390, measuredTextSize.width + 32)),
                height: min(maxWindowSize.height, max(260, measuredTextSize.height + chromeHeight))
            )
        case .color:
            return CGSize(
                width: min(620, maxWindowSize.width),
                height: min(330, maxWindowSize.height)
            )
        case .file:
            return CGSize(
                width: max(720, maxWindowSize.width),
                height: max(520, maxWindowSize.height)
            )
        }
    }

    private func stablePreviewSize(for screenFrame: CGRect) -> CGSize {
        let maxWidth = max(390, screenFrame.width - horizontalMargin * 2)
        let maxHeight = max(260, screenFrame.height - 130)
        return CGSize(
            width: min(defaultPreviewSize.width, maxWidth),
            height: min(defaultPreviewSize.height, maxHeight)
        )
    }

    private func contentSizeLimit(for screenFrame: CGRect) -> CGSize {
        let visibleWidthLimit = max(390, screenFrame.width - horizontalMargin * 2)
        let visibleHeightLimit = max(260, screenFrame.height - 130)
        return CGSize(
            width: min(1_920, visibleWidthLimit),
            height: min(1_080, visibleHeightLimit)
        )
    }

    private func imagePreviewSize(
        for item: ClipboardItem,
        maxWindowSize: CGSize,
        chromeHeight: CGFloat
    ) -> CGSize {
        guard let imageWidth = item.imageWidth,
              let imageHeight = item.imageHeight,
              imageWidth > 0,
              imageHeight > 0 else {
            return stablePreviewSize(forScreenLimitedWindowSize: maxWindowSize)
        }

        let maxContentWidth = max(1, maxWindowSize.width)
        let maxContentHeight = max(1, maxWindowSize.height - chromeHeight)
        let ratio = CGFloat(imageWidth) / CGFloat(imageHeight)
        let scale = min(maxContentWidth / CGFloat(imageWidth), maxContentHeight / CGFloat(imageHeight), 1)
        var contentWidth = CGFloat(imageWidth) * scale
        var contentHeight = CGFloat(imageHeight) * scale

        if contentWidth > maxContentWidth {
            contentWidth = maxContentWidth
            contentHeight = contentWidth / ratio
        }
        if contentHeight > maxContentHeight {
            contentHeight = maxContentHeight
            contentWidth = contentHeight * ratio
        }

        let minimumContentWidth = min(imagePreviewMinimumContentSize.width, maxContentWidth)
        let minimumContentHeight = min(imagePreviewMinimumContentSize.height, maxContentHeight)
        let usableContentWidth = min(maxContentWidth, max(minimumContentWidth, ceil(contentWidth)))
        let usableContentHeight = min(maxContentHeight, max(minimumContentHeight, ceil(contentHeight)))

        return CGSize(
            width: usableContentWidth,
            height: min(maxWindowSize.height, usableContentHeight + chromeHeight)
        )
    }

    private func stablePreviewSize(forScreenLimitedWindowSize maxWindowSize: CGSize) -> CGSize {
        CGSize(
            width: min(defaultPreviewSize.width, maxWindowSize.width),
            height: min(defaultPreviewSize.height, maxWindowSize.height)
        )
    }

    private func estimatedTextSize(for text: String, wrappingWidth: CGFloat) -> CGSize {
        let averageCharacterWidth: CGFloat = 8
        let lineHeight: CGFloat = 22
        let charactersPerLine = max(1, Int(wrappingWidth / averageCharacterWidth))
        let sourceLines = text.isEmpty ? [" "] : text.components(separatedBy: .newlines)
        var visualLineCount = 0
        var widestCharacterCount = 0

        for line in sourceLines {
            let count = max(1, line.count)
            visualLineCount += max(1, Int(ceil(Double(count) / Double(charactersPerLine))))
            widestCharacterCount = max(widestCharacterCount, min(count, charactersPerLine))
        }

        return CGSize(
            width: ceil(min(max(CGFloat(widestCharacterCount) * averageCharacterWidth, 390 - 32), wrappingWidth)),
            height: ceil(CGFloat(max(1, visualLineCount)) * lineHeight + 32)
        )
    }

}

enum HistoryPreviewDetachedFramePolicy {
    static func frame(for size: CGSize, keepingTopEdgeFrom frame: CGRect) -> CGRect {
        CGRect(
            x: frame.minX,
            y: frame.maxY - size.height,
            width: size.width,
            height: size.height
        )
    }
}

private struct PreviewContentConfiguration {
    let item: ClipboardItem
    let ocrResult: ClipboardOCRMatch?
    let ocrOutcome: ClipboardOCRExecutionOutcome?
    let arrowX: CGFloat
    let size: CGSize
    let onCopy: () -> Void
    let onOpen: () -> Void
    let onReveal: () -> Void
    let onCopyURL: () -> Void
    let onCopyMarkdown: () -> Void
    let onCopyPath: () -> Void
    let onCopyRGB: () -> Void
    let onClose: () -> Void
    let onDetach: () -> Void
    let onRetryOCR: (() -> Void)?

    func withArrowX(_ arrowX: CGFloat) -> PreviewContentConfiguration {
        PreviewContentConfiguration(
            item: item,
            ocrResult: ocrResult,
            ocrOutcome: ocrOutcome,
            arrowX: arrowX,
            size: size,
            onCopy: onCopy,
            onOpen: onOpen,
            onReveal: onReveal,
            onCopyURL: onCopyURL,
            onCopyMarkdown: onCopyMarkdown,
            onCopyPath: onCopyPath,
            onCopyRGB: onCopyRGB,
            onClose: onClose,
            onDetach: onDetach,
            onRetryOCR: onRetryOCR
        )
    }

    func withOCR(
        item: ClipboardItem,
        ocrResult: ClipboardOCRMatch?,
        ocrOutcome: ClipboardOCRExecutionOutcome?,
        onRetryOCR: (() -> Void)?,
        arrowX: CGFloat,
        size: CGSize
    ) -> PreviewContentConfiguration {
        PreviewContentConfiguration(
            item: item,
            ocrResult: ocrResult,
            ocrOutcome: ocrOutcome,
            arrowX: arrowX,
            size: size,
            onCopy: onCopy,
            onOpen: onOpen,
            onReveal: onReveal,
            onCopyURL: onCopyURL,
            onCopyMarkdown: onCopyMarkdown,
            onCopyPath: onCopyPath,
            onCopyRGB: onCopyRGB,
            onClose: onClose,
            onDetach: onDetach,
            onRetryOCR: onRetryOCR
        )
    }
}

struct HistoryPreviewPlacementPolicy {
    struct Placement: Equatable {
        let frame: CGRect
        let arrowX: CGFloat
    }

    static func placement(
        anchorScreenPoint: CGPoint,
        screenFrame: CGRect,
        size: CGSize,
        arrowHeight: CGFloat = 14,
        arrowGap: CGFloat = 18,
        horizontalMargin: CGFloat = 12
    ) -> Placement {
        let originY = min(
            max(anchorScreenPoint.y + arrowGap, screenFrame.minY + 8),
            screenFrame.maxY - size.height - arrowHeight - 8
        )
        let originX = min(
            max(anchorScreenPoint.x - size.width / 2, screenFrame.minX + horizontalMargin),
            screenFrame.maxX - horizontalMargin - size.width
        )
        let arrowX = min(max(anchorScreenPoint.x - originX, 28), size.width - 28)
        return Placement(
            frame: CGRect(
                x: originX,
                y: originY,
                width: size.width,
                height: size.height + arrowHeight
            ),
            arrowX: arrowX
        )
    }
}

final class HistoryPreviewPanel: NSPanel {
    var onKeyStateChange: ((Bool) -> Void)?
    var onEscape: (() -> Void)?
    var isDetachedPreview = false

    override var canBecomeKey: Bool {
        true
    }

    override var canBecomeMain: Bool {
        isDetachedPreview
    }

    override func becomeKey() {
        super.becomeKey()
        onKeyStateChange?(true)
    }

    override func resignKey() {
        super.resignKey()
        onKeyStateChange?(false)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.modifierFlags.contains(.command),
              let characters = event.charactersIgnoringModifiers?.lowercased(),
              characters.count == 1 else {
            return super.performKeyEquivalent(with: event)
        }

        switch characters {
        case "w" where isDetachedPreview:
            onEscape?()
            return true
        case "a":
            return sendStandardEditAction(#selector(NSResponder.selectAll(_:)))
        case "c":
            return sendStandardEditAction(#selector(NSText.copy(_:)))
        case "x":
            return sendStandardEditAction(#selector(NSText.cut(_:)))
        case "v":
            return sendStandardEditAction(#selector(NSText.paste(_:)))
        case "z":
            return event.modifierFlags.contains(.shift)
                ? sendStandardEditAction(Selector(("redo:")))
                : sendStandardEditAction(Selector(("undo:")))
        default:
            return super.performKeyEquivalent(with: event)
        }
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == KeyCode.escape {
            onEscape?()
            return
        }

        super.keyDown(with: event)
    }

    private func sendStandardEditAction(_ selector: Selector) -> Bool {
        guard let target = firstResponder ?? contentView else {
            return false
        }

        return NSApp.sendAction(selector, to: target, from: self)
    }
}

private extension CGRect {
    var area: CGFloat {
        guard !isNull, !isEmpty else {
            return 0
        }

        return width * height
    }
}
