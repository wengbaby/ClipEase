import AppKit
import Foundation
import SwiftUI
import Testing
@testable import ClipEase

@MainActor
@Test func collectionRailLayoutMatchesHistoryWindowPanelMetrics() {
    let layout = HistoryCardRailLayout()

    #expect(layout.scrollDirection == .horizontal)
    #expect(layout.itemSize.width == HistoryWindowPanelMetrics.cardWidth)
    #expect(layout.itemSize.height == HistoryWindowPanelMetrics.cardHeight)
    #expect(layout.minimumLineSpacing == HistoryWindowPanelMetrics.horizontalCardSpacing)
    #expect(layout.minimumInteritemSpacing == 0)
    #expect(layout.sectionInset.top == HistoryWindowPanelMetrics.selectedCardTopContentInset)
    #expect(layout.sectionInset.bottom == HistoryWindowPanelMetrics.railBottomPadding)
    #expect(layout.sectionInset.left == 28)
    #expect(layout.sectionInset.right == 28)
    #expect(layout.itemSize.width + layout.minimumLineSpacing == 270)
    #expect(HistoryCardRailLayout.expectedItemStride == 270)
    #expect(layout.sectionInset.top + layout.itemSize.height + layout.sectionInset.bottom == 292)
    #expect(HistoryCardRailLayout.expectedRailHeight == 292)
}

@MainActor
@Test func collectionRailReusesCellsAcrossLargeDatasetAndPreservesOffsetOnAppend() {
    let window = makeHostedTestWindow(width: 1100, height: HistoryCardRailLayout.expectedRailHeight)
    let controller = HistoryCardCollectionViewController()
    let interactionStore = HistoryCardInteractionStore()
    let callbacks = HistoryCardRailCallbacks()

    window.contentViewController = controller
    controller.view.frame = NSRect(x: 0, y: 0, width: 1100, height: HistoryCardRailLayout.expectedRailHeight)

    let initialItems = makeTestPreviewItems(count: 1_000)
    controller.apply(
        input: makeSnapshotInput(items: initialItems),
        callbacks: callbacks,
        interactionStore: interactionStore
    )
    window.layoutIfNeeded()
    controller.collectionView.layoutSubtreeIfNeeded()

    let visibleCount = controller.collectionView.visibleItems().count
    #expect(visibleCount > 0)
    #expect(visibleCount < 20)

    let targetOffsetX: CGFloat = 540
    controller.scrollView.contentView.scroll(to: NSPoint(x: targetOffsetX, y: 0))
    controller.scrollView.reflectScrolledClipView(controller.scrollView.contentView)
    controller.collectionView.layoutSubtreeIfNeeded()

    let visibleCellsBeforeAppend = Dictionary(
        uniqueKeysWithValues: controller.collectionView.visibleItems().compactMap { item -> (IndexPath, ObjectIdentifier)? in
            guard let cell = item as? HistoryCardCollectionViewItem,
                  let indexPath = controller.collectionView.indexPath(for: cell),
                  let identity = cell.hostingViewIdentity else {
                return nil
            }
            return (indexPath, identity)
        }
    )
    #expect(!visibleCellsBeforeAppend.isEmpty)

    let appendedItems = initialItems + makeTestPreviewItems(count: 50, startIndex: 1_000)
    controller.apply(
        input: makeSnapshotInput(items: appendedItems),
        callbacks: callbacks,
        interactionStore: interactionStore
    )
    controller.collectionView.layoutSubtreeIfNeeded()

    #expect(abs(controller.scrollView.contentView.bounds.minX - targetOffsetX) < 0.5)

    let visibleIdentitiesBeforeAppend = Set(visibleCellsBeforeAppend.values)
    let visibleIdentitiesAfterAppend = Set(
        controller.collectionView.visibleItems().compactMap { item in
            (item as? HistoryCardCollectionViewItem)?.hostingViewIdentity
        }
    )
    #expect(!visibleIdentitiesAfterAppend.isEmpty)
    #expect(visibleIdentitiesAfterAppend.isSubset(of: visibleIdentitiesBeforeAppend))
}

