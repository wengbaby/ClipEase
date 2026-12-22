import Combine
import Foundation
import Carbon

enum HistoryKeyboardAction: Equatable {
    case moveLeft
    case moveRight
    case paste
    case pastePlainText
    case togglePreview
    case close
    case selectVisibleCard(Int)
    case openSearch
    case showSettings
    case copy
    case copyPlainText
    case delete
    case togglePinned
    case edit
    case closeWindow
    case createText
    case toggleRecording
    case appendSearchText(String)
    case beginComposedSearchInput(HistoryKeyboardPendingTextInputEvent)
    case enterFirstSearchResult
    case focusFirstSearchResult
}

struct HistoryKeyboardPendingTextInputEvent: Equatable {
    let keyCode: UInt16
    let modifierFlags: UInt
    let characters: String
}

enum HistoryKeyboardShortcutPolicy {
    static func allowsHistoryCommand(
        _ action: HistoryKeyboardAction,
        isTextInputActive: Bool,
        isPreviewContentActive: Bool
    ) -> Bool {
        if isPreviewContentActive {
            return action == .close
        }

        if isTextInputActive {
            switch action {
            case .enterFirstSearchResult, .focusFirstSearchResult:
                return true
            case .moveLeft, .moveRight, .paste, .pastePlainText, .togglePreview, .close, .selectVisibleCard, .openSearch, .showSettings, .copy, .copyPlainText, .delete, .togglePinned, .edit, .closeWindow, .createText, .toggleRecording, .appendSearchText, .beginComposedSearchInput:
                return false
            }
        }

        return true
    }
}

enum HistoryShortcutOverlayPolicy {
    static func isVisible(
        isCommandKeyPressed: Bool,
        isInputCommandKeyPressed: Bool,
        isTextInputActive: Bool,
        isPreviewContentActive: Bool
    ) -> Bool {
        guard !isTextInputActive,
              !isPreviewContentActive else {
            return false
        }

        return isCommandKeyPressed || isInputCommandKeyPressed
    }
}

enum HistoryKeyboardInputPolicy {
    static func actionForTextInput(
        keyCode: UInt16,
        hasTextEditingModifier: Bool,
        isShiftPressed: Bool,
        cursorIsAtEnd: Bool
    ) -> HistoryKeyboardAction? {
        guard !hasTextEditingModifier else {
            return nil
        }

        switch keyCode {
        case KeyCode.downArrow, KeyCode.tab:
            return .focusFirstSearchResult
        case KeyCode.rightArrow:
            return cursorIsAtEnd ? .focusFirstSearchResult : nil
        case KeyCode.returnKey, KeyCode.enter:
            return .enterFirstSearchResult
        default:
            return nil
        }
    }
}

enum HistoryCardFocusPolicy {
    static func isCardFocusActive(
        selectedItemID: ClipboardItem.ID?,
        isSearchFieldFocused: Bool,
        searchHasHandedOffFocusToCard: Bool = false
    ) -> Bool {
        selectedItemID != nil && (!isSearchFieldFocused || searchHasHandedOffFocusToCard)
    }
}

struct HistorySearchFocusTransition: Equatable {
    let isSearchFocused: Bool
    let isTextInputFocused: Bool
    let searchHasHandedOffFocusToCard: Bool
    let shouldRefocusSearchField: Bool
}

enum HistorySearchFocusTransitionEvent {
    case searchFieldFocused
    case focusFirstResult
    case searchClosed
}

