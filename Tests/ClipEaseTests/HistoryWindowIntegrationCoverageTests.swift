import AppKit
import Foundation
import SwiftUI
import Testing
@testable import ClipEase

@MainActor
@Test func historyWindowRendersSearchesAndReopensWithOnePresentationPlan() async throws {
    let suiteName = "HistoryWindowIntegrationCoverageTests-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let store = ClipboardHistoryStore(
        persistence: ClipboardHistoryPersistence(
            repository: ClipboardPayloadStagingEmptyRepository()
        ),
        userDefaults: defaults
    )
    store.addText("侧悬浮窗口、迷你窗口、主窗口", sourceApp: .clipease)
    store.addText("ordinary clipboard value", sourceApp: .clipease)

    let permission = AccessibilityPermissionState { _ in true }
    let recording = RecordingController(userDefaults: defaults)
    let pasteExecutor = PasteExecutor(
        store: store,
        permissionState: permission,
        pasteboard: NSPasteboard(name: .init("HistoryWindowIntegration-\(UUID().uuidString)"))
    )
    let shortcutSettings = GlobalShortcutSettings(userDefaults: defaults)
    let menu = AppMenuController(
        historyStore: store,
        recordingController: recording,
        loginItemController: LoginItemController(),
        ignoredAppSettings: IgnoredAppSettings(userDefaults: defaults),
        globalShortcutSettings: shortcutSettings,
        accessibilityPermissionState: permission,
        pasteExecutor: pasteExecutor
    )
    let inputState = HistoryWindowInputState()
    let controller = HistoryWindowController(
        store: store,
        pasteExecutor: pasteExecutor,
        accessibilityPermissionState: permission,
        recordingController: recording,
        appMenuController: menu,
        inputState: inputState,
        keyboardEventTapBackend: HistoryWindowIntegrationKeyboardBackend(),
        setOCRInteractiveThrottleActive: { _ in },
        appearanceSettings: AppearanceSettings(userDefaults: defaults)
    )

    controller.show(accessibilityAlreadyVerified: true)
    try await Task.sleep(nanoseconds: 300_000_000)
    inputState.dispatch(.openSearch)
    inputState.dispatch(.appendSearchText("窗口"))
    try await Task.sleep(nanoseconds: 350_000_000)
    inputState.dispatch(.close)
    try await Task.sleep(nanoseconds: 80_000_000)
    inputState.dispatch(.close)
    try await Task.sleep(nanoseconds: 80_000_000)
    store.addText("visible insert", sourceApp: .clipease)
    try await Task.sleep(nanoseconds: 350_000_000)
    let countBeforeDelete = store.items.count
    inputState.dispatch(.delete)
    try await Task.sleep(nanoseconds: 200_000_000)
    #expect(store.items.count == countBeforeDelete - 1)
    inputState.dispatch(.close)
    try await Task.sleep(nanoseconds: 300_000_000)
    controller.show(accessibilityAlreadyVerified: true)
    try await Task.sleep(nanoseconds: 300_000_000)
    controller.hideImmediatelyForAutoPaste()
    controller.shutdown()

    #expect(inputState.presentationRequest?.plan.selectedID != nil)
}

