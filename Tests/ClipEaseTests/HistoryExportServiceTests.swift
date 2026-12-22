import Foundation
import Testing
@testable import ClipEase

@Test func historyExportServiceExportBackupAndAtomicOverwriteWork() throws {
    let tempDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("clipease-export-test-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let backupURL = tempDir.appendingPathComponent("backup.clipeasebackup", isDirectory: true)
    let firstItem = ClipboardItem.text("第一版备份内容", sourceApp: .clipease)
    try HistoryExportService.exportBackup(
        items: [firstItem],
        groups: [],
        to: backupURL,
        includesAttachments: false
    )

    let firstImported = try HistoryExportService.importBackup(from: backupURL)
    #expect(firstImported.items.map(\.text) == ["第一版备份内容"])

    // 原子覆盖已有备份
    let secondItem = ClipboardItem.text("第二版覆盖内容", sourceApp: .clipease)
    try HistoryExportService.exportBackup(
        items: [secondItem],
        groups: [],
        to: backupURL,
        includesAttachments: false
    )

    let secondImported = try HistoryExportService.importBackup(from: backupURL)
    #expect(secondImported.items.map(\.text) == ["第二版覆盖内容"])
}

@Test func historyExportServiceClearsDanglingRichTextReferenceWhenMissing() throws {
    let tempDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("clipease-export-missing-rtf-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let backupURL = tempDir.appendingPathComponent("missing-rtf.clipeasebackup", isDirectory: true)
    let missingFileName = "test-missing-\(UUID().uuidString).rtf"
    let item = ClipboardItem.richText(
        plainText: "缺少富文本附件但保留纯文本",
        fileName: missingFileName,
        sourceApp: .clipease
    )

    try HistoryExportService.exportBackup(
        items: [item],
        groups: [],
        to: backupURL,
        includesAttachments: false
    )

    let result = try HistoryExportService.importBackup(from: backupURL)
    #expect(result.items.count == 1)
    #expect(result.items.first?.text == "缺少富文本附件但保留纯文本")
    #expect(result.items.first?.richTextFileName == nil)
    #expect(result.missingAttachmentCount == 1)
}

@Test func historyExportServiceExportsAndRestoresRichTextRawHTMLCompanion() throws {
    let fileManager = FileManager.default
    let tempDir = fileManager.temporaryDirectory
        .appendingPathComponent("clipease-export-raw-html-\(UUID().uuidString)", isDirectory: true)
    try fileManager.createDirectory(at: tempDir, withIntermediateDirectories: true)
    defer { try? fileManager.removeItem(at: tempDir) }

    let richTextsDir = try ClipEaseStoragePaths.richTextsDirectory()
    try fileManager.createDirectory(at: richTextsDir, withIntermediateDirectories: true)

    let fileName = "test-companion-\(UUID().uuidString).rtf"
    let companionName = ".\(fileName).raw.html"
    let liveRTFURL = richTextsDir.appendingPathComponent(fileName)
    let liveCompanionURL = richTextsDir.appendingPathComponent(companionName)
    defer {
        try? fileManager.removeItem(at: liveRTFURL)
        try? fileManager.removeItem(at: liveCompanionURL)
    }

    let rtfData = Data("rtf-body".utf8)
    let htmlData = Data("<b>raw-html</b>".utf8)
    try rtfData.write(to: liveRTFURL)
    try htmlData.write(to: liveCompanionURL)

    let item = ClipboardItem.richText(
        plainText: "富文本伴生文件测试",
        fileName: fileName,
        sourceApp: .clipease
    )
    let backupURL = tempDir.appendingPathComponent("companion.clipeasebackup", isDirectory: true)
    try HistoryExportService.exportBackup(
        items: [item],
        groups: [],
        to: backupURL,
        includesAttachments: true
    )

    let backupCompanionURL = backupURL
        .appendingPathComponent("RichTexts", isDirectory: true)
        .appendingPathComponent(companionName)
    #expect(fileManager.fileExists(atPath: backupCompanionURL.path))

    // 删除生产文件后通过 importBackup 恢复，验证伴生文件一并恢复
    try fileManager.removeItem(at: liveRTFURL)
    try fileManager.removeItem(at: liveCompanionURL)
    let imported = try HistoryExportService.importBackup(from: backupURL)
    #expect(imported.items.first?.richTextFileName == fileName)
    #expect(imported.missingAttachmentCount == 0)
    #expect(fileManager.fileExists(atPath: liveRTFURL.path))
    #expect(fileManager.fileExists(atPath: liveCompanionURL.path))
    #expect(try Data(contentsOf: liveCompanionURL) == htmlData)
}

@Test func historyExportServiceDiscardPreventsOrphanAttachmentsBeforeConfirmation() throws {
    let fileManager = FileManager.default
    let tempDir = fileManager.temporaryDirectory
        .appendingPathComponent("clipease-export-discard-\(UUID().uuidString)", isDirectory: true)
    try fileManager.createDirectory(at: tempDir, withIntermediateDirectories: true)
    defer { try? fileManager.removeItem(at: tempDir) }

    let richTextsDir = try ClipEaseStoragePaths.richTextsDirectory()
    try fileManager.createDirectory(at: richTextsDir, withIntermediateDirectories: true)

    let fileName = "test-discard-\(UUID().uuidString).rtf"
    let companionName = ".\(fileName).raw.html"
    let liveRTFURL = richTextsDir.appendingPathComponent(fileName)
    let liveCompanionURL = richTextsDir.appendingPathComponent(companionName)
    defer {
        try? fileManager.removeItem(at: liveRTFURL)
        try? fileManager.removeItem(at: liveCompanionURL)
    }

    try Data("rtf-discard".utf8).write(to: liveRTFURL)
    try Data("<p>html-discard</p>".utf8).write(to: liveCompanionURL)

    let item = ClipboardItem.richText(
        plainText: "取消导入不留孤儿附件",
        fileName: fileName,
        sourceApp: .clipease
    )
    let backupURL = tempDir.appendingPathComponent("discard.clipeasebackup", isDirectory: true)
    try HistoryExportService.exportBackup(
        items: [item],
        groups: [],
        to: backupURL,
        includesAttachments: true
    )

    try fileManager.removeItem(at: liveRTFURL)
    try fileManager.removeItem(at: liveCompanionURL)

    // 第一阶段暂存不应写入生产目录
    let staged = try HistoryExportService.prepareBackupImport(from: backupURL)
    #expect(staged.result.items.count == 1)
    #expect(!fileManager.fileExists(atPath: liveRTFURL.path))
    #expect(!fileManager.fileExists(atPath: liveCompanionURL.path))

    // 模拟用户在确认框点「取消」
    staged.discard()
    #expect(!fileManager.fileExists(atPath: liveRTFURL.path))
    #expect(!fileManager.fileExists(atPath: liveCompanionURL.path))
}

@Test func historyExportServiceJSONRoundTripPreservesGroupsOCRAndFiltersUnsafeURLs() throws {
    let tempDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("clipease-json-roundtrip-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let group = ClipboardGroup.makeDefault(name: "工作组", sortOrder: 0)
    var itemWithOCR = ClipboardItem(
        id: UUID(),
        type: .text,
        text: "OCR 文本记录",
        url: nil,
        linkTitle: nil,
        linkSubtitle: nil,
        imageFileName: nil,
        imageWidth: nil,
        imageHeight: nil,
        imageHash: nil,
        richTextFileName: nil,
        fileReferences: [],
        createdAt: Date(timeIntervalSince1970: 1_700_000_000),
        sourceAppName: SourceAppInfo.clipease.name,
        sourceBundleID: SourceAppInfo.clipease.bundleID,
        iconName: "doc.on.clipboard",
        iconFileName: nil,
        headerColorHex: "#0A84FF",
        isPinned: false,
        pinnedAt: nil,
        groupID: group.id,
        groupedAt: Date(timeIntervalSince1970: 1_700_000_000),
        ocrStatus: .completed,
        ocrText: "发票编号 9988",
        ocrEmails: ["billing@example.com"],
        ocrPhoneNumbers: ["13800138000"],
        ocrURLs: ["https://example.com/pay"],
        ocrTextRegions: [],
        ocrUpdatedAt: Date(timeIntervalSince1970: 1_700_000_100)
    )
    itemWithOCR.groupID = group.id

    let jsonURL = tempDir.appendingPathComponent("history.json")
    try HistoryExportService.export(items: [itemWithOCR], groups: [group], to: jsonURL)

    let snapshot = try HistoryExportService.importSnapshot(from: jsonURL)
    #expect(snapshot.groups.map(\.name) == ["工作组"])
    #expect(snapshot.items.count == 1)
    #expect(snapshot.items.first?.ocrStatus == .completed)
    #expect(snapshot.items.first?.ocrText == "发票编号 9988")
    #expect(snapshot.items.first?.ocrEmails == ["billing@example.com"])

    // 验证恶意 URL scheme 在 JSON 导入边界被过滤
    let maliciousJSON = """
    [
      {
        "id": "\(UUID().uuidString)",
        "type": "link",
        "text": "applescript://com.apple.scripteditor",
        "urlString": "applescript://com.apple.scripteditor",
        "createdAt": "2026-12-22T00:00:00Z",
        "sourceAppName": "Safari",
        "isPinned": false
      }
    ]
    """
    let maliciousURL = tempDir.appendingPathComponent("malicious.json")
    try Data(maliciousJSON.utf8).write(to: maliciousURL)
    let importedMalicious = try HistoryExportService.importItems(from: maliciousURL)
    #expect(importedMalicious.count == 1)
    #expect(importedMalicious.first?.url == nil)
}
