import AppKit
import Foundation
import SwiftUI
import Testing
@testable import ClipEase

// MARK: - 1. HistoryMotionSpec 三档参数与 Reduce Motion 降级测试

@Test func motionSpecResolvesThreeStylesAndEnforcesShorterExits() {
    let spring = HistoryMotionSpec.resolve(style: .springGlass, reduceMotion: false)
    let crisp = HistoryMotionSpec.resolve(style: .crispNative, reduceMotion: false)
    let minimal = HistoryMotionSpec.resolve(style: .minimalFade, reduceMotion: false)

    #expect(spring.effectiveStyle == .springGlass)
    #expect(crisp.effectiveStyle == .crispNative)
    #expect(minimal.effectiveStyle == .minimalFade)

    // 退场严格短于进场
    #expect(spring.panelCloseDuration < spring.panelOpenBackdropDuration)
    #expect(spring.previewCloseDuration < spring.previewOpenDuration)
    #expect(spring.searchCollapseDuration < spring.searchExpandDuration)
    #expect(spring.toastExitDuration < spring.toastEnterDuration)
    #expect(spring.suggestionHideDuration < spring.suggestionShowDuration)

    #expect(crisp.panelCloseDuration < crisp.panelOpenBackdropDuration)
    #expect(crisp.previewCloseDuration < crisp.previewOpenDuration)
    #expect(crisp.searchCollapseDuration < crisp.searchExpandDuration)
    #expect(crisp.toastExitDuration < crisp.toastEnterDuration)

    // 方案 2 具备物理弹性与护底内容过冲，方案 1 零回弹
    #expect(spring.panelOpenContentSpring != nil)
    #expect(crisp.panelOpenContentSpring == nil)
    #expect(spring.previewOpenSpring != nil)
    #expect(crisp.previewOpenSpring == nil)
    #expect(spring.cardEntranceSheenDuration == 0.75)
    #expect(crisp.cardEntranceSheenDuration == 0.55)
    #expect(minimal.cardEntranceSheenDuration == 0)
}

@Test func motionSpecForcesMinimalFadeUnderSystemReduceMotion() {
    for style in AppearanceMotionStyle.allCases {
        let spec = HistoryMotionSpec.resolve(style: style, reduceMotion: true)
        #expect(spec.effectiveStyle == .minimalFade)
        #expect(spec.isReducedMotion)
        #expect(!spec.allowsSpatialMotion)
        #expect(!spec.panelUsesSlideTranslation)
        #expect(spec.panelOpenContentSpring == nil)
        #expect(spec.previewOpenInitialScale == 1)
        #expect(spec.previewOpenInitialOffsetY == 0)
        #expect(spec.previewRepositionDuration == 0)
        #expect(spec.cardDeleteScale == 1)
        #expect(spec.cardDeleteLiftY == 0)
        #expect(spec.cardPressScale == 1)
        #expect(spec.buttonPressScale == 1)
        #expect(spec.wheelScrollDuration == 0)
        #expect(spec.programmaticScrollDuration == 0)
    }
}

// MARK: - 2. AppearanceMotionStyle 配置持久化与旧 key 迁移

@MainActor
@Test func appearanceMotionStyleMigratesLegacyGlassMotionSettingAndPersists() throws {
    let suiteName = "ClipEaseTests.AppearanceMotionStyle.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    // 新安装默认灵动弹性
    let fresh = AppearanceSettings(userDefaults: defaults)
    #expect(fresh.motionStyle == .springGlass)
    #expect(fresh.glassMotionEnabled)

    // 切换为克制高效并验证持久化
    fresh.motionStyle = .crispNative
    let reloaded = AppearanceSettings(userDefaults: defaults)
    #expect(reloaded.motionStyle == .crispNative)
    #expect(reloaded.glassMotionEnabled)

    // 恢复默认还原为灵动弹性
    reloaded.resetToDefaults()
    #expect(reloaded.motionStyle == .springGlass)

    // 模拟旧版本关闭了「动态玻璃效果」的迁移
    defaults.removeObject(forKey: "appearance.motionStyle")
    defaults.set(false, forKey: "appearance.glassMotionEnabled")
    let migrated = AppearanceSettings(userDefaults: defaults)
    #expect(migrated.motionStyle == .minimalFade)
    #expect(!migrated.glassMotionEnabled)
}

