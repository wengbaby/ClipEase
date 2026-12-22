import AppKit
import Combine
import SwiftUI

@MainActor
protocol HistoryWindowEventMonitorBackend: AnyObject {
    func addGlobalMonitor(
        matching mask: NSEvent.EventTypeMask,
        handler: @escaping (NSEvent) -> Void
    ) -> Any?
    func addLocalMonitor(
        matching mask: NSEvent.EventTypeMask,
        handler: @escaping (NSEvent) -> NSEvent?
    ) -> Any?
    func removeMonitor(_ monitor: Any)
}

@MainActor
protocol HistoryWindowOpenAnimationCompletionDriver: AnyObject {
    func scheduleCompletion(_ completion: @escaping @MainActor () -> Void)
}

@MainActor
private final class SystemHistoryWindowEventMonitorBackend: HistoryWindowEventMonitorBackend {
    static let shared = SystemHistoryWindowEventMonitorBackend()

    private init() {}

    func addGlobalMonitor(
        matching mask: NSEvent.EventTypeMask,
        handler: @escaping (NSEvent) -> Void
    ) -> Any? {
        NSEvent.addGlobalMonitorForEvents(matching: mask, handler: handler)
    }

    func addLocalMonitor(
        matching mask: NSEvent.EventTypeMask,
        handler: @escaping (NSEvent) -> NSEvent?
    ) -> Any? {
        NSEvent.addLocalMonitorForEvents(matching: mask, handler: handler)
    }

    func removeMonitor(_ monitor: Any) {
        NSEvent.removeMonitor(monitor)
    }
}

@MainActor
final class HistoryWindowController: NSObject, NSWindowDelegate {
    enum PresentationPhase: Equatable, Sendable {
        case hidden
        case opening
        case presented
        case closing
    }

    private let panelHeight: CGFloat = HistoryWindowPanelMetrics.height
    private let panelAnimationDistance: CGFloat = HistoryWindowPanelMetrics.animationDistance
    nonisolated(unsafe) private var accessibilityDisplayOptionsObserver: NSObjectProtocol?
    private let store: ClipboardHistoryStore
    private let pasteExecutor: PasteExecutor
    private let accessibilityPermissionState: AccessibilityPermissionState
    private let recordingController: RecordingController
    private let appMenuController: AppMenuController
    private let previewWindowController: HistoryPreviewWindowController
    private let previewState = HistoryPreviewState()
    private let renderState = HistoryWindowRenderState()
    private let inputState: HistoryWindowInputState
    private let keyboardRouter = HistoryKeyboardActionRouter()
    private let keyboardEventTap: HistoryKeyboardEventTap
    private let eventMonitorBackend: any HistoryWindowEventMonitorBackend
    private let usesSystemEventMonitorBackend: Bool
    private let panelFactory: (() -> HistoryPanel)?
    private let openAnimationCompletionDriver: (any HistoryWindowOpenAnimationCompletionDriver)?
    private let setOCRInteractiveThrottleActive: (Bool) -> Void
    private let appearanceSettings: AppearanceSettings
    private var appearanceObservation: AnyCancellable?
    private var panel: HistoryPanel?
    private var hostingView: HistoryWindowHostingView<HistoryWindowView>?
    nonisolated(unsafe) private var outsideClickMonitor: Any?
    nonisolated(unsafe) private var localOutsideClickMonitor: Any?
    private(set) var presentationPhase: PresentationPhase = .hidden
    private var isClosing: Bool { presentationPhase == .closing }
    private weak var previousFrontmostApplication: NSRunningApplication?
    private var lastKnownPanelFrame: NSRect?
    private var presentationRecoveryTask: Task<Void, Never>?
    private var contentLayerAnimationGeneration: UInt64 = 0
    private var isShutDown = false

    private var currentMotionSpec: HistoryMotionSpec {
        HistoryMotionSpec.resolve(
            style: appearanceSettings.motionStyle,
            reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        )
    }

    init(
        store: ClipboardHistoryStore,
        pasteExecutor: PasteExecutor,
        accessibilityPermissionState: AccessibilityPermissionState,
        recordingController: RecordingController,
        appMenuController: AppMenuController,
        inputState: HistoryWindowInputState? = nil,
        keyboardEventTapBackend: (any HistoryKeyboardEventTapBackend)? = nil,
        eventMonitorBackend: (any HistoryWindowEventMonitorBackend)? = nil,
        panelFactory: (() -> HistoryPanel)? = nil,
        openAnimationCompletionDriver: (any HistoryWindowOpenAnimationCompletionDriver)? = nil,
        setOCRInteractiveThrottleActive: ((Bool) -> Void)? = nil,
        appearanceSettings: AppearanceSettings = .shared
    ) {
        let resolvedInputState = inputState ?? HistoryWindowInputState()
        self.store = store
        self.pasteExecutor = pasteExecutor
        self.accessibilityPermissionState = accessibilityPermissionState
        self.recordingController = recordingController
        self.appMenuController = appMenuController
        self.previewWindowController = HistoryPreviewWindowController(
            clipboardWriter: .generalTextWriter(registerSelfWrite: { [weak store] changeCount, payload in
                store?.registerSelfWrite(changeCount: changeCount, payload: payload)
            })
        )
        self.inputState = resolvedInputState
        if let keyboardEventTapBackend {
            self.keyboardEventTap = HistoryKeyboardEventTap(
                inputState: resolvedInputState,
                backend: keyboardEventTapBackend
            )
        } else {
            self.keyboardEventTap = HistoryKeyboardEventTap(inputState: resolvedInputState)
        }
        self.usesSystemEventMonitorBackend = eventMonitorBackend == nil
        self.eventMonitorBackend = eventMonitorBackend ?? SystemHistoryWindowEventMonitorBackend.shared
        self.panelFactory = panelFactory
        self.openAnimationCompletionDriver = openAnimationCompletionDriver
        self.setOCRInteractiveThrottleActive = setOCRInteractiveThrottleActive ?? { isActive in
            store.setOCRInteractiveThrottleActive(isActive)
        }
        self.appearanceSettings = appearanceSettings
        super.init()
        installAccessibilityDisplayOptionsObserver()
        appearanceObservation = appearanceSettings.objectWillChange.sink { [weak self] _ in
            DispatchQueue.main.async {
                self?.applyAppearancePreference()
            }
        }
    }