@MainActor
@Test func historyWindowHiddenCopyThenShowPreservesNewItemSelectionAndPinnedOffset() async throws {
    let suiteName = "HistoryWindowHiddenFocusTests-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer {
        defaults.removePersistentDomain(forName: suiteName)
        HistoryScrollCoordinator.shared.detachScrollView()
        HistoryScrollCoordinator.shared.setScope("all", restoreOffset: false)
    }

    let store = ClipboardHistoryStore(
        persistence: ClipboardHistoryPersistence(
            repository: ClipboardPayloadStagingEmptyRepository()
        ),
        userDefaults: defaults
    )
    for index in 0..<10 {
        store.addText("seed item \(index)", sourceApp: .clipease)
    }
    let pinnedFirst = store.items[0].id
    let pinnedSecond = store.items[1].id
    store.togglePinned(for: pinnedFirst)
    store.togglePinned(for: pinnedSecond)
    let pinnedCount = store.items.filter(\.isPinned).count
    #expect(pinnedCount == 2)

    let permission = AccessibilityPermissionState { _ in true }
    let recording = RecordingController(userDefaults: defaults)
    let pasteExecutor = PasteExecutor(
        store: store,
        permissionState: permission,
        pasteboard: NSPasteboard(name: .init("HistoryWindowHiddenFocus-\(UUID().uuidString)"))
    )
    let menu = AppMenuController(
        historyStore: store,
        recordingController: recording,
        loginItemController: LoginItemController(),
        ignoredAppSettings: IgnoredAppSettings(userDefaults: defaults),
        globalShortcutSettings: GlobalShortcutSettings(userDefaults: defaults),
        accessibilityPermissionState: permission,
        pasteExecutor: pasteExecutor
    )
    let inputState = HistoryWindowInputState()
    let controller = HistoryWindowController(
        store: store,
        pasteExecutor: pasteExecutor,
        accessibilityPermissionState: permission,
        recordingController: recording,
        appMenuController: menu,
        inputState: inputState,
        keyboardEventTapBackend: HistoryWindowIntegrationKeyboardBackend(),
        setOCRInteractiveThrottleActive: { _ in },
        appearanceSettings: AppearanceSettings(userDefaults: defaults)
    )

    // 先开窗再关窗，模拟用户滚远后隐藏窗口
    controller.show(accessibilityAlreadyVerified: true)
    try await Task.sleep(nanoseconds: 250_000_000)
    HistoryScrollCoordinator.shared.snapOffsetIfBound(1080, forScope: HistoryGroupSelection.all.storageValue)
    inputState.dispatch(.close)
    try await Task.sleep(nanoseconds: 250_000_000)

    // 隐藏期复制新卡片并立刻开窗
    store.addText("hidden new card", sourceApp: .clipease)
    let newCard = try #require(store.items.first { $0.text == "hidden new card" })
    #expect(store.latestItemFocusRequest?.itemID == newCard.id)

    controller.show(accessibilityAlreadyVerified: true)
    try await Task.sleep(nanoseconds: 350_000_000)

    #expect(inputState.presentationRequest?.plan.selectedID == newCard.id)
    let expectedOffset = CGFloat(pinnedCount) * HistoryWindowPanelMetrics.itemStride
    #expect(
        HistoryPresentationPlanner.leadingOffset(
            for: newCard.id,
            orderedIDs: store.items.map(\.id)
        ) == expectedOffset
    )
    controller.hideImmediatelyForAutoPaste()
    controller.shutdown()
}

@MainActor
@Test func historyWindowConsecutiveSearchChangesResetOffsetToZero() async throws {
    let suiteName = "HistoryWindowConsecutiveSearchTests-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer {
        defaults.removePersistentDomain(forName: suiteName)
        HistoryScrollCoordinator.shared.detachScrollView()
        HistoryScrollCoordinator.shared.setScope("all", restoreOffset: false)
    }

    let store = ClipboardHistoryStore(
        persistence: ClipboardHistoryPersistence(
            repository: ClipboardPayloadStagingEmptyRepository()
        ),
        userDefaults: defaults
    )
    for index in 0..<25 {
        store.addText("alpha item \(index)", sourceApp: .clipease)
    }
    for index in 0..<10 {
        store.addText("alpha beta item \(index)", sourceApp: .clipease)
    }

    let permission = AccessibilityPermissionState { _ in true }
    let recording = RecordingController(userDefaults: defaults)
    let pasteExecutor = PasteExecutor(
        store: store,
        permissionState: permission,
        pasteboard: NSPasteboard(name: .init("HistoryWindowConsecutiveSearch-\(UUID().uuidString)"))
    )
    let menu = AppMenuController(
        historyStore: store,
        recordingController: recording,
        loginItemController: LoginItemController(),
        ignoredAppSettings: IgnoredAppSettings(userDefaults: defaults),
        globalShortcutSettings: GlobalShortcutSettings(userDefaults: defaults),
        accessibilityPermissionState: permission,
        pasteExecutor: pasteExecutor
    )
    let inputState = HistoryWindowInputState()
    let controller = HistoryWindowController(
        store: store,
        pasteExecutor: pasteExecutor,
        accessibilityPermissionState: permission,
        recordingController: recording,
        appMenuController: menu,
        inputState: inputState,
        keyboardEventTapBackend: HistoryWindowIntegrationKeyboardBackend(),
        setOCRInteractiveThrottleActive: { _ in },
        appearanceSettings: AppearanceSettings(userDefaults: defaults)
    )

    controller.show(accessibilityAlreadyVerified: true)
    try await Task.sleep(nanoseconds: 300_000_000)

    inputState.dispatch(.openSearch)
    inputState.dispatch(.appendSearchText("alpha"))
    try await Task.sleep(nanoseconds: 350_000_000)

    // 模拟用户滚动第一轮搜索结果
    HistoryScrollCoordinator.shared.snapOffsetIfBound(540)
    try await Task.sleep(nanoseconds: 50_000_000)

    // 连续输入追加搜索词，必须强制回到 offset 0
    inputState.dispatch(.appendSearchText(" beta"))
    try await Task.sleep(nanoseconds: 350_000_000)
    #expect(HistoryScrollCoordinator.shared.currentOffset <= 1.0)

    controller.hideImmediatelyForAutoPaste()
    controller.shutdown()
}