// MARK: - 3. 主窗口反向打断与开窗动画期即刻按键响应

@Test func keyboardEventTapAcceptsInputDuringOpenAnimation() {
    #expect(HistoryKeyboardEventTap.shouldHandleEvent(isWindowPresented: false, isOpenAnimationActive: true))
    #expect(HistoryKeyboardEventTap.shouldHandleEvent(isWindowPresented: true, isOpenAnimationActive: false))
    #expect(!HistoryKeyboardEventTap.shouldHandleEvent(isWindowPresented: false, isOpenAnimationActive: false))
}

@MainActor
@Test func layerAnimatorResetClearsActiveAnimationsAndTransform() {
    let layer = CALayer()
    layer.frame = CGRect(x: 0, y: 0, width: 200, height: 100)
    HistoryMotionLayerAnimator.setAnchorPoint(CGPoint(x: 0.25, y: 0), on: layer)
    HistoryMotionLayerAnimator.animateTransformAndOpacity(
        on: layer,
        fromTransform: HistoryMotionLayerAnimator.makeTransform(scale: 0.86, translateY: -10),
        toTransform: CATransform3DIdentity,
        fromOpacity: 0,
        toOpacity: 1,
        duration: 0.28,
        curve: .easeOutExpo,
        keyPrefix: "test.bloom"
    )
    #expect(!(layer.animationKeys() ?? []).isEmpty)

    HistoryMotionLayerAnimator.resetLayer(layer, restoreCenterAnchor: true)
    #expect((layer.animationKeys() ?? []).isEmpty)
    #expect(layer.anchorPoint == CGPoint(x: 0.5, y: 0.5))
    #expect(layer.opacity == 1)
    #expect(CATransform3DEqualToTransform(layer.transform, CATransform3DIdentity))
}

@MainActor
@Test func layerAnimatorReplacesConflictingAnimationsAcrossKeyPrefixes() {
    let layer = CALayer()
    layer.frame = CGRect(x: 0, y: 0, width: 300, height: 200)
    HistoryMotionLayerAnimator.animateTransformAndOpacity(
        on: layer,
        fromTransform: HistoryMotionLayerAnimator.makeTransform(scale: 0.86, translateY: -10),
        toTransform: CATransform3DIdentity,
        fromOpacity: 0,
        toOpacity: 1,
        duration: 0.28,
        curve: .easeOutExpo,
        keyPrefix: "preview.bloomOpen"
    )
    #expect(Set(layer.animationKeys() ?? []) == ["preview.bloomOpen.transform", "preview.bloomOpen.opacity"])

    // 预览开启尚未结束时立刻按空格关闭：必须清除旧 open 动画，避免双动画打架闪回
    HistoryMotionLayerAnimator.animateTransformAndOpacity(
        on: layer,
        fromTransform: HistoryMotionLayerAnimator.currentTransform(of: layer),
        toTransform: HistoryMotionLayerAnimator.makeTransform(scale: 0.90, translateY: -8),
        fromOpacity: HistoryMotionLayerAnimator.currentOpacity(of: layer),
        toOpacity: 0,
        duration: 0.16,
        curve: .easeInPreviewExit,
        keyPrefix: "preview.bloomClose"
    )
    #expect(Set(layer.animationKeys() ?? []) == ["preview.bloomClose.transform", "preview.bloomClose.opacity"])
    #expect(layer.opacity == 0)
}

