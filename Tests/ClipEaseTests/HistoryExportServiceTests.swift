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
