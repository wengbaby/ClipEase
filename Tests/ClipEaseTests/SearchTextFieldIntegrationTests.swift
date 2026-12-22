import AppKit
import Foundation
import SwiftUI
import Testing
@testable import ClipEase

@MainActor
@Test func searchTextFieldCoordinatorSyncsTokensCommitsTextAndRoutesEditingCommands() async throws {
    let state = SearchTextFieldIntegrationState()
    let token = HistorySearchToken(kind: .type(.text), title: "文字", iconFileName: nil)
    let representable = state.representable(tokens: [token], selectedTokenKind: token.kind)
    let coordinator = representable.makeCoordinator()
    let scrollView = SearchTextField.InlineSearchScrollView()
    let textView = scrollView.inlineTextView
    textView.delegate = coordinator
    textView.coordinator = coordinator
    coordinator.textView = textView

    coordinator.applyState(to: textView, forceTextSync: true)
    #expect(textView.textStorage?.length == 1)
    #expect(textView.trailingText == "")

    // 模拟在末尾输入文字，60ms 防抖提交到 binding，且不破坏前导 token。
    textView.insertText("窗口", replacementRange: NSRange(location: 1, length: 0))
    for _ in 0..<200 where state.text != "窗口" {
        try await Task.sleep(nanoseconds: 10_000_000)
    }
    #expect(state.text == "窗口")
    #expect(textView.tokenCount == 1)
    #expect(textView.trailingText == "窗口")

    // 左右键与退格键路由
    textView.setSelectedRange(NSRange(location: 1, length: 0))
    #expect(coordinator.routeCommand(#selector(NSResponder.moveLeft(_:)), textView: textView))
    #expect(state.previousTokenCount == 1)
    #expect(coordinator.routeCommand(#selector(NSResponder.moveRight(_:)), textView: textView))
    #expect(state.nextTokenCount == 1)
    #expect(coordinator.routeCommand(#selector(NSResponder.deleteBackward(_:)), textView: textView))
    #expect(state.deleteTokenCount == 1)
    #expect(coordinator.routeCommand(#selector(NSResponder.insertNewline(_:)), textView: textView))
    #expect(state.enterCount == 1)
    #expect(coordinator.routeCommand(#selector(NSResponder.cancelOperation(_:)), textView: textView))
    #expect(state.cancelCount == 1)

    // Cmd+A 全选连 token 一起覆盖：必须通知 selectionLength > 0（以隐藏联想），退格触发清空全部
    textView.selectAll(nil)
    #expect(textView.selectedRange() == NSRange(location: 0, length: textView.textStorage?.length ?? 0))
    coordinator.notifySuggestionContext(in: textView)
    #expect((state.lastSelectionLength ?? 0) > 0)
    #expect(coordinator.routeCommand(#selector(NSResponder.deleteBackward(_:)), textView: textView))
    #expect(state.clearAllCount == 1)

    // Cmd+A 全选后直接输入文字触发 replaceAll
    textView.selectAll(nil)
    textView.insertText("新词", replacementRange: textView.selectedRange())
    #expect(state.replacedAllText == "新词")
}