    deinit {
        if let accessibilityDisplayOptionsObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(accessibilityDisplayOptionsObserver)
        }
        if usesSystemEventMonitorBackend {
            if let outsideClickMonitor {
                NSEvent.removeMonitor(outsideClickMonitor)
            }
            if let localOutsideClickMonitor {
                NSEvent.removeMonitor(localOutsideClickMonitor)
            }
        }
    }

    func shutdown() {
        guard !isShutDown else {
            return
        }

        isShutDown = true
        removeAccessibilityDisplayOptionsObserver()
        appearanceObservation = nil
        presentationRecoveryTask?.cancel()
        presentationRecoveryTask = nil
        contentLayerAnimationGeneration &+= 1
        keyboardEventTap.stop()
        removeOutsideClickMonitor()
        closePreview()
        inputState.notifyWindowWillHide()
        panel?.orderOut(nil)
        panel?.hasShadow = false
        if let panel {
            resetHistoryContentLayerAnimationState(for: panel)
        }
        setHistoryContentRasterization(false, for: panel)
        setOCRInteractiveThrottleActive(false)
        presentationPhase = .hidden
    }

    func preloadHistoryDataAfterLaunch() {
        guard !isShutDown else {
            return
        }

        guard HistoryWindowLifecycleScheduler.shouldRunLaunchPreload(
            hasPanel: panel != nil,
            isWindowVisible: inputState.isWindowVisibleSnapshot,
            isOpenAnimationActive: inputState.isOpenAnimationActiveSnapshot
        ) else {
            return
        }

        let panel = panel ?? makePanel()
        self.panel = panel
        let targetFrame = frameForPanel()
        let usesContentLayerAnimation = HistoryWindowLifecycleScheduler.shouldUseContentLayerAnimation(
            shouldAnimate: true
        )
        if HistoryWindowLifecycleScheduler.shouldKeepHiddenPanelAtTargetFrame(
            usesContentLayerAnimation: usesContentLayerAnimation
        ) {
            applyTargetFrameIfNeeded(to: panel, targetFrame: targetFrame)
        } else {
            applyHiddenFrameIfNeeded(to: panel, targetFrame: targetFrame)
        }
        renderState.prepareForPreload(itemCount: store.items.count)
        if HistoryWindowLifecycleScheduler.shouldPublishVisibleStateForLaunchPreload() {
            inputState.setWindowVisible(true)
        }
        inputState.setWindowPresented(false)
        PerformanceDiagnosticsService.shared.record(
            "history.preload.start",
            category: "history",
            durationMS: 0,
            itemCount: store.items.count,
            metadata: ["reason": "app.launch"]
        )
        renderState.mark("prepared")
        renderState.finishTrace()
    }

    func toggle() {
        guard !isShutDown else {
            return
        }

        if let panel,
           HistoryWindowLifecycleScheduler.shouldCloseOnToggle(
               isPanelOrdered: panel.isVisible,
               isWindowVisible: inputState.isWindowVisibleSnapshot,
               isClosing: presentationPhase == .closing
           ) {
            close()
            return
        }

        let shouldRefreshAccessibility = HistoryWindowLifecycleScheduler.shouldRefreshAccessibilityBeforeToggle(
            isWindowVisible: false
        )
        guard !shouldRefreshAccessibility || accessibilityPermissionState.refresh() else {
            appMenuController.showPermissionGuide()
            return
        }

        show(accessibilityAlreadyVerified: true)
    }

    func show(accessibilityAlreadyVerified: Bool = false) {
        guard !isShutDown else {
            return
        }

        if HistoryWindowLifecycleScheduler.shouldRefreshAccessibilityBeforeShow(
            alreadyVerified: accessibilityAlreadyVerified
        ) {
            guard accessibilityPermissionState.refresh() else {
                appMenuController.showPermissionGuide()
                return
            }
        }

        captureFrontmostApplicationIfNeeded()
        presentationRecoveryTask?.cancel()
        presentationRecoveryTask = nil
        let panel = panel ?? makePanel()
        self.panel = panel
        let wasClosing = presentationPhase == .closing
        let wasOpening = presentationPhase == .opening
        let wasVisible = panel.isVisible && !wasClosing
        let shouldAnimate = !wasVisible || wasClosing
        let spec = currentMotionSpec
        let interruptedStartY: CGFloat? = (wasClosing || wasOpening)
            ? panel.contentView?.layer.map(HistoryMotionLayerAnimator.currentTranslationY(of:))
            : nil
        let interruptedStartOpacity: Float? = (wasClosing || wasOpening)
            ? panel.contentView?.layer.map(HistoryMotionLayerAnimator.currentOpacity(of:))
            : nil
        let interruptedContentY: CGFloat? = (wasClosing || wasOpening)
            ? hostingView?.layer.map(HistoryMotionLayerAnimator.currentTranslationY(of:))
            : nil

        setHistoryContentRasterization(false, for: panel)
        if !wasClosing && !wasOpening {
            resetHistoryContentLayerAnimationState(for: panel)
        }
        presentationPhase = shouldAnimate ? .opening : .presented
        let targetFrame = frameForPanel()
        lastKnownPanelFrame = targetFrame
        GlobalStatusToastController.shared.updateHistoryWindowFrame(targetFrame, screen: panel.screen ?? NSScreen.clipeaseScreenContainingMouse ?? NSScreen.main)
        appMenuController.setStatusToastAnchorWindow(panel)
        let latestFocusRequest = store.latestItemFocusRequest
        let hasPendingFocus = latestFocusRequest != nil
        let hasPresentationPlan = latestFocusRequest != nil
        if let latestFocusRequest {
            let presentationPlan = HistoryPresentationPlanner.show(
                latestItemID: latestFocusRequest.itemID,
                rememberedItemID: nil,
                firstItemID: store.items.first?.id,
                hasUserNavigation: false
            )
            if case .item(let itemID, _) = presentationPlan.viewport,
               let offset = HistoryPresentationPlanner.leadingOffset(
                for: itemID,
                orderedIDs: store.items.map(\.id)
               ) {
                HistoryScrollCoordinator.shared.snapOffsetIfBound(
                    offset,
                    forScope: presentationPlan.resetsScope ? HistoryGroupSelection.all.storageValue : nil
                )
            }
            inputState.requestPresentation(presentationPlan)
            if store.latestItemFocusRequest?.id == latestFocusRequest.id {
                _ = store.consumeLatestItemFocusRequest()
            }
        }
        let hadPendingExplicitOffset = hasPresentationPlan || HistoryScrollCoordinator.shared.hasPendingExplicitOffset
        let shouldUseContentLayerAnimation = HistoryWindowLifecycleScheduler.shouldUseContentLayerAnimation(
            shouldAnimate: shouldAnimate
        )
        inputState.setOpenAnimationActive(shouldAnimate)
        HistoryWindowLifecycleDiagnostics.record(
            .openRequest,
            itemCount: store.items.count,
            wasVisible: wasVisible,
            shouldAnimate: shouldAnimate,
            hasPendingFocus: hasPendingFocus
        )

        panel.hasShadow = false
        panel.alphaValue = 1
        panel.ignoresMouseEvents = false
        if shouldAnimate {
            renderState.prepareForShow(itemCount: store.items.count)
            if shouldUseContentLayerAnimation {
                applyTargetFrameIfNeeded(to: panel, targetFrame: targetFrame)
                let initialTranslationY: CGFloat = spec.panelUsesSlideTranslation
                    ? (interruptedStartY ?? -panelAnimationDistance)
                    : 0
                let initialOpacity: Float = interruptedStartOpacity ?? spec.panelOpenInitialOpacity
                prepareHistoryContentLayerForAnimatedOrdering(
                    panel,
                    initialTranslationY: initialTranslationY,
                    initialOpacity: initialOpacity
                )
            } else {
                applyHiddenFrameIfNeeded(to: panel, targetFrame: targetFrame)
                if HistoryWindowLifecycleScheduler.shouldPrepareContentLayerBeforeOrdering(
                    shouldAnimate: shouldAnimate
                ) {
                    prepareHistoryContentLayerForAnimatedOrdering(panel)
                }
            }
        } else {
            panel.disableScreenUpdatesUntilFlush()
            lockHistoryContentSize(for: panel, size: targetFrame.size)
            panel.setFrame(targetFrame, display: true)
        }
        renderState.mark("panel-frame-ready")

        if HistoryWindowLifecycleScheduler.shouldStartKeyboardEventTapBeforeOrdering(shouldAnimate: shouldAnimate) {
            keyboardEventTap.start()
            renderState.mark("keyboard-tap-ready-before-order")
        }
        panel.orderFrontRegardless()
        renderState.mark("panel-ordered")
        if HistoryWindowLifecycleScheduler.shouldMakeKeyBeforeAnimation(shouldAnimate: shouldAnimate) {
            panel.makeKey()
        }
        if panel.firstResponder is NSTextView {
            panel.makeFirstResponder(nil)
        }
        inputState.requestImmediateCardFocusOnShow()
        installOutsideClickMonitor()
        HistoryWindowLifecycleDiagnostics.record(
            .openOrdered,
            itemCount: store.items.count,
            wasVisible: wasVisible,
            shouldAnimate: shouldAnimate,
            hasPendingFocus: hasPendingFocus
        )

        if HistoryWindowLifecycleScheduler.shouldApplyPresentationStateBeforeAnimation(shouldAnimate: shouldAnimate) {
            applyOpenPresentationState(
                latestFocusRequest: latestFocusRequest,
                hadPendingExplicitOffset: hadPendingExplicitOffset,
                wasVisible: wasVisible,
                shouldAnimate: shouldAnimate
            )
        }

        guard shouldAnimate else {
            finishShowingWindow(shouldAnimate: shouldAnimate)
            return
        }

        let completeOpenAnimation: @MainActor (Bool) -> Void = { [weak self, weak panel] resetsContentLayerState in
            guard let self,
                  !self.isShutDown,
                  let panel else {
                return
            }

            if resetsContentLayerState {
                self.resetHistoryContentLayerAnimationState(for: panel)
            } else {
                self.setHistoryContentRasterization(false, for: panel)
            }
            self.presentationPhase = .presented
            panel.hasShadow = false
            panel.makeKey()
            self.renderState.mark("open-animation-complete")
            self.finishShowingWindow(shouldAnimate: shouldAnimate)
            self.applyOpenPresentationState(
                latestFocusRequest: latestFocusRequest,
                hadPendingExplicitOffset: hadPendingExplicitOffset,
                wasVisible: wasVisible,
                shouldAnimate: shouldAnimate
            )
        }

        if let openAnimationCompletionDriver {
            openAnimationCompletionDriver.scheduleCompletion {
                completeOpenAnimation(true)
            }
            return
        }

        if shouldUseContentLayerAnimation {
            contentLayerAnimationGeneration &+= 1
            let animationGeneration = contentLayerAnimationGeneration
            let startY: CGFloat = spec.panelUsesSlideTranslation
                ? (interruptedStartY ?? -panelAnimationDistance)
                : 0
            let startOpacity: Float = interruptedStartOpacity ?? spec.panelOpenInitialOpacity
            animateHistoryContentLayerOpen(
                panel,
                fromTranslationY: startY,
                fromOpacity: startOpacity,
                fromContentOffsetY: interruptedContentY,
                spec: spec,
                generation: animationGeneration
            ) { [weak panel] in
                guard panel?.isVisible == true else {
                    return
                }
                completeOpenAnimation(true)
            }
            return
        }

        setHistoryContentRasterization(
            HistoryWindowLifecycleScheduler.shouldRasterizeContentDuringWindowAnimation(
                shouldAnimate: shouldAnimate
            ),
            for: panel
        )
        NSAnimationContext.runAnimationGroup { context in
            context.duration = spec.panelOpenBackdropDuration
            context.timingFunction = spec.panelOpenBackdropCurve.timingFunction
            panel.animator().setFrame(targetFrame, display: false)
        } completionHandler: {
            Task { @MainActor [weak panel] in
                guard panel?.isVisible == true else {
                    return
                }
                completeOpenAnimation(false)
            }
        }
    }

    func close() {
        presentationRecoveryTask?.cancel()
        presentationRecoveryTask = nil
        let wasVisible = panel?.isVisible == true
        let shouldAnimate = wasVisible && presentationPhase != .closing
        inputState.setOpenAnimationActive(false)
        HistoryWindowLifecycleDiagnostics.record(
            .closeRequest,
            itemCount: store.items.count,
            wasVisible: wasVisible,
            shouldAnimate: shouldAnimate,
            hasPendingFocus: false
        )
        renderState.finishTrace()
        guard let panel,
              panel.isVisible,
              presentationPhase != .closing else {
            if presentationPhase != .closing {
                presentationPhase = .hidden
                inputState.notifyWindowWillHide()
                keyboardEventTap.suspend()
                removeOutsideClickMonitor()
                closePreview()
                panel?.orderOut(nil)
                panel?.hasShadow = false
                setHistoryContentRasterization(false, for: panel)
            }
            HistoryWindowLifecycleDiagnostics.record(
                .closeCleanupComplete,
                itemCount: store.items.count,
                wasVisible: wasVisible,
                shouldAnimate: false,
                hasPendingFocus: false
            )
            return
        }

        let spec = currentMotionSpec
        let startY = panel.contentView?.layer.map(HistoryMotionLayerAnimator.currentTranslationY(of:)) ?? 0
        let startOpacity = panel.contentView?.layer.map(HistoryMotionLayerAnimator.currentOpacity(of:)) ?? 1

        presentationPhase = .closing
        inputState.requestWindowHideCleanup()
        panel.hasShadow = false
        let targetFrame = hiddenFrame(for: frameForPanel())
        closePreview()
        if HistoryWindowLifecycleScheduler.shouldUseContentLayerCloseAnimation(shouldAnimate: shouldAnimate) {
            contentLayerAnimationGeneration &+= 1
            let animationGeneration = contentLayerAnimationGeneration
            lockHistoryContentSize(for: panel, size: panel.frame.size)
            prepareHistoryContentLayerForAnimatedOrdering(
                panel,
                initialTranslationY: spec.panelUsesSlideTranslation ? startY : 0,
                initialOpacity: startOpacity
            )
            animateHistoryContentLayerClose(
                panel,
                fromTranslationY: spec.panelUsesSlideTranslation ? startY : 0,
                fromOpacity: startOpacity,
                spec: spec,
                generation: animationGeneration
            ) { [weak self, weak panel] in
                HistoryWindowLifecycleDiagnostics.record(
                    .closeAnimationComplete,
                    itemCount: self?.store.items.count,
                    wasVisible: true,
                    shouldAnimate: true,
                    hasPendingFocus: false
                )
                self?.inputState.notifyWindowWillHide()
                self?.keyboardEventTap.suspend()
                self?.removeOutsideClickMonitor()
                self?.closePreview()
                panel?.alphaValue = 1
                panel?.hasShadow = false
                panel?.ignoresMouseEvents = true
                if let self,
                   let panel {
                    if !HistoryWindowLifecycleScheduler.shouldKeepPanelOrderedAfterClose(
                        usesContentLayerAnimation: true
                    ) {
                        panel.orderOut(nil)
                        self.resetHistoryContentLayerAnimationState(for: panel)
                    }
                    if HistoryWindowLifecycleScheduler.shouldRepairHiddenPanelTargetFrameAfterClose(
                        usesContentLayerAnimation: true
                    ) {
                        self.applyTargetFrameIfNeeded(to: panel, targetFrame: self.frameForPanel())
                    }
                }
                self?.setOCRInteractiveThrottleActive(false)
                self?.presentationPhase = .hidden
                HistoryWindowLifecycleDiagnostics.record(
                    .closeCleanupComplete,
                    itemCount: self?.store.items.count,
                    wasVisible: true,
                    shouldAnimate: true,
                    hasPendingFocus: false
                )
            }
            return
        }

        lockHistoryContentSize(for: panel, size: targetFrame.size)
        setHistoryContentRasterization(
            HistoryWindowLifecycleScheduler.shouldRasterizeContentDuringWindowAnimation(
                shouldAnimate: shouldAnimate
            ),
            for: panel
        )
        NSAnimationContext.runAnimationGroup { context in
            context.duration = spec.panelCloseDuration
            context.timingFunction = spec.panelCloseCurve.timingFunction
            panel.animator().setFrame(targetFrame, display: false)
        } completionHandler: { [weak self, weak panel] in
            Task { @MainActor in
                HistoryWindowLifecycleDiagnostics.record(
                    .closeAnimationComplete,
                    itemCount: self?.store.items.count,
                    wasVisible: true,
                    shouldAnimate: true,
                    hasPendingFocus: false
                )
                self?.inputState.notifyWindowWillHide()
                self?.keyboardEventTap.suspend()
                self?.removeOutsideClickMonitor()
                self?.closePreview()
                self?.lockHistoryContentSize(for: panel, size: targetFrame.size)
                panel?.setFrame(targetFrame, display: false)
                panel?.orderOut(nil)
                panel?.alphaValue = 1
                panel?.hasShadow = false
                self?.setHistoryContentRasterization(false, for: panel)
                self?.setOCRInteractiveThrottleActive(false)
                self?.presentationPhase = .hidden
                HistoryWindowLifecycleDiagnostics.record(
                    .closeCleanupComplete,
                    itemCount: self?.store.items.count,
                    wasVisible: true,
                    shouldAnimate: true,
                    hasPendingFocus: false
                )
            }
        }
    }

    func hideImmediatelyForAutoPaste() {
        presentationRecoveryTask?.cancel()
        presentationRecoveryTask = nil
        contentLayerAnimationGeneration &+= 1
        inputState.setOpenAnimationActive(false)
        inputState.notifyWindowWillHide()
        keyboardEventTap.suspend()
        removeOutsideClickMonitor()
        closePreview()
        panel?.orderOut(nil)
        panel?.hasShadow = false
        previousFrontmostApplication?.activate()
        if let panel {
            resetHistoryContentLayerAnimationState(for: panel)
        }
        setHistoryContentRasterization(false, for: panel)
        setOCRInteractiveThrottleActive(false)
        presentationPhase = .hidden
    }

    private func finishShowingWindow(shouldAnimate: Bool) {
        guard !isShutDown else {
            return
        }

        renderState.mark("finish-showing-start")
        inputState.setOpenAnimationActive(false)
        renderState.mark("finish-showing-animation-state-cleared")
        if HistoryWindowLifecycleScheduler.shouldStartKeyboardEventTapWhenFinishingShow(
            shouldAnimate: shouldAnimate
        ) {
            keyboardEventTap.start()
            renderState.mark("finish-showing-keyboard-tap-started")
        }
        installOutsideClickMonitor()
        renderState.mark("finish-showing-outside-monitor-installed")
    }

    private func applyOpenPresentationState(
        latestFocusRequest: ClipboardItemFocusRequest?,
        hadPendingExplicitOffset: Bool,
        wasVisible: Bool,
        shouldAnimate: Bool
    ) {
        guard !isShutDown else {
            return
        }

        renderState.mark("presentation-state-start")
        inputState.setWindowVisible(true)
        renderState.mark("presentation-window-visible")
        inputState.setWindowPresented(true)
        renderState.mark("presentation-window-presented")
        renderState.mark("open-presented")
        HistoryWindowLifecycleDiagnostics.record(
            .openPresented,
            itemCount: store.items.count,
            wasVisible: wasVisible,
            shouldAnimate: shouldAnimate,
            hasPendingFocus: latestFocusRequest != nil
        )
        setOCRInteractiveThrottleActive(true)
        schedulePresentationRecovery(
            latestFocusRequest: latestFocusRequest,
            hadPendingExplicitOffset: hadPendingExplicitOffset,
            shouldAnimate: shouldAnimate
        )
    }

    private func schedulePresentationRecovery(
        latestFocusRequest: ClipboardItemFocusRequest?,
        hadPendingExplicitOffset: Bool,
        shouldAnimate: Bool
    ) {
        guard !isShutDown else {
            return
        }

        let delayNanoseconds = HistoryWindowLifecycleScheduler.presentationRecoveryDelayNanoseconds(
            shouldAnimate: shouldAnimate
        )

        guard delayNanoseconds > 0 else {
            applyPresentationRecovery(
                latestFocusRequest: latestFocusRequest,
                hadPendingExplicitOffset: hadPendingExplicitOffset,
                shouldAnimate: shouldAnimate
            )
            return
        }

        presentationRecoveryTask?.cancel()
        presentationRecoveryTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: delayNanoseconds)
            guard !Task.isCancelled,
                  !isShutDown,
                  inputState.isWindowVisibleSnapshot,
                  inputState.isWindowPresentedSnapshot else {
                return
            }

            applyPresentationRecovery(
                latestFocusRequest: latestFocusRequest,
                hadPendingExplicitOffset: hadPendingExplicitOffset,
                shouldAnimate: shouldAnimate
            )
            presentationRecoveryTask = nil
        }
    }

    private func applyPresentationRecovery(
        latestFocusRequest: ClipboardItemFocusRequest?,
        hadPendingExplicitOffset: Bool,
        shouldAnimate: Bool
    ) {
        guard !isShutDown else {
            return
        }

        renderState.mark("presentation-recovery-start")
        // presentationPlan 已在 show() 中通过 requestPresentation 交接；
        // 此处不再无条件重放旧 latestFocusRequest，避免动画期新复制或手动切换/搜索被抢回旧卡。
        renderState.mark("presentation-scroll-restored")
        if latestFocusRequest == nil,
           !hadPendingExplicitOffset {
            inputState.requestDefaultFocus(resetToFirst: shouldAnimate)
        }
        renderState.mark("presentation-recovery-complete")
        if HistoryWindowLifecycleScheduler.shouldStartKeyboardEventTapDuringPresentationRecovery(
            shouldAnimate: shouldAnimate
        ) {
            keyboardEventTap.start()
            renderState.mark("presentation-recovery-keyboard-tap-started")
        }
    }

    private func makePanel() -> HistoryPanel {
        if let panelFactory {
            let panel = panelFactory()
            AppearanceWindowApplicator.apply(appearanceSettings.windowAppearance, to: panel)
            keyboardEventTap.setKeyWindow(panel)
            panel.delegate = self
            return panel
        }

        let contentView = HistoryWindowView(
            store: store,
            previewState: previewState,
            renderState: renderState,
            inputState: inputState,
            recordingController: recordingController,
            accessibilityPermissionState: accessibilityPermissionState,
            appMenuController: appMenuController,
            pasteExecutor: pasteExecutor,
            onClose: { [weak self] in
                self?.close()
            },
            onPreview: { [weak self] item, cardFrame in
                self?.showPreview(item, cardFrame: cardFrame)
            },
            onMovePreview: { [weak self] cardFrame in
                self?.movePreview(cardFrame: cardFrame)
            },
            onClosePreview: { [weak self] in
                self?.closePreview()
            },
            onCreateText: { [weak self] defaultGroupID in
                self?.createTextFromHistoryWindow(defaultGroupID: defaultGroupID)
            }
        )

        let panel = HistoryPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        AppearanceWindowApplicator.apply(appearanceSettings.windowAppearance, to: panel)

        keyboardEventTap.setKeyWindow(panel)
        panel.delegate = self
        panel.onEscape = { [weak self] in
            self?.inputState.dispatch(.close)
        }
        panel.onSpace = { [weak self] in
            guard let self,
                  keyboardRouter.shouldTogglePreviewFromPanelSpace(
                    isHistoryTextInputActive: self.inputState.isHistoryTextInputActiveSnapshot,
                    isPreviewActive: self.inputState.isPreviewActiveSnapshot
                  ) else {
                return false
            }

            self.inputState.dispatch(.togglePreview)
            return true
        }
        panel.onDelete = { [weak self] in
            self?.inputState.dispatch(.delete)
        }
        panel.onSearchText = { [weak self] text in
            self?.inputState.dispatch(.appendSearchText(text))
        }
        panel.onBeginComposedSearchInput = { [weak self] pendingEvent in
            self?.inputState.dispatch(.beginComposedSearchInput(pendingEvent))
        }
        panel.onTextFirstResponderChanged = { [weak self] isActive in
            self?.inputState.setAppTextFirstResponderActive(isActive)
        }
        panel.level = .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovable = false
        panel.animationBehavior = .none
        panel.hasShadow = false
        previewWindowController.onKeyStateChange = { [weak self] isKey in
            self?.inputState.setPreviewKeyWindowActive(isKey)
        }

        let hostingView = HistoryWindowHostingView(rootView: contentView)
        hostingView.autoresizingMask = [.width, .height]
        hostingView.focusRingType = .none
        hostingView.wantsLayer = true
        hostingView.layer?.borderWidth = 0
        hostingView.layer?.shadowOpacity = 0
        hostingView.layer?.masksToBounds = false
        self.hostingView = hostingView
        panel.contentView = hostingView
        applyPanelMaterialState(to: panel)
        return panel
    }

    private func frameForPanel() -> NSRect {
        let screen = NSScreen.clipeaseScreenContainingMouse ?? NSScreen.main
        let frame = screen?.frame ?? NSScreen.main?.frame ?? .zero
        return NSRect(
            x: frame.minX,
            y: frame.minY,
            width: frame.width,
            height: panelHeight
        )
    }

    private func hiddenFrame(for frame: NSRect) -> NSRect {
        frame.offsetBy(dx: 0, dy: -panelAnimationDistance)
    }

    private func applyHiddenFrameIfNeeded(to panel: NSPanel, targetFrame: NSRect) {
        let hiddenFrame = hiddenFrame(for: targetFrame)
        lockHistoryContentSize(for: panel, size: hiddenFrame.size)
        guard HistoryWindowLifecycleScheduler.shouldApplyHiddenFrame(
            currentFrame: panel.frame,
            targetFrame: hiddenFrame
        ) else {
            renderState.mark("panel-frame-reused")
            return
        }

        renderState.mark("panel-frame-applying")
        panel.setFrame(hiddenFrame, display: false)
        renderState.mark("panel-frame-applied")
    }

    private func applyTargetFrameIfNeeded(to panel: NSPanel, targetFrame: NSRect) {
        lockHistoryContentSize(for: panel, size: targetFrame.size)
        let beforeFrame = panel.frame
        let beforeFrameMetadata = targetFrameDiagnosticsMetadata(
            currentFrame: beforeFrame,
            targetFrame: targetFrame
        )
        guard HistoryWindowLifecycleScheduler.shouldApplyTargetFrame(
            currentFrame: beforeFrame,
            targetFrame: targetFrame
        ) else {
            renderState.mark("panel-target-frame-reused", metadata: beforeFrameMetadata)
            return
        }

        renderState.mark("panel-target-frame-applying", metadata: beforeFrameMetadata)
        panel.setFrame(targetFrame, display: false)
        renderState.mark(
            "panel-target-frame-applied",
            metadata: targetFrameDiagnosticsMetadata(
                currentFrame: panel.frame,
                targetFrame: targetFrame
            )
        )
    }

    private func targetFrameDiagnosticsMetadata(
        currentFrame: NSRect,
        targetFrame: NSRect
    ) -> [String: String] {
        [
            "currentX": diagnosticFrameValue(currentFrame.minX),
            "currentY": diagnosticFrameValue(currentFrame.minY),
            "currentWidth": diagnosticFrameValue(currentFrame.width),
            "currentHeight": diagnosticFrameValue(currentFrame.height),
            "targetX": diagnosticFrameValue(targetFrame.minX),
            "targetY": diagnosticFrameValue(targetFrame.minY),
            "targetWidth": diagnosticFrameValue(targetFrame.width),
            "targetHeight": diagnosticFrameValue(targetFrame.height),
            "deltaX": diagnosticFrameValue(targetFrame.minX - currentFrame.minX),
            "deltaY": diagnosticFrameValue(targetFrame.minY - currentFrame.minY),
            "deltaWidth": diagnosticFrameValue(targetFrame.width - currentFrame.width),
            "deltaHeight": diagnosticFrameValue(targetFrame.height - currentFrame.height)
        ]
    }

    private func diagnosticFrameValue(_ value: CGFloat) -> String {
        String(format: "%.1f", Double(value))
    }

    private func lockHistoryContentSize(for panel: NSPanel?, size: NSSize) {
        HistoryWindowPanelSizeLock.apply(to: panel, frameSize: size)
        hostingView?.lockContentSize(size)
    }

    private func prepareHistoryContentLayerForAnimatedOrdering(
        _ panel: NSPanel,
        initialTranslationY: CGFloat = 0,
        initialOpacity: Float = 1
    ) {
        let shouldApplyTransformPreparation = HistoryWindowLifecycleScheduler
            .shouldApplyContentLayerTransformPreparation(initialTranslationY: initialTranslationY)
        if shouldApplyTransformPreparation || initialOpacity < 0.999 {
            panel.isOpaque = false
            panel.backgroundColor = .clear
            setHistoryContentLayerTranslation(initialTranslationY, for: panel)
            if let layer = panel.contentView?.layer {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                layer.opacity = initialOpacity
                layer.masksToBounds = shouldApplyTransformPreparation
                CATransaction.commit()
            }
        }
        setHistoryContentRasterization(
            HistoryWindowLifecycleScheduler.shouldRasterizeContentDuringWindowAnimation(
                shouldAnimate: true
            ),
            for: panel
        )
        if HistoryWindowLifecycleScheduler.shouldSynchronouslyFlushContentLayerBeforeOrdering(
            usesContentLayerAnimation: shouldApplyTransformPreparation
        ) {
            panel.contentView?.needsLayout = true
            panel.contentView?.layoutSubtreeIfNeeded()
            panel.contentView?.displayIfNeeded()
        }
        renderState.mark("content-layer-prepared-before-order")
    }

    private func animateHistoryContentLayerOpen(
        _ panel: NSPanel,
        fromTranslationY startTranslationY: CGFloat,
        fromOpacity startOpacity: Float,
        fromContentOffsetY interruptedContentY: CGFloat?,
        spec: HistoryMotionSpec,
        generation: UInt64,
        completion: @MainActor @escaping () -> Void
    ) {
        guard let layer = panel.contentView?.layer else {
            completion()
            return
        }

        let handleCompletion: @MainActor () -> Void = { [weak self, weak panel] in
            guard let self,
                  let panel,
                  self.contentLayerAnimationGeneration == generation else {
                return
            }
            panel.contentView?.layer?.removeAnimation(forKey: "history.open.contentTranslation")
            panel.contentView?.layer?.removeAnimation(forKey: "history.open.opacity")
            self.hostingView?.layer?.removeAnimation(forKey: "history.open.innerSpring")
            completion()
        }

        if !spec.panelUsesSlideTranslation {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.removeAnimation(forKey: "history.open.contentTranslation")
            layer.removeAnimation(forKey: "history.close.contentTranslation")
            layer.transform = CATransform3DIdentity
            CATransaction.commit()
            HistoryMotionLayerAnimator.animateOpacity(
                on: layer,
                from: startOpacity,
                to: 1,
                duration: spec.panelOpenBackdropDuration,
                curve: spec.panelOpenBackdropCurve,
                key: "history.open.opacity",
                completion: handleCompletion
            )
            return
        }

        // 外层底座零超调滑入，保证底边严丝合缝贴合屏幕底部不露黑缝。
        HistoryMotionLayerAnimator.animateTranslationY(
            on: layer,
            from: startTranslationY,
            to: 0,
            duration: spec.panelOpenBackdropDuration,
            curve: spec.panelOpenBackdropCurve,
            key: "history.open.contentTranslation",
            completion: handleCompletion
        )
        HistoryMotionLayerAnimator.animateOpacity(
            on: layer,
            from: startOpacity,
            to: 1,
            duration: spec.panelOpenOpacityDuration,
            curve: spec.panelOpenBackdropCurve,
            key: "history.open.opacity"
        )

        // 灵动弹性档且存在独立内层内容视图（macOS 26 原生玻璃底座）时，叠加轻量内容落位弹性。
        if let contentSpring = spec.panelOpenContentSpring,
           let hostingLayer = hostingView?.layer,
           hostingLayer !== layer {
            let contentStartY = interruptedContentY ?? spec.panelOpenContentOvershootStartY
            HistoryMotionLayerAnimator.animateTranslationY(
                on: hostingLayer,
                from: contentStartY,
                to: 0,
                duration: contentSpring.duration,
                curve: spec.panelOpenBackdropCurve,
                spring: contentSpring,
                key: "history.open.innerSpring"
            )
        }
    }

    private func animateHistoryContentLayerClose(
        _ panel: NSPanel,
        fromTranslationY startTranslationY: CGFloat,
        fromOpacity startOpacity: Float,
        spec: HistoryMotionSpec,
        generation: UInt64,
        completion: @MainActor @escaping () -> Void
    ) {
        guard let layer = panel.contentView?.layer else {
            completion()
            return
        }

        if let hostingLayer = hostingView?.layer, hostingLayer !== layer {
            HistoryMotionLayerAnimator.resetLayer(hostingLayer)
        }

        let handleCompletion: @MainActor () -> Void = { [weak self, weak panel] in
            guard let self,
                  let panel,
                  self.contentLayerAnimationGeneration == generation else {
                return
            }
            panel.contentView?.layer?.removeAnimation(forKey: "history.close.contentTranslation")
            panel.contentView?.layer?.removeAnimation(forKey: "history.close.opacity")
            completion()
        }

        if !spec.panelUsesSlideTranslation {
            HistoryMotionLayerAnimator.animateOpacity(
                on: layer,
                from: startOpacity,
                to: 0,
                duration: spec.panelCloseDuration,
                curve: spec.panelCloseCurve,
                key: "history.close.opacity",
                completion: handleCompletion
            )
            return
        }

        HistoryMotionLayerAnimator.animateTranslationY(
            on: layer,
            from: startTranslationY,
            to: -panelAnimationDistance,
            duration: spec.panelCloseDuration,
            curve: spec.panelCloseCurve,
            key: "history.close.contentTranslation",
            completion: handleCompletion
        )
        HistoryMotionLayerAnimator.animateOpacity(
            on: layer,
            from: startOpacity,
            to: 0,
            duration: spec.panelCloseDuration,
            curve: spec.panelCloseCurve,
            key: "history.close.opacity"
        )
    }

    private func resetHistoryContentLayerAnimationState(for panel: NSPanel) {
        if let layer = panel.contentView?.layer {
            HistoryMotionLayerAnimator.resetLayer(layer)
            layer.masksToBounds = false
        }
        if let hostingLayer = hostingView?.layer,
           hostingLayer !== panel.contentView?.layer {
            HistoryMotionLayerAnimator.resetLayer(hostingLayer)
        }
        applyPanelMaterialState(to: panel)
        setHistoryContentRasterization(false, for: panel)
    }

    private func installAccessibilityDisplayOptionsObserver() {
        accessibilityDisplayOptionsObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshPanelMaterialState()
            }
        }
    }

    private func removeAccessibilityDisplayOptionsObserver() {
        guard let accessibilityDisplayOptionsObserver else {
            return
        }

        NSWorkspace.shared.notificationCenter.removeObserver(accessibilityDisplayOptionsObserver)
        self.accessibilityDisplayOptionsObserver = nil
    }

    private func refreshPanelMaterialState() {
        guard let panel else {
            return
        }

        applyPanelMaterialState(to: panel)
    }

    private func applyPanelMaterialState(to panel: NSPanel) {
        let isDarkMode = panel.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let environment = HistoryGlassEnvironment(
            supportsNativeGlass: HistoryGlassRuntime.supportsNativeGlass,
            reduceTransparency: NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency,
            reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
            increaseContrast: NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast,
            isDarkMode: isDarkMode,
            isWindowActive: panel.isKeyWindow,
            prefersLiquidGlass: appearanceSettings.usesLiquidGlass,
            prefersGlassMotion: appearanceSettings.glassMotionEnabled,
            materialTheme: appearanceSettings.materialTheme,
            windowEffectOpacity: appearanceSettings.windowEffectOpacity,
            cardEffectOpacity: appearanceSettings.cardEffectOpacity,
            cardHeaderColorIntensity: appearanceSettings.cardHeaderColorIntensity,
            groupColorIntensity: appearanceSettings.groupColorIntensity,
            toolbarTextContrast: appearanceSettings.toolbarTextContrast,
            cardTypography: appearanceSettings.typography(for: .card)
        )
        let plan = HistoryGlassPolicy.resolve(role: .panel, environment: environment)
        let backingState = HistoryGlassPanelBackingPolicy.resolve(plan: plan)
        let backgroundColor: NSColor = backingState.isOpaque ? .windowBackgroundColor : .clear

        installPanelBackdropHostIfNeeded(for: panel, plan: plan)

        panel.isOpaque = backingState.isOpaque
        panel.backgroundColor = backgroundColor
        panel.contentView?.wantsLayer = true
        panel.contentView?.layer?.backgroundColor = backgroundColor.cgColor
        hostingView?.wantsLayer = true
        hostingView?.layer?.backgroundColor = backgroundColor.cgColor
    }

    private func installPanelBackdropHostIfNeeded(for panel: NSPanel, plan: HistoryGlassRenderPlan) {
        guard let hostingView else {
            return
        }

#if compiler(>=6.2)
        if #available(macOS 26.0, *), plan.path == .native {
            let glassView: NSGlassEffectView
            if let existing = panel.contentView as? NSGlassEffectView {
                glassView = existing
            } else {
                glassView = NSGlassEffectView(frame: panel.contentView?.bounds ?? .zero)
                glassView.autoresizingMask = [.width, .height]
                glassView.wantsLayer = true
                glassView.layer?.masksToBounds = false
                glassView.contentView = hostingView
                hostingView.frame = glassView.bounds
                panel.contentView = glassView
            }
            glassView.style = .regular
            glassView.cornerRadius = 0
            glassView.tintColor = nil
            return
        }