enum HistorySearchFocusTransitionPolicy {
    static func transition(
        event: HistorySearchFocusTransitionEvent,
        hasSearchResult: Bool,
        isSearchVisible: Bool
    ) -> HistorySearchFocusTransition {
        switch event {
        case .searchFieldFocused:
            return HistorySearchFocusTransition(
                isSearchFocused: true,
                isTextInputFocused: true,
                searchHasHandedOffFocusToCard: false,
                shouldRefocusSearchField: false
            )
        case .focusFirstResult:
            guard hasSearchResult else {
                return HistorySearchFocusTransition(
                    isSearchFocused: isSearchVisible,
                    isTextInputFocused: isSearchVisible,
                    searchHasHandedOffFocusToCard: false,
                    shouldRefocusSearchField: isSearchVisible
                )
            }

            return HistorySearchFocusTransition(
                isSearchFocused: false,
                isTextInputFocused: false,
                searchHasHandedOffFocusToCard: true,
                shouldRefocusSearchField: false
            )
        case .searchClosed:
            return HistorySearchFocusTransition(
                isSearchFocused: false,
                isTextInputFocused: false,
                searchHasHandedOffFocusToCard: false,
                shouldRefocusSearchField: false
            )
        }
    }
}

enum HistorySearchTextFieldFocusPolicy {
    static func shouldRestoreFocusOnKeyEvent(searchHasHandedOffFocusToCard: Bool) -> Bool {
        !searchHasHandedOffFocusToCard
    }
}

enum HistorySearchTextFirstResponderHandoffPolicy {
    static func shouldClearTextFirstResponder(
        isSearchFocused: Bool,
        isTextInputFocused: Bool,
        hasSearchResult: Bool
    ) -> Bool {
        hasSearchResult && (isSearchFocused || isTextInputFocused)
    }
}

enum HistoryPanelSpaceKeyPolicy {
    static func shouldTogglePreview(
        isHistoryTextInputActive: Bool,
        isPreviewActive: Bool
    ) -> Bool {
        !isHistoryTextInputActive && !isPreviewActive
    }
}

enum HistoryTextInputActivityPolicy {
    static func isTextInputActive(
        stateSnapshot: Bool,
        appTextFirstResponderActive: Bool
    ) -> Bool {
        stateSnapshot || appTextFirstResponderActive
    }
}

enum HistoryKeyboardCharacterPolicy {
    static func searchText(from text: String?) -> String? {
        guard let text,
              text.rangeOfCharacter(from: .newlines) == nil,
              text.rangeOfCharacter(from: .controlCharacters) == nil,
              text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false,
              text.unicodeScalars.contains(where: isAppleFunctionKeyScalar) == false else {
            return nil
        }

        return text
    }

    private static func isAppleFunctionKeyScalar(_ scalar: UnicodeScalar) -> Bool {
        (0xF700...0xF8FF).contains(scalar.value)
    }
}

enum HistoryKeyboardTextEntryPolicy {
    static func action(
        for text: String,
        usesMarkedTextInputSource: Bool
    ) -> HistoryKeyboardAction? {
        action(
            for: text,
            pendingEvent: HistoryKeyboardPendingTextInputEvent(
                keyCode: 0,
                modifierFlags: 0,
                characters: text
            ),
            usesMarkedTextInputSource: usesMarkedTextInputSource
        )
    }

    static func action(
        for text: String,
        pendingEvent: HistoryKeyboardPendingTextInputEvent,
        usesMarkedTextInputSource: Bool
    ) -> HistoryKeyboardAction? {
        guard let searchText = HistoryKeyboardCharacterPolicy.searchText(from: text) else {
            return nil
        }

        if usesMarkedTextInputSource {
            return .beginComposedSearchInput(pendingEvent)
        }

        return .appendSearchText(searchText)
    }
}

enum HistoryKeyboardInputSourcePolicy {
    static func usesMarkedTextInputSource() -> Bool {
        guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
              let languagesPointer = TISGetInputSourceProperty(source, kTISPropertyInputSourceLanguages) else {
            return false
        }

        let languages = Unmanaged<CFArray>
            .fromOpaque(languagesPointer)
            .takeUnretainedValue() as? [String]
        return languages?.contains(where: isMarkedTextLanguage) == true
    }

    private static func isMarkedTextLanguage(_ language: String) -> Bool {
        language.hasPrefix("zh") || language.hasPrefix("ja") || language.hasPrefix("ko")
    }
}

enum HistoryGroupRenameKeyAction: Equatable {
    case submit
    case cancel
}

