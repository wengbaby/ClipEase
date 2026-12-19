import Foundation

@MainActor
final class HistoryCardInteractionStore: ObservableObject {
    @Published var hoveredCardID: HistoryPreviewItem.ID?
    @Published var pressedCardID: HistoryPreviewItem.ID?
    @Published var enteringItemIDs: Set<ClipboardItem.ID> = []
    @Published var entranceSheenItemIDs: Set<ClipboardItem.ID> = []
    @Published var entranceSheenStartTime: CFTimeInterval?

    var enteringItemClearTask: Task<Void, Never>?
    var entranceSheenClearTask: Task<Void, Never>?

    @discardableResult
    func setHover(_ id: HistoryPreviewItem.ID, isHovered: Bool) -> Bool {
        if isHovered {
            guard hoveredCardID != id else {
                return false
            }
            hoveredCardID = id
        } else if hoveredCardID == id {
            hoveredCardID = nil
        } else {
            return false
        }
        return true
    }

    @discardableResult
    func setPress(_ id: HistoryPreviewItem.ID, isPressed: Bool) -> Bool {
        if isPressed {
            guard pressedCardID != id else {
                return false
            }
            pressedCardID = id
        } else if pressedCardID == id {
            pressedCardID = nil
        } else {
            return false
        }
        return true
    }

    func startEntranceAnimation(for id: ClipboardItem.ID, startTime: CFTimeInterval) {
        enteringItemClearTask?.cancel()
        entranceSheenClearTask?.cancel()
        enteringItemIDs = [id]
        entranceSheenItemIDs = [id]
        entranceSheenStartTime = startTime
    }

    func finishEntranceSheen(for id: ClipboardItem.ID) {
        entranceSheenItemIDs.remove(id)
        entranceSheenStartTime = nil
        entranceSheenClearTask = nil
    }

    func finishEntering(for id: ClipboardItem.ID) {
        enteringItemIDs.remove(id)
        enteringItemClearTask = nil
    }

    func clearTransientState() {
        enteringItemClearTask?.cancel()
        entranceSheenClearTask?.cancel()
        enteringItemClearTask = nil
        entranceSheenClearTask = nil
        if !enteringItemIDs.isEmpty {
            enteringItemIDs.removeAll()
        }
        if !entranceSheenItemIDs.isEmpty {
            entranceSheenItemIDs.removeAll()
        }
        if entranceSheenStartTime != nil {
            entranceSheenStartTime = nil
        }
        if hoveredCardID != nil {
            hoveredCardID = nil
        }
        if pressedCardID != nil {
            pressedCardID = nil
        }
    }
}