@MainActor
@Test func collectionRailAnchorProviderReturnsTopLeftWindowCoordinates() {
    let railHeight = HistoryCardRailLayout.expectedRailHeight
    let window = makeHostedTestWindow(width: 1000, height: railHeight)
    let controller = HistoryCardCollectionViewController()
    let interactionStore = HistoryCardInteractionStore()

    window.contentViewController = controller
    controller.view.frame = NSRect(x: 0, y: 0, width: 1000, height: railHeight)

    let items = makeTestPreviewItems(count: 10)
    controller.apply(
        input: makeSnapshotInput(items: items),
        callbacks: HistoryCardRailCallbacks(),
        interactionStore: interactionStore
    )
    window.layoutIfNeeded()
    controller.collectionView.layoutSubtreeIfNeeded()

    let firstFrame = controller.cardViewportFrameInWindow(for: items[0].id)
    #expect(firstFrame != nil)
    if let firstFrame {
        #expect(abs(firstFrame.minX - 28) < 1)
        #expect(abs(firstFrame.minY - HistoryWindowPanelMetrics.selectedCardTopContentInset) < 1)
        #expect(abs(firstFrame.width - HistoryWindowPanelMetrics.cardWidth) < 1)
        #expect(abs(firstFrame.height - HistoryWindowPanelMetrics.cardHeight) < 1)
    }

    let secondFrame = controller.cardViewportFrameInWindow(for: items[1].id)
    #expect(secondFrame != nil)
    if let secondFrame {
        #expect(abs(secondFrame.minX - (28 + HistoryWindowPanelMetrics.itemStride)) < 1)
    }
}

@MainActor
@Test func collectionRailShortcutNumbersAssignOneThroughNineAndNilAfter() {
    let controller = HistoryCardCollectionViewController()
    let interactionStore = HistoryCardInteractionStore()
    let items = makeTestPreviewItems(count: 12)

    controller.apply(
        input: makeSnapshotInput(items: items),
        callbacks: HistoryCardRailCallbacks(),
        interactionStore: interactionStore
    )

    for index in 0..<9 {
        #expect(HistoryCardCollectionViewController.shortcutNumber(for: index) == index + 1)
        #expect(controller.shortcutNumber(for: items[index].id) == index + 1)
    }

    #expect(HistoryCardCollectionViewController.shortcutNumber(for: 9) == nil)
    #expect(controller.shortcutNumber(for: items[9].id) == nil)
    #expect(controller.shortcutNumber(for: items[11].id) == nil)
}

@MainActor
@Test func collectionRailPreservesPendingScrollOffsetUntilSnapshotLaysOutDocumentWidth() {
    let coordinator = HistoryScrollCoordinator.shared
    let testScope = "test.collectionRail.pendingOffset.\(UUID().uuidString)"
    defer {
        coordinator.discardSavedOffset(for: testScope)
        coordinator.detachScrollView()
        coordinator.setScope("all", restoreOffset: false)
    }

    coordinator.detachScrollView()
    coordinator.setScope(testScope, restoreOffset: false)
    coordinator.snapOffsetIfBound(540, forScope: testScope)
    #expect(coordinator.hasPendingExplicitOffset)

    let window = makeHostedTestWindow(width: 1100, height: HistoryCardRailLayout.expectedRailHeight)
    let controller = HistoryCardCollectionViewController()
    let interactionStore = HistoryCardInteractionStore()
    var boundCount = 0
    let callbacks = HistoryCardRailCallbacks(onScrollViewBound: {
        boundCount += 1
    })

    window.contentViewController = controller
    controller.view.frame = NSRect(x: 0, y: 0, width: 1100, height: HistoryCardRailLayout.expectedRailHeight)
    window.layoutIfNeeded()

    // Empty snapshot must not prematurely bind or consume pending offset.
    controller.apply(
        input: makeSnapshotInput(items: []),
        callbacks: callbacks,
        interactionStore: interactionStore
    )
    #expect(boundCount == 0)
    #expect(coordinator.hasPendingExplicitOffset)

    let items = makeTestPreviewItems(count: 50)
    controller.apply(
        input: makeSnapshotInput(items: items),
        callbacks: callbacks,
        interactionStore: interactionStore
    )
    window.layoutIfNeeded()
    controller.collectionView.layoutSubtreeIfNeeded()

    #expect(boundCount == 1)
    #expect(!coordinator.hasPendingExplicitOffset)
    #expect(abs(controller.scrollView.contentView.bounds.minX - 540) < 1.0)
}