@MainActor
@Test func previewPopoverLaysOutBodyAndMatchingArrowSurface() {
    let item = ClipboardItem.text("preview surface", sourceApp: .clipease)
    let writer = ClipboardWriteCoordinator(
        pasteboard: NSPasteboard(name: .init("PreviewSurface-\(UUID().uuidString)"))
    )
    let view = HistoryPreviewPopoverView(
        item: item,
        ocrResult: nil,
        arrowX: 120,
        size: CGSize(width: 390, height: 260),
        showsArrow: true,
        isContentReady: true,
        onClose: {},
        onCopy: {},
        onOpen: {},
        onReveal: {},
        onCopyURL: {},
        onCopyMarkdown: {},
        onCopyPath: {},
        onCopyRGB: {},
        onDetachDrag: { nil },
        clipboardWriter: writer
    )
    let hostingView = NSHostingView(rootView: view)
    hostingView.frame = CGRect(x: 0, y: 0, width: 390, height: 274)
    hostingView.layoutSubtreeIfNeeded()

    #expect(hostingView.fittingSize.width > 0)
    #expect(hostingView.fittingSize.height > 0)
}

@MainActor
@Test func historyWindowCommandsRemoveGroupMembershipAndDeleteSelectedItem() {
    let suiteName = "HistoryWindowCommandCoverageTests-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let store = ClipboardHistoryStore(
        persistence: ClipboardHistoryPersistence(repository: ClipboardPayloadStagingEmptyRepository()),
        userDefaults: defaults
    )
    store.addText("grouped", sourceApp: .clipease)
    store.addText("delete me", sourceApp: .clipease)
    let grouped = store.items.first { $0.text == "grouped" }!
    let deletable = store.items.first { $0.text == "delete me" }!
    let group = store.createGroup()
    store.addItem(grouped.id, toGroup: group.id)

    let permission = AccessibilityPermissionState { _ in true }
    let recording = RecordingController(userDefaults: defaults)
    let pasteExecutor = PasteExecutor(
        store: store,
        permissionState: permission,
        pasteboard: NSPasteboard(name: .init("HistoryCommands-\(UUID().uuidString)"))
    )
    let menu = AppMenuController(
        historyStore: store,
        recordingController: recording,
        loginItemController: LoginItemController(),
        ignoredAppSettings: IgnoredAppSettings(userDefaults: defaults),
        globalShortcutSettings: GlobalShortcutSettings(userDefaults: defaults),
        accessibilityPermissionState: permission,
        pasteExecutor: pasteExecutor
    )
    let inputState = HistoryWindowInputState()
    let view = HistoryWindowView(
        store: store,
        previewState: HistoryPreviewState(),
        renderState: HistoryWindowRenderState(),
        inputState: inputState,
        recordingController: recording,
        accessibilityPermissionState: permission,
        appMenuController: menu,
        pasteExecutor: pasteExecutor,
        onClose: {},
        onPreview: { _, _ in },
        onMovePreview: { _ in },
        onClosePreview: {},
        onCreateText: { _ in }
    )

    view.selectedItemID = grouped.id
    view.removeItemFromGroup(grouped.id)
    #expect(store.item(with: grouped.id)?.groupID == nil)

    view.selectedItemID = deletable.id
    view.deleteItem(deletable.id)
    #expect(store.item(with: deletable.id) == nil)

    view.copyItem(nil)
    view.copyPlainTextItem(nil)
    view.pastePlainTextItem(nil)
    view.copyMarkdownLink(nil)
    view.copyLinkURL(nil)
    view.openLink(nil)
    view.copyColorHex(nil)
    view.copyColorRGB(nil)
    view.pasteItem(nil)
    view.showPreview(nil)
    view.beginEditItem(nil)
    view.removeItemFromGroup(nil)
    view.togglePinned(nil)
    view.toggleSourceAppIgnored(nil)
    view.copySourceAppName(nil)
    view.copySourceBundleID(nil)
    view.revealImageInFinder(nil)
    view.openImage(nil)
    view.copyImage(nil)
    view.copyImagePath(nil)
    view.copyFilePaths(nil)
    view.copyFile(nil)
    view.openFile(nil)
    view.revealFilesInFinder(nil)
}

