import Foundation

private let backupSQLiteFileName = "ClipEase.sqlite"
private let backupImagesDirectoryName = "Images"
private let backupRichTextsDirectoryName = "RichTexts"

struct BackupImportResult: Sendable {
    let items: [ClipboardItem]
    let groups: [ClipboardGroup]
    let totalItems: Int
    let missingAttachmentCount: Int

    var skippedItemCount: Int {
        max(0, totalItems - items.count)
    }
}

enum HistoryExportError: LocalizedError {
    case missingSQLiteBackup
    case incompatibleSQLiteBackupSchema(Int)
    case invalidSQLiteBackupFile(String)
    case invalidBackupAttachmentFileName(String)
    case invalidBackupAttachmentPath(String)
    case invalidBackupAttachmentDirectory(String)
    case invalidBackupAttachmentFile(String)

    var errorDescription: String? {
        switch self {
        case .missingSQLiteBackup:
            L("备份包缺少 ClipEase.sqlite")
        case .incompatibleSQLiteBackupSchema(let version):
            L("备份包 SQLite schema 版本不兼容：\(version)")
        case .invalidSQLiteBackupFile(let fileName):
            L("备份包包含非法 SQLite 文件：\(fileName)")
        case .invalidBackupAttachmentFileName(let fileName):
            L("备份包包含非法附件文件名：\(fileName)")
        case .invalidBackupAttachmentPath(let fileName):
            L("备份包附件路径越界：\(fileName)")
        case .invalidBackupAttachmentDirectory(let directory):
            L("备份包包含非法附件目录：\(directory)")
        case .invalidBackupAttachmentFile(let fileName):
            L("备份包包含非法附件文件：\(fileName)")
        }
    }
}

enum HistoryExportService {
    static func export(items: [ClipboardItem], to url: URL) throws {
        try export(items: items, groups: [], to: url)
    }

    static func export(items: [ClipboardItem], groups: [ClipboardGroup], to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601

        let export = HistoryExport(
            exportedAt: Date(),
            itemCount: items.count,
            groups: groups.map(ExportedClipboardGroup.init),
            items: items.map(ExportedClipboardItem.init)
        )
        let data = try encoder.encode(export)
        try data.write(to: url, options: [.atomic])
    }

    static func exportBackup(items: [ClipboardItem], to url: URL) throws {
        try exportBackup(items: items, groups: [], to: url, includesAttachments: true)
    }

    static func exportBackup(
        items: [ClipboardItem],
        to url: URL,
        includesAttachments: Bool
    ) throws {
        try exportBackup(items: items, groups: [], to: url, includesAttachments: includesAttachments)
    }

    static func exportBackup(
        items: [ClipboardItem],
        groups: [ClipboardGroup],
        to url: URL,
        includesAttachments: Bool
    ) throws {
        let fileManager = FileManager.default
        let parentDirectory = url.deletingLastPathComponent()
        try fileManager.createDirectory(at: parentDirectory, withIntermediateDirectories: true)
        let temporaryURL = parentDirectory.appendingPathComponent(
            ".\(url.lastPathComponent).tmp-\(UUID().uuidString)",
            isDirectory: true
        )
        do {
            try fileManager.createDirectory(at: temporaryURL, withIntermediateDirectories: true)
            try exportSQLiteBackup(
                items: items,
                groups: groups,
                to: temporaryURL.appendingPathComponent(backupSQLiteFileName)
            )

            if includesAttachments {
                let imagesDirectory = try ClipEaseStoragePaths.imagesDirectory()
                let richTextsDirectory = try ClipEaseStoragePaths.richTextsDirectory()
                try copyAttachments(
                    for: items,
                    fromImagesDirectory: imagesDirectory,
                    fromRichTextsDirectory: richTextsDirectory,
                    toImagesDirectory: temporaryURL.appendingPathComponent(backupImagesDirectoryName, isDirectory: true),
                    toRichTextsDirectory: temporaryURL.appendingPathComponent(backupRichTextsDirectoryName, isDirectory: true)
                )
            }

            if fileManager.fileExists(atPath: url.path) {
                _ = try fileManager.replaceItemAt(url, withItemAt: temporaryURL)
            } else {
                try fileManager.moveItem(at: temporaryURL, to: url)
            }
        } catch {
            try? fileManager.removeItem(at: temporaryURL)
            throw error
        }
    }