enum HistoryGroupRenameKeyPolicy {
    static func action(for keyCode: UInt16) -> HistoryGroupRenameKeyAction? {
        switch keyCode {
        case KeyCode.returnKey, KeyCode.enter:
            .submit
        case KeyCode.escape:
            .cancel
        default:
            nil
        }
    }
}

enum HistoryGroupRenameActionPolicy {
    enum Action: Equatable {
        case submit
        case cancel
        case consume
    }

    static func action(for keyboardAction: HistoryKeyboardAction) -> Action {
        switch keyboardAction {
        case .enterFirstSearchResult:
            .submit
        case .close:
            .cancel
        case .moveLeft, .moveRight, .paste, .pastePlainText, .togglePreview, .selectVisibleCard, .openSearch, .showSettings, .copy, .copyPlainText, .delete, .togglePinned, .edit, .closeWindow, .createText, .toggleRecording, .appendSearchText, .beginComposedSearchInput, .focusFirstSearchResult:
            .consume
        }
    }
}

enum PersistentPopoverInitialShowPolicy {
    static func shouldScheduleDeferredInitialShow(
        isPresented: Bool,
        isPopoverShown: Bool,
        isShowScheduled: Bool
    ) -> Bool {
        isPresented && !isPopoverShown && !isShowScheduled
    }
}

enum PersistentPopoverContentSizePolicy {
    static func shouldApply(_ size: CGSize) -> Bool {
        size.width > 0 && size.height > 0
    }
}

enum HistoryGroupAppearanceEventWindowRole {
    case hostWindow
    case popover
    case colorPanel
    case outsideApp
}

enum HistoryGroupAppearanceOutsideClickPolicy {
    static func shouldClose(
        isEnabled: Bool,
        eventWindowRole: HistoryGroupAppearanceEventWindowRole
    ) -> Bool {
        guard isEnabled else {
            return false
        }

        switch eventWindowRole {
        case .hostWindow, .outsideApp:
            return true
        case .popover, .colorPanel:
            return false
        }
    }
}

enum HistorySearchCancelPolicy {
    enum Action: Equatable {
        case clearSearch
        case closeSearchAndFocusFirstResult
    }

    static func action(hasSearchContent: Bool) -> Action {
        hasSearchContent ? .clearSearch : .closeSearchAndFocusFirstResult
    }
}

enum HistoryPreviewFollowPolicy {
    static let retryDelaysNanoseconds: [UInt64] = [
        16_000_000,
        33_000_000,
        66_000_000
    ]
}

enum HistoryDefaultSelectionPolicy {
    static func selectedID(
        orderedIDs: [ClipboardItem.ID]
    ) -> ClipboardItem.ID? {
        orderedIDs.first
    }
}

enum HistoryOpenNavigationPolicy {
    enum Action: Equatable {
        case restore
        case resetToFirst
    }

    static func action(hasUserNavigation: Bool) -> Action {
        hasUserNavigation ? .restore : .resetToFirst
    }

    static func hasMembershipChange(
        previousIDs: Set<ClipboardItem.ID>,
        currentIDs: Set<ClipboardItem.ID>
    ) -> Bool {
        previousIDs != currentIDs
    }

    static func shouldResetForMembershipChange(
        previousIDs: Set<ClipboardItem.ID>,
        currentIDs: Set<ClipboardItem.ID>,
        isUserInitiated: Bool
    ) -> Bool {
        guard hasMembershipChange(previousIDs: previousIDs, currentIDs: currentIDs),
              !isUserInitiated else {
            return false
        }

        return currentIDs.isStrictSubset(of: previousIDs)
    }
}

enum HistorySearchTokenNavigationPolicy {
    enum Direction {
        case left
        case right
    }

