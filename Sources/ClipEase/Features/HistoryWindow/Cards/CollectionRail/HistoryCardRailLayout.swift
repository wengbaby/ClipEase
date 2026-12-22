import AppKit

@MainActor
final class HistoryCardRailLayout: NSCollectionViewFlowLayout {
    static let horizontalInset: CGFloat = 28

    var activeMotionSpec: HistoryMotionSpec = .resolve(style: .springGlass, reduceMotion: false)
    private var deletingIndexPaths: Set<IndexPath> = []
    private var insertingIndexPaths: Set<IndexPath> = []

    static var expectedRailHeight: CGFloat {
        HistoryWindowPanelMetrics.selectedCardTopContentInset +
            HistoryWindowPanelMetrics.cardHeight +
            HistoryWindowPanelMetrics.railBottomPadding
    }

    static var expectedItemStride: CGFloat {
        HistoryWindowPanelMetrics.itemStride
    }

    override init() {
        super.init()
        configureMetrics()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configureMetrics()
    }

    private func configureMetrics() {
        scrollDirection = .horizontal
        itemSize = NSSize(
            width: HistoryWindowPanelMetrics.cardWidth,
            height: HistoryWindowPanelMetrics.cardHeight
        )
        minimumLineSpacing = HistoryWindowPanelMetrics.horizontalCardSpacing
        minimumInteritemSpacing = 0
        sectionInset = NSEdgeInsets(
            top: HistoryWindowPanelMetrics.selectedCardTopContentInset,
            left: Self.horizontalInset,
            bottom: HistoryWindowPanelMetrics.railBottomPadding,
            right: Self.horizontalInset
        )
    }

    override func prepare(forCollectionViewUpdates updateItems: [NSCollectionViewUpdateItem]) {
        super.prepare(forCollectionViewUpdates: updateItems)
        deletingIndexPaths.removeAll(keepingCapacity: true)
        insertingIndexPaths.removeAll(keepingCapacity: true)
        for updateItem in updateItems {
            switch updateItem.updateAction {
            case .delete:
                if let indexPath = updateItem.indexPathBeforeUpdate {
                    deletingIndexPaths.insert(indexPath)
                }
            case .insert:
                if let indexPath = updateItem.indexPathAfterUpdate {
                    insertingIndexPaths.insert(indexPath)
                }
            default:
                break
            }
        }
    }

    override func finalLayoutAttributesForDisappearingItem(
        at itemIndexPath: IndexPath
    ) -> NSCollectionViewLayoutAttributes? {
        guard let attributes = super.finalLayoutAttributesForDisappearingItem(at: itemIndexPath)?.copy() as? NSCollectionViewLayoutAttributes else {
            return nil
        }
        if deletingIndexPaths.contains(itemIndexPath) {
            attributes.alpha = 0
            if activeMotionSpec.cardDeleteLiftY != 0 {
                attributes.frame.origin.y += activeMotionSpec.cardDeleteLiftY
            }
        }
        return attributes
    }

    override func initialLayoutAttributesForAppearingItem(
        at itemIndexPath: IndexPath
    ) -> NSCollectionViewLayoutAttributes? {
        guard let attributes = super.initialLayoutAttributesForAppearingItem(at: itemIndexPath)?.copy() as? NSCollectionViewLayoutAttributes else {
            return nil
        }
        if insertingIndexPaths.contains(itemIndexPath) {
            attributes.alpha = 0
            if activeMotionSpec.cardInsertOffsetX != 0 {
                attributes.frame.origin.x += activeMotionSpec.cardInsertOffsetX
            }
        }
        return attributes
    }

    override func finalizeCollectionViewUpdates() {
        super.finalizeCollectionViewUpdates()
        deletingIndexPaths.removeAll(keepingCapacity: true)
        insertingIndexPaths.removeAll(keepingCapacity: true)
    }
}
