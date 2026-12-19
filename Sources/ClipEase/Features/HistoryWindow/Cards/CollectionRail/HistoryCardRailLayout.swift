import AppKit

@MainActor
final class HistoryCardRailLayout: NSCollectionViewFlowLayout {
    static let horizontalInset: CGFloat = 28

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
}