    static func selection(
        current: HistorySearchTokenKind?,
        direction: Direction,
        orderedKinds: [HistorySearchTokenKind]
    ) -> HistorySearchTokenKind? {
        guard !orderedKinds.isEmpty else {
            return nil
        }

        guard let current,
              let currentIndex = orderedKinds.firstIndex(of: current) else {
            return direction == .left ? orderedKinds.last : nil
        }

        switch direction {
        case .left:
            guard currentIndex > orderedKinds.startIndex else {
                return orderedKinds[currentIndex]
            }
            return orderedKinds[orderedKinds.index(before: currentIndex)]
        case .right:
            let nextIndex = orderedKinds.index(after: currentIndex)
            return nextIndex < orderedKinds.endIndex ? orderedKinds[nextIndex] : nil
        }
    }
}

enum HistoryRemovedItemSelectionPolicy {
    static func selectedID(
        removingID: ClipboardItem.ID,
        orderedIDs: [ClipboardItem.ID]
    ) -> ClipboardItem.ID? {
        guard let removedIndex = orderedIDs.firstIndex(of: removingID),
              orderedIDs.count > 1 else {
            return nil
        }

        let nextIndex = orderedIDs.index(after: removedIndex)
        if nextIndex < orderedIDs.endIndex {
            return orderedIDs[nextIndex]
        }
        return orderedIDs[orderedIDs.index(before: removedIndex)]
    }
}

enum HistorySearchResultSelectionPolicy {
    static func selectedID(
        currentSelectedID: ClipboardItem.ID?,
        resultIDs: [ClipboardItem.ID],
        isSearchActive: Bool
    ) -> ClipboardItem.ID? {
        if isSearchActive {
            return resultIDs.first
        }

        if let currentSelectedID,
           resultIDs.contains(currentSelectedID) {
            return currentSelectedID
        }

        return resultIDs.first
    }
}

enum HistoryOrdinarySelectionRestorePolicy {
    static func canRestore(
        hasPendingLatestFocus: Bool,
        hasPendingDefaultFocus: Bool,
        hasPendingPastedFocus: Bool
    ) -> Bool {
        !hasPendingLatestFocus && !hasPendingDefaultFocus && !hasPendingPastedFocus
    }
}

enum HistorySelectionRecoveryPolicy {
    static func selectedID(
        pendingPastedID: ClipboardItem.ID?,
        preferredID: ClipboardItem.ID?,
        rememberedID: ClipboardItem.ID?,
        firstID: ClipboardItem.ID?,
        containsID: (ClipboardItem.ID) -> Bool
    ) -> ClipboardItem.ID? {
        if let pendingPastedID,
           containsID(pendingPastedID) {
            return pendingPastedID
        }

        if let preferredID,
           containsID(preferredID) {
            return preferredID
        }

        if let rememberedID,
           containsID(rememberedID) {
            return rememberedID
        }

        return firstID
    }
}

enum HistoryRememberedViewportRestorePolicy {
    static func canRestore(
        didRestoreRememberedViewport: Bool,
        hasPendingLatestFocus: Bool,
        hasPendingDefaultFocus: Bool,
        hasPendingPastedFocus: Bool,
        hasRememberedSelection: Bool
    ) -> Bool {
        !didRestoreRememberedViewport &&
            hasRememberedSelection &&
            HistoryOrdinarySelectionRestorePolicy.canRestore(
                hasPendingLatestFocus: hasPendingLatestFocus,
                hasPendingDefaultFocus: hasPendingDefaultFocus,
                hasPendingPastedFocus: hasPendingPastedFocus
            )
    }
}

struct HistoryKeyboardRequest: Equatable {
    let id = UUID()
    let action: HistoryKeyboardAction
}

struct HistoryItemFocusRequest: Equatable {
    let id = UUID()
    let itemID: ClipboardItem.ID
    let resetToAll: Bool
    let reason: ClipboardItemFocusRequest.Reason?
}

struct HistoryDefaultFocusRequest: Equatable {
    let id = UUID()
    let resetToFirst: Bool
}

struct HistoryPresentationRequest: Equatable {
    let id = UUID()
    let plan: HistoryPresentationPlan
}