@MainActor
@Test func attachedPreviewCloseKeepsOpacityZeroBeforeOrderOutAndIsIdempotent() async {
    let parentWindow = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 800, height: 360),
        styleMask: [.borderless],
        backing: .buffered,
        defer: false
    )
    parentWindow.orderFront(nil)
    defer { parentWindow.orderOut(nil) }

    let controller = HistoryPreviewWindowController(clipboardWriter: .generalTextWriter())
    let item = ClipboardItem(
        id: UUID(),
        type: .text,
        text: "preview flash regression",
        url: nil,
        linkSubtitle: nil,
        imageFileName: nil,
        imageWidth: nil,
        imageHeight: nil,
        imageHash: nil,
        richTextFileName: nil,
        fileReferences: [],
        createdAt: Date(),
        sourceAppName: "Notes",
        sourceBundleID: "com.apple.Notes",
        iconName: "doc.text",
        iconFileName: nil,
        headerColorHex: "#3B82F6",
        isPinned: false
    )
    let shown = controller.show(
        item: item,
        parentWindow: parentWindow,
        anchorScreenPoint: CGPoint(x: 320, y: 360),
        screenFrame: CGRect(x: 0, y: 0, width: 1440, height: 900),
        onCopy: {},
        onOpen: {},
        onReveal: {},
        onCopyURL: {},
        onCopyMarkdown: {},
        onCopyPath: {},
        onCopyRGB: {},
        onClose: {},
        onDetach: {}
    )
    #expect(shown)
    #expect(controller.isAttachedVisible)

    // 连续触发两次 close（模拟关闭期间重复事件）：不得重置动画或让预览重新显现
    controller.close()
    controller.close()
    let deadline = Date(timeIntervalSinceNow: 1.5)
    while controller.isAttachedVisible && Date() < deadline {
        try? await Task.sleep(nanoseconds: 25_000_000)
    }
    #expect(!controller.isAttachedVisible)
}

// MARK: - 4. 卡片轨道离散动画门控、复用清理与跨卡过渡抑制

@MainActor
@Test func collectionRailMutationPolicyGatesDiscreteVsBatchUpdates() {
    let ids = (0..<20).map { _ in UUID() }
    let deletedID = ids[2]
    let nextAfterDelete = ids.filter { $0 != deletedID }

    // 正常可见区单卡删除 -> 开启动画
    #expect(HistoryCardCollectionViewController.shouldAnimateSnapshotDiff(
        intent: .discreteDelete([deletedID]),
        isNewMutation: true,
        isWindowVisible: true,
        isOpenAnimationActive: false,
        previousIDs: ids,
        nextIDs: nextAfterDelete,
        visibleIndexRange: 0..<5
    ))

    // 搜索 / 分组切换 / 翻页批量刷新 -> 严禁动画
    #expect(!HistoryCardCollectionViewController.shouldAnimateSnapshotDiff(
        intent: .instantBatch,
        isNewMutation: true,
        isWindowVisible: true,
        isOpenAnimationActive: false,
        previousIDs: ids,
        nextIDs: nextAfterDelete,
        visibleIndexRange: 0..<5
    ))

    // 视口外删除 -> 不浪费动画帧
    #expect(!HistoryCardCollectionViewController.shouldAnimateSnapshotDiff(
        intent: .discreteDelete([ids[18]]),
        isNewMutation: true,
        isWindowVisible: true,
        isOpenAnimationActive: false,
        previousIDs: ids,
        nextIDs: ids.filter { $0 != ids[18] },
        visibleIndexRange: 0..<4
    ))

    // 超过 4 张批量删除 -> 退化为瞬切
    #expect(!HistoryCardCollectionViewController.shouldAnimateSnapshotDiff(
        intent: .discreteDelete(Set(ids.prefix(5))),
        isNewMutation: true,
        isWindowVisible: true,
        isOpenAnimationActive: false,
        previousIDs: ids,
        nextIDs: Array(ids.dropFirst(5)),
        visibleIndexRange: 0..<6
    ))

    // 超出 2,000 条大列表保护 -> 退化为瞬切
    let hugeIDs = (0..<2_050).map { _ in UUID() }
    #expect(!HistoryCardCollectionViewController.shouldAnimateSnapshotDiff(
        intent: .discreteDelete([hugeIDs[0]]),
        isNewMutation: true,
        isWindowVisible: true,
        isOpenAnimationActive: false,
        previousIDs: hugeIDs,
        nextIDs: Array(hugeIDs.dropFirst()),
        visibleIndexRange: 0..<5
    ))

    // 开窗动画期 -> 严禁抢帧
    #expect(!HistoryCardCollectionViewController.shouldAnimateSnapshotDiff(
        intent: .discreteInsert([UUID()]),
        isNewMutation: true,
        isWindowVisible: true,
        isOpenAnimationActive: true,
        previousIDs: ids,
        nextIDs: [UUID()] + ids,
        visibleIndexRange: 0..<5
    ))
}