@MainActor
@Test func historyWindowRendersInlineTokenSuggestionContent() {
    let items = [
        SearchTokenSuggestionItem(
            kind: .type(.text),
            title: "文字",
            category: .type,
            iconName: "text.alignleft",
            iconFileName: nil,
            score: 100
        )
    ]
    let content = SearchTokenSuggestionPopoverContent(
        items: items,
        highlightedIndex: 0,
        onHover: { _ in },
        onSelect: { _ in }
    )
    let hostingView = NSHostingView(rootView: content)
    hostingView.frame = CGRect(x: 0, y: 0, width: 220, height: 80)
    hostingView.layoutSubtreeIfNeeded()

    #expect(hostingView.fittingSize.width > 0)
    #expect(hostingView.fittingSize.height >= SearchTokenSuggestionPanelLayoutPolicy.panelHeight(itemCount: 1))
}

@MainActor
@Test func historyWindowInlineSearchScrollViewCentersAndTracksTokens() {
    let scrollView = SearchTextField.InlineSearchScrollView()
    scrollView.frame = CGRect(x: 0, y: 0, width: 240, height: 30)
    scrollView.layoutSubtreeIfNeeded()
    scrollView.updateVerticalCentering()

    #expect(scrollView.inlineTextView.frame.height >= 24)
    #expect(scrollView.inlineTextView.textContainerInset.height >= 0)
}