final class HistoryWindowInputState: ObservableObject, @unchecked Sendable {
    @MainActor static weak var currentForTextEditing: HistoryWindowInputState?
    static let windowPresentedDidChangeNotification = Notification.Name("HistoryWindowInputState.windowPresentedDidChange")

    @Published private(set) var isCommandKeyPressed = false
    @Published private(set) var request: HistoryKeyboardRequest?
    @Published private(set) var itemFocusRequest: HistoryItemFocusRequest?
    @Published private(set) var defaultFocusRequest: HistoryDefaultFocusRequest?
    @Published private(set) var presentationRequest: HistoryPresentationRequest?
    @Published private(set) var windowHideRequestID = UUID()
    @Published private(set) var windowShowFocusRequestID = UUID()
    @Published private(set) var isWindowVisible = false
    private(set) var isWindowPresented = false
    @Published private(set) var isPreviewContentActive = false
    @Published private(set) var isWindowPinnedOpen = false

    private let lock = NSLock()
    private var textInputFocused = false
    private var searchVisible = false
    private var windowVisible = false
    private var windowPresented = false
    private var openAnimationActive = false
    private var windowPinnedOpen = false
    private var presentedInputLayerActive = false
    private var appTextFirstResponderActive = false
    private var previewActive = false
    private var previewKeyWindowActive = false
    private var searchHasHandedOffFocusToCard = false
    private var searchTokenSuggestionMenuVisible = false

    var isSearchTokenSuggestionMenuVisibleSnapshot: Bool {
        lock.lock()
        defer { lock.unlock() }
        return searchTokenSuggestionMenuVisible
    }

    func setSearchTokenSuggestionMenuVisible(_ isVisible: Bool) {
        lock.lock()
        searchTokenSuggestionMenuVisible = isVisible
        lock.unlock()
    }

    var isTextInputFocusedSnapshot: Bool {
        lock.lock()
        defer { lock.unlock() }
        return textInputFocused
    }

    var isHistoryTextInputActiveSnapshot: Bool {
        lock.lock()
        defer { lock.unlock() }
        return HistoryTextInputActivityPolicy.isTextInputActive(
            stateSnapshot: textInputFocused && !searchHasHandedOffFocusToCard,
            appTextFirstResponderActive: appTextFirstResponderActive
        )
    }

    var isAnyTextInputActiveSnapshot: Bool {
        lock.lock()
        defer { lock.unlock() }
        return textInputFocused || appTextFirstResponderActive || presentedInputLayerActive
    }

    var isSearchVisibleSnapshot: Bool {
        lock.lock()
        defer { lock.unlock() }
        return searchVisible
    }

    var isWindowVisibleSnapshot: Bool {
        lock.lock()
        defer { lock.unlock() }
        return windowVisible
    }

    var isWindowPresentedSnapshot: Bool {
        lock.lock()
        defer { lock.unlock() }
        return windowPresented
    }

    var isOpenAnimationActiveSnapshot: Bool {
        lock.lock()
        defer { lock.unlock() }
        return openAnimationActive
    }

    var isWindowPinnedOpenSnapshot: Bool {
        lock.lock()
        defer { lock.unlock() }
        return windowPinnedOpen
    }

    var shouldSuppressHistoryCommandShortcutsSnapshot: Bool {
        lock.lock()
        defer { lock.unlock() }
        return (textInputFocused && !searchHasHandedOffFocusToCard) || presentedInputLayerActive
    }

    var isPreviewActiveSnapshot: Bool {
        lock.lock()
        defer { lock.unlock() }
        return previewActive && previewKeyWindowActive
    }

    func dispatch(_ action: HistoryKeyboardAction) {
        request = HistoryKeyboardRequest(action: action)
    }

    func requestItemFocus(
        _ itemID: ClipboardItem.ID,
        resetToAll: Bool,
        reason: ClipboardItemFocusRequest.Reason? = nil
    ) {
        itemFocusRequest = HistoryItemFocusRequest(itemID: itemID, resetToAll: resetToAll, reason: reason)
    }

