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
        groupColorHex: String?
    ) {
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

        guard hasChanges else {
            return
        }

        // 单次原子通知，消除 15 个 @Published 逐个触发多次 SwiftUI 重绘
        objectWillChange.send()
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
    }

    func resetForReuse() {
        // 静默重置瞬态字段，不触发重绘；等待随后的 configureCell 一次性原子刷新
        isHovered = false
        isPressed = false
        isEnteringLatestItem = false
        isShowingEntranceSheen = false
        entranceSheenStartTime = nil
    }
}