@MainActor
@Test func historyWindowControllerOpensExistingFilePreviewAndBlocksUnsafeLinkPreview() throws {
    let suiteName = "HistoryWindowOpenPreviewTests-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let store = ClipboardHistoryStore(
        persistence: ClipboardHistoryPersistence(
            repository: ClipboardPayloadStagingEmptyRepository()
        ),
        userDefaults: defaults
    )
    let permission = AccessibilityPermissionState { _ in true }
    let recording = RecordingController(userDefaults: defaults)
    let pasteExecutor = PasteExecutor(
        store: store,
        permissionState: permission,
        pasteboard: NSPasteboard(name: .init("HistoryOpenPreview-\(UUID().uuidString)"))
    )
    let menu = AppMenuController(
        historyStore: store,
        recordingController: recording,
        loginItemController: LoginItemController(),
        ignoredAppSettings: IgnoredAppSettings(userDefaults: defaults),
        globalShortcutSettings: GlobalShortcutSettings(userDefaults: defaults),
        accessibilityPermissionState: permission,
        pasteExecutor: pasteExecutor
    )
    let controller = HistoryWindowController(
        store: store,
        pasteExecutor: pasteExecutor,
        accessibilityPermissionState: permission,
        recordingController: recording,
        appMenuController: menu,
        keyboardEventTapBackend: HistoryWindowIntegrationKeyboardBackend(),
        setOCRInteractiveThrottleActive: { _ in },
        appearanceSettings: AppearanceSettings(userDefaults: defaults)
    )
    defer { controller.shutdown() }

    let tempFile = FileManager.default.temporaryDirectory
        .appendingPathComponent("clipease-preview-open-\(UUID().uuidString).txt")
    try Data("preview".utf8).write(to: tempFile)
    defer { try? FileManager.default.removeItem(at: tempFile) }

    let fileRef = ClipboardFileReference(itemID: UUID(), orderIndex: 0, path: tempFile.path, displayName: tempFile.lastPathComponent)
    let existingFileItem = ClipboardItem(
        id: fileRef.itemID,
        type: .file,
        text: tempFile.path,
        url: nil,
        linkTitle: nil,
        linkSubtitle: nil,
        imageFileName: nil,
        imageWidth: nil,
        imageHeight: nil,
        imageHash: nil,
        richTextFileName: nil,
        fileReferences: [fileRef],
        createdAt: Date(),
        sourceAppName: SourceAppInfo.clipease.name,
        sourceBundleID: SourceAppInfo.clipease.bundleID,
        iconName: "doc",
        iconFileName: nil,
        headerColorHex: "#0A84FF",
        isPinned: false,
        pinnedAt: nil,
        groupID: nil,
        groupedAt: nil
    )

    var openedURLs: [URL] = []
    controller.openPreviewItem(existingFileItem) { url in
        openedURLs.append(url)
        return true
    }
    #expect(openedURLs == [tempFile.standardizedFileURL])

    let missingRef = ClipboardFileReference(
        itemID: UUID(),
        orderIndex: 0,
        path: "/tmp/clipease-missing-\(UUID().uuidString).txt",
        displayName: "missing.txt"
    )
    let missingFileItem = ClipboardItem(
        id: missingRef.itemID,
        type: .file,
        text: missingRef.path,
        url: nil,
        linkTitle: nil,
        linkSubtitle: nil,
        imageFileName: nil,
        imageWidth: nil,
        imageHeight: nil,
        imageHash: nil,
        richTextFileName: nil,
        fileReferences: [missingRef],
        createdAt: Date(),
        sourceAppName: SourceAppInfo.clipease.name,
        sourceBundleID: SourceAppInfo.clipease.bundleID,
        iconName: "doc",
        iconFileName: nil,
        headerColorHex: "#0A84FF",
        isPinned: false,
        pinnedAt: nil,
        groupID: nil,
        groupedAt: nil
    )
    openedURLs.removeAll()
    controller.openPreviewItem(missingFileItem) { url in
        openedURLs.append(url)
        return true
    }
    #expect(openedURLs.isEmpty)

    let unsafeLinkItem = ClipboardItem(
        id: UUID(),
        type: .link,
        text: "file:///etc/passwd",
        url: URL(string: "file:///etc/passwd"),
        linkTitle: nil,
        linkSubtitle: nil,
        imageFileName: nil,
        imageWidth: nil,
        imageHeight: nil,
        imageHash: nil,
        richTextFileName: nil,
        fileReferences: [],
        createdAt: Date(),
        sourceAppName: SourceAppInfo.clipease.name,
        sourceBundleID: SourceAppInfo.clipease.bundleID,
        iconName: "link",
        iconFileName: nil,
        headerColorHex: "#0A84FF",
        isPinned: false,
        pinnedAt: nil,
        groupID: nil,
        groupedAt: nil
    )
    controller.openPreviewItem(unsafeLinkItem) { url in
        openedURLs.append(url)
        return true
    }
    #expect(openedURLs.isEmpty)
}

private final class HistoryWindowIntegrationKeyboardBackend: HistoryKeyboardEventTapBackend {
    func createTap(
        eventMask: CGEventMask,
        callback: CGEventTapCallBack,
        userInfo: UnsafeMutableRawPointer?
    ) -> HistoryKeyboardEventTapHandle? {
        nil
    }

    func createRunLoopSource(
        for tap: HistoryKeyboardEventTapHandle
    ) -> HistoryKeyboardEventTapRunLoopSource? {
        nil
    }

    func addRunLoopSource(_ source: HistoryKeyboardEventTapRunLoopSource) {}
    func removeRunLoopSource(_ source: HistoryKeyboardEventTapRunLoopSource) {}
    func setEnabled(_ enabled: Bool, for tap: HistoryKeyboardEventTapHandle) {}
    func invalidate(_ tap: HistoryKeyboardEventTapHandle) {}
}
