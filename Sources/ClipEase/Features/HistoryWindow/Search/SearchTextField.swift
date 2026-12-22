import SwiftUI
import AppKit

struct SearchTextField: NSViewRepresentable {
    static let textCommitDelayNanoseconds: UInt64 = 60_000_000

    @Binding var text: String
    @Binding var isFocused: Bool
    @Binding var isComposing: Bool
    @Binding var pendingComposedInputEvent: HistoryKeyboardPendingTextInputEvent?
    let tokens: [HistorySearchToken]
    let focusRequestID: Int
    let forceTextSyncRevision: Int
    let searchHasHandedOffFocusToCard: Bool
    let hasSearchResult: Bool
    let selectedTokenKind: HistorySearchTokenKind?
    let isSuggestionMenuVisible: Bool
    let textColor: NSColor
    let font: NSFont
    let onFocusChanged: (Bool) -> Void
    let onEnterFirstResult: () -> Void
    let onDeleteLastToken: () -> Void
    let onRemoveToken: (HistorySearchToken) -> Void
    let onSelectToken: (HistorySearchTokenKind?) -> Void
    let onClearAll: () -> Void
    let onReplaceAllWithText: (String) -> Void
    let onMoveToPreviousToken: () -> Void
    let onMoveToNextToken: () -> Void
    let onCancel: () -> Void
    let onMoveSuggestionSelection: (Int) -> Bool
    let onAcceptSuggestion: () -> Bool
    let onDismissSuggestions: () -> Bool
    let onSuggestionContextChanged: (String, Int, Int, Bool) -> Void

    init(
        text: Binding<String>,
        isFocused: Binding<Bool>,
        isComposing: Binding<Bool>,
        pendingComposedInputEvent: Binding<HistoryKeyboardPendingTextInputEvent?>,
        tokens: [HistorySearchToken] = [],
        focusRequestID: Int,
        forceTextSyncRevision: Int = 0,
        searchHasHandedOffFocusToCard: Bool,
        hasSearchResult: Bool,
        selectedTokenKind: HistorySearchTokenKind?,
        isSuggestionMenuVisible: Bool = false,
        textColor: NSColor,
        font: NSFont,
        onFocusChanged: @escaping (Bool) -> Void,
        onEnterFirstResult: @escaping () -> Void,
        onDeleteLastToken: @escaping () -> Void,
        onRemoveToken: @escaping (HistorySearchToken) -> Void = { _ in },
        onSelectToken: @escaping (HistorySearchTokenKind?) -> Void = { _ in },
        onClearAll: @escaping () -> Void = {},
        onReplaceAllWithText: @escaping (String) -> Void = { _ in },
        onMoveToPreviousToken: @escaping () -> Void,
        onMoveToNextToken: @escaping () -> Void,
        onCancel: @escaping () -> Void,
        onMoveSuggestionSelection: @escaping (Int) -> Bool = { _ in false },
        onAcceptSuggestion: @escaping () -> Bool = { false },
        onDismissSuggestions: @escaping () -> Bool = { false },
        onSuggestionContextChanged: @escaping (String, Int, Int, Bool) -> Void = { _, _, _, _ in }
    ) {
        self._text = text
        self._isFocused = isFocused
        self._isComposing = isComposing
        self._pendingComposedInputEvent = pendingComposedInputEvent
        self.tokens = tokens
        self.focusRequestID = focusRequestID
        self.forceTextSyncRevision = forceTextSyncRevision
        self.searchHasHandedOffFocusToCard = searchHasHandedOffFocusToCard
        self.hasSearchResult = hasSearchResult
        self.selectedTokenKind = selectedTokenKind
        self.isSuggestionMenuVisible = isSuggestionMenuVisible
        self.textColor = textColor
        self.font = font
        self.onFocusChanged = onFocusChanged
        self.onEnterFirstResult = onEnterFirstResult
        self.onDeleteLastToken = onDeleteLastToken
        self.onRemoveToken = onRemoveToken
        self.onSelectToken = onSelectToken
        self.onClearAll = onClearAll
        self.onReplaceAllWithText = onReplaceAllWithText
        self.onMoveToPreviousToken = onMoveToPreviousToken
        self.onMoveToNextToken = onMoveToNextToken
        self.onCancel = onCancel
        self.onMoveSuggestionSelection = onMoveSuggestionSelection
        self.onAcceptSuggestion = onAcceptSuggestion
        self.onDismissSuggestions = onDismissSuggestions
        self.onSuggestionContextChanged = onSuggestionContextChanged
    }

    func makeNSView(context: Context) -> InlineSearchScrollView {
        let scrollView = InlineSearchScrollView()
        let textView = scrollView.inlineTextView
        textView.delegate = context.coordinator
        textView.coordinator = context.coordinator
        textView.font = font
        textView.textColor = textColor
        textView.insertionPointColor = textColor
        textView.typingAttributes = [
            .font: font,
            .foregroundColor: textColor
        ]
        context.coordinator.textView = textView
        context.coordinator.applyState(to: textView, forceTextSync: true)
        return scrollView
    }