@MainActor
@Test func cardCellViewModelSuppressesTransitionOnReuseAndEnablesWithinSameItem() {
    let env = HistoryGlassEnvironment(
        supportsNativeGlass: false,
        reduceTransparency: false,
        reduceMotion: false,
        increaseContrast: false,
        isDarkMode: false,
        isWindowActive: true
    )
    let plan = HistoryGlassPolicy.resolve(role: .card, environment: env)
    let visualState = HistoryCardVisualState(
        isSelected: false,
        isKeyboardFocused: false,
        isHovered: false,
        isPressed: false,
        isEnteringLatestItem: false,
        isShortcutOverlayVisible: false,
        environment: env,
        renderPlan: plan
    )
    let itemA = HistoryPreviewItem(
        id: UUID(),
        type: .text,
        kind: "文本",
        time: "现在",
        iconName: "text.alignleft",
        headerColor: .blue,
        preview: "A",
        footer: "1"
    )
    let itemB = HistoryPreviewItem(
        id: UUID(),
        type: .text,
        kind: "文本",
        time: "现在",
        iconName: "text.alignleft",
        headerColor: .blue,
        preview: "B",
        footer: "1"
    )

    let cell = HistoryCardCollectionViewItem()
    _ = cell.view
    cell.viewModel.update(
        item: itemA,
        searchQuery: "",
        shortcutNumber: 1,
        isShortcutOverlayVisible: false,
        isSelected: false,
        isCardFocused: false,
        isHovered: false,
        isPressed: false,
        isEnteringLatestItem: false,
        isShowingEntranceSheen: false,
        entranceSheenStartTime: nil,
        entranceSheenDuration: 0.75,
        visualState: visualState,
        groupIconName: nil,
        groupColorHex: nil
    )
    #expect(cell.viewModel.isReuseTransitionSuppressed)

    // 同一张卡按下 -> 允许微交互过渡
    cell.viewModel.update(
        item: itemA,
        searchQuery: "",
        shortcutNumber: 1,
        isShortcutOverlayVisible: false,
        isSelected: false,
        isCardFocused: false,
        isHovered: false,
        isPressed: true,
        isEnteringLatestItem: false,
        isShowingEntranceSheen: false,
        entranceSheenStartTime: nil,
        entranceSheenDuration: 0.75,
        visualState: visualState,
        groupIconName: nil,
        groupColorHex: nil
    )
    #expect(!cell.viewModel.isReuseTransitionSuppressed)

    // 模拟删除动画后复用清理
    cell.view.layer?.transform = CATransform3DMakeScale(0.88, 0.88, 1)
    cell.view.layer?.opacity = 0
    cell.prepareForReuse()
    #expect(cell.view.layer?.opacity == 1)
    #expect(CATransform3DEqualToTransform(cell.view.layer?.transform ?? CATransform3DIdentity, CATransform3DIdentity))

    // 绑定新卡 B -> 再次抑制跨卡过渡防止串场
    cell.viewModel.update(
        item: itemB,
        searchQuery: "",
        shortcutNumber: 2,
        isShortcutOverlayVisible: false,
        isSelected: true,
        isCardFocused: false,
        isHovered: false,
        isPressed: false,
        isEnteringLatestItem: false,
        isShowingEntranceSheen: false,
        entranceSheenStartTime: nil,
        entranceSheenDuration: 0.75,
        visualState: visualState,
        groupIconName: nil,
        groupColorHex: nil
    )
    #expect(cell.viewModel.isReuseTransitionSuppressed)
}

