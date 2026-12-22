import Foundation

typealias AttachmentResourceValuesProvider = @Sendable (URL, Set<URLResourceKey>) throws -> URLResourceValues

struct OrphanedAttachmentCleanupResult: Sendable {
    let removedFiles: Int
    let removedBytes: UInt64

    var formattedRemovedSize: String {
        ByteCountFormatter.string(
            fromByteCount: Int64(removedBytes),
            countStyle: .file
        )
    }
}

enum OrphanedAttachmentCleaner {
    static func candidates(
        items: [ClipboardItem],
        fileManager: FileManager = .default,
        resourceValuesProvider: @escaping AttachmentResourceValuesProvider = { url, keys in
            try url.resourceValues(forKeys: keys)
        }
    ) -> ClipboardAttachmentCleanup {
        let referencedImages = Set(items.compactMap(\.imageFileName))
        let referencedRichTexts = referencedRichTextAndCompanionFileNames(from: items)
        let imageCandidates = fileNames(
            in: try? ClipEaseStoragePaths.imagesDirectory(fileManager: fileManager),
            referencedFileNames: referencedImages,
            fileManager: fileManager,
            resourceValuesProvider: resourceValuesProvider
        ).union(
            fileNames(
                in: try? ClipEaseStoragePaths.thumbnailsDirectory(fileManager: fileManager),
                referencedFileNames: referencedImages,
                fileManager: fileManager,
                resourceValuesProvider: resourceValuesProvider
            )
        ).subtracting(referencedImages)
        let richTextCandidates = fileNames(
            in: try? ClipEaseStoragePaths.richTextsDirectory(fileManager: fileManager),
            referencedFileNames: referencedRichTexts,
            includeHiddenFiles: true,
            fileManager: fileManager,
            resourceValuesProvider: resourceValuesProvider
        ).subtracting(referencedRichTexts)

        return ClipboardAttachmentCleanup(
            imageFileNames: imageCandidates,
            richTextFileNames: richTextCandidates
        )
    }

    static func clean(
        items: [ClipboardItem],
        fileManager: FileManager = .default,
        resourceValuesProvider: @escaping AttachmentResourceValuesProvider = { url, keys in
            try url.resourceValues(forKeys: keys)
        }
    ) -> OrphanedAttachmentCleanupResult {
        let referencedImages = Set(items.compactMap(\.imageFileName))
        let referencedRichTexts = referencedRichTextAndCompanionFileNames(from: items)

        var removedFiles = 0
        var removedBytes: UInt64 = 0

        cleanDirectory(
            try? ClipEaseStoragePaths.imagesDirectory(fileManager: fileManager),
            referencedFileNames: referencedImages,
            includeHiddenFiles: false,
            fileManager: fileManager,
            resourceValuesProvider: resourceValuesProvider,
            removedFiles: &removedFiles,
            removedBytes: &removedBytes
        )
        cleanDirectory(
            try? ClipEaseStoragePaths.thumbnailsDirectory(fileManager: fileManager),
            referencedFileNames: referencedImages,
            includeHiddenFiles: false,
            fileManager: fileManager,
            resourceValuesProvider: resourceValuesProvider,
            removedFiles: &removedFiles,
            removedBytes: &removedBytes
        )
        cleanDirectory(
            try? ClipEaseStoragePaths.richTextsDirectory(fileManager: fileManager),
            referencedFileNames: referencedRichTexts,
            includeHiddenFiles: true,
            fileManager: fileManager,
            resourceValuesProvider: resourceValuesProvider,
            removedFiles: &removedFiles,
            removedBytes: &removedBytes
        )

        return OrphanedAttachmentCleanupResult(
            removedFiles: removedFiles,
            removedBytes: removedBytes
        )
    }

    static func referencedRichTextAndCompanionFileNames(from items: [ClipboardItem]) -> Set<String> {
        var names = Set<String>()
        for fileName in items.compactMap(\.richTextFileName) {
            names.insert(fileName)
            names.insert(".\(fileName).raw.html")
        }
        return names
    }

    private static func fileNames(
        in directoryURL: URL?,
        referencedFileNames: Set<String>,
        includeHiddenFiles: Bool = false,
        fileManager: FileManager,
        resourceValuesProvider: @escaping AttachmentResourceValuesProvider
    ) -> Set<String> {
        let options: FileManager.DirectoryEnumerationOptions = includeHiddenFiles ? [] : [.skipsHiddenFiles]
        guard let directoryURL,
              let fileURLs = try? fileManager.contentsOfDirectory(
                at: directoryURL,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: options
              ) else {
            return []
        }

        return Set(fileURLs.compactMap { fileURL in
            let name = fileURL.lastPathComponent
            if name == ".DS_Store" {
                return nil
            }
            if includeHiddenFiles, name.hasPrefix("."), !name.hasSuffix(".raw.html") {
                return nil
            }
            guard !referencedFileNames.contains(name),
                  let values = try? resourceValuesProvider(fileURL, [.isRegularFileKey]),
                  values.isRegularFile == true else {
                return nil
            }
            return name
        })
    }

    private static func cleanDirectory(
        _ directoryURL: URL?,
        referencedFileNames: Set<String>,
        includeHiddenFiles: Bool,
        fileManager: FileManager,
        resourceValuesProvider: @escaping AttachmentResourceValuesProvider,
        removedFiles: inout Int,
        removedBytes: inout UInt64
    ) {
        let options: FileManager.DirectoryEnumerationOptions = includeHiddenFiles ? [] : [.skipsHiddenFiles]
        guard let directoryURL,
              let fileURLs = try? fileManager.contentsOfDirectory(
                at: directoryURL,
                includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
                options: options
              ) else {
            return
        }

        for fileURL in fileURLs {
            let name = fileURL.lastPathComponent
            if name == ".DS_Store" {
                continue
            }
            if includeHiddenFiles, name.hasPrefix("."), !name.hasSuffix(".raw.html") {
                continue
            }
            guard !referencedFileNames.contains(name),
                  let values = try? resourceValuesProvider(fileURL, [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true else {
                continue
            }

            let fileSize = UInt64(values.fileSize ?? 0)
            do {
                try fileManager.removeItem(at: fileURL)
                removedFiles += 1
                removedBytes += fileSize
            } catch {
                NSLog("ClipEase failed to remove orphaned attachment: \(fileURL.path), \(error.localizedDescription)")
            }
        }
    }
}