    func updateNSView(_ nsView: InlineSearchScrollView, context: Context) {
        context.coordinator.parent = self
        let textView = nsView.inlineTextView
        textView.coordinator = context.coordinator
        context.coordinator.textView = textView

        var forceTextSync = context.coordinator.handledForceTextSyncRevision != forceTextSyncRevision
        if forceTextSync {
            context.coordinator.handledForceTextSyncRevision = forceTextSyncRevision
            if context.coordinator.skipNextForceTextSyncForComposition {
                context.coordinator.skipNextForceTextSyncForComposition = false
                // 全选清空已在 setMarkedText 同步完成，跳过本次 forceTextSync 避免 unmarkText 吞掉首拼音字母。
                if textView.hasMarkedText() && tokens.isEmpty && text.isEmpty {
                    forceTextSync = false
                }
            }
        }
        context.coordinator.applyState(to: textView, forceTextSync: forceTextSync)
        nsView.updateVerticalCentering()

        let hasMarkedText = textView.hasMarkedText()
        if searchHasHandedOffFocusToCard {
            if textView.window?.firstResponder === textView {
                textView.window?.makeFirstResponder(nil)
            }
        } else if isFocused {
            if textView.window?.firstResponder !== textView {
                textView.window?.makeFirstResponder(textView)
            }
            if context.coordinator.handledFocusRequestID != focusRequestID {
                context.coordinator.handledFocusRequestID = focusRequestID
                if !hasMarkedText && selectedTokenKind == nil {
                    context.coordinator.moveInsertionPointToEndSoon(in: textView)
                }
            }
            context.coordinator.consumePendingComposedInputEventSoon(in: textView)
        } else if textView.window?.firstResponder === textView {
            textView.window?.makeFirstResponder(nil)
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    @MainActor
    final class InlineSearchScrollView: NSScrollView {
        let inlineTextView: InlineSearchTextView

        override init(frame frameRect: NSRect) {
            let textStorage = NSTextStorage()
            let layoutManager = NSLayoutManager()
            let textContainer = NSTextContainer(
                size: NSSize(width: CGFloat.greatestFiniteMagnitude, height: 28)
            )
            textContainer.widthTracksTextView = false
            textContainer.heightTracksTextView = false
            textContainer.lineFragmentPadding = 0
            textContainer.maximumNumberOfLines = 1
            layoutManager.addTextContainer(textContainer)
            textStorage.addLayoutManager(layoutManager)

            inlineTextView = InlineSearchTextView(frame: .zero, textContainer: textContainer)
            super.init(frame: frameRect)

            drawsBackground = false
            borderType = .noBorder
            hasHorizontalScroller = false
            hasVerticalScroller = false
            autohidesScrollers = true
            scrollerStyle = .overlay
            documentView = inlineTextView
        }

        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override func layout() {
            super.layout()
            updateVerticalCentering()
        }

        func updateVerticalCentering() {
            // 组合态期间跳过容器尺寸重写，避免打扰搜狗等 IMK 输入法候选框几何查询。
            if inlineTextView.hasMarkedText() {
                return
            }
            let viewHeight = max(24, contentView.bounds.height)
            let font = inlineTextView.font ?? .systemFont(ofSize: 13)
            let contentHeight = max(SearchTokenAttachmentCell.capsuleHeight, ceil(font.ascender - font.descender))
            let insetY = max(0, (viewHeight - contentHeight) / 2)
            let desiredInset = NSSize(width: 0, height: insetY)
            if inlineTextView.textContainerInset != desiredInset {
                inlineTextView.textContainerInset = desiredInset
            }
            if abs(inlineTextView.frame.height - viewHeight) > 0.5 {
                var frame = inlineTextView.frame
                frame.size.height = viewHeight
                frame.size.width = max(contentView.bounds.width, frame.width)
                inlineTextView.frame = frame
            }
            let desiredMinSize = NSSize(width: contentView.bounds.width, height: viewHeight)
            if inlineTextView.minSize != desiredMinSize {
                inlineTextView.minSize = desiredMinSize
            }
            let desiredMaxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: viewHeight)
            if inlineTextView.maxSize != desiredMaxSize {
                inlineTextView.maxSize = desiredMaxSize
            }
            let desiredContainerSize = NSSize(
                width: CGFloat.greatestFiniteMagnitude,
                height: contentHeight
            )
            if let textContainer = inlineTextView.textContainer,
               textContainer.containerSize != desiredContainerSize {
                textContainer.containerSize = desiredContainerSize
            }
        }

        override func scrollWheel(with event: NSEvent) {
            let delta = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY)
                ? event.scrollingDeltaX
                : event.scrollingDeltaY
            guard delta != 0 else {
                super.scrollWheel(with: event)
                return
            }
            let maxOffset = max(0, inlineTextView.frame.width - contentView.bounds.width)
            guard maxOffset > 0 else {
                super.scrollWheel(with: event)
                return
            }
            var origin = contentView.bounds.origin
            origin.x = min(maxOffset, max(0, origin.x - delta))
            contentView.scroll(to: origin)
            reflectScrolledClipView(contentView)
        }
    }

    @MainActor
    final class InlineSearchTextView: NSTextView {
        weak var coordinator: Coordinator?

