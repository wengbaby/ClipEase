import AppKit
import Combine
import Foundation

@MainActor
final class HistoryCardCollectionViewController: NSViewController, NSCollectionViewDelegate, HistoryCardRailAnchorProvider {
    let scrollView = HistoryCardRailScrollView()
    let collectionView = NSCollectionView()
    let layout = HistoryCardRailLayout()

    private var dataSource: NSCollectionViewDiffableDataSource<Int, HistoryPreviewItem.ID>?
    private var currentInput: HistoryCardRailSnapshotInput?
    private var currentItemIDs: [HistoryPreviewItem.ID] = []
    private var itemByID: [HistoryPreviewItem.ID: HistoryPreviewItem] = [:]
    private var indexByID: [HistoryPreviewItem.ID: Int] = [:]
    private var shortcutNumberByID: [HistoryPreviewItem.ID: Int] = [:]
    private var callbacks: HistoryCardRailCallbacks
    private weak var interactionStore: HistoryCardInteractionStore?
    private var interactionCancellables: Set<AnyCancellable> = []

    private var lastHoveredCardID: HistoryPreviewItem.ID?
    private var lastPressedCardID: HistoryPreviewItem.ID?
    private var lastEnteringItemIDs: Set<ClipboardItem.ID> = []
    private var lastEntranceSheenItemIDs: Set<ClipboardItem.ID> = []
    private var lastEntranceSheenStartTime: CFTimeInterval?
    private var lastReportedVisibleRange: Range<Int>?
    private var pendingVisibleRangeReportTask: Task<Void, Never>?
    private var didBindScrollCoordinator = false
    private var cachedGlassEnvironment: HistoryGlassEnvironment?
    private var cachedCardRenderPlan: HistoryGlassRenderPlan?
    private var cachedSelectedCardRenderPlan: HistoryGlassRenderPlan?
    private var lastAppliedMutationRevision: UInt64 = 0
    private static let maxAnimatedItemCount = 2_000
    private static let maxAnimatedDiscreteBatchSize = 4

    nonisolated(unsafe) private var boundsDidChangeObserver: NSObjectProtocol?

    init(callbacks: HistoryCardRailCallbacks = HistoryCardRailCallbacks()) {
        self.callbacks = callbacks
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        if let boundsDidChangeObserver {
            NotificationCenter.default.removeObserver(boundsDidChangeObserver)
        }
    }

