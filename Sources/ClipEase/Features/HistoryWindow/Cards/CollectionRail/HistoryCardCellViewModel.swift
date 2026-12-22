import Foundation
import SwiftUI

@MainActor
final class HistoryCardCellViewModel: ObservableObject {
    private(set) var item: HistoryPreviewItem?
    private(set) var searchQuery: String = ""
    private(set) var shortcutNumber: Int?
    private(set) var isShortcutOverlayVisible: Bool = false
    private(set) var isSelected: Bool = false
    private(set) var isCardFocused: Bool = false
    private(set) var isHovered: Bool = false
    private(set) var isPressed: Bool = false
    private(set) var isEnteringLatestItem: Bool = false
    private(set) var isShowingEntranceSheen: Bool = false
    private(set) var entranceSheenStartTime: CFTimeInterval?
    private(set) var entranceSheenDuration: TimeInterval = 1.8
    private(set) var visualState: HistoryCardVisualState
    private(set) var groupIconName: String?
    private(set) var groupColorHex: String?
    private(set) var motionSpec: HistoryMotionSpec
    private(set) var isReuseTransitionSuppressed: Bool = true
    private var wasResetForReuse: Bool = true

    init() {
        let defaultEnvironment = HistoryGlassEnvironment(
            supportsNativeGlass: HistoryGlassRuntime.supportsNativeGlass,
            reduceTransparency: false,
            reduceMotion: false,
            increaseContrast: false,
            isDarkMode: false,
            isWindowActive: true
        )
        self.visualState = HistoryCardVisualState(
            isSelected: false,
            isKeyboardFocused: false,
            isHovered: false,
            isPressed: false,
            isEnteringLatestItem: false,
            isShortcutOverlayVisible: false,
            environment: defaultEnvironment,
            renderPlan: HistoryGlassPolicy.resolve(role: .card, environment: defaultEnvironment),
            cardStyle: .liquidGlass
        )
        self.motionSpec = HistoryMotionSpec.resolve(style: .springGlass, reduceMotion: false)
    }

    func update(
        item: HistoryPreviewItem,
        searchQuery: String,
        shortcutNumber: Int?,
        isShortcutOverlayVisible: Bool,
        isSelected: Bool,
        isCardFocused: Bool,
        isHovered: Bool,
        isPressed: Bool,
        isEnteringLatestItem: Bool,
        isShowingEntranceSheen: Bool,
        entranceSheenStartTime: CFTimeInterval?,
        entranceSheenDuration: TimeInterval,
        visualState: HistoryCardVisualState,
        groupIconName: String?,
        groupColorHex: String?,
        motionSpec: HistoryMotionSpec = .resolve(style: .springGlass, reduceMotion: false)
    ) {
        let isSwitchingItem = wasResetForReuse || self.item?.id != item.id
        let nextSuppressTransition = isSwitchingItem
        let hasChanges = self.item != item
            || self.searchQuery != searchQuery
            || self.shortcutNumber != shortcutNumber
            || self.isShortcutOverlayVisible != isShortcutOverlayVisible
            || self.isSelected != isSelected
            || self.isCardFocused != isCardFocused
            || self.isHovered != isHovered
            || self.isPressed != isPressed
            || self.isEnteringLatestItem != isEnteringLatestItem
            || self.isShowingEntranceSheen != isShowingEntranceSheen
            || self.entranceSheenStartTime != entranceSheenStartTime
            || self.entranceSheenDuration != entranceSheenDuration
            || self.visualState != visualState
            || self.groupIconName != groupIconName
            || self.groupColorHex != groupColorHex
            || self.motionSpec != motionSpec
            || self.isReuseTransitionSuppressed != nextSuppressTransition

        guard hasChanges else {
            return
        }

        // 单次原子通知，消除逐个属性触发多次 SwiftUI 重绘
        objectWillChange.send()
        self.wasResetForReuse = false
        self.isReuseTransitionSuppressed = nextSuppressTransition
        self.item = item
        self.searchQuery = searchQuery
        self.shortcutNumber = shortcutNumber
        self.isShortcutOverlayVisible = isShortcutOverlayVisible
        self.isSelected = isSelected
        self.isCardFocused = isCardFocused
        self.isHovered = isHovered
        self.isPressed = isPressed
        self.isEnteringLatestItem = isEnteringLatestItem
        self.isShowingEntranceSheen = isShowingEntranceSheen
        self.entranceSheenStartTime = entranceSheenStartTime
        self.entranceSheenDuration = entranceSheenDuration
        self.visualState = visualState
        self.groupIconName = groupIconName
        self.groupColorHex = groupColorHex
        self.motionSpec = motionSpec
    }

    func resetForReuse() {
        // 静默重置瞬态字段，不触发重绘；等待随后的 configureCell 一次性原子刷新并抑制跨卡过渡动画
        wasResetForReuse = true
        isReuseTransitionSuppressed = true
        isHovered = false
        isPressed = false
        isEnteringLatestItem = false
        isShowingEntranceSheen = false
        entranceSheenStartTime = nil
    }
}