        override init(frame frameRect: NSRect, textContainer container: NSTextContainer?) {
            super.init(frame: frameRect, textContainer: container)
            isEditable = true
            isSelectable = true
            isRichText = false
            importsGraphics = false
            allowsUndo = true
            drawsBackground = false
            focusRingType = .none
            isHorizontallyResizable = true
            isVerticallyResizable = false
            usesFindBar = false
            isAutomaticQuoteSubstitutionEnabled = false
            isAutomaticDashSubstitutionEnabled = false
            isAutomaticTextReplacementEnabled = false
            isAutomaticSpellingCorrectionEnabled = false
            isContinuousSpellCheckingEnabled = false
            isGrammarCheckingEnabled = false
            isAutomaticTextCompletionEnabled = false
            smartInsertDeleteEnabled = false
            isAutomaticLinkDetectionEnabled = false
            isAutomaticDataDetectionEnabled = false
            selectedTextAttributes = [
                .backgroundColor: NSColor.selectedTextBackgroundColor,
                .foregroundColor: NSColor.selectedTextColor
            ]
        }

        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override var acceptsFirstResponder: Bool {
            true
        }

        var tokenCount: Int {
            coordinator?.currentTokens.count ?? 0
        }

        var trailingText: String {
            guard let storage = textStorage else {
                return ""
            }
            let count = min(tokenCount, storage.length)
            return (storage.string as NSString).substring(from: count)
        }

        override func becomeFirstResponder() -> Bool {
            let result = super.becomeFirstResponder()
            if result {
                coordinator?.parent.onFocusChanged(true)
            }
            return result
        }

        override func resignFirstResponder() -> Bool {
            let result = super.resignFirstResponder()
            if result {
                coordinator?.handleDidEndEditing()
            }
            return result
        }

        override func keyDown(with event: NSEvent) {
            guard HistoryInputFocusCoordinator().shouldRestoreSearchTextFieldFocus(
                searchHasHandedOffFocusToCard: coordinator?.parent.searchHasHandedOffFocusToCard ?? false
            ) else {
                if event.keyCode == KeyCode.space {
                    HistoryWindowInputState.currentForTextEditing?.dispatch(.togglePreview)
                    return
                }
                super.keyDown(with: event)
                return
            }

            // 仅在尚未聚焦或刚从卡片交接回时才同步聚焦状态，避免每次按键都触发 SwiftUI 重绘干扰 IME。
            if let parent = coordinator?.parent,
               !parent.isFocused || parent.searchHasHandedOffFocusToCard {
                parent.onFocusChanged(true)
            }
            super.keyDown(with: event)
        }

        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            guard window?.firstResponder === self else {
                return super.performKeyEquivalent(with: event)
            }
            guard HistoryInputFocusCoordinator().shouldRestoreSearchTextFieldFocus(
                searchHasHandedOffFocusToCard: coordinator?.parent.searchHasHandedOffFocusToCard ?? false
            ) else {
                return super.performKeyEquivalent(with: event)
            }

            if let parent = coordinator?.parent,
               !parent.isFocused || parent.searchHasHandedOffFocusToCard {
                parent.onFocusChanged(true)
            }

            let hasCommand = event.modifierFlags.contains(.command)
            let hasOptionOnly = event.modifierFlags.contains(.option)
                && !event.modifierFlags.contains(.control)
                && !hasCommand

            // 支持 Cmd+A，同时兼容外接键盘习惯的 Option+A (Alt+A) 全选全部 token 与文字。
            if (hasCommand || hasOptionOnly) && event.keyCode == KeyCode.a {
                selectAll(nil)
                return true
            }

            guard hasCommand else {
                return super.performKeyEquivalent(with: event)
            }

            switch event.keyCode {
            case KeyCode.c:
                copy(nil)
                return true
            case KeyCode.x:
                cut(nil)
                return true
            case KeyCode.v:
                paste(nil)
                return true
            case KeyCode.z:
                if event.modifierFlags.contains(.shift) {
                    undoManager?.redo()
                } else {
                    undoManager?.undo()
                }
                return true
            default:
                return super.performKeyEquivalent(with: event)
            }
        }

        override func selectAll(_ sender: Any?) {
            let totalLength = textStorage?.length ?? 0
            setSelectedRange(NSRange(location: 0, length: totalLength))
            if coordinator?.parent.selectedTokenKind != nil {
                coordinator?.parent.onSelectToken(nil)
            }
            needsDisplay = true
        }

        override func copy(_ sender: Any?) {
            let selected = selectedPlainText()
            guard !selected.isEmpty else {
                return
            }
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(selected, forType: .string)
        }

        override func cut(_ sender: Any?) {
            let range = selectedRange()
            guard range.length > 0 else {
                return
            }
            copy(sender)
            if range.location == 0 && range.length >= tokenCount && tokenCount > 0 {
                coordinator?.parent.onClearAll()
                return
            }
            let safeLocation = max(range.location, tokenCount)
            let safeLength = max(0, range.location + range.length - safeLocation)
            if safeLength > 0, shouldChangeText(in: NSRange(location: safeLocation, length: safeLength), replacementString: "") {
                textStorage?.replaceCharacters(in: NSRange(location: safeLocation, length: safeLength), with: "")
                didChangeText()
            }
        }