@MainActor
@Test func searchTextFieldProtectsIMECompositionAcrossConsecutiveChineseWords() async throws {
    let state = SearchTextFieldIntegrationState()
    let token = HistorySearchToken(kind: .type(.image), title: "图片", iconFileName: nil)
    let representable = state.representable(
        tokens: [token],
        selectedTokenKind: token.kind,
        isSuggestionMenuVisible: true
    )
    let coordinator = representable.makeCoordinator()
    let scrollView = SearchTextField.InlineSearchScrollView()
    let textView = scrollView.inlineTextView
    textView.delegate = coordinator
    textView.coordinator = coordinator
    coordinator.textView = textView
    coordinator.applyState(to: textView, forceTextSync: true)

    // 第 1 字「新」上屏后 60ms 内立即进入第 2 字「nian」组合态：
    // 组合态中即使 selectedTokenKind 变化调用 applyState，也绝不能摧毁 markedRange。
    textView.insertText("新", replacementRange: NSRange(location: 1, length: 0))
    textView.setMarkedText("n", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
    textView.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
    #expect(textView.hasMarkedText())
    // 进入组合态时应主动通知关闭已打开的联想菜单
    #expect(state.lastHasMarkedText == true)

    // 模拟外部状态变更触发 applyState
    coordinator.parent = state.representable(tokens: [token], selectedTokenKind: nil, isSuggestionMenuVisible: false)
    coordinator.applyState(to: textView, forceTextSync: false)
    #expect(textView.hasMarkedText())

    // 等待超过 60ms 防抖窗口，确认旧 textCommitTask 不会回写打断组合态
    try await Task.sleep(nanoseconds: 90_000_000)
    #expect(textView.hasMarkedText())
    #expect(state.text == "")

    // 组合态下 routeCommand 绝不劫持 Enter / Tab / Arrow / Esc
    #expect(!coordinator.routeCommand(#selector(NSResponder.insertNewline(_:)), textView: textView))
    #expect(!coordinator.routeCommand(#selector(NSResponder.moveDown(_:)), textView: textView))
    #expect(!coordinator.routeCommand(#selector(NSResponder.cancelOperation(_:)), textView: textView))
    #expect(state.enterCount == 0)
    #expect(state.suggestionAcceptCount == 0)

    textView.setMarkedText("nian", selectedRange: NSRange(location: 4, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
    textView.insertText("年", replacementRange: NSRange(location: NSNotFound, length: 0))
    #expect(!textView.hasMarkedText())
    #expect(textView.trailingText == "新年")
}

@MainActor
@Test func searchTextFieldRoutesSuggestionCommandsWhenMenuVisibleAndNotComposing() {
    let state = SearchTextFieldIntegrationState()
    let token = HistorySearchToken(kind: .type(.image), title: "图片", iconFileName: nil)
    let representable = state.representable(
        tokens: [token],
        selectedTokenKind: nil,
        isSuggestionMenuVisible: true
    )
    let coordinator = representable.makeCoordinator()
    let scrollView = SearchTextField.InlineSearchScrollView()
    let textView = scrollView.inlineTextView
    textView.delegate = coordinator
    textView.coordinator = coordinator
    coordinator.textView = textView
    coordinator.applyState(to: textView, forceTextSync: true)

    #expect(coordinator.routeCommand(#selector(NSResponder.moveDown(_:)), textView: textView))
    #expect(coordinator.routeCommand(#selector(NSResponder.moveUp(_:)), textView: textView))
    #expect(state.suggestionMoves == [1, -1])
    #expect(coordinator.routeCommand(#selector(NSResponder.insertNewline(_:)), textView: textView))
    #expect(coordinator.routeCommand(#selector(NSResponder.insertTab(_:)), textView: textView))
    #expect(state.suggestionAcceptCount == 2)
    #expect(coordinator.routeCommand(#selector(NSResponder.cancelOperation(_:)), textView: textView))
    #expect(state.suggestionDismissCount == 1)
}

@MainActor
@Test func searchTokenAttachmentCellComputesCloseHitRectInsideCapsule() {
    let token = HistorySearchToken(kind: .type(.text), title: "文字", iconFileName: nil)
    let attachment = SearchTokenAttachment(token: token, isSelected: false, textFont: .systemFont(ofSize: 13))
    let cell = attachment.attachmentCell as! SearchTokenAttachmentCell
    let size = cell.cellSize()
    let cellFrame = NSRect(origin: .zero, size: size)
    let capsule = cell.capsuleRect(in: cellFrame)
    let closeRect = cell.closeButtonRect(in: cellFrame)

    #expect(size.height == SearchTokenAttachmentCell.capsuleHeight)
    #expect(capsule.contains(NSPoint(x: closeRect.midX, y: closeRect.midY)))
    #expect(!closeRect.contains(NSPoint(x: capsule.minX + 6, y: capsule.midY)))
}

@MainActor
@Test func searchTextFieldClearsSynchronouslyWhenStartingCompositionOverFullSelection() {
    let state = SearchTextFieldIntegrationState()
    let token = HistorySearchToken(kind: .sourceApp("微信"), title: "微信", iconFileName: nil)
    let representable = state.representable(tokens: [token], selectedTokenKind: nil, isSuggestionMenuVisible: true)
    let coordinator = representable.makeCoordinator()
    let scrollView = SearchTextField.InlineSearchScrollView()
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 240, height: 34),
        styleMask: [.borderless],
        backing: .buffered,
        defer: false
    )
    window.contentView = scrollView
    let textView = scrollView.inlineTextView
    textView.delegate = coordinator
    textView.coordinator = coordinator
    coordinator.textView = textView
    coordinator.applyState(to: textView, forceTextSync: true)

    // 先输入文字确认 undo 栈已在 applyState 后被清空
    textView.insertText("旧词", replacementRange: NSRange(location: 1, length: 0))
    #expect(textView.undoManager?.canUndo == true)
    coordinator.applyState(to: textView, forceTextSync: true)
    #expect(textView.undoManager?.canUndo == false)

    // 全选覆盖全部 token 后直接进入中文组合态：必须同步清空旧 token、保留首拼音字母且通知关闭联想
    textView.selectAll(nil)
    textView.setMarkedText("n", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
    #expect(state.clearAllCount == 1)
    #expect(textView.hasMarkedText())
    #expect(textView.tokenCount == 0)
    #expect(textView.trailingText == "n")
    #expect(coordinator.skipNextForceTextSyncForComposition == true)
    #expect(state.lastHasMarkedText == true)
}

@MainActor
@Test func searchTextFieldDeleteRoutingRespectsDebounceWindowAndDeleteForward() {
    let state = SearchTextFieldIntegrationState()
    let token = HistorySearchToken(kind: .sourceApp("微信"), title: "微信", iconFileName: nil)
    // 模拟 60ms 防抖窗口内：parent.text 仍为 ""，但 textView 中已输入 "a"
    let representable = state.representable(tokens: [token], selectedTokenKind: nil)
    let coordinator = representable.makeCoordinator()
    let scrollView = SearchTextField.InlineSearchScrollView()
    let textView = scrollView.inlineTextView
    textView.delegate = coordinator
    textView.coordinator = coordinator
    coordinator.textView = textView
    coordinator.applyState(to: textView, forceTextSync: true)

    textView.insertText("a", replacementRange: NSRange(location: 1, length: 0))
    textView.setSelectedRange(NSRange(location: 2, length: 0))
    // 退格在 "a" 后应交还 NSTextView 删 "a"，不得误选/误删 token
    #expect(!coordinator.routeCommand(#selector(NSResponder.deleteBackward(_:)), textView: textView))
    #expect(state.deleteTokenCount == 0)

    // 光标回到文字起点时，向前删除 Delete 应交还 NSTextView 删 "a"，不得误删左侧 token
    textView.setSelectedRange(NSRange(location: 1, length: 0))
    #expect(!coordinator.routeCommand(#selector(NSResponder.deleteForward(_:)), textView: textView))
    #expect(state.deleteTokenCount == 0)

    // 同位置退格 Backspace 才选中/删除左侧 token
    #expect(coordinator.routeCommand(#selector(NSResponder.deleteBackward(_:)), textView: textView))
    #expect(state.deleteTokenCount == 1)
}

@MainActor
@Test func searchTextFieldPerformKeyEquivalentIgnoresUnfocusedTextView() {
    let state = SearchTextFieldIntegrationState()
    let token = HistorySearchToken(kind: .type(.text), title: "文字", iconFileName: nil)
    let representable = state.representable(tokens: [token], selectedTokenKind: nil)
    let coordinator = representable.makeCoordinator()
    let scrollView = SearchTextField.InlineSearchScrollView()
    let textView = scrollView.inlineTextView
    textView.delegate = coordinator
    textView.coordinator = coordinator
    coordinator.textView = textView
    coordinator.applyState(to: textView, forceTextSync: true)

    // 未挂入窗口（window?.firstResponder !== textView）时，Option+A 不得被吞掉也不得抢焦点
    let optionA = NSEvent.keyEvent(
        with: .keyDown,
        location: .zero,
        modifierFlags: [.option],
        timestamp: 0,
        windowNumber: 0,
        context: nil,
        characters: "å",
        charactersIgnoringModifiers: "a",
        isARepeat: false,
        keyCode: KeyCode.a
    )!
    #expect(!textView.performKeyEquivalent(with: optionA))
    #expect(state.focusChanges.isEmpty)
}

@MainActor
@Test func searchTextFieldDoesNotLoseNewlyCommittedChineseTextAfterCompositionOrStaleParentSync() async throws {
    let state = SearchTextFieldIntegrationState()
    let representable = state.representable(tokens: [], selectedTokenKind: nil)
    let coordinator = representable.makeCoordinator()
    let scrollView = SearchTextField.InlineSearchScrollView()
    let textView = scrollView.inlineTextView
    textView.delegate = coordinator
    textView.coordinator = coordinator
    coordinator.textView = textView
    coordinator.applyState(to: textView, forceTextSync: true)

    // 1. 「新」上屏后 60ms 内立即进入「n」组合态，触发 textCommitTask 取消；
    // 组合态期间外部状态变更触发 applyState（置 pendingStateSyncAfterComposition = true）。
    textView.insertText("新", replacementRange: NSRange(location: 0, length: 0))
    textView.setMarkedText("n", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
    coordinator.applyState(to: textView, forceTextSync: false)

    // 上屏「年」（退出组合态）：pendingStateSyncAfterComposition 绝不能用旧 parent.text ("") 抹掉「新年」。
    textView.insertText("年", replacementRange: NSRange(location: NSNotFound, length: 0))
    #expect(!textView.hasMarkedText())
    #expect(textView.trailingText == "新年")

    // 2. 等待 60ms 提交完成后，模拟 SwiftUI 滞后传入旧 parent.text ("")。
    for _ in 0..<200 where state.text != "新年" {
        try await Task.sleep(nanoseconds: 10_000_000)
    }
    #expect(state.text == "新年")
    let staleState = SearchTextFieldIntegrationState()
    staleState.text = ""
    coordinator.parent = staleState.representable(tokens: [], selectedTokenKind: nil)
    coordinator.applyState(to: textView, forceTextSync: false)
    #expect(textView.trailingText == "新年")

    // 3. SwiftUI 追上「新年」后，外部非强制清空应正常同步。
    coordinator.parent = state.representable(tokens: [], selectedTokenKind: nil)
    coordinator.applyState(to: textView, forceTextSync: false)
    state.text = ""
    coordinator.parent = state.representable(tokens: [], selectedTokenKind: nil)
    coordinator.applyState(to: textView, forceTextSync: false)
    #expect(textView.trailingText == "")
}

@MainActor
@Test func searchTextFieldTokenClickSelectsKeepsSelectedAndNonTokenMisses() throws {
    let state = SearchTextFieldIntegrationState()
    let tokens = [
        HistorySearchToken(kind: .type(.text), title: "文字", iconFileName: nil),
        HistorySearchToken(kind: .type(.image), title: "图片", iconFileName: nil)
    ]
    let representable = state.representable(tokens: tokens, selectedTokenKind: nil)
    let coordinator = representable.makeCoordinator()
    let scrollView = SearchTextField.InlineSearchScrollView(frame: NSRect(x: 0, y: 0, width: 320, height: 28))
    let textView = scrollView.inlineTextView
    textView.delegate = coordinator
    textView.coordinator = coordinator
    coordinator.textView = textView
    coordinator.applyState(to: textView, forceTextSync: true)
    scrollView.updateVerticalCentering()

    let layoutManager = try #require(textView.layoutManager)
    let textContainer = try #require(textView.textContainer)
    let storage = try #require(textView.textStorage)
    layoutManager.ensureLayout(for: textContainer)
    let origin = textView.textContainerOrigin
    let firstGlyphRange = layoutManager.glyphRange(forCharacterRange: NSRange(location: 0, length: 1), actualCharacterRange: nil)
    var firstRect = layoutManager.boundingRect(forGlyphRange: firstGlyphRange, in: textContainer)
    firstRect.origin.x += origin.x
    firstRect.origin.y += origin.y
    let firstAttachment = try #require(storage.attribute(.attachment, at: 0, effectiveRange: nil) as? SearchTokenAttachment)
    let firstCell = try #require(firstAttachment.attachmentCell as? SearchTokenAttachmentCell)
    let capsule = firstCell.capsuleRect(in: firstRect)
    let closeRect = firstCell.closeButtonRect(in: firstRect)

    // 1. 点击第 1 个 token 本体 -> 选中该 token
    let bodyPoint = NSPoint(x: capsule.minX + 10, y: capsule.midY)
    #expect(textView.handleTokenClickIfHit(at: bodyPoint))
    #expect(state.selectedTokenHistory == [.type(.text)])

    // 同步选中状态后再次点击同一 token -> 保持选中，不取消
    coordinator.parent = state.representable(tokens: tokens, selectedTokenKind: .type(.text))
    coordinator.applyState(to: textView, forceTextSync: false)
    #expect(textView.handleTokenClickIfHit(at: bodyPoint))
    #expect(state.selectedTokenHistory == [.type(.text)])

    // 2. 点击关闭按钮区域 -> 触发删除 token
    let closePoint = NSPoint(x: closeRect.midX, y: closeRect.midY)
    #expect(textView.handleTokenClickIfHit(at: closePoint))
    #expect(state.removedTokens.map(\.kind) == [.type(.text)])

    // 3. 点击右侧空白文本区域 -> 未命中 token，交由 mouseDown 取消选中
    let blankPoint = NSPoint(x: 280, y: capsule.midY)
    #expect(!textView.handleTokenClickIfHit(at: blankPoint))
}

@MainActor
private final class SearchTextFieldIntegrationState {
    var text = ""
    var isFocused = true
    var isComposing = false
    var pendingEvent: HistoryKeyboardPendingTextInputEvent?
    var focusChanges: [Bool] = []
    var enterCount = 0
    var deleteTokenCount = 0
    var removedTokens: [HistorySearchToken] = []
    var selectedTokenHistory: [HistorySearchTokenKind?] = []
    var clearAllCount = 0
    var replacedAllText: String?
    var previousTokenCount = 0
    var nextTokenCount = 0
    var cancelCount = 0
    var suggestionMoves: [Int] = []
    var suggestionAcceptCount = 0
    var suggestionDismissCount = 0
    var lastSelectionLength: Int?
    var lastHasMarkedText: Bool?

    func representable(
        tokens: [HistorySearchToken],
        selectedTokenKind: HistorySearchTokenKind?,
        isSuggestionMenuVisible: Bool = false
    ) -> SearchTextField {
        SearchTextField(
            text: Binding(get: { self.text }, set: { self.text = $0 }),
            isFocused: Binding(get: { self.isFocused }, set: { self.isFocused = $0 }),
            isComposing: Binding(get: { self.isComposing }, set: { self.isComposing = $0 }),
            pendingComposedInputEvent: Binding(get: { self.pendingEvent }, set: { self.pendingEvent = $0 }),
            tokens: tokens,
            focusRequestID: 1,
            searchHasHandedOffFocusToCard: false,
            hasSearchResult: true,
            selectedTokenKind: selectedTokenKind,
            isSuggestionMenuVisible: isSuggestionMenuVisible,
            textColor: .labelColor,
            font: .systemFont(ofSize: 13),
            onFocusChanged: { self.focusChanges.append($0) },
            onEnterFirstResult: { self.enterCount += 1 },
            onDeleteLastToken: { self.deleteTokenCount += 1 },
            onRemoveToken: { self.removedTokens.append($0) },
            onSelectToken: { self.selectedTokenHistory.append($0) },
            onClearAll: { self.clearAllCount += 1 },
            onReplaceAllWithText: { self.replacedAllText = $0 },
            onMoveToPreviousToken: { self.previousTokenCount += 1 },
            onMoveToNextToken: { self.nextTokenCount += 1 },
            onCancel: { self.cancelCount += 1 },
            onMoveSuggestionSelection: { delta in
                self.suggestionMoves.append(delta)
                return true
            },
            onAcceptSuggestion: {
                self.suggestionAcceptCount += 1
                return true
            },
            onDismissSuggestions: {
                self.suggestionDismissCount += 1
                return true
            },
            onSuggestionContextChanged: { _, _, selectionLength, hasMarkedText in
                self.lastSelectionLength = selectionLength
                self.lastHasMarkedText = hasMarkedText
            }
        )
    }
}