// MARK: - 5. 独立预览窗口关闭在淡出前保留内容

@MainActor
@Test func detachedPreviewCloseRetainsHostedContentUntilFadeCompletes() {
    let controller = HistoryPreviewWindowController(clipboardWriter: .generalTextWriter())
    let panel = NSPanel(
        contentRect: NSRect(x: 0, y: 0, width: 320, height: 220),
        styleMask: [.borderless],
        backing: .buffered,
        defer: false
    )
    let hosted = NSHostingView(rootView: Text("Preview"))
    hosted.wantsLayer = true
    panel.contentView = hosted
    let hostedID = ObjectIdentifier(hosted)

    controller.closeDetachedPreview(panel)

    // 关闭动画启动瞬间内容视图尚未被替换为占位空 NSView（修复旧版先清空再淡出的 bug）
    #expect(panel.contentView.map(ObjectIdentifier.init) == hostedID)
}

// MARK: - 6. 自动联想面板快速 show -> hide -> show 竞态保护

@MainActor
@Test func suggestionPanelHideDoesNotDismissSubsequentShow() {
    let parentWindow = NSWindow(
        contentRect: NSRect(x: 100, y: 100, width: 800, height: 360),
        styleMask: [.borderless],
        backing: .buffered,
        defer: false
    )
    parentWindow.orderFront(nil)
    defer { parentWindow.orderOut(nil) }

    let controller = SearchTokenSuggestionPanelController()
    let item = SearchTokenSuggestionItem(
        kind: .type(.image),
        title: "图片",
        category: .type,
        iconName: "photo",
        iconFileName: nil,
        score: 100
    )
    let anchor = CGRect(x: 120, y: 380, width: 320, height: 34)

    controller.update(
        isVisible: true,
        items: [item],
        highlightedIndex: 0,
        anchorScreenRect: anchor,
        parentWindow: parentWindow,
        onHover: { _ in },
        onSelect: { _ in }
    )
    #expect(controller.isPanelVisibleForTesting)

    // 发起动画隐藏后立刻重新展示，新的展示态不得被旧 hide 标记覆盖
    controller.hide(animated: true)
    #expect(!controller.isPanelVisibleForTesting)

    controller.update(
        isVisible: true,
        items: [item],
        highlightedIndex: 0,
        anchorScreenRect: anchor,
        parentWindow: parentWindow,
        onHover: { _ in },
        onSelect: { _ in }
    )
    #expect(controller.isPanelVisibleForTesting)

    controller.hide(animated: false)
    #expect(!controller.isPanelVisibleForTesting)
}

// MARK: - 7. 全局 Toast 复用 HostingView 且连续触发不黑闪

@MainActor
@Test func globalStatusToastReusesHostingViewWithoutZeroingOpacityOnConsecutiveShows() {
    let controller = GlobalStatusToastController.shared
    controller.show("已删除", relativeTo: nil)
    let firstHostID = controller.hostingViewIdentityForTesting
    #expect(firstHostID != nil)
    #expect(controller.isShowingForTesting)

    controller.show("已删除 2", relativeTo: nil)
    let secondHostID = controller.hostingViewIdentityForTesting
    #expect(secondHostID == firstHostID)
    #expect(controller.currentOpacityForTesting == 1)
}

// MARK: - 8. PersistentPopoverPresenter 防抖重定位阈值