        override func paste(_ sender: Any?) {
            guard let pasted = NSPasteboard.general.string(forType: .string), !pasted.isEmpty else {
                return
            }
            let sanitized = pasted
                .replacingOccurrences(of: "\n", with: " ")
                .replacingOccurrences(of: "\r", with: " ")
            insertText(sanitized, replacementRange: selectedRange())
        }

        private func selectedPlainText() -> String {
            guard let storage = textStorage else {
                return ""
            }
            let range = selectedRange()
            guard range.length > 0, range.location + range.length <= storage.length else {
                return ""
            }
            return (storage.string as NSString)
                .substring(with: range)
                .replacingOccurrences(of: "\u{FFFC}", with: "")
        }

        override func mouseDown(with event: NSEvent) {
            window?.makeFirstResponder(self)
            let point = convert(event.locationInWindow, from: nil)

            if handleTokenClickIfHit(at: point) {
                return
            }

            if coordinator?.parent.selectedTokenKind != nil {
                coordinator?.parent.onSelectToken(nil)
            }
            super.mouseDown(with: event)

            // 若点击落在 token 与文本交界左侧，自动把光标修正到文字区起点。
            let currentSelection = selectedRange()
            if currentSelection.length == 0 && currentSelection.location < tokenCount {
                setSelectedRange(NSRange(location: tokenCount, length: 0))
            }
        }

        @discardableResult
        func handleTokenClickIfHit(at point: NSPoint) -> Bool {
            guard let hit = hitTestToken(at: point) else {
                return false
            }

            if hit.isCloseButton {
                coordinator?.parent.onRemoveToken(hit.token)
            } else {
                // 点击 token 保持选中态（仅点击非 token 位置时取消选中）。
                if coordinator?.parent.selectedTokenKind != hit.token.kind {
                    coordinator?.parent.onSelectToken(hit.token.kind)
                } else if let parent = coordinator?.parent,
                          !parent.isFocused || parent.searchHasHandedOffFocusToCard {
                    parent.onFocusChanged(true)
                }
                scrollRangeToVisible(NSRange(location: hit.index, length: 1))
            }
            return true
        }

        private func hitTestToken(at point: NSPoint) -> (index: Int, token: HistorySearchToken, isCloseButton: Bool)? {
            guard let storage = textStorage,
                  let layoutManager,
                  let textContainer else {
                return nil
            }
            let count = min(tokenCount, storage.length)
            guard count > 0 else {
                return nil
            }

            layoutManager.ensureLayout(for: textContainer)
            let origin = textContainerOrigin
            for index in 0..<count {
                guard let attachment = storage.attribute(.attachment, at: index, effectiveRange: nil) as? SearchTokenAttachment,
                      let cell = attachment.attachmentCell as? SearchTokenAttachmentCell else {
                    continue
                }
                let glyphRange = layoutManager.glyphRange(
                    forCharacterRange: NSRange(location: index, length: 1),
                    actualCharacterRange: nil
                )
                var rect = layoutManager.boundingRect(forGlyphRange: glyphRange, in: textContainer)
                rect.origin.x += origin.x
                rect.origin.y += origin.y
                let capsule = cell.capsuleRect(in: rect)
                if capsule.contains(point) {
                    let closeRect = cell.closeButtonRect(in: rect)
                    return (index, attachment.token, closeRect.contains(point))
                }
            }
            return nil
        }

        override func insertText(_ string: Any, replacementRange: NSRange) {
            let isComposing = hasMarkedText()

            // 中文输入法组合态上屏时，原样透传 string 与 replacementRange 给 super，
            // 绝不改写 typingAttributes 或将 NSNotFound 换成 selectedRange()（否则会变成 wwo 我 / 新ni按）。
            if isComposing {
                super.insertText(string, replacementRange: replacementRange)
                return
            }

            let text = (string as? NSAttributedString)?.string ?? (string as? String) ?? ""
            let effectiveRange = replacementRange.location == NSNotFound ? selectedRange() : replacementRange

            // 全选态（覆盖全部 token）下直接输入新文本：清空 token 并仅写入新字符。
            if tokenCount > 0,
               effectiveRange.location == 0,
               effectiveRange.length >= tokenCount,
               !text.isEmpty {
                coordinator?.handleReplaceAll(with: text)
                return
            }

            // 如果当前光标落在 token 区内，自动跳转到文字末尾再输入，保持固定前导结构。
            var adjustedRange = replacementRange
            if effectiveRange.location < tokenCount {
                let end = textStorage?.length ?? tokenCount
                adjustedRange = NSRange(location: end, length: 0)
                setSelectedRange(adjustedRange)
            }
            if coordinator?.parent.selectedTokenKind != nil {
                coordinator?.parent.onSelectToken(nil)
            }

            let savedAttributes: [NSAttributedString.Key: Any] = [
                .font: font ?? .systemFont(ofSize: 13),
                .foregroundColor: textColor ?? .labelColor
            ]
            typingAttributes = savedAttributes
            super.insertText(text, replacementRange: adjustedRange)
        }

