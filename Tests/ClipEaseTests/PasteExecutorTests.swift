import AppKit
import Foundation
import Testing
@testable import ClipEase

@MainActor
@Test func pasteboardWriterPreservesLeadingIndentationAndTrailingNewlines() {
    let pasteboard = NSPasteboard(name: NSPasteboard.Name("ClipEaseTests-\(UUID().uuidString)"))
    let indentedCode = "    func greet() {\n        print(\"hi\")\n    }\n"
    var registeredPayload: ClipboardSelfWritePayload?

    let didWrite = PasteboardWriter.writeText(
        indentedCode,
        to: pasteboard,
        registerSelfWrite: { _, payload in registeredPayload = payload }
    )

    #expect(didWrite)
    #expect(pasteboard.string(forType: .string) == indentedCode)
    #expect(registeredPayload == .text(indentedCode))
}

@MainActor
@Test func pasteboardWriterRejectsWhitespaceOnlyStrings() {
    let pasteboard = NSPasteboard(name: NSPasteboard.Name("ClipEaseTests-\(UUID().uuidString)"))
    var registerCalled = false

    let didWrite = PasteboardWriter.writeText(
        "   \n\t  ",
        to: pasteboard,
        registerSelfWrite: { _, _ in registerCalled = true }
    )

    #expect(!didWrite)
    #expect(!registerCalled)
}

@MainActor
@Test func pasteExecutorPreservesIndentationWhenCopyingTextAndItem() {
    let store = ClipboardHistoryStore(
        persistence: ClipboardHistoryPersistence(repository: EmptyClipboardHistoryRepository())
    )
    let pasteboard = NSPasteboard(name: NSPasteboard.Name("ClipEaseTests-\(UUID().uuidString)"))
    let executor = PasteExecutor(
        store: store,
        permissionState: AccessibilityPermissionState(),
        pasteboard: pasteboard
    )

    let indented = "\tlet value = 42\n"
    let result = executor.copyTextToPasteboard(indented)
    guard case .copied = result else {
        Issue.record("Expected .copied")
        return
    }
    #expect(pasteboard.string(forType: .string) == indented)

    let whitespaceResult = executor.copyTextToPasteboard("   \n\t")
    guard case .failed = whitespaceResult else {
        Issue.record("Expected .failed for whitespace-only text")
        return
    }
}

@MainActor
@Test func pasteExecutorFallsBackToPathTextWhenFileIsMissing() throws {
    let store = ClipboardHistoryStore(
        persistence: ClipboardHistoryPersistence(repository: EmptyClipboardHistoryRepository())
    )
    let pasteboard = NSPasteboard(name: NSPasteboard.Name("ClipEaseTests-\(UUID().uuidString)"))
    let executor = PasteExecutor(
        store: store,
        permissionState: AccessibilityPermissionState(),
        pasteboard: pasteboard
    )

    let missingPath = "/tmp/clipease-nonexistent-\(UUID().uuidString).txt"
    let missingRef = ClipboardFileReference(
        itemID: UUID(),
        orderIndex: 0,
        path: missingPath,
        displayName: "missing.txt"
    )
    let missingFileItem = ClipboardItem(
        id: missingRef.itemID,
        type: .file,
        text: missingPath,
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

    let missingCopy = executor.copyToPasteboard(missingFileItem)
    guard case .copiedFallbackText = missingCopy else {
        Issue.record("Expected .copiedFallbackText when file does not exist")
        return
    }
    #expect(pasteboard.string(forType: .string) == missingPath)

    // Existing file writes file URL reference directly
    let tempFile = FileManager.default.temporaryDirectory
        .appendingPathComponent("clipease-paste-existing-\(UUID().uuidString).txt")
    try Data("hello".utf8).write(to: tempFile)
    defer { try? FileManager.default.removeItem(at: tempFile) }

    let existingRef = ClipboardFileReference(
        itemID: UUID(),
        orderIndex: 0,
        path: tempFile.path,
        displayName: tempFile.lastPathComponent
    )
    let existingFileItem = ClipboardItem(
        id: existingRef.itemID,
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
        fileReferences: [existingRef],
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

    let existingCopy = executor.copyToPasteboard(existingFileItem)
    guard case .copied = existingCopy else {
        Issue.record("Expected .copied when file exists")
        return
    }
}