@MainActor
@Test func persistentPopoverSkipsRedundantRepositionWithinOnePointTolerance() {
    let initial = NSRect(x: 10, y: 20, width: 80, height: 28)
    let jittered = NSRect(x: 10.5, y: 20.5, width: 80.5, height: 28)
    let moved = NSRect(x: 24, y: 20, width: 80, height: 28)

    #expect(!PersistentPopoverPresenter<EmptyView>.Coordinator.shouldReposition(
        previousBounds: initial,
        currentBounds: jittered,
        sizeChanged: false
    ))
    #expect(PersistentPopoverPresenter<EmptyView>.Coordinator.shouldReposition(
        previousBounds: initial,
        currentBounds: moved,
        sizeChanged: false
    ))
    #expect(PersistentPopoverPresenter<EmptyView>.Coordinator.shouldReposition(
        previousBounds: initial,
        currentBounds: initial,
        sizeChanged: true
    ))
}

// MARK: - 9. 圆角 App 图标绝不因临时 NSImage 指针复用串图

@Test func roundedAppIconDoesNotCrossContaminateAcrossTemporaryNSImageAllocations() throws {
    func makeSolidImage(red: UInt8, green: UInt8, blue: UInt8) throws -> NSImage {
        let colorSpace = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(CGContext(
            data: nil,
            width: 64,
            height: 64,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        let fillColor = try #require(CGColor(
            colorSpace: colorSpace,
            components: [CGFloat(red) / 255, CGFloat(green) / 255, CGFloat(blue) / 255, 1]
        ))
        context.setFillColor(fillColor)
        context.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        let cgImage = try #require(context.makeImage())
        return NSImage(cgImage: cgImage, size: NSSize(width: 64, height: 64))
    }

    func sampleCenterRGB(_ image: NSImage) throws -> (Int, Int, Int) {
        let cgImage = try #require(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let bitmap = NSBitmapImageRep(cgImage: cgImage)
        var pixel: [Int] = [0, 0, 0, 0]
        bitmap.getPixel(&pixel, atX: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh / 2)
        return (pixel[0], pixel[1], pixel[2])
    }

    let palette: [(UInt8, UInt8, UInt8)] = [
        (70, 203, 118),  // 微信绿
        (228, 92, 51),   // WPS 红
        (63, 138, 214),  // Windows App 蓝
        (103, 202, 170), // WorkBuddy 青
        (240, 180, 40)   // 黄色
    ]

    for round in 0..<6 {
        for (r, g, b) in palette {
            let rounded: NSImage = try autoreleasepool {
                let temporarySource = try makeSolidImage(red: r, green: g, blue: b)
                return ClipEaseAppIcon.roundedImage(temporarySource, size: NSSize(width: 64, height: 64))
            }
            let (sr, sg, sb) = try sampleCenterRGB(rounded)
            #expect(abs(sr - Int(r)) <= 4, "round \(round) expected red \(r), got \(sr)")
            #expect(abs(sg - Int(g)) <= 4, "round \(round) expected green \(g), got \(sg)")
            #expect(abs(sb - Int(b)) <= 4, "round \(round) expected blue \(b), got \(sb)")
        }
    }
}

// MARK: - 10. 开窗瞬间 0ms 清除搜索焦点，卡片即刻激活

@MainActor
@Test func immediateCardFocusOnShowClearsSearchFocusAndActivatesCard() {
    let inputState = HistoryWindowInputState()
    let selectedID = UUID()

    inputState.setTextInputFocused(true)
    inputState.setAppTextFirstResponderActive(true)
    let beforeToken = inputState.windowShowFocusRequestID
    #expect(!HistoryCardFocusPolicy.isCardFocusActive(
        selectedItemID: selectedID,
        isSearchFieldFocused: inputState.isTextInputFocusedSnapshot,
        searchHasHandedOffFocusToCard: false
    ))

    inputState.requestImmediateCardFocusOnShow()

    #expect(inputState.windowShowFocusRequestID != beforeToken)
    #expect(!inputState.isTextInputFocusedSnapshot)
    #expect(!inputState.isHistoryTextInputActiveSnapshot)
    #expect(HistoryCardFocusPolicy.isCardFocusActive(
        selectedItemID: selectedID,
        isSearchFieldFocused: inputState.isTextInputFocusedSnapshot,
        searchHasHandedOffFocusToCard: false
    ))
}