    func requestDefaultFocus(resetToFirst: Bool) {
        defaultFocusRequest = HistoryDefaultFocusRequest(resetToFirst: resetToFirst)
    }

    func requestPresentation(_ plan: HistoryPresentationPlan) {
        presentationRequest = HistoryPresentationRequest(plan: plan)
    }

    func notifyWindowWillHide() {
        setOpenAnimationActive(false)
        setWindowPresented(false)
        setWindowVisible(false)
        windowHideRequestID = UUID()
    }

    func requestWindowHideCleanup() {
        setWindowPresented(false)
        windowHideRequestID = UUID()
    }

    func requestImmediateCardFocusOnShow() {
        setTextInputFocused(false)
        setAppTextFirstResponderActive(false)
        setSearchHasHandedOffFocusToCard(false)
        windowShowFocusRequestID = UUID()
    }

    func setCommandKeyPressed(_ isPressed: Bool) {
        guard isCommandKeyPressed != isPressed else {
            return
        }

        isCommandKeyPressed = isPressed
    }

    func setTextInputFocused(_ isFocused: Bool) {
        lock.lock()
        textInputFocused = isFocused
        if isFocused {
            searchHasHandedOffFocusToCard = false
        }
        lock.unlock()
    }

    func setSearchHasHandedOffFocusToCard(_ hasHandedOff: Bool) {
        lock.lock()
        searchHasHandedOffFocusToCard = hasHandedOff
        lock.unlock()
    }

    func setSearchVisible(_ isVisible: Bool) {
        lock.lock()
        searchVisible = isVisible
        lock.unlock()
    }

    func setWindowVisible(_ isVisible: Bool) {
        lock.lock()
        windowVisible = isVisible
        lock.unlock()

        if isWindowVisible != isVisible {
            isWindowVisible = isVisible
        }
    }

    func setWindowPresented(_ isPresented: Bool) {
        lock.lock()
        windowPresented = isPresented
        lock.unlock()

        if isWindowPresented != isPresented {
            isWindowPresented = isPresented
            NotificationCenter.default.post(
                name: Self.windowPresentedDidChangeNotification,
                object: self
            )
        }
    }

    func setOpenAnimationActive(_ isActive: Bool) {
        lock.lock()
        openAnimationActive = isActive
        lock.unlock()
    }

    func setWindowPinnedOpen(_ isPinned: Bool) {
        lock.lock()
        windowPinnedOpen = isPinned
        lock.unlock()

        if isWindowPinnedOpen != isPinned {
            isWindowPinnedOpen = isPinned
        }
    }

    func toggleWindowPinnedOpen() {
        setWindowPinnedOpen(!isWindowPinnedOpen)
    }

    func setPresentedInputLayerActive(_ isActive: Bool) {
        lock.lock()
        presentedInputLayerActive = isActive
        lock.unlock()
    }

    func setAppTextFirstResponderActive(_ isActive: Bool) {
        lock.lock()
        appTextFirstResponderActive = isActive
        lock.unlock()
    }

    func setPreviewActive(_ isActive: Bool) {
        lock.lock()
        previewActive = isActive
        lock.unlock()
    }

    func setPreviewKeyWindowActive(_ isActive: Bool) {
        lock.lock()
        previewKeyWindowActive = isActive
        let nextPreviewContentActive = previewActive && previewKeyWindowActive
        lock.unlock()

        if isPreviewContentActive != nextPreviewContentActive {
            isPreviewContentActive = nextPreviewContentActive
        }
    }

    func resetTransientState() {
        setCommandKeyPressed(false)
        setTextInputFocused(false)
        setSearchVisible(false)
        setOpenAnimationActive(false)
        setWindowVisible(false)
        setWindowPresented(false)
        setWindowPinnedOpen(false)
        setPresentedInputLayerActive(false)
        setAppTextFirstResponderActive(false)
        setPreviewActive(false)
        setPreviewKeyWindowActive(false)
        setSearchTokenSuggestionMenuVisible(false)
        if isPreviewContentActive {
            isPreviewContentActive = false
        }
    }
}
