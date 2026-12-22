import AppKit
import SwiftUI

@MainActor
protocol HistoryCardRailAnchorProvider: AnyObject {
    func cardViewportFrameInWindow(for id: HistoryPreviewItem.ID) -> CGRect?
}

struct HistoryCardGroupAppearance: Equatable, Sendable {
    let iconName: String?
    let colorHex: String?
}

enum HistoryCardRailMutationIntent: Equatable, Sendable {
    case instantBatch
    case discreteDelete(Set<HistoryPreviewItem.ID>)
    case discreteReorder(Set<HistoryPreviewItem.ID>)
    case discreteInsert(Set<HistoryPreviewItem.ID>)

    var affectedIDs: Set<HistoryPreviewItem.ID> {
        switch self {
        case .instantBatch:
            []
        case .discreteDelete(let ids),
             .discreteReorder(let ids),
             .discreteInsert(let ids):
            ids
        }
    }
}

struct HistoryCardRailMutationToken: Equatable, Sendable {
    let revision: UInt64
    let intent: HistoryCardRailMutationIntent

    static let instant = HistoryCardRailMutationToken(revision: 0, intent: .instantBatch)
}

struct HistoryCardRailSnapshotInput: Equatable {
    let items: [HistoryPreviewItem]
    let appliedSearchQuery: String
    let selectedItemID: HistoryPreviewItem.ID?
    let isCardFocusActive: Bool
    let isShortcutOverlayVisible: Bool
    let glassEnvironment: HistoryGlassEnvironment
    let cardStyle: AppearanceCardStyle
    let groupAppearanceByID: [ClipboardGroup.ID: HistoryCardGroupAppearance]
    let isSearchActive: Bool
    let isOpenAnimationActive: Bool
    let latestItemEntranceSheenDuration: TimeInterval
    let motionSpec: HistoryMotionSpec
    let mutationToken: HistoryCardRailMutationToken

    init(
        items: [HistoryPreviewItem],
        appliedSearchQuery: String = "",
        selectedItemID: HistoryPreviewItem.ID? = nil,
        isCardFocusActive: Bool = false,
        isShortcutOverlayVisible: Bool = false,
        glassEnvironment: HistoryGlassEnvironment,
        cardStyle: AppearanceCardStyle = .liquidGlass,
        groupAppearanceByID: [ClipboardGroup.ID: HistoryCardGroupAppearance] = [:],
        isSearchActive: Bool = false,
        isOpenAnimationActive: Bool = false,
        latestItemEntranceSheenDuration: TimeInterval = 0.75,
        motionSpec: HistoryMotionSpec? = nil,
        mutationToken: HistoryCardRailMutationToken = .instant
    ) {
        self.items = items
        self.appliedSearchQuery = appliedSearchQuery
        self.selectedItemID = selectedItemID
        self.isCardFocusActive = isCardFocusActive
        self.isShortcutOverlayVisible = isShortcutOverlayVisible
        self.glassEnvironment = glassEnvironment
        self.cardStyle = cardStyle
        self.groupAppearanceByID = groupAppearanceByID
        self.isSearchActive = isSearchActive
        self.isOpenAnimationActive = isOpenAnimationActive
        self.latestItemEntranceSheenDuration = latestItemEntranceSheenDuration
        self.motionSpec = motionSpec ?? HistoryMotionSpec.resolve(
            style: glassEnvironment.prefersGlassMotion ? .springGlass : .minimalFade,
            reduceMotion: glassEnvironment.reduceMotion
        )
        self.mutationToken = mutationToken
    }
}

@MainActor
struct HistoryCardRailCallbacks {
    let onClick: (HistoryPreviewItem) -> Void
    let onDoubleClick: (HistoryPreviewItem) -> Void
    let onPreview: (HistoryPreviewItem) -> Void
    let onRightMouseDown: (HistoryPreviewItem) -> Void
    let onMenu: (HistoryPreviewItem) -> NSMenu
    let onFileDragStatus: (String) -> Void
    let onHoverChanged: (HistoryPreviewItem.ID, Bool) -> Void
    let onPressChanged: (HistoryPreviewItem.ID, Bool) -> Void
    let onMouseExitedWindow: () -> Void
    let onScrollViewBound: () -> Void
    let onVisibleRangeChanged: (Range<Int>) -> Void
    let onAnchorProviderReady: (any HistoryCardRailAnchorProvider) -> Void

    init(
        onClick: @escaping (HistoryPreviewItem) -> Void = { _ in },
        onDoubleClick: @escaping (HistoryPreviewItem) -> Void = { _ in },
        onPreview: @escaping (HistoryPreviewItem) -> Void = { _ in },
        onRightMouseDown: @escaping (HistoryPreviewItem) -> Void = { _ in },
        onMenu: @escaping (HistoryPreviewItem) -> NSMenu = { _ in NSMenu() },
        onFileDragStatus: @escaping (String) -> Void = { _ in },
        onHoverChanged: @escaping (HistoryPreviewItem.ID, Bool) -> Void = { _, _ in },
        onPressChanged: @escaping (HistoryPreviewItem.ID, Bool) -> Void = { _, _ in },
        onMouseExitedWindow: @escaping () -> Void = {},
        onScrollViewBound: @escaping () -> Void = {},
        onVisibleRangeChanged: @escaping (Range<Int>) -> Void = { _ in },
        onAnchorProviderReady: @escaping (any HistoryCardRailAnchorProvider) -> Void = { _ in }
    ) {
        self.onClick = onClick
        self.onDoubleClick = onDoubleClick
        self.onPreview = onPreview
        self.onRightMouseDown = onRightMouseDown
        self.onMenu = onMenu
        self.onFileDragStatus = onFileDragStatus
        self.onHoverChanged = onHoverChanged
        self.onPressChanged = onPressChanged
        self.onMouseExitedWindow = onMouseExitedWindow
        self.onScrollViewBound = onScrollViewBound
        self.onVisibleRangeChanged = onVisibleRangeChanged
        self.onAnchorProviderReady = onAnchorProviderReady
    }
}