    static func importItems(from url: URL) throws -> [ClipboardItem] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        let data = try Data(contentsOf: url)
        if let export = try? decoder.decode(HistoryExport.self, from: data) {
            return export.items.compactMap(\.clipboardItem)
        }

        return try decoder
            .decode([ExportedClipboardItem].self, from: data)
            .compactMap(\.clipboardItem)
    }

    static func importBackup(from url: URL) throws -> BackupImportResult {
        let sqliteURL = url.appendingPathComponent(backupSQLiteFileName)
        if FileManager.default.fileExists(atPath: sqliteURL.path) {
            return try importSQLiteBackup(from: url, sqliteURL: sqliteURL)
        }

        throw HistoryExportError.missingSQLiteBackup
    }

    private static func exportSQLiteBackup(items: [ClipboardItem], to url: URL) throws {
        try exportSQLiteBackup(items: items, groups: [], to: url)
    }

    private static func exportSQLiteBackup(items: [ClipboardItem], groups: [ClipboardGroup], to url: URL) throws {
        let store = SQLiteClipboardStore(databaseURL: url)
        try store.replaceAllItems(with: items, groups: groups)
    }

    private static func importSQLiteBackup(from backupURL: URL, sqliteURL: URL) throws -> BackupImportResult {
        let temporaryDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("clipease-backup-import-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporaryDirectory) }

        let temporarySQLiteURL = temporaryDirectory.appendingPathComponent(backupSQLiteFileName)
        try copySQLiteBackupFiles(from: sqliteURL, to: temporarySQLiteURL)
        try validateBackupSchemaVersion(at: temporarySQLiteURL)

        let store = SQLiteClipboardStore(databaseURL: temporarySQLiteURL)
        let snapshot = try store.loadSnapshot()
        let items = snapshot.items
        var missingAttachmentCount = 0
        let stagingImagesDirectory = temporaryDirectory.appendingPathComponent("staging-\(backupImagesDirectoryName)", isDirectory: true)
        let stagingRichTextsDirectory = temporaryDirectory.appendingPathComponent("staging-\(backupRichTextsDirectoryName)", isDirectory: true)
        var stagedImageFileNames: [String] = []
        var stagedRichTextFileNames: [String] = []

        let restoredItems = try items.compactMap { item throws -> ClipboardItem? in
            try stageBackupAttachments(
                for: item,
                backupURL: backupURL,
                stagingImagesDirectory: stagingImagesDirectory,
                stagingRichTextsDirectory: stagingRichTextsDirectory,
                stagedImageFileNames: &stagedImageFileNames,
                stagedRichTextFileNames: &stagedRichTextFileNames,
                missingAttachmentCount: &missingAttachmentCount
            )
        }

        try commitStagedAttachments(
            stagedImageFileNames: stagedImageFileNames,
            stagedRichTextFileNames: stagedRichTextFileNames,
            stagingImagesDirectory: stagingImagesDirectory,
            stagingRichTextsDirectory: stagingRichTextsDirectory
        )

        return BackupImportResult(
            items: restoredItems,
            groups: snapshot.groups,
            totalItems: items.count,
            missingAttachmentCount: missingAttachmentCount
        )
    }

    private static func copySQLiteBackupFiles(from sourceURL: URL, to destinationURL: URL) throws {
        let fileManager = FileManager.default
        try validateSQLiteBackupFileIsRegular(sourceURL)
        try fileManager.copyItem(at: sourceURL, to: destinationURL)
        try validateSQLiteBackupFileIsRegular(destinationURL)

        for suffix in ["-wal", "-shm"] {
            let sourceSidecarURL = URL(fileURLWithPath: sourceURL.path + suffix)
            guard fileManager.fileExists(atPath: sourceSidecarURL.path) else {
                continue
            }

            let destinationSidecarURL = URL(fileURLWithPath: destinationURL.path + suffix)
            try validateSQLiteBackupFileIsRegular(sourceSidecarURL)
            try fileManager.copyItem(at: sourceSidecarURL, to: destinationSidecarURL)
            try validateSQLiteBackupFileIsRegular(destinationSidecarURL)
        }
    }

    private static func validateSQLiteBackupFileIsRegular(_ url: URL) throws {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular else {
            throw HistoryExportError.invalidSQLiteBackupFile(url.lastPathComponent)
        }
    }

    private static func validateBackupSchemaVersion(at sqliteURL: URL) throws {
        let database = try SQLiteDatabase(url: sqliteURL)
        let userVersion = try database.queryInt("PRAGMA user_version")
        database.close()

        guard userVersion == SQLiteClipboardStore.currentSchemaVersion else {
            throw HistoryExportError.incompatibleSQLiteBackupSchema(userVersion)
        }
    }

    private static func stageBackupAttachments(
        for item: ClipboardItem,
        backupURL: URL,
        stagingImagesDirectory: URL,
        stagingRichTextsDirectory: URL,
        stagedImageFileNames: inout [String],
        stagedRichTextFileNames: inout [String],
        missingAttachmentCount: inout Int
    ) throws -> ClipboardItem? {
        if let imageFileName = item.imageFileName {
            guard try stageBackupImageAttachment(
                fileName: imageFileName,
                backupURL: backupURL,
                stagingImagesDirectory: stagingImagesDirectory,
                missingAttachmentCount: &missingAttachmentCount
            ) else {
                return nil
            }
            stagedImageFileNames.append(imageFileName)
        }

        var restoredItem = item
        if let richTextFileName = item.richTextFileName {
            let restored = try stageBackupRichTextAttachment(
                fileName: richTextFileName,
                backupURL: backupURL,
                stagingRichTextsDirectory: stagingRichTextsDirectory,
                missingAttachmentCount: &missingAttachmentCount
            )
            if restored {
                stagedRichTextFileNames.append(richTextFileName)
            } else {
                restoredItem = item.updatingEditableContent(
                    text: item.text,
                    url: item.url,
                    linkTitle: item.linkTitle,
                    linkSubtitle: item.linkSubtitle,
                    preserveLinkImage: true,
                    richTextFileUpdate: .remove
                )
            }
        }

        return restoredItem
    }

    private static func stageBackupImageAttachment(
        fileName: String,
        backupURL: URL,
        stagingImagesDirectory: URL,
        missingAttachmentCount: inout Int
    ) throws -> Bool {
        let backupImagesDirectory = backupURL.appendingPathComponent(backupImagesDirectoryName, isDirectory: true)
        guard try validateBackupAttachmentDirectory(backupImagesDirectory) else {
            missingAttachmentCount += 1
            return false
        }

        let backupImageURL = try backupAttachmentFileURL(fileName: fileName, in: backupImagesDirectory)
        let stagedImageURL = try backupAttachmentFileURL(fileName: fileName, in: stagingImagesDirectory)
        guard FileManager.default.fileExists(atPath: backupImageURL.path) else {
            missingAttachmentCount += 1
            return false
        }

        try stageAttachment(
            from: backupImageURL,
            sourceDirectoryURL: backupImagesDirectory,
            to: stagedImageURL,
            destinationDirectoryURL: stagingImagesDirectory,
            fileName: fileName
        )
        return true
    }

    private static func stageBackupRichTextAttachment(
        fileName: String,
        backupURL: URL,
        stagingRichTextsDirectory: URL,
        missingAttachmentCount: inout Int
    ) throws -> Bool {
        let backupRichTextsDirectory = backupURL.appendingPathComponent(backupRichTextsDirectoryName, isDirectory: true)
        guard try validateBackupAttachmentDirectory(backupRichTextsDirectory) else {
            missingAttachmentCount += 1
            return false
        }

        let backupRichTextURL = try backupAttachmentFileURL(fileName: fileName, in: backupRichTextsDirectory)
        let stagedRichTextURL = try backupAttachmentFileURL(fileName: fileName, in: stagingRichTextsDirectory)
        guard FileManager.default.fileExists(atPath: backupRichTextURL.path) else {
            missingAttachmentCount += 1
            return false
        }

        try stageAttachment(
            from: backupRichTextURL,
            sourceDirectoryURL: backupRichTextsDirectory,
            to: stagedRichTextURL,
            destinationDirectoryURL: stagingRichTextsDirectory,
            fileName: fileName
        )

        let companionName = rawHTMLCompanionFileName(for: fileName)
        let backupCompanionURL = try backupAttachmentFileURL(fileName: companionName, in: backupRichTextsDirectory)
        if FileManager.default.fileExists(atPath: backupCompanionURL.path) {
            let stagedCompanionURL = try backupAttachmentFileURL(fileName: companionName, in: stagingRichTextsDirectory)
            try stageAttachment(
                from: backupCompanionURL,
                sourceDirectoryURL: backupRichTextsDirectory,
                to: stagedCompanionURL,
                destinationDirectoryURL: stagingRichTextsDirectory,
                fileName: companionName
            )
        }
        return true
    }

    private static func stageAttachment(
        from sourceURL: URL,
        sourceDirectoryURL: URL,
        to destinationURL: URL,
        destinationDirectoryURL: URL,
        fileName: String
    ) throws {
        let fileManager = FileManager.default
        try validateAttachmentURL(sourceURL, isInside: sourceDirectoryURL, fileName: fileName)
        try validateAttachmentURL(destinationURL, isInside: destinationDirectoryURL, fileName: fileName)
        try validateBackupAttachmentFileIsRegular(sourceURL, fileName: fileName)
        try fileManager.createDirectory(at: destinationDirectoryURL, withIntermediateDirectories: true)
        if !fileManager.fileExists(atPath: destinationURL.path) {
            try fileManager.copyItem(at: sourceURL, to: destinationURL)
        }
    }

    private static func commitStagedAttachments(
        stagedImageFileNames: [String],
        stagedRichTextFileNames: [String],
        stagingImagesDirectory: URL,
        stagingRichTextsDirectory: URL
    ) throws {
        let fileManager = FileManager.default
        var createdURLs: [URL] = []
        do {
            if !stagedImageFileNames.isEmpty {
                let liveImagesDirectory = try ClipEaseStoragePaths.imagesDirectory()
                try fileManager.createDirectory(at: liveImagesDirectory, withIntermediateDirectories: true)
                try validateLiveAttachmentDirectory(liveImagesDirectory)
                for fileName in Set(stagedImageFileNames) {
                    let sourceURL = try backupAttachmentFileURL(fileName: fileName, in: stagingImagesDirectory)
                    let destinationURL = try backupAttachmentFileURL(fileName: fileName, in: liveImagesDirectory)
                    if try copyIfMissing(
                        from: sourceURL,
                        sourceDirectoryURL: stagingImagesDirectory,
                        to: destinationURL,
                        destinationDirectoryURL: liveImagesDirectory,
                        fileName: fileName
                    ) {
                        createdURLs.append(destinationURL)
                    }
                }
            }

            if !stagedRichTextFileNames.isEmpty {
                let liveRichTextsDirectory = try ClipEaseStoragePaths.richTextsDirectory()
                try fileManager.createDirectory(at: liveRichTextsDirectory, withIntermediateDirectories: true)
                try validateLiveAttachmentDirectory(liveRichTextsDirectory)
                for fileName in Set(stagedRichTextFileNames) {
                    let sourceURL = try backupAttachmentFileURL(fileName: fileName, in: stagingRichTextsDirectory)
                    let destinationURL = try backupAttachmentFileURL(fileName: fileName, in: liveRichTextsDirectory)
                    if try copyIfMissing(
                        from: sourceURL,
                        sourceDirectoryURL: stagingRichTextsDirectory,
                        to: destinationURL,
                        destinationDirectoryURL: liveRichTextsDirectory,
                        fileName: fileName
                    ) {
                        createdURLs.append(destinationURL)
                    }

                    let companionName = rawHTMLCompanionFileName(for: fileName)
                    let companionSourceURL = try backupAttachmentFileURL(fileName: companionName, in: stagingRichTextsDirectory)
                    if fileManager.fileExists(atPath: companionSourceURL.path) {
                        let companionDestinationURL = try backupAttachmentFileURL(fileName: companionName, in: liveRichTextsDirectory)
                        if try copyIfMissing(
                            from: companionSourceURL,
                            sourceDirectoryURL: stagingRichTextsDirectory,
                            to: companionDestinationURL,
                            destinationDirectoryURL: liveRichTextsDirectory,
                            fileName: companionName
                        ) {
                            createdURLs.append(companionDestinationURL)
                        }
                    }
                }
            }
        } catch {
            for createdURL in createdURLs {
                try? fileManager.removeItem(at: createdURL)
            }
            throw error
        }
    }

    private static func copyIfMissing(
        from sourceURL: URL,
        sourceDirectoryURL: URL,
        to destinationURL: URL,
        destinationDirectoryURL: URL,
        fileName: String
    ) throws -> Bool {
        let fileManager = FileManager.default
        try validateAttachmentURL(sourceURL, isInside: sourceDirectoryURL, fileName: fileName)
        try validateAttachmentURL(destinationURL, isInside: destinationDirectoryURL, fileName: fileName)
        try validateBackupAttachmentFileIsRegular(sourceURL, fileName: fileName)
        if fileManager.fileExists(atPath: destinationURL.path) {
            return false
        }
        try fileManager.copyItem(at: sourceURL, to: destinationURL)
        return true
    }

    private static func rawHTMLCompanionFileName(for fileName: String) -> String {
        ".\(fileName).raw.html"
    }

    fileprivate static func restoreBackupImageAttachment(
        fileName: String,
        backupURL: URL,
        missingAttachmentCount: inout Int
    ) throws -> Bool {
        let backupImagesDirectory = backupURL.appendingPathComponent(backupImagesDirectoryName, isDirectory: true)
        let liveImagesDirectory = try ClipEaseStoragePaths.imagesDirectory()
        guard try validateBackupAttachmentDirectory(backupImagesDirectory) else {
            missingAttachmentCount += 1
            return false
        }

        let backupImageURL = try backupAttachmentFileURL(fileName: fileName, in: backupImagesDirectory)
        let liveImageURL = try backupAttachmentFileURL(fileName: fileName, in: liveImagesDirectory)
        guard FileManager.default.fileExists(atPath: backupImageURL.path) else {
            missingAttachmentCount += 1
            return false
        }

        try validateLiveAttachmentDirectory(liveImagesDirectory)
        try restoreAttachment(
            from: backupImageURL,
            sourceDirectoryURL: backupImagesDirectory,
            to: liveImageURL,
            destinationDirectoryURL: liveImagesDirectory,
            fileName: fileName
        )
        return true
    }

    fileprivate static func restoreBackupRichTextAttachment(
        fileName: String,
        backupURL: URL,
        missingAttachmentCount: inout Int
    ) throws -> Bool {
        let backupRichTextsDirectory = backupURL.appendingPathComponent(backupRichTextsDirectoryName, isDirectory: true)
        let liveRichTextsDirectory = try ClipEaseStoragePaths.richTextsDirectory()
        guard try validateBackupAttachmentDirectory(backupRichTextsDirectory) else {
            missingAttachmentCount += 1
            return false
        }

        let backupRichTextURL = try backupAttachmentFileURL(fileName: fileName, in: backupRichTextsDirectory)
        let liveRichTextURL = try backupAttachmentFileURL(fileName: fileName, in: liveRichTextsDirectory)
        guard FileManager.default.fileExists(atPath: backupRichTextURL.path) else {
            missingAttachmentCount += 1
            return false
        }

        try validateLiveAttachmentDirectory(liveRichTextsDirectory)
        try restoreAttachment(
            from: backupRichTextURL,
            sourceDirectoryURL: backupRichTextsDirectory,
            to: liveRichTextURL,
            destinationDirectoryURL: liveRichTextsDirectory,
            fileName: fileName
        )
        return true
    }

    private static func backupAttachmentFileURL(fileName: String, in directoryURL: URL) throws -> URL {
        do {
            return try ClipEaseStoragePaths.attachmentFileURL(fileName: fileName, in: directoryURL)
        } catch ClipEaseStoragePathError.invalidAttachmentFileName(_) {
            throw HistoryExportError.invalidBackupAttachmentFileName(fileName)
        } catch ClipEaseStoragePathError.attachmentPathOutsideDirectory(_, _) {
            throw HistoryExportError.invalidBackupAttachmentPath(fileName)
        }
    }

    private static func validateAttachmentURL(_ fileURL: URL, isInside directoryURL: URL, fileName: String) throws {
        do {
            try ClipEaseStoragePaths.validateAttachmentURL(fileURL, isInside: directoryURL, fileName: fileName)
        } catch {
            throw HistoryExportError.invalidBackupAttachmentPath(fileName)
        }
    }

    private static func validateBackupAttachmentDirectory(_ directoryURL: URL) throws -> Bool {
        let fileManager = FileManager.default
        if (try? fileManager.destinationOfSymbolicLink(atPath: directoryURL.path)) != nil {
            throw HistoryExportError.invalidBackupAttachmentDirectory(directoryURL.lastPathComponent)
        }

        var isDirectory = ObjCBool(false)
        guard fileManager.fileExists(atPath: directoryURL.path, isDirectory: &isDirectory) else {
            return false
        }

        guard isDirectory.boolValue else {
            throw HistoryExportError.invalidBackupAttachmentDirectory(directoryURL.lastPathComponent)
        }

        return true
    }

    private static func validateLiveAttachmentDirectory(_ directoryURL: URL) throws {
        do {
            try ClipEaseStoragePaths.validateLiveAttachmentDirectory(directoryURL)
        } catch {
            throw HistoryExportError.invalidBackupAttachmentDirectory(directoryURL.lastPathComponent)
        }
    }

    fileprivate static func restoreAttachment(
        from sourceURL: URL,
        sourceDirectoryURL: URL,
        to destinationURL: URL,
        destinationDirectoryURL: URL,
        fileName: String
    ) throws {
        let fileManager = FileManager.default
        try validateAttachmentURL(sourceURL, isInside: sourceDirectoryURL, fileName: fileName)
        try validateAttachmentURL(destinationURL, isInside: destinationDirectoryURL, fileName: fileName)
        try validateBackupAttachmentFileIsRegular(sourceURL, fileName: fileName)
        try fileManager.createDirectory(
            at: destinationURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try validateLiveAttachmentDirectory(destinationDirectoryURL)
        try validateAttachmentURL(destinationURL, isInside: destinationDirectoryURL, fileName: fileName)

        if fileManager.fileExists(atPath: destinationURL.path) {
            return
        }

        try fileManager.copyItem(at: sourceURL, to: destinationURL)
    }

    private static func validateBackupAttachmentFileIsRegular(_ url: URL, fileName: String) throws {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular else {
            throw HistoryExportError.invalidBackupAttachmentFile(fileName)
        }
    }

    private static func copyAttachments(
        for items: [ClipboardItem],
        fromImagesDirectory: URL?,
        fromRichTextsDirectory: URL?,
        toImagesDirectory: URL,
        toRichTextsDirectory: URL
    ) throws {
        let fileManager = FileManager.default
        let imageNames = Set(items.compactMap(\.imageFileName))
        if let fromImagesDirectory, !imageNames.isEmpty {
            try fileManager.createDirectory(at: toImagesDirectory, withIntermediateDirectories: true)
            try imageNames.forEach { fileName in
                let sourceURL = try ClipEaseStoragePaths.attachmentFileURL(fileName: fileName, in: fromImagesDirectory)
                let destinationURL = try ClipEaseStoragePaths.attachmentFileURL(fileName: fileName, in: toImagesDirectory)
                guard fileManager.fileExists(atPath: sourceURL.path) else {
                    return
                }

                try fileManager.copyItem(at: sourceURL, to: destinationURL)
            }
        }

        let richTextNames = Set(items.compactMap(\.richTextFileName))
        if let fromRichTextsDirectory, !richTextNames.isEmpty {
            try fileManager.createDirectory(at: toRichTextsDirectory, withIntermediateDirectories: true)
            try richTextNames.forEach { fileName in
                let sourceURL = try ClipEaseStoragePaths.attachmentFileURL(fileName: fileName, in: fromRichTextsDirectory)
                let destinationURL = try ClipEaseStoragePaths.attachmentFileURL(fileName: fileName, in: toRichTextsDirectory)
                guard fileManager.fileExists(atPath: sourceURL.path) else {
                    return
                }

                try fileManager.copyItem(at: sourceURL, to: destinationURL)

                let companionName = rawHTMLCompanionFileName(for: fileName)
                let companionSourceURL = try ClipEaseStoragePaths.attachmentFileURL(fileName: companionName, in: fromRichTextsDirectory)
                if fileManager.fileExists(atPath: companionSourceURL.path) {
                    let companionDestinationURL = try ClipEaseStoragePaths.attachmentFileURL(fileName: companionName, in: toRichTextsDirectory)
                    try fileManager.copyItem(at: companionSourceURL, to: companionDestinationURL)
                }
            }
        }
    }
}

private struct HistoryExport: Codable {
    let exportedAt: Date
    let itemCount: Int
    let groups: [ExportedClipboardGroup]?
    let items: [ExportedClipboardItem]
}

private struct ExportedClipboardGroup: Codable {
    let id: UUID
    let name: String
    let colorHex: String
    let iconName: String
    let sortOrder: Int
    let createdAt: Date
    let updatedAt: Date

    init(_ group: ClipboardGroup) {
        self.id = group.id
        self.name = group.name
        self.colorHex = group.colorHex
        self.iconName = group.iconName
        self.sortOrder = group.sortOrder
        self.createdAt = group.createdAt
        self.updatedAt = group.updatedAt
    }

    var clipboardGroup: ClipboardGroup {
        ClipboardGroup(
            id: id,
            name: name,
            colorHex: colorHex,
            iconName: iconName,
            sortOrder: sortOrder,
            createdAt: createdAt,
            updatedAt: updatedAt
        )
    }
}

private struct ExportedClipboardItem: Codable {
    let id: UUID
    let type: String
    let text: String
    let urlString: String?
    let linkTitle: String?
    let linkSubtitle: String?
    let imageFileName: String?
    let imageWidth: Int?
    let imageHeight: Int?
    let richTextFileName: String?
    let fileReferences: [ExportedClipboardFileReference]?
    let createdAt: Date
    let sourceAppName: String
    let sourceBundleID: String?
    let isPinned: Bool
    let pinnedAt: Date?
    let groupID: UUID?
    let groupedAt: Date?
    let ocrStatus: ClipboardOCRStatus
    let ocrText: String
    let ocrEmails: [String]
    let ocrPhoneNumbers: [String]
    let ocrURLs: [String]
    let ocrUpdatedAt: Date?

    init(_ item: ClipboardItem) {
        self.id = item.id
        self.type = item.type.rawValue
        self.text = item.text
        self.urlString = item.url?.absoluteString
        self.linkTitle = item.linkTitle
        self.linkSubtitle = item.linkSubtitle
        self.imageFileName = item.imageFileName
        self.imageWidth = item.imageWidth
        self.imageHeight = item.imageHeight
        self.richTextFileName = item.richTextFileName
        self.fileReferences = item.fileReferences.map(ExportedClipboardFileReference.init)
        self.createdAt = item.createdAt
        self.sourceAppName = item.sourceAppName
        self.sourceBundleID = item.sourceBundleID
        self.isPinned = item.isPinned
        self.pinnedAt = item.pinnedAt
        self.groupID = item.groupID
        self.groupedAt = item.groupedAt
        self.ocrStatus = item.ocrStatus
        self.ocrText = item.ocrText
        self.ocrEmails = item.ocrEmails
        self.ocrPhoneNumbers = item.ocrPhoneNumbers
        self.ocrURLs = item.ocrURLs
        self.ocrUpdatedAt = item.ocrUpdatedAt
    }

    var clipboardItem: ClipboardItem? {
        switch ClipboardItemType(rawValue: type) ?? .text {
        case .image:
            return nil
        case .text, .link, .color, .file:
            return ClipboardItem(
                id: id,
                type: ClipboardItemType(rawValue: type) ?? .text,
                text: text,
                url: urlString.flatMap(URL.init(string:)),
                linkTitle: linkTitle,
                linkSubtitle: linkSubtitle,
                imageFileName: nil,
                imageWidth: nil,
                imageHeight: nil,
                imageHash: nil,
                richTextFileName: nil,
                fileReferences: restoredFileReferences(itemID: id),
                createdAt: createdAt,
                sourceAppName: sourceAppName,
                sourceBundleID: sourceBundleID,
                iconName: "doc.on.clipboard",
                iconFileName: nil,
                headerColorHex: "#0A84FF",
                isPinned: isPinned,
                pinnedAt: pinnedAt,
                groupID: groupID,
                groupedAt: groupedAt,
                ocrStatus: .none,
                ocrText: "",
                ocrEmails: [],
                ocrPhoneNumbers: [],
                ocrURLs: [],
                ocrUpdatedAt: nil
            )
        }
    }

    func clipboardItemForBackupImport(
        backupURL: URL,
        missingAttachmentCount: inout Int
    ) throws -> ClipboardItem? {
        let itemType = ClipboardItemType(rawValue: type) ?? .text
        switch itemType {
        case .image:
            guard let imageFileName,
                  let imageWidth,
                  let imageHeight else {
                return nil
            }

            guard try HistoryExportService.restoreBackupImageAttachment(
                fileName: imageFileName,
                backupURL: backupURL,
                missingAttachmentCount: &missingAttachmentCount
            ) else {
                return nil
            }

            return ClipboardItem(
                id: id,
                type: .image,
                text: text,
                url: nil,
                linkTitle: linkTitle,
                linkSubtitle: linkSubtitle,
                imageFileName: imageFileName,
                imageWidth: imageWidth,
                imageHeight: imageHeight,
                imageHash: nil,
                richTextFileName: nil,
                fileReferences: [],
                createdAt: createdAt,
                sourceAppName: sourceAppName,
                sourceBundleID: sourceBundleID,
                iconName: "photo",
                iconFileName: nil,
                headerColorHex: "#0A84FF",
                isPinned: isPinned,
                pinnedAt: pinnedAt,
                groupID: groupID,
                groupedAt: groupedAt,
                ocrStatus: .none,
                ocrText: "",
                ocrEmails: [],
                ocrPhoneNumbers: [],
                ocrURLs: [],
                ocrUpdatedAt: nil
            )
        case .text, .link, .color, .file:
            var restoredRichTextFileName: String?
            if let richTextFileName {
                if try HistoryExportService.restoreBackupRichTextAttachment(
                    fileName: richTextFileName,
                    backupURL: backupURL,
                    missingAttachmentCount: &missingAttachmentCount
                ) {
                    restoredRichTextFileName = richTextFileName
                }
            }

            return ClipboardItem(
                id: id,
                type: itemType,
                text: text,
                url: urlString.flatMap(URL.init(string:)),
                linkTitle: linkTitle,
                linkSubtitle: linkSubtitle,
                imageFileName: nil,
                imageWidth: nil,
                imageHeight: nil,
                imageHash: nil,
                richTextFileName: restoredRichTextFileName,
                fileReferences: restoredFileReferences(itemID: id),
                createdAt: createdAt,
                sourceAppName: sourceAppName,
                sourceBundleID: sourceBundleID,
                iconName: "doc.on.clipboard",
                iconFileName: nil,
                headerColorHex: "#0A84FF",
                isPinned: isPinned,
                pinnedAt: pinnedAt,
                groupID: groupID,
                groupedAt: groupedAt,
                ocrStatus: .none,
                ocrText: "",
                ocrEmails: [],
                ocrPhoneNumbers: [],
                ocrURLs: [],
                ocrUpdatedAt: nil
            )
        }
    }

    private func restoredFileReferences(itemID: UUID) -> [ClipboardFileReference] {
        (fileReferences ?? []).enumerated().map { index, fileReference in
            fileReference.clipboardFileReference(itemID: itemID, fallbackOrderIndex: index)
        }
    }
}

private struct ExportedClipboardFileReference: Codable {
    let id: UUID
    let orderIndex: Int
    let path: String
    let displayName: String
    let fileExtension: String?
    let contentType: String?
    let fileSize: Int?
    let modifiedAt: Date?
    let isDirectory: Bool
    let isAlias: Bool
    let pathStatus: String
    let lastCheckedAt: Date?
    let createdAt: Date

    init(_ fileReference: ClipboardFileReference) {
        self.id = fileReference.id
        self.orderIndex = fileReference.orderIndex
        self.path = fileReference.path
        self.displayName = fileReference.displayName
        self.fileExtension = fileReference.fileExtension
        self.contentType = fileReference.contentType
        self.fileSize = fileReference.fileSize
        self.modifiedAt = fileReference.modifiedAt
        self.isDirectory = fileReference.isDirectory
        self.isAlias = fileReference.isAlias
        self.pathStatus = fileReference.pathStatus.rawValue
        self.lastCheckedAt = fileReference.lastCheckedAt
        self.createdAt = fileReference.createdAt
    }

    func clipboardFileReference(itemID: UUID, fallbackOrderIndex: Int) -> ClipboardFileReference {
        ClipboardFileReference(
            id: id,
            itemID: itemID,
            orderIndex: orderIndex >= 0 ? orderIndex : fallbackOrderIndex,
            path: path,
            displayName: displayName,
            fileExtension: fileExtension,
            contentType: contentType,
            fileSize: fileSize,
            modifiedAt: modifiedAt,
            isDirectory: isDirectory,
            isAlias: isAlias,
            pathStatus: ClipboardFilePathStatus(rawValue: pathStatus) ?? .unknown,
            lastCheckedAt: lastCheckedAt,
            createdAt: createdAt
        )
    }
}