    override func loadView() {
        scrollView.frame = NSRect(
            x: 0,
            y: 0,
            width: 800,
            height: HistoryCardRailLayout.expectedRailHeight
        )
        scrollView.autoresizingMask = [.width, .height]
        view = scrollView
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        collectionView.collectionViewLayout = layout
        collectionView.delegate = self
        collectionView.isSelectable = false
        collectionView.allowsMultipleSelection = false
        collectionView.backgroundColors = [.clear]
        collectionView.wantsLayer = true
        collectionView.layer?.backgroundColor = NSColor.clear.cgColor
        collectionView.layer?.masksToBounds = false
        collectionView.register(
            HistoryCardCollectionViewItem.self,
            forItemWithIdentifier: HistoryCardCollectionViewItem.reuseIdentifier
        )

        scrollView.documentView = collectionView

        dataSource = NSCollectionViewDiffableDataSource<Int, HistoryPreviewItem.ID>(
            collectionView: collectionView
        ) { [weak self] collectionView, indexPath, itemID in
            let item = collectionView.makeItem(
                withIdentifier: HistoryCardCollectionViewItem.reuseIdentifier,
                for: indexPath
            )
            guard let cell = item as? HistoryCardCollectionViewItem,
                  let self else {
                return item
            }

            cell.callbacksProvider = { [weak self] in self?.callbacks }
            self.configureCell(cell, for: itemID)
            return cell
        }

        boundsDidChangeObserver = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification,
            object: scrollView.contentView,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.scheduleVisibleRangeReport()
            }
        }

        callbacks.onAnchorProviderReady(self)
    }

    func apply(
        input: HistoryCardRailSnapshotInput,
        callbacks: HistoryCardRailCallbacks,
        interactionStore: HistoryCardInteractionStore
    ) {
        self.callbacks = callbacks
        bindInteractionStoreIfNeeded(interactionStore)

        if !isViewLoaded {
            _ = view
        }

        let needsScrollCoordinatorBind = !input.items.isEmpty &&
            (!didBindScrollCoordinator || !HistoryScrollCoordinator.shared.isBound(to: scrollView))

        if currentInput == input, !needsScrollCoordinatorBind {
            return
        }

        if cachedGlassEnvironment != input.glassEnvironment {
            cachedGlassEnvironment = input.glassEnvironment
            cachedCardRenderPlan = HistoryGlassPolicy.resolve(role: .card, environment: input.glassEnvironment)
            cachedSelectedCardRenderPlan = HistoryGlassPolicy.resolve(role: .selectedCard, environment: input.glassEnvironment)
        }

        let didItemsChange = currentInput?.items != input.items
        var didIDsChange = false
        let previousItemIDs = currentItemIDs
        let previousIndexByID = indexByID
        let isNewMutation = input.mutationToken.revision != lastAppliedMutationRevision
        lastAppliedMutationRevision = input.mutationToken.revision

        if didItemsChange {
            let newIDs = input.items.map(\.id)
            didIDsChange = newIDs != currentItemIDs

            var nextItemByID: [HistoryPreviewItem.ID: HistoryPreviewItem] = [:]
            nextItemByID.reserveCapacity(input.items.count)
            var nextIndexByID: [HistoryPreviewItem.ID: Int] = [:]
            nextIndexByID.reserveCapacity(input.items.count)
            var nextShortcutByID: [HistoryPreviewItem.ID: Int] = [:]
            nextShortcutByID.reserveCapacity(min(9, input.items.count))

            for (index, item) in input.items.enumerated() {
                nextItemByID[item.id] = item
                nextIndexByID[item.id] = index
                if let shortcut = Self.shortcutNumber(for: index) {
                    nextShortcutByID[item.id] = shortcut
                }
            }

            itemByID = nextItemByID
            indexByID = nextIndexByID
            shortcutNumberByID = nextShortcutByID

            if didIDsChange {
                currentItemIDs = newIDs
                lastReportedVisibleRange = nil
            }
        }

        currentInput = input

        if didIDsChange {
            let shouldAnimateDiff = Self.shouldAnimateSnapshotDiff(
                intent: input.mutationToken.intent,
                isNewMutation: isNewMutation,
                isWindowVisible: scrollView.window?.isVisible == true,
                isOpenAnimationActive: input.isOpenAnimationActive,
                previousIDs: previousItemIDs,
                nextIDs: currentItemIDs,
                visibleIndexRange: currentVisibleIndexRange(totalCount: max(previousItemIDs.count, currentItemIDs.count))
            )

            var snapshot = NSDiffableDataSourceSnapshot<Int, HistoryPreviewItem.ID>()
            snapshot.appendSections([0])
            snapshot.appendItems(currentItemIDs, toSection: 0)

            if shouldAnimateDiff {
                layout.activeMotionSpec = input.motionSpec
                if case .discreteDelete(let removedIDs) = input.mutationToken.intent {
                    animateDisappearingCellsIfVisible(
                        removedIDs: removedIDs,
                        previousIndexByID: previousIndexByID,
                        spec: input.motionSpec
                    )
                }
                NSAnimationContext.runAnimationGroup { context in
                    context.allowsImplicitAnimation = true
                    context.duration = input.motionSpec.cardRailReflowDuration
                    context.timingFunction = input.motionSpec.cardRailReflowCurve.timingFunction
                    dataSource?.apply(snapshot, animatingDifferences: true)
                }
            } else {
                dataSource?.apply(snapshot, animatingDifferences: false)
                collectionView.layoutSubtreeIfNeeded()
                scrollView.layoutSubtreeIfNeeded()
            }
        }

        if needsScrollCoordinatorBind {
            if !didIDsChange {
                scrollView.layoutSubtreeIfNeeded()
            }
            let hadPendingOffset = HistoryScrollCoordinator.shared.hasPendingExplicitOffset
            HistoryScrollCoordinator.shared.update(scrollView: scrollView)
            didBindScrollCoordinator = true
            callbacks.onScrollViewBound()
            if hadPendingOffset {
                scrollView.layoutSubtreeIfNeeded()
            }
        } else if didIDsChange, HistoryScrollCoordinator.shared.hasPendingExplicitOffset {
            HistoryScrollCoordinator.shared.update(scrollView: scrollView)
            scrollView.layoutSubtreeIfNeeded()
        }

        for visibleItem in collectionView.visibleItems() {
            guard let cell = visibleItem as? HistoryCardCollectionViewItem else {
                continue
            }
            if let indexPath = collectionView.indexPath(for: cell),
               indexPath.item >= 0,
               indexPath.item < currentItemIDs.count {
                configureCell(cell, for: currentItemIDs[indexPath.item])
            }
        }

        reportVisibleRangeIfNeeded()
    }

    static func shouldAnimateSnapshotDiff(
        intent: HistoryCardRailMutationIntent,
        isNewMutation: Bool,
        isWindowVisible: Bool,
        isOpenAnimationActive: Bool,
        previousIDs: [HistoryPreviewItem.ID],
        nextIDs: [HistoryPreviewItem.ID],
        visibleIndexRange: Range<Int>?
    ) -> Bool {
        guard isNewMutation,
              intent != .instantBatch,
              isWindowVisible,
              !isOpenAnimationActive,
              !previousIDs.isEmpty,
              previousIDs.count <= maxAnimatedItemCount,
              nextIDs.count <= maxAnimatedItemCount else {
            return false
        }

        let affectedIDs = intent.affectedIDs
        guard !affectedIDs.isEmpty,
              affectedIDs.count <= maxAnimatedDiscreteBatchSize else {
            return false
        }

        guard let visibleIndexRange else {
            return true
        }

        let bufferedLower = max(0, visibleIndexRange.lowerBound - 2)
        let bufferedUpper = visibleIndexRange.upperBound + 2
        let bufferedRange = bufferedLower..<bufferedUpper

        for id in affectedIDs {
            if let oldIndex = previousIDs.firstIndex(of: id), bufferedRange.contains(oldIndex) {
                return true
            }
            if let newIndex = nextIDs.firstIndex(of: id), bufferedRange.contains(newIndex) {
                return true
            }
        }
        return false
    }

    private func currentVisibleIndexRange(totalCount: Int) -> Range<Int>? {
        guard totalCount > 0 else {
            return nil
        }
        let visibleBounds = scrollView.contentView.bounds
        guard visibleBounds.width > 1 else {
            return 0..<min(totalCount, 8)
        }
        let stride = HistoryWindowPanelMetrics.itemStride
        let leadingInset = layout.sectionInset.left
        let minIndex = max(0, min(totalCount - 1, Int(floor((visibleBounds.minX - leadingInset) / stride))))
        let maxIndex = max(minIndex, min(totalCount - 1, Int(ceil((visibleBounds.maxX - leadingInset) / stride))))
        return minIndex..<(maxIndex + 1)
    }

    private func animateDisappearingCellsIfVisible(
        removedIDs: Set<HistoryPreviewItem.ID>,
        previousIndexByID: [HistoryPreviewItem.ID: Int],
        spec: HistoryMotionSpec
    ) {
        guard spec.allowsSpatialMotion, spec.cardDeleteScale < 0.999 else {
            return
        }
        for id in removedIDs {
            guard let oldIndex = previousIndexByID[id],
                  let cell = collectionView.item(at: IndexPath(item: oldIndex, section: 0)),
                  let layer = cell.view.layer else {
                continue
            }
            HistoryMotionLayerAnimator.setAnchorPoint(CGPoint(x: 0.5, y: 0.5), on: layer)
            HistoryMotionLayerAnimator.animateTransformAndOpacity(
                on: layer,
                fromTransform: HistoryMotionLayerAnimator.currentTransform(of: layer),
                toTransform: HistoryMotionLayerAnimator.makeTransform(
                    scale: spec.cardDeleteScale,
                    translateY: spec.cardDeleteLiftY
                ),
                fromOpacity: HistoryMotionLayerAnimator.currentOpacity(of: layer),
                toOpacity: 0,
                duration: spec.cardDeleteItemDuration,
                curve: .standardEaseOut,
                keyPrefix: "history.card.delete"
            )
        }
    }

    static func shortcutNumber(for index: Int) -> Int? {
        guard index >= 0, index < 9 else {
            return nil
        }
        return index + 1
    }

    func shortcutNumber(for id: HistoryPreviewItem.ID) -> Int? {
        shortcutNumberByID[id]
    }

    func cardViewportFrameInWindow(for id: HistoryPreviewItem.ID) -> CGRect? {
        guard let index = indexByID[id],
              let item = collectionView.item(at: IndexPath(item: index, section: 0)),
              let window = item.view.window else {
            return nil
        }

        let rectInWindow = item.view.convert(item.view.bounds, to: nil)
        let flippedY = window.contentLayoutRect.height - rectInWindow.maxY
        return CGRect(
            x: rectInWindow.minX,
            y: flippedY,
            width: rectInWindow.width,
            height: rectInWindow.height
        )
    }

    private func bindInteractionStoreIfNeeded(_ store: HistoryCardInteractionStore) {
        guard interactionStore !== store else {
            return
        }

        interactionStore = store
        interactionCancellables.removeAll()

        lastHoveredCardID = store.hoveredCardID
        lastPressedCardID = store.pressedCardID
        lastEnteringItemIDs = store.enteringItemIDs
        lastEntranceSheenItemIDs = store.entranceSheenItemIDs
        lastEntranceSheenStartTime = store.entranceSheenStartTime

        store.$hoveredCardID
            .dropFirst()
            .sink { [weak self] newHoveredID in
                guard let self else { return }
                var affected: Set<HistoryPreviewItem.ID> = []
                if let oldID = self.lastHoveredCardID { affected.insert(oldID) }
                if let newHoveredID { affected.insert(newHoveredID) }
                self.lastHoveredCardID = newHoveredID
                self.refreshVisibleCells(for: affected)
            }
            .store(in: &interactionCancellables)

        store.$pressedCardID
            .dropFirst()
            .sink { [weak self] newPressedID in
                guard let self else { return }
                var affected: Set<HistoryPreviewItem.ID> = []
                if let oldID = self.lastPressedCardID { affected.insert(oldID) }
                if let newPressedID { affected.insert(newPressedID) }
                self.lastPressedCardID = newPressedID
                self.refreshVisibleCells(for: affected)
            }
            .store(in: &interactionCancellables)

        store.$enteringItemIDs
            .dropFirst()
            .sink { [weak self] newEnteringIDs in
                guard let self else { return }
                let affected = self.lastEnteringItemIDs.symmetricDifference(newEnteringIDs)
                self.lastEnteringItemIDs = newEnteringIDs
                self.refreshVisibleCells(for: affected)
            }
            .store(in: &interactionCancellables)

        store.$entranceSheenItemIDs
            .dropFirst()
            .sink { [weak self] newSheenIDs in
                guard let self else { return }
                let affected = self.lastEntranceSheenItemIDs.symmetricDifference(newSheenIDs)
                self.lastEntranceSheenItemIDs = newSheenIDs
                self.refreshVisibleCells(for: affected)
            }
            .store(in: &interactionCancellables)

        store.$entranceSheenStartTime
            .dropFirst()
            .sink { [weak self] newStartTime in
                guard let self else { return }
                self.lastEntranceSheenStartTime = newStartTime
                self.refreshVisibleCells(for: self.lastEntranceSheenItemIDs)
            }
            .store(in: &interactionCancellables)
    }

    private func refreshVisibleCells(for ids: Set<HistoryPreviewItem.ID>) {
        guard !ids.isEmpty else {
            return
        }

        for id in ids {
            guard let index = indexByID[id],
                  let cell = collectionView.item(at: IndexPath(item: index, section: 0)) as? HistoryCardCollectionViewItem else {
                continue
            }
            configureCell(cell, for: id)
        }
    }

    private func configureCell(
        _ cell: HistoryCardCollectionViewItem,
        for id: HistoryPreviewItem.ID
    ) {
        guard let input = currentInput,
              let item = itemByID[id] else {
            return
        }

        let isSelected = input.selectedItemID == id
        let isCardFocused = isSelected && input.isCardFocusActive
        let isHovered = lastHoveredCardID == id
        let isPressed = lastPressedCardID == id
        let isEnteringLatestItem = lastEnteringItemIDs.contains(id)
        let isShowingEntranceSheen = lastEntranceSheenItemIDs.contains(id)

        let resolvedPlan: HistoryGlassRenderPlan
        if isSelected, let cachedSelectedCardRenderPlan {
            resolvedPlan = cachedSelectedCardRenderPlan
        } else if !isSelected, let cachedCardRenderPlan {
            resolvedPlan = cachedCardRenderPlan
        } else {
            resolvedPlan = HistoryGlassPolicy.resolve(
                role: isSelected ? .selectedCard : .card,
                environment: input.glassEnvironment
            )
        }

        let visualState = HistoryCardVisualState(
            isSelected: isSelected,
            isKeyboardFocused: isCardFocused,
            isHovered: isHovered,
            isPressed: isPressed,
            isEnteringLatestItem: isEnteringLatestItem,
            isShortcutOverlayVisible: input.isShortcutOverlayVisible,
            environment: input.glassEnvironment,
            renderPlan: resolvedPlan,
            cardStyle: input.cardStyle
        )

        let groupAppearance = item.groupID.flatMap { input.groupAppearanceByID[$0] }

        cell.viewModel.update(
            item: item,
            searchQuery: input.appliedSearchQuery,
            shortcutNumber: shortcutNumberByID[id],
            isShortcutOverlayVisible: input.isShortcutOverlayVisible,
            isSelected: isSelected,
            isCardFocused: isCardFocused,
            isHovered: isHovered,
            isPressed: isPressed,
            isEnteringLatestItem: isEnteringLatestItem,
            isShowingEntranceSheen: isShowingEntranceSheen,
            entranceSheenStartTime: lastEntranceSheenStartTime,
            entranceSheenDuration: input.latestItemEntranceSheenDuration,
            visualState: visualState,
            groupIconName: groupAppearance?.iconName,
            groupColorHex: groupAppearance?.colorHex,
            motionSpec: input.motionSpec
        )
        cell.syncLayerZPosition()
    }

    private func scheduleVisibleRangeReport() {
        guard pendingVisibleRangeReportTask == nil else {
            return
        }
        pendingVisibleRangeReportTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 80_000_000)
            guard let self else {
                return
            }
            self.pendingVisibleRangeReportTask = nil
            self.reportVisibleRangeIfNeeded()
        }
    }

    private func reportVisibleRangeIfNeeded() {
        let totalCount = currentItemIDs.count
        guard totalCount > 0 else {
            return
        }

        // O(1) 数学计算可见索引范围，避免滚动帧内扫描 indexPathsForVisibleItems()
        let visibleBounds = scrollView.contentView.bounds
        let stride = HistoryWindowPanelMetrics.itemStride
        let leadingInset = layout.sectionInset.left
        let minIndex = max(0, min(totalCount - 1, Int(floor((visibleBounds.minX - leadingInset) / stride))))
        let maxIndex = max(minIndex, min(totalCount - 1, Int(ceil((visibleBounds.maxX - leadingInset) / stride))))

        let range = minIndex..<(maxIndex + 1)
        guard lastReportedVisibleRange != range else {
            return
        }

        lastReportedVisibleRange = range
        callbacks.onVisibleRangeChanged(range)
    }
}