        override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
            // 仅当尚未处于组合态且光标落在 token 区内时，才将起点移至文字末尾；
            // 全选态覆盖全部 token 时同步清空旧 token，其余情况原样透传给系统 IME，绝不干扰 markedRange。
            let alreadyComposing = hasMarkedText()
            var adjustedReplacement = replacementRange
            if !alreadyComposing {
                let effectiveSelection = self.selectedRange()
                if tokenCount > 0,
                   effectiveSelection.location == 0,
                   effectiveSelection.length >= tokenCount {
                    coordinator?.clearSynchronouslyForCompositionStart(in: self)
                    adjustedReplacement = NSRange(location: 0, length: 0)
                } else {
                    let effectiveLocation = replacementRange.location == NSNotFound
                        ? effectiveSelection.location
                        : replacementRange.location
                    if effectiveLocation < tokenCount {
                        let end = textStorage?.length ?? tokenCount
                        adjustedReplacement = NSRange(location: end, length: 0)
                    }
                }
            }
            super.setMarkedText(string, selectedRange: selectedRange, replacementRange: adjustedReplacement)
            // 进入组合态后无条件通知隐藏联想下拉（避免同帧 SwiftUI 尚未刷回 isSuggestionMenuVisible）。
            coordinator?.parent.onSuggestionContextChanged(trailingText, -1, 0, true)
        }

        override func draw(_ dirtyRect: NSRect) {
            super.draw(dirtyRect)

            guard trailingText.isEmpty, !hasMarkedText() else {
                return
            }

            let placeholder = L("搜索") as NSString
            let activeFont = font ?? .systemFont(ofSize: 13)
            let placeholderColor = NSColor.placeholderTextColor
            let attributes: [NSAttributedString.Key: Any] = [
                .font: activeFont,
                .foregroundColor: placeholderColor
            ]
            let measured = placeholder.size(withAttributes: attributes)

            var originX = textContainerOrigin.x + 1
            if tokenCount > 0,
               let storage = textStorage,
               let layoutManager,
               let textContainer,
               storage.length >= tokenCount {
                let lastGlyphRange = layoutManager.glyphRange(
                    forCharacterRange: NSRange(location: tokenCount - 1, length: 1),
                    actualCharacterRange: nil
                )
                let lastRect = layoutManager.boundingRect(forGlyphRange: lastGlyphRange, in: textContainer)
                originX = textContainerOrigin.x + lastRect.maxX + 4
            }

            let drawRect = NSRect(
                x: originX,
                y: bounds.midY - measured.height / 2,
                width: ceil(measured.width),
                height: ceil(measured.height)
            )
            placeholder.draw(in: drawRect, withAttributes: attributes)
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: SearchTextField
        weak var textView: InlineSearchTextView?
        var handledFocusRequestID = 0
        var handledForceTextSyncRevision = 0
        var currentTokens: [HistorySearchToken] = []
        private var currentSelectedTokenKind: HistorySearchTokenKind?
        private var isSynchronizingProgrammatically = false
        private var pendingStateSyncAfterComposition = false
        private var hasPendingLocalText = false
        private var awaitingParentText: String?
        var skipNextForceTextSyncForComposition = false
        private var textCommitTask: Task<Void, Never>?

        init(parent: SearchTextField) {
            self.parent = parent
        }

        private func tokensStructurallyEqual(_ lhs: [HistorySearchToken], _ rhs: [HistorySearchToken]) -> Bool {
            guard lhs.count == rhs.count else {
                return false
            }
            for (l, r) in zip(lhs, rhs) {
                if l.kind != r.kind || l.title != r.title {
                    return false
                }
            }
            return true
        }

        func applyState(to textView: InlineSearchTextView, forceTextSync: Bool) {
            let hasMarkedText = textView.hasMarkedText()
            // 组合态绝对早退：在未强制清空的前提下，绝不修改 font/textColor/typingAttributes/textStorage/selectedRange。
            if hasMarkedText && !forceTextSync {
                pendingStateSyncAfterComposition = true
                return
            }

            let tokensChanged = !tokensStructurallyEqual(currentTokens, parent.tokens)
            let selectionChanged = currentSelectedTokenKind != parent.selectedTokenKind
            let fontChanged = textView.font != parent.font
            let colorChanged = textView.textColor != parent.textColor

            if fontChanged {
                textView.font = parent.font
            }
            if colorChanged {
                textView.textColor = parent.textColor
                textView.insertionPointColor = parent.textColor
            }
            if fontChanged || colorChanged {
                textView.typingAttributes = [
                    .font: parent.font,
                    .foregroundColor: parent.textColor
                ]
            }

            let currentTrailing = textView.trailingText
            if let awaiting = awaitingParentText, parent.text == awaiting {
                awaitingParentText = nil
            }
            // 仅在强制同步，或确认无未提交本地编辑/无滞后待确认提交时，才允许用 parent.text 覆写 textView。
            let shouldSyncText = forceTextSync || (
                !hasMarkedText
                    && !hasPendingLocalText
                    && awaitingParentText == nil
                    && textCommitTask == nil
                    && currentTrailing != parent.text
            )

            if tokensChanged || selectionChanged || fontChanged || shouldSyncText {
                let targetTrailing = shouldSyncText ? parent.text : currentTrailing
                let oldSelected = textView.selectedRange()
                let oldTrailingStart = currentTokens.count
                let relativeSelection = NSRange(
                    location: max(0, oldSelected.location - oldTrailingStart),
                    length: max(0, oldSelected.length)
                )

                isSynchronizingProgrammatically = true
                if forceTextSync && textView.hasMarkedText() {
                    textView.unmarkText()
                }
                if forceTextSync {
                    textCommitTask?.cancel()
                    textCommitTask = nil
                    hasPendingLocalText = false
                    awaitingParentText = nil
                    pendingStateSyncAfterComposition = false
                }

                currentTokens = parent.tokens
                currentSelectedTokenKind = parent.selectedTokenKind

                let attributed = buildAttributedString(
                    tokens: parent.tokens,
                    selectedTokenKind: parent.selectedTokenKind,
                    trailingText: targetTrailing,
                    font: parent.font,
                    textColor: parent.textColor
                )

                if let storage = textView.textStorage {
                    storage.beginEditing()
                    storage.setAttributedString(attributed)
                    storage.endEditing()
                }
                // 直接替换 textStorage 绕过了 undoManager，清空旧撤销栈以防 Cmd+Z 破坏前导 token 不变量。
                textView.undoManager?.removeAllActions()

                let newTokenCount = parent.tokens.count
                let maxLength = attributed.length
                if forceTextSync {
                    textView.setSelectedRange(NSRange(location: maxLength, length: 0))
                } else if let selectedKind = parent.selectedTokenKind,
                          let selectedIndex = parent.tokens.firstIndex(where: { $0.kind == selectedKind }) {
                    textView.setSelectedRange(NSRange(location: newTokenCount, length: 0))
                    textView.scrollRangeToVisible(NSRange(location: selectedIndex, length: 1))
                } else {
                    let clampedLoc = min(maxLength, newTokenCount + relativeSelection.location)
                    let clampedLen = min(maxLength - clampedLoc, relativeSelection.length)
                    textView.setSelectedRange(NSRange(location: clampedLoc, length: clampedLen))
                }

                // 触发异步加载 App 图标，完成后刷新胶囊（按 textView 去重避免重复入队）。
                let ownerID = ObjectIdentifier(textView)
                for token in parent.tokens where token.iconFileName != nil {
                    SearchTokenIconStore.shared.loadIconIfNeeded(
                        fileName: token.iconFileName,
                        ownerID: ownerID
                    ) { [weak textView] in
                        textView?.needsDisplay = true
                    }
                }

                // 保持文本视图宽度包裹内容，支持横向平滑滚动。
                if let layoutManager = textView.layoutManager,
                   let textContainer = textView.textContainer {
                    layoutManager.ensureLayout(for: textContainer)
                    let usedRect = layoutManager.usedRect(for: textContainer)
                    let minWidth = textView.enclosingScrollView?.contentView.bounds.width ?? 0
                    let targetWidth = max(minWidth, ceil(usedRect.width) + 28)
                    var frame = textView.frame
                    if abs(frame.width - targetWidth) > 0.5 {
                        frame.size.width = targetWidth
                        textView.frame = frame
                    }
                }

                isSynchronizingProgrammatically = false
                textView.needsDisplay = true

                if tokensChanged && parent.selectedTokenKind == nil {
                    if let lastIndex = parent.tokens.indices.last {
                        textView.scrollRangeToVisible(NSRange(location: lastIndex, length: 1))
                    }
                    textView.scrollRangeToVisible(NSRange(location: maxLength, length: 0))
                }

                if forceTextSync || tokensChanged || shouldSyncText {
                    notifySuggestionContext(in: textView)
                }
            }
        }

        private func buildAttributedString(
            tokens: [HistorySearchToken],
            selectedTokenKind: HistorySearchTokenKind?,
            trailingText: String,
            font: NSFont,
            textColor: NSColor
        ) -> NSMutableAttributedString {
            let attributed = NSMutableAttributedString()
            for token in tokens {
                let attachment = SearchTokenAttachment(
                    token: token,
                    isSelected: token.kind == selectedTokenKind,
                    textFont: font
                )
                let tokenAttr = NSMutableAttributedString(attachment: attachment)
                tokenAttr.addAttributes(
                    [
                        .searchTokenKind: token.kind,
                        .font: font
                    ],
                    range: NSRange(location: 0, length: tokenAttr.length)
                )
                attributed.append(tokenAttr)
            }
            if !trailingText.isEmpty {
                attributed.append(
                    NSAttributedString(
                        string: trailingText,
                        attributes: [
                            .font: font,
                            .foregroundColor: textColor
                        ]
                    )
                )
            }
            return attributed
        }

        func clearSynchronouslyForCompositionStart(in textView: InlineSearchTextView) {
            textCommitTask?.cancel()
            textCommitTask = nil
            hasPendingLocalText = false
            awaitingParentText = nil
            isSynchronizingProgrammatically = true
            currentTokens = []
            currentSelectedTokenKind = nil
            if let storage = textView.textStorage {
                storage.beginEditing()
                storage.setAttributedString(NSAttributedString())
                storage.endEditing()
            }
            textView.setSelectedRange(NSRange(location: 0, length: 0))
            textView.undoManager?.removeAllActions()
            isSynchronizingProgrammatically = false
            skipNextForceTextSyncForComposition = true
            parent.onClearAll()
        }

        func handleReplaceAll(with text: String) {
            textCommitTask?.cancel()
            textCommitTask = nil
            hasPendingLocalText = false
            awaitingParentText = nil
            parent.onReplaceAllWithText(text)
        }

        func handleDidEndEditing() {
            textCommitTask?.cancel()
            textCommitTask = nil
            if !isSynchronizingProgrammatically, let textView, !textView.hasMarkedText() {
                let finalText = textView.trailingText
                if parent.text != finalText {
                    awaitingParentText = finalText
                    parent.text = finalText
                }
                hasPendingLocalText = false
            }
            parent.isComposing = false
            parent.onFocusChanged(false)
        }

        func textDidChange(_ notification: Notification) {
            guard !isSynchronizingProgrammatically,
                  let textView = notification.object as? InlineSearchTextView else {
                return
            }

            let nextComposing = textView.hasMarkedText()
            if parent.isComposing != nextComposing {
                parent.isComposing = nextComposing
            }

            if nextComposing {
                // 组合态期间立刻取消旧的 60ms 提交任务（防止「新」定时回写打断随后的「nian」），
                // 但保留 hasPendingLocalText，防止取消组合态或退出组合态时被旧 parent.text 抹掉已上屏字符。
                textCommitTask?.cancel()
                textCommitTask = nil
                let trailingNow = textView.trailingText
                hasPendingLocalText = hasPendingLocalText || trailingNow != parent.text
                parent.onSuggestionContextChanged(trailingNow, -1, 0, true)
                return
            }

            // 必须先标记本地待提交并调度 textCommitTask，再执行 pendingStateSyncAfterComposition，
            // 否则退出组合态瞬间 applyState 会因 textCommitTask == nil 把刚上屏的字覆写回旧 parent.text。
            scheduleTextCommit(for: textView)

            if pendingStateSyncAfterComposition {
                pendingStateSyncAfterComposition = false
                applyState(to: textView, forceTextSync: false)
            }

            if parent.selectedTokenKind != nil {
                parent.onSelectToken(nil)
            }

            notifySuggestionContext(in: textView)

            // 保持滚动跟随输入光标。
            let cursor = textView.selectedRange()
            textView.scrollRangeToVisible(NSRange(location: cursor.location, length: 0))
        }

        private func scheduleTextCommit(for textView: InlineSearchTextView) {
            textCommitTask?.cancel()
            let trailingNow = textView.trailingText
            hasPendingLocalText = (trailingNow != parent.text) || (awaitingParentText != nil && trailingNow != awaitingParentText)
            textCommitTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: SearchTextField.textCommitDelayNanoseconds)
                guard !Task.isCancelled,
                      let self,
                      let textView = self.textView else {
                    return
                }
                guard !textView.hasMarkedText() else {
                    self.textCommitTask = nil
                    return
                }
                let committed = textView.trailingText
                if committed != self.parent.text {
                    self.awaitingParentText = committed
                    self.parent.text = committed
                } else {
                    self.awaitingParentText = nil
                }
                self.hasPendingLocalText = false
                self.textCommitTask = nil
            }
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard !isSynchronizingProgrammatically,
                  let textView = notification.object as? InlineSearchTextView,
                  !textView.hasMarkedText() else {
                return
            }
            notifySuggestionContext(in: textView)
        }

        func notifySuggestionContext(in textView: InlineSearchTextView) {
            let count = currentTokens.count
            let trailing = textView.trailingText
            let selection = textView.selectedRange()
            let relativeCursor = selection.location < count ? -1 : (selection.location - count)
            parent.onSuggestionContextChanged(trailing, relativeCursor, selection.length, textView.hasMarkedText())
        }

        func textView(
            _ textView: NSTextView,
            shouldChangeTextIn affectedCharRange: NSRange,
            replacementString: String?
        ) -> Bool {
            guard !isSynchronizingProgrammatically else {
                return true
            }
            // 组合态下放行全部编辑变更，避免打断中文输入法替换 markedRange。
            if textView.hasMarkedText() {
                return true
            }
            let count = currentTokens.count
            guard count > 0 else {
                return true
            }

            // 选区完整覆盖全部 token（例如 Cmd+A 全选）
            if affectedCharRange.location == 0 && affectedCharRange.length >= count {
                if let replacementString, !replacementString.isEmpty {
                    handleReplaceAll(with: replacementString)
                } else {
                    parent.onClearAll()
                }
                return false
            }

            // 禁止普通编辑破坏前导 token 区间。
            if affectedCharRange.location < count {
                return false
            }
            return true
        }

        func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            routeCommand(commandSelector, textView: textView)
        }

        /// 供单测与 delegate 共用的命令路由入口。
        func routeCommand(_ commandSelector: Selector, textView: NSTextView) -> Bool {
            let hasMarkedText = textView.hasMarkedText()
            let tokenCount = max(currentTokens.count, parent.tokens.count)
            let selection = textView.selectedRange()
            let isFullTokenSelection = tokenCount > 0 && selection.location == 0 && selection.length >= tokenCount

            // IME 组合态激活时，所有按键一律交由系统输入法处理，绝不劫持。
            if hasMarkedText {
                return false
            }

            if parent.isSuggestionMenuVisible {
                switch commandSelector {
                case #selector(NSResponder.moveUp(_:)):
                    return parent.onMoveSuggestionSelection(-1)
                case #selector(NSResponder.moveDown(_:)):
                    return parent.onMoveSuggestionSelection(1)
                case #selector(NSResponder.insertNewline(_:)),
                     #selector(NSResponder.insertTab(_:)):
                    return parent.onAcceptSuggestion()
                case #selector(NSResponder.cancelOperation(_:)):
                    return parent.onDismissSuggestions()
                default:
                    break
                }
            }

            let hasSearchTokens = !parent.tokens.isEmpty
            switch commandSelector {
            case #selector(NSResponder.insertNewline(_:)):
                if parent.hasSearchResult {
                    parent.onEnterFirstResult()
                }
                return true
            case #selector(NSResponder.cancelOperation(_:)):
                parent.onCancel()
                return true
            case #selector(NSResponder.insertTab(_:)):
                if parent.hasSearchResult {
                    parent.onEnterFirstResult()
                }
                return true
            case #selector(NSResponder.moveDown(_:)):
                if parent.hasSearchResult {
                    parent.onEnterFirstResult()
                }
                return true
            case #selector(NSResponder.moveLeft(_:)):
                let atTextStart = selection.length == 0 && selection.location <= tokenCount
                if hasSearchTokens, (parent.selectedTokenKind != nil || atTextStart) {
                    parent.onMoveToPreviousToken()
                    return true
                }
                return false
            case #selector(NSResponder.moveRight(_:)):
                if parent.selectedTokenKind != nil {
                    parent.onMoveToNextToken()
                    return true
                }
                return false
            case #selector(NSResponder.deleteBackward(_:)):
                if isFullTokenSelection {
                    parent.onClearAll()
                    return true
                }
                if parent.selectedTokenKind != nil, hasSearchTokens {
                    parent.onDeleteLastToken()
                    return true
                }
                // 仅按当前光标位置判定，不依赖有 60ms 防抖滞后的 parent.text.isEmpty。
                let atTextStart = selection.length == 0 && selection.location <= tokenCount
                if hasSearchTokens && atTextStart {
                    parent.onDeleteLastToken()
                    return true
                }
                return false
            case #selector(NSResponder.deleteForward(_:)):
                if isFullTokenSelection {
                    parent.onClearAll()
                    return true
                }
                if parent.selectedTokenKind != nil, hasSearchTokens {
                    parent.onDeleteLastToken()
                    return true
                }
                return false
            case #selector(NSResponder.selectAll(_:)):
                textView.selectAll(nil)
                return true
            default:
                return false
            }
        }

        func moveInsertionPointToEnd(in textView: NSTextView) {
            let endLocation = textView.textStorage?.length ?? 0
            if textView.selectedRange.location != endLocation || textView.selectedRange.length != 0 {
                textView.setSelectedRange(NSRange(location: endLocation, length: 0))
            }
            textView.scrollRangeToVisible(NSRange(location: endLocation, length: 0))
        }

        func moveInsertionPointToEndSoon(in textView: InlineSearchTextView) {
            DispatchQueue.main.async { [weak self, weak textView] in
                guard let self, let textView, !textView.hasMarkedText() else {
                    return
                }
                if textView.window?.firstResponder !== textView {
                    textView.window?.makeFirstResponder(textView)
                }
                self.moveInsertionPointToEnd(in: textView)
            }
        }

        func consumePendingComposedInputEventSoon(in textView: InlineSearchTextView) {
            guard parent.pendingComposedInputEvent != nil else {
                return
            }

            DispatchQueue.main.async { [weak self, weak textView] in
                guard let self,
                      let textView,
                      let event = self.parent.pendingComposedInputEvent else {
                    return
                }

                // 若当前已有组合态或已接收过输入字符，不再重放同一首键（避免 wwo 重复输入）。
                guard !textView.hasMarkedText() else {
                    self.parent.pendingComposedInputEvent = nil
                    return
                }

                if textView.window?.firstResponder !== textView {
                    textView.window?.makeFirstResponder(textView)
                }

                guard let nsEvent = NSEvent.keyEvent(
                    with: .keyDown,
                    location: .zero,
                    modifierFlags: NSEvent.ModifierFlags(rawValue: event.modifierFlags),
                    timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: textView.window?.windowNumber ?? 0,
                    context: nil,
                    characters: event.characters,
                    charactersIgnoringModifiers: event.characters,
                    isARepeat: false,
                    keyCode: event.keyCode
                ) else {
                    return
                }

                self.parent.pendingComposedInputEvent = nil
                textView.keyDown(with: nsEvent)
            }
        }
    }
}