@MainActor
@Test func collectionRailKeepsPendingOffsetAcrossNarrowSnapshotAndLandsAfterExpansion() throws {
    let coordinator = HistoryScrollCoordinator.shared
    let testScope = "test.collectionRail.narrowExpand.\(UUID().uuidString)"
    let savedJSON = try #require(
        String(data: JSONEncoder().encode([testScope: 200.0]), encoding: .utf8)
    )
    defer {
        coordinator.discardSavedOffset(for: testScope)
        coordinator.detachScrollView()
        coordinator.setScope("all", restoreOffset: false)
    }

    coordinator.detachScrollView()
    coordinator.loadSavedOffsets(from: savedJSON)
    coordinator.setScope(testScope, restoreOffset: false)

    let window = makeHostedTestWindow(width: 1000, height: HistoryCardRailLayout.expectedRailHeight)
    let controller = HistoryCardCollectionViewController()
    let interactionStore = HistoryCardInteractionStore()
    let callbacks = HistoryCardRailCallbacks()

    window.contentViewController = controller
    controller.view.frame = NSRect(x: 0, y: 0, width: 1000, height: HistoryCardRailLayout.expectedRailHeight)

    // 先绑定仅 3 张卡片的窄快照（maxX == 0）
    let narrowItems = makeTestPreviewItems(count: 3)
    controller.apply(
        input: makeSnapshotInput(items: narrowItems),
        callbacks: callbacks,
        interactionStore: interactionStore
    )
    window.layoutIfNeeded()
    controller.collectionView.layoutSubtreeIfNeeded()

    // 窄宽度下 snap 到 1080：必须保留 pendingOffset 且不以截断值覆写旧保存值
    coordinator.snapOffsetIfBound(1080, forScope: testScope)
    #expect(coordinator.hasPendingExplicitOffset)
    let savedBeforeExpand = try decodedOffsets(from: coordinator.savedOffsetsStorageValue())
    #expect(savedBeforeExpand[testScope] == 200.0)

    // 更新为 50 张卡片并布局后，应自动落到 1080 并清空 pendingOffset
    let wideItems = makeTestPreviewItems(count: 50)
    controller.apply(
        input: makeSnapshotInput(items: wideItems),
        callbacks: callbacks,
        interactionStore: interactionStore
    )
    window.layoutIfNeeded()
    controller.collectionView.layoutSubtreeIfNeeded()

    #expect(!coordinator.hasPendingExplicitOffset)
    #expect(abs(controller.scrollView.contentView.bounds.minX - 1080) < 1.0)
}

@MainActor
@Test func collectionRailCancelWheelAnimationResetsPendingTarget() throws {
    let coordinator = HistoryScrollCoordinator.shared
    let testScope = "test.collectionRail.cancelWheel.\(UUID().uuidString)"
    defer {
        coordinator.discardSavedOffset(for: testScope)
        coordinator.detachScrollView()
        coordinator.setScope("all", restoreOffset: false)
    }

    let scrollView = HistoryCardRailScrollView(frame: NSRect(x: 0, y: 0, width: 800, height: 292))
    let documentView = NSView(frame: NSRect(x: 0, y: 0, width: 3000, height: 292))
    scrollView.documentView = documentView
    coordinator.setScope(testScope, restoreOffset: false)
    coordinator.update(scrollView: scrollView)

    let cgEvent = try #require(
        CGEvent(
            scrollWheelEvent2Source: nil,
            units: .line,
            wheelCount: 1,
            wheel1: -3,
            wheel2: 0,
            wheel3: 0
        )
    )
    let nsEvent = try #require(NSEvent(cgEvent: cgEvent))
    scrollView.scrollWheel(with: nsEvent)
    #expect(scrollView.pendingWheelTargetX != nil)

    coordinator.cancelWheelAnimation()
    #expect(scrollView.pendingWheelTargetX == nil)
}