#endif
        if panel.contentView !== hostingView {
            hostingView.removeFromSuperview()
            hostingView.frame = panel.contentView?.bounds ?? .zero
            panel.contentView = hostingView
        }
    }

    private func applyAppearancePreference() {
        AppearanceWindowApplicator.apply(appearanceSettings.windowAppearance, to: panel)
        previewWindowController.applyAppearance(appearanceSettings.windowAppearance)
        if let panel {
            applyPanelMaterialState(to: panel)
        }
    }

    private func setHistoryContentLayerTranslation(_ translationY: CGFloat, for panel: NSPanel?) {
        guard let layer = panel?.contentView?.layer else {
            return
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.transform = CATransform3DMakeTranslation(0, translationY, 0)
        CATransaction.commit()
    }

    private func setHistoryContentRasterization(_ isEnabled: Bool, for panel: NSPanel?) {
        guard let contentView = panel?.contentView else {
            return
        }

        contentView.wantsLayer = true
        guard let layer = contentView.layer else {
            return
        }

        let targetScale = max(panel?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 1, 1)
        guard HistoryWindowLifecycleScheduler.shouldUpdateContentRasterization(
            currentIsRasterized: layer.shouldRasterize,
            targetIsRasterized: isEnabled,
            currentScale: layer.rasterizationScale,
            targetScale: targetScale
        ) else {
            return
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.shouldRasterize = isEnabled
        layer.rasterizationScale = targetScale
        CATransaction.commit()
        renderState.mark(isEnabled ? "content-rasterization-enabled" : "content-rasterization-disabled")
    }

    func pasteTargetApplication() -> NSRunningApplication? {
        previousFrontmostApplication
    }

    var isPreviewInteractionActive: Bool {
        previewWindowController.isRecordingSuppressionActive
    }

    private func captureFrontmostApplicationIfNeeded() {
        guard let frontmostApplication = NSWorkspace.shared.frontmostApplication,
              frontmostApplication.bundleIdentifier != Bundle.main.bundleIdentifier else {
            return
        }

        previousFrontmostApplication = frontmostApplication
    }

    private func installOutsideClickMonitor() {
        guard !isShutDown else {
            return
        }

        removeOutsideClickMonitor()
        outsideClickMonitor = eventMonitorBackend.addGlobalMonitor(matching: [.leftMouseDown, .rightMouseDown, .leftMouseUp, .rightMouseUp]) { [weak self] event in
            Task { @MainActor in
                self?.closeIfClickIsOutsideHistory(event)
            }
        }
        localOutsideClickMonitor = eventMonitorBackend.addLocalMonitor(matching: [.leftMouseDown, .rightMouseDown, .leftMouseUp, .rightMouseUp]) { [weak self] event in
            self?.closeIfClickIsOutsideHistory(event)
            return event
        }
    }

    private func removeOutsideClickMonitor() {
        if let outsideClickMonitor {
            eventMonitorBackend.removeMonitor(outsideClickMonitor)
            self.outsideClickMonitor = nil
        }
        if let localOutsideClickMonitor {
            eventMonitorBackend.removeMonitor(localOutsideClickMonitor)
            self.localOutsideClickMonitor = nil
        }
    }

    private func closeIfClickIsOutsideHistory(_ event: NSEvent) {
        guard let panel, panel.isVisible else {
            return
        }
        guard !inputState.isWindowPinnedOpenSnapshot else {
            return
        }
        guard !inputState.isPreviewContentActive else {
            return
        }

        if event.window === panel {
            return
        }

        if let eventWindow = event.window,
           NSApp.windows.contains(eventWindow) {
            return
        }

        let screenPoint = NSEvent.mouseLocation
        if panel.frame.contains(screenPoint) || previewWindowController.contains(screenPoint: screenPoint) {
            return
        }

        close()
    }

    private func showPreview(_ item: ClipboardItem, cardFrame: CGRect) {
        guard let panel else {
            inputState.setPreviewActive(false)
            previewState.close()
            return
        }

        let anchorScreenPoint = CGPoint(
            x: panel.frame.minX + cardFrame.midX,
            y: panel.frame.maxY - cardFrame.minY
        )
        let screenFrame = panel.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? panel.frame
        let didShowPreview = previewWindowController.show(
            item: item,
            parentWindow: panel,
            anchorScreenPoint: anchorScreenPoint,
            screenFrame: screenFrame,
            onCopy: { [weak self, pasteExecutor] in
                guard let self else {
                    return
                }
                switch pasteExecutor.copyToPasteboard(item) {
                case .copied:
                    ClipEaseSoundPlayer.shared.playCopyFeedback()
                    self.showStatus(self.copyStatus(for: item))
                case .copiedFallbackText:
                    ClipEaseSoundPlayer.shared.playCopyFeedback()
                    self.showStatus(self.copyFallbackTextStatus(for: item))
                case .failed(let reason):
                    self.showStatus(reason)
                }
            },
            onOpen: { [weak self] in
                self?.openPreviewItem(item)
            },
            onReveal: { [weak self] in
                self?.revealPreviewItem(item)
            },
            onCopyURL: { [weak self] in
                self?.copyPlainPreviewText(item.text)
            },
            onCopyMarkdown: { [weak self] in
                self?.copyPlainPreviewText(self?.markdownLink(for: item))
            },
            onCopyPath: { [weak self] in
                self?.copyPreviewPath(for: item)
            },
            onCopyRGB: { [weak self] in
                self?.copyPlainPreviewText(self?.rgbString(from: item.text))
            },
            onClose: { [weak self] in
                self?.closePreview()
            },
            onDetach: { [weak self] in
                guard let self else {
                    return
                }
                self.inputState.setPreviewActive(false)
                self.previewState.close()
                self.close()
            },
            ocrOutcome: store.ocrExecutionOutcome(for: item.id),
            onRetryOCR: { [weak self] in
                self?.store.retryOCR(for: item.id)
            }
        )
        guard didShowPreview else {
            inputState.setPreviewActive(false)
            previewState.close()
            return
        }

        guard previewWindowController.isAttachedVisible else {
            inputState.setPreviewActive(false)
            previewState.close()
            return
        }

        previewState.open(item.id)
        inputState.setPreviewActive(true)
        previewWindowController.installOutsideClickMonitor { [weak self] in
            self?.closePreview()
        }
        previewWindowController.installEscapeKeyMonitor { [weak self] in
            self?.closePreview()
        }
    }

    private func movePreview(cardFrame: CGRect) {
        guard let panel else {
            return
        }

        let anchorScreenPoint = CGPoint(
            x: panel.frame.minX + cardFrame.midX,
            y: panel.frame.maxY - cardFrame.minY
        )
        let screenFrame = panel.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? panel.frame
        previewWindowController.move(anchorScreenPoint: anchorScreenPoint, screenFrame: screenFrame)
    }

    func openPreviewItem(
        _ item: ClipboardItem,
        openURL: (URL) -> Bool = { NSWorkspace.shared.open($0) }
    ) {
        switch item.type {
        case .link:
            if let url = URLParser.safeExternalHTTPURL(from: item.url) {
                _ = openURL(url)
            } else {
                showStatus(L("无法打开链接"))
            }
        case .image:
            if let url = imageURL(for: item) {
                _ = openURL(url)
            }
        case .file:
            guard let firstURL = existingPreviewFileURLs(for: item).first else {
                showStatus(L("未找到文件"))
                return
            }
            _ = openURL(firstURL)
        case .text, .color:
            break
        }
    }

    private func revealPreviewItem(_ item: ClipboardItem) {
        switch item.type {
        case .image:
            guard let url = imageURL(for: item) else {
                return
            }

            NSWorkspace.shared.activateFileViewerSelecting([url])
        case .file:
            let urls = existingPreviewFileURLs(for: item)
            guard !urls.isEmpty else {
                showStatus(L("未找到文件"))
                return
            }

            NSWorkspace.shared.activateFileViewerSelecting(urls)
        case .text, .link, .color:
            break
        }
    }

    private func copyPlainPreviewText(_ text: String?) {
        guard let text,
              !text.isEmpty else {
            return
        }

        ClipboardWriteCoordinator.generalTextWriter(registerSelfWrite: store.registerSelfWrite)
            .writeText(text)
        ClipEaseSoundPlayer.shared.playCopyFeedback()
    }

    private func copyPreviewPath(for item: ClipboardItem) {
        switch item.type {
        case .image:
            copyPlainPreviewText(imagePath(for: item))
        case .file:
            copyPreviewFilePaths(for: item)
        case .text, .link, .color:
            break
        }
    }

    private func copyPreviewFilePaths(for item: ClipboardItem) {
        guard item.type == .file else {
            showStatus(L("未找到文件"))
            return
        }

        let paths = item.fileReferences
            .map(\.path)
            .filter { !$0.isEmpty }

        guard !paths.isEmpty else {
            showStatus(L("未找到文件"))
            return
        }

        let pathsText = paths.joined(separator: "\n")
        ClipboardWriteCoordinator.generalTextWriter(registerSelfWrite: store.registerSelfWrite)
            .writeText(pathsText)
        ClipEaseSoundPlayer.shared.playCopyFeedback()
        showStatus(paths.count > 1 ? L("已复制 \(paths.count) 个文件路径") : L("已复制文件路径"))
    }

    private func markdownLink(for item: ClipboardItem) -> String? {
        guard item.type == .link else {
            return nil
        }

        let title = (item.linkTitle?.isEmpty == false ? item.linkTitle : nil)
            ?? item.url?.host(percentEncoded: false)
            ?? item.text
        return "[\(title)](\(item.text))"
    }

    private func imagePath(for item: ClipboardItem) -> String? {
        imageURL(for: item)?.path
    }

    private func imageURL(for item: ClipboardItem) -> URL? {
        guard item.type == .image,
              let fileName = item.imageFileName else {
            return nil
        }

        return try? ClipEaseStoragePaths.imageFileURL(fileName: fileName)
    }

    private func existingPreviewFileURLs(for item: ClipboardItem) -> [URL] {
        guard item.type == .file else {
            return []
        }

        return item.fileReferences.compactMap { reference in
            guard !reference.path.isEmpty else {
                return nil
            }

            let url = URL(fileURLWithPath: reference.path).standardizedFileURL
            guard FileManager.default.fileExists(atPath: url.path) else {
                return nil
            }

            return url
        }
    }

    private func showStatus(_ text: String) {
        if let frame = lastKnownPanelFrame {
            GlobalStatusToastController.shared.updateHistoryWindowFrame(frame, screen: panel?.screen ?? NSScreen.clipeaseScreenContainingMouse ?? NSScreen.main)
        }
        appMenuController.setStatusToastAnchorWindow(panel)
        GlobalStatusToastController.shared.show(text, relativeTo: panel)
    }

    private func copyStatus(for item: ClipboardItem) -> String {
        switch item.type {
        case .text:
            item.richTextFileName == nil ? L("已复制文本") : L("已复制富文本")
        case .link:
            L("已复制链接")
        case .image:
            L("已复制图片")
        case .color:
            L("已复制颜色")
        case .file:
            L("已复制文件引用")
        }
    }

    private func copyFallbackTextStatus(for item: ClipboardItem) -> String {
        switch item.type {
        case .file:
            L("文件不可用，已复制文件路径")
        default:
            copyStatus(for: item)
        }
    }

    private func rgbString(from hex: String) -> String? {
        guard let components = ClipEaseColorComponents(hex: hex) else {
            return nil
        }

        let red = Int(round(components.red * 255))
        let green = Int(round(components.green * 255))
        let blue = Int(round(components.blue * 255))
        return "rgb(\(red), \(green), \(blue))"
    }

    private func closePreview() {
        inputState.setPreviewActive(false)
        previewState.close()
        previewWindowController.close()
    }

    private func showAndFocusCreatedItem(_ item: ClipboardItem) {
        show()
        inputState.requestItemFocus(item.id, resetToAll: item.groupID == nil)
    }

    func createTextFromHistoryWindow(defaultGroupID: ClipboardGroup.ID?) {
        close()
        appMenuController.createTextItem(defaultGroupID: defaultGroupID) { [weak self] item in
            self?.showAndFocusCreatedItem(item)
        }
    }

    func windowDidResignKey(_ notification: Notification) {
        if previewWindowController.isAttachedVisible {
            return
        }

        closePreview()
    }
}
