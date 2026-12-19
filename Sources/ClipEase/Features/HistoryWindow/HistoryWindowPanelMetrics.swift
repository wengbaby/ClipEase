import CoreGraphics

enum HistoryWindowPanelMetrics {
    static let height: CGFloat = 360
    static let animationDistance: CGFloat = height
    static let toolbarHeight: CGFloat = 36
    static let topPadding: CGFloat = 18
    static let toolbarRailSpacing: CGFloat = 14
    static let cardHeight: CGFloat = 270
    static let cardWidth: CGFloat = 250
    static let horizontalCardSpacing: CGFloat = 20
    static let itemStride: CGFloat = cardWidth + horizontalCardSpacing
    static let selectedCardTopContentInset: CGFloat = 6
    static let railBottomPadding: CGFloat = 16
    static let railFrameHeight: CGFloat = cardHeight
}