@MainActor
@Test func scrollCoordinatorSearchScopeIsolatesSavedOffsetsAndRestoresOriginalScope() throws {
    let coordinator = HistoryScrollCoordinator.shared
    let testScope = "test.collectionRail.searchScope.\(UUID().uuidString)"
    defer {
        coordinator.discardSavedOffset(for: testScope)
        coordinator.detachScrollView()
        coordinator.setScope("all", restoreOffset: false)
    }

    let window = makeHostedTestWindow(width: 1000, height: HistoryCardRailLayout.expectedRailHeight)
    let controller = HistoryCardCollectionViewController()
    let interactionStore = HistoryCardInteractionStore()
    window.contentViewController = controller
    controller.view.frame = NSRect(x: 0, y: 0, width: 1000, height: HistoryCardRailLayout.expectedRailHeight)

    controller.apply(
        input: makeSnapshotInput(items: makeTestPreviewItems(count: 50)),
        callbacks: HistoryCardRailCallbacks(),
        interactionStore: interactionStore
    )
    window.layoutIfNeeded()
    controller.collectionView.layoutSubtreeIfNeeded()

    coordinator.setScope(testScope, restoreOffset: false)
    coordinator.snapOffsetIfBound(810, forScope: testScope)
    #expect(abs(controller.scrollView.contentView.bounds.minX - 810) < 1.0)

    // 进入搜索隔离 scope 并模拟滚动，绝不污染原 scope 或写入 "__search__"
    coordinator.setScope(HistoryScrollCoordinator.searchScope, restoreOffset: false)
    coordinator.snapOffsetIfBound(1350)
    coordinator.saveOffset(1350)
    coordinator.captureCurrentOffset()

    let savedDuringSearch = try decodedOffsets(from: coordinator.savedOffsetsStorageValue())
    #expect(savedDuringSearch[HistoryScrollCoordinator.searchScope] == nil)
    #expect(abs((savedDuringSearch[testScope] ?? 0) - 810) < 1.0)

    // 退出搜索后自动恢复搜索前原位置 810
    coordinator.setScope(testScope, restoreOffset: true)
    #expect(abs(controller.scrollView.contentView.bounds.minX - 810) < 1.0)
}

private func decodedOffsets(from storageValue: String) throws -> [String: Double] {
    let data = try #require(storageValue.data(using: .utf8))
    return try JSONDecoder().decode([String: Double].self, from: data)
}

@MainActor
private func makeHostedTestWindow(width: CGFloat, height: CGFloat) -> NSWindow {
    NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: width, height: height),
        styleMask: [.borderless],
        backing: .buffered,
        defer: false
    )
}

private func makeSnapshotInput(items: [HistoryPreviewItem]) -> HistoryCardRailSnapshotInput {
    let environment = HistoryGlassEnvironment(
        supportsNativeGlass: false,
        reduceTransparency: false,
        reduceMotion: true,
        increaseContrast: false,
        isDarkMode: false,
        isWindowActive: true
    )
    return HistoryCardRailSnapshotInput(
        items: items,
        glassEnvironment: environment,
        cardStyle: .regular
    )
}

private func makeTestPreviewItems(count: Int, startIndex: Int = 0) -> [HistoryPreviewItem] {
    (startIndex..<(startIndex + count)).map { index in
        HistoryPreviewItem(
            id: UUID(),
            type: .text,
            kind: "文本",
            time: "现在",
            iconName: "text.alignleft",
            headerColor: Color(red: 0.04, green: 0.50, blue: 0.95),
            preview: "Test item \(index)",
            footer: "\(index) 个字符"
        )
    }
}
