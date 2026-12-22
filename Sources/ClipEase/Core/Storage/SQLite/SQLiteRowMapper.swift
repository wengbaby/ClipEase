import Foundation

struct SQLiteAssetRow {
    let type: String
    let fileName: String
    let width: Int?
    let height: Int?
}

struct SQLiteOCRResultRow {
    let status: ClipboardOCRStatus
    let text: String
    let emails: [String]
    let phoneNumbers: [String]
    let urls: [String]
    let textRegions: [ClipboardOCRTextRegion]
    let updatedAt: Date?
}

struct SQLiteGroupItemRow {
    let groupID: UUID
    let createdAt: Date
    let sortOrder: Int
}

enum SQLiteRowMapper {
    static func makeItem(
        from row: SQLiteRow,
        id: UUID,
        assets: [SQLiteAssetRow],
        fileReferences: [ClipboardFileReference],
        groupInfo: SQLiteGroupItemRow?,
        ocrResult: SQLiteOCRResultRow?
    ) -> ClipboardItem {
        let imageAsset = assets.first { $0.type == "image" }
        let richTextAsset = assets.first { $0.type == "rich_text" }

        let resolvedType = ClipboardItemType(rawValue: row.requiredText("type")) ?? .text
        let rawURLString = row.optionalText("url")
        let safeURL: URL? = resolvedType == .link
            ? URLParser.safeExternalHTTPURL(from: rawURLString)
            : URLParser.safeExternalHTTPURL(from: rawURLString)

        return ClipboardItem(
            id: id,
            type: resolvedType,
            text: row.requiredText("plain_text"),
            url: safeURL,
            linkTitle: row.optionalText("link_title"),
            linkSubtitle: row.optionalText("link_subtitle"),
            imageFileName: imageAsset?.fileName,
            imageWidth: imageAsset?.width,
            imageHeight: imageAsset?.height,
            imageHash: row.optionalText("content_hash"),
            richTextFileName: richTextAsset?.fileName,
            fileReferences: fileReferences,
            createdAt: Date(timeIntervalSince1970: row.requiredDouble("created_at")),
            sourceAppName: row.requiredText("source_app_name"),
            sourceBundleID: row.optionalText("source_bundle_id"),
            iconName: row.requiredText("source_icon_name"),
            iconFileName: row.optionalText("source_icon_file_name"),
            headerColorHex: row.requiredText("header_color"),
            isPinned: row.requiredBool("is_pinned"),
            pinnedAt: row.optionalDouble("pinned_at").map(Date.init(timeIntervalSince1970:)),
            groupID: groupInfo?.groupID,
            groupedAt: groupInfo?.createdAt,
            ocrStatus: ocrResult?.status ?? .none,
            ocrText: ocrResult?.text ?? "",
            ocrEmails: ocrResult?.emails ?? [],
            ocrPhoneNumbers: ocrResult?.phoneNumbers ?? [],
            ocrURLs: ocrResult?.urls ?? [],
            ocrTextRegions: ocrResult?.textRegions ?? [],
            ocrUpdatedAt: ocrResult?.updatedAt
        )
    }

    static func searchText(for item: ClipboardItem) -> String {
        item.cardSearchText
    }

    static func escapedFTS5Query(_ query: String) -> String {
        let tokens = query
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
        guard !tokens.isEmpty else {
            return "\"\""
        }

        return tokens
            .map { "\"\($0.replacingOccurrences(of: "\"", with: "\"\""))\"*" }
            .joined(separator: " ")
    }

    static func substringSearchTokens(_ query: String) -> [String] {
        query
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .map { $0.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current) }
    }

    static func requiresSubstringSearch(_ query: String) -> Bool {
        query.unicodeScalars.contains(where: isCJKScalar)
    }

    static func cjkSearchTokens(for normalizedSearchText: String) -> String {
        var seen: Set<String> = []
        var tokens: [String] = []
        var segment: [Unicode.Scalar] = []

        func flushSegment() {
            guard !segment.isEmpty else {
                return
            }
            for scalar in segment {
                let unigram = String(scalar)
                if seen.insert(unigram).inserted {
                    tokens.append(unigram)
                }
            }
            if segment.count >= 2 {
                for index in 0..<(segment.count - 1) {
                    let bigram = String(segment[index]) + String(segment[index + 1])
                    if seen.insert(bigram).inserted {
                        tokens.append(bigram)
                    }
                }
            }
            segment.removeAll(keepingCapacity: true)
        }

        for scalar in normalizedSearchText.unicodeScalars {
            if isCJKScalar(scalar) {
                segment.append(scalar)
            } else {
                flushSegment()
            }
        }
        flushSegment()

        return tokens.joined(separator: " ")
    }

    private static let maxCJKFTS5QueryTerms = 32

    static func escapedCJKFTS5Query(for substringTokens: [String]) -> String? {
        var seen: Set<String> = []
        var terms: [String] = []
        var segment: [Unicode.Scalar] = []

        func appendTerm(_ raw: String) {
            guard terms.count < maxCJKFTS5QueryTerms else {
                return
            }
            if seen.insert(raw).inserted {
                terms.append("\"\(raw.replacingOccurrences(of: "\"", with: "\"\""))\"")
            }
        }

        func flushSegment() {
            guard !segment.isEmpty else {
                return
            }
            if segment.count == 1 {
                appendTerm(String(segment[0]))
            } else {
                for index in 0..<(segment.count - 1) {
                    guard terms.count < maxCJKFTS5QueryTerms else {
                        break
                    }
                    appendTerm(String(segment[index]) + String(segment[index + 1]))
                }
            }
            segment.removeAll(keepingCapacity: true)
        }

        for token in substringTokens {
            guard terms.count < maxCJKFTS5QueryTerms else {
                break
            }
            for scalar in token.unicodeScalars {
                if isCJKScalar(scalar) {
                    segment.append(scalar)
                } else {
                    flushSegment()
                }
            }
            flushSegment()
        }

        guard !terms.isEmpty else {
            return nil
        }
        return terms.joined(separator: " ")
    }

    private static func isCJKScalar(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x30A0, 0x30FB:
            false
        case 0x3400...0x4DBF,
             0x4E00...0x9FFF,
             0x3040...0x30FF,
             0xAC00...0xD7AF,
             0x20000...0x2FA1F:
            true
        default:
            false
        }
    }

    static func encodeList(_ values: [String]) -> String {
        guard !values.isEmpty else {
            return "[]"
        }
        return (try? String(data: JSONEncoder().encode(values), encoding: .utf8)) ?? "[]"
    }

    static func decodeList(_ text: String) -> [String] {
        guard !text.isEmpty, text != "[]",
              let data = text.data(using: .utf8),
              let values = try? JSONDecoder().decode([String].self, from: data) else {
            return []
        }

        return values
    }

    static func encodeRegions(_ regions: [ClipboardOCRTextRegion]) -> String {
        guard !regions.isEmpty else {
            return "[]"
        }
        return (try? String(data: JSONEncoder().encode(regions), encoding: .utf8)) ?? "[]"
    }

    static func decodeRegions(_ text: String) -> [ClipboardOCRTextRegion] {
        guard !text.isEmpty, text != "[]",
              let data = text.data(using: .utf8),
              let regions = try? JSONDecoder().decode([ClipboardOCRTextRegion].self, from: data) else {
            return []
        }

        return regions
    }
}
