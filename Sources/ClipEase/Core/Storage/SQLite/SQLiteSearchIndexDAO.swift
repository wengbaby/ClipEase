import Foundation

struct SQLiteSearchCursor: Equatable, Sendable {
    let rank: Double?
    let isPinned: Bool
    let createdAt: Date
    let pinnedOrCreatedAt: Date
    let id: ClipboardItem.ID
}

struct SQLiteSearchIDPage: Equatable, Sendable {
    let itemIDs: [ClipboardItem.ID]
    let nextCursor: SQLiteSearchCursor?
}

enum SQLiteSearchIndexDAO {
    static let cjkIndexReadyStateKey = "cjk_index_ready"
    static let pinyinIndexReadyStateKey = "pinyin_index_ready"
    static let searchIndexDirtyStateKey = "search_index_dirty"
    private static let skippedInvalidUUIDCountStateKey = "skipped_invalid_uuid_count"
    private static let deleteBatchSize = 400

    private static func skippedInvalidUUIDCount(in database: SQLiteDatabase) -> Int {
        guard let raw = try? database.query(
            "SELECT value FROM clipboard_search_index_state WHERE key = ?",
            values: [.text(skippedInvalidUUIDCountStateKey)]
        ).first?.optionalText("value"),
              let count = Int(raw),
              count > 0 else {
            return 0
        }
        return count
    }

    static func isCJKIndexReady(in database: SQLiteDatabase) -> Bool {
        let count = try? database.queryInt(
            "SELECT COUNT(*) FROM clipboard_search_index_state WHERE key = ? AND value = '1'",
            values: [.text(cjkIndexReadyStateKey)]
        )
        return (count ?? 0) > 0
    }

    static func isPinyinIndexReady(in database: SQLiteDatabase) -> Bool {
        let count = try? database.queryInt(
            "SELECT COUNT(*) FROM clipboard_search_index_state WHERE key = ? AND value = '1'",
            values: [.text(pinyinIndexReadyStateKey)]
        )
        return (count ?? 0) > 0
    }

    static func clearPinyinTables(in database: SQLiteDatabase) throws {
        if SQLiteSchemaManager.hasPinyinMetaTable(in: database) {
            try database.execute("DELETE FROM clipboard_items_pinyin_meta")
        }
        if SQLiteSchemaManager.hasPinyinFTSTable(in: database) {
            try database.execute("DELETE FROM clipboard_items_pinyin_fts")
        }
    }

    static func markDirty(in database: SQLiteDatabase) throws {
        try database.execute(
            """
            INSERT OR REPLACE INTO clipboard_search_index_state (key, value, updated_at)
            VALUES (?, '1', ?)
            """,
            values: [.text(searchIndexDirtyStateKey), .double(Date().timeIntervalSince1970)]
        )
    }

    private static func isSearchIndexDirty(in database: SQLiteDatabase) -> Bool {
        let count = try? database.queryInt(
            "SELECT COUNT(*) FROM clipboard_search_index_state WHERE key = ? AND value = '1'",
            values: [.text(searchIndexDirtyStateKey)]
        )
        return (count ?? 0) > 0
    }

    static func searchItemIDs(_ query: ClipboardSearchQuery, in database: SQLiteDatabase) throws -> [ClipboardItem.ID] {
        guard let statement = searchItemsStatement(query, in: database) else {
            return []
        }
        let rows = try database.query(statement.sql, values: statement.values)
        return rows.compactMap { UUID(uuidString: $0.requiredText("id")) }
    }

    static func searchPage(
        _ query: ClipboardSearchQuery,
        after cursor: SQLiteSearchCursor?,
        in database: SQLiteDatabase
    ) throws -> SQLiteSearchIDPage {
        guard let statement = searchStatement(query, after: cursor, offset: 0, in: database) else {
            return SQLiteSearchIDPage(itemIDs: [], nextCursor: nil)
        }
        return page(from: try database.query(statement.sql, values: statement.values))
    }

    static func searchPageCancellable(
        _ query: ClipboardSearchQuery,
        after cursor: SQLiteSearchCursor?,
        in database: SQLiteDatabase
    ) async throws -> SQLiteSearchIDPage {
        guard let statement = searchStatement(query, after: cursor, offset: 0, in: database) else {
            return SQLiteSearchIDPage(itemIDs: [], nextCursor: nil)
        }
        let rows = try await database.queryCancellable(
            statement.sql,
            values: statement.values
        )
        return page(from: rows)
    }

    static func explainQueryPlan(
        _ query: ClipboardSearchQuery,
        after cursor: SQLiteSearchCursor?,
        in database: SQLiteDatabase
    ) throws -> [String] {
        guard let statement = searchStatement(query, after: cursor, offset: 0, in: database) else {
            return []
        }
        let rows = try database.query(
            "EXPLAIN QUERY PLAN \(statement.sql)",
            values: statement.values
        )
        return rows.map { $0.requiredText("detail") }
    }

    static func ensureReady(in database: SQLiteDatabase) throws {
        if !SQLiteSchemaManager.hasPinyinMetaTable(in: database)
            || !SQLiteSchemaManager.hasPinyinFTSTable(in: database) {
            try SQLiteSchemaManager.ensurePinyinSearchIndexTable(in: database)
        }
        let hasPinyinFTS = SQLiteSchemaManager.hasPinyinFTSTable(in: database)
        let initialLiveCount = try database.queryInt("SELECT COUNT(*) FROM clipboard_items WHERE is_deleted = 0")
        let knownSkippedInvalidCount = skippedInvalidUUIDCount(in: database)
        let expectedIndexedCount = max(0, initialLiveCount - knownSkippedInvalidCount)
        let initialFTSCount = try database.queryInt("SELECT COUNT(*) FROM clipboard_items_fts")
        let initialCJKFTSCount = try database.queryInt("SELECT COUNT(*) FROM clipboard_items_cjk_fts")
        let initialPinyinMetaCount = try database.queryInt("SELECT COUNT(*) FROM clipboard_items_pinyin_meta")
        let initialPinyinFTSCount = hasPinyinFTS
            ? try database.queryInt("SELECT COUNT(*) FROM clipboard_items_pinyin_fts")
            : initialFTSCount
        let isDirty = isSearchIndexDirty(in: database)

        if isCJKIndexReady(in: database),
           isPinyinIndexReady(in: database),
           !isDirty,
           expectedIndexedCount == initialFTSCount,
           initialFTSCount == initialCJKFTSCount,
           initialFTSCount == initialPinyinMetaCount,
           initialFTSCount == initialPinyinFTSCount {
            let latestFTSRowIsLive: Bool
            if initialFTSCount == 0 {
                latestFTSRowIsLive = true
            } else {
                latestFTSRowIsLive = try database.queryInt(
                    """
                    SELECT COUNT(*)
                    FROM (
                        SELECT item_id FROM clipboard_items_fts ORDER BY rowid DESC LIMIT 1
                    ) AS latest_fts
                    INNER JOIN clipboard_items
                        ON clipboard_items.id = latest_fts.item_id
                       AND clipboard_items.is_deleted = 0
                    """
                ) == 1
            }
            if latestFTSRowIsLive {
                return
            }
        }

        try database.execute("BEGIN IMMEDIATE TRANSACTION")
        do {
            try database.execute(
                """
                DELETE FROM clipboard_items_fts
                WHERE item_id NOT IN (
                    SELECT id FROM clipboard_items WHERE is_deleted = 0
                )
                """
            )
            try database.execute(
                """
                DELETE FROM clipboard_items_cjk_fts
                WHERE rowid NOT IN (SELECT rowid FROM clipboard_items_fts)
                   OR item_id NOT IN (
                    SELECT id FROM clipboard_items WHERE is_deleted = 0
                )
                """
            )
            try database.execute(
                """
                DELETE FROM clipboard_items_pinyin_meta
                WHERE item_id NOT IN (
                    SELECT id FROM clipboard_items WHERE is_deleted = 0
                )
                """
            )
            if hasPinyinFTS {
                try database.execute(
                    """
                    DELETE FROM clipboard_items_pinyin_fts
                    WHERE item_id NOT IN (
                        SELECT id FROM clipboard_items WHERE is_deleted = 0
                    )
                    """
                )
            }
            try database.execute("COMMIT")
        } catch {
            try? database.execute("ROLLBACK")
            throw error
        }

        let itemCount = try database.queryInt("SELECT COUNT(*) FROM clipboard_items WHERE is_deleted = 0")
        let indexedCount = try database.queryInt("SELECT COUNT(*) FROM clipboard_items_fts")
        let batchLimit = 500
        var skippedInvalidCount = 0

        if indexedCount < itemCount {
            var lastRowID = 0
            while true {
                let rows = try database.query(
                    """
                    SELECT
                        ci.rowid AS item_rowid,
                        ci.id, ci.type, ci.plain_text, ci.url, ci.link_title, ci.link_subtitle,
                        ci.source_app_name, ci.created_at,
                        ocr.recognized_text AS ocr_recognized_text,
                        ocr.emails AS ocr_emails,
                        ocr.phone_numbers AS ocr_phone_numbers,
                        ocr.urls AS ocr_urls,
                        (
                            SELECT group_concat(f.file_name || ' ' || f.file_path, ' ')
                            FROM clipboard_item_files f
                            WHERE f.item_id = ci.id
                        ) AS file_search_text
                    FROM clipboard_items ci
                    LEFT JOIN item_ocr_results ocr ON ocr.item_id = ci.id
                    WHERE ci.is_deleted = 0
                      AND ci.rowid > ?
                      AND NOT EXISTS (
                          SELECT 1 FROM clipboard_items_fts fts WHERE fts.item_id = ci.id
                      )
                    ORDER BY ci.rowid ASC
                    LIMIT ?
                    """,
                    values: [.int(lastRowID), .int(batchLimit)]
                )
                guard !rows.isEmpty else {
                    break
                }

                try database.execute("BEGIN IMMEDIATE TRANSACTION")
                do {
                    for row in rows {
                        lastRowID = row.requiredInt("item_rowid")
                        guard let id = UUID(uuidString: row.requiredText("id")) else {
                            skippedInvalidCount += 1
                            continue
                        }

                        try insertText(rebuiltSearchText(from: row), for: id, in: database)
                    }
                    try database.execute("COMMIT")
                } catch {
                    try? database.execute("ROLLBACK")
                    throw error
                }
            }

            try database.execute(
                """
                INSERT OR REPLACE INTO clipboard_search_index_state (key, value, updated_at)
                VALUES ('last_rebuild_count', ?, ?)
                """,
                values: [.text("\(itemCount)"), .double(Date().timeIntervalSince1970)]
            )
        }

        let validIndexedCount = try database.queryInt("SELECT COUNT(*) FROM clipboard_items_fts")
        let computedSkippedCount = max(skippedInvalidCount, max(0, itemCount - validIndexedCount))
        try database.execute(
            """
            INSERT OR REPLACE INTO clipboard_search_index_state (key, value, updated_at)
            VALUES (?, ?, ?)
            """,
            values: [
                .text(skippedInvalidUUIDCountStateKey),
                .text("\(computedSkippedCount)"),
                .double(Date().timeIntervalSince1970)
            ]
        )

        let cjkIndexedCount = try database.queryInt("SELECT COUNT(*) FROM clipboard_items_cjk_fts")
        if cjkIndexedCount < validIndexedCount {
            var lastCJKRowID = 0
            while true {
                let rows = try database.query(
                    """
                    SELECT
                        rowid AS fts_rowid,
                        item_id,
                        search_text
                    FROM clipboard_items_fts
                    WHERE rowid > ?
                      AND rowid NOT IN (SELECT rowid FROM clipboard_items_cjk_fts)
                    ORDER BY rowid ASC
                    LIMIT ?
                    """,
                    values: [.int(lastCJKRowID), .int(batchLimit)]
                )
                guard !rows.isEmpty else {
                    break
                }

                try database.execute("BEGIN IMMEDIATE TRANSACTION")
                do {
                    for row in rows {
                        let ftsRowID = row.requiredInt("fts_rowid")
                        lastCJKRowID = ftsRowID
                        let itemID = row.requiredText("item_id")
                        let searchText = row.requiredText("search_text")
                        try database.execute(
                            "INSERT INTO clipboard_items_cjk_fts (rowid, item_id, cjk_tokens) VALUES (?, ?, ?)",
                            values: [
                                .int(ftsRowID),
                                .text(itemID),
                                .text(SQLiteRowMapper.cjkSearchTokens(for: searchText))
                            ]
                        )
                    }
                    try database.execute("COMMIT")
                } catch {
                    try? database.execute("ROLLBACK")
                    throw error
                }
            }
        }

        let pinyinMetaCount = try database.queryInt("SELECT COUNT(*) FROM clipboard_items_pinyin_meta")
        if pinyinMetaCount < validIndexedCount {
            var lastPinyinRowID = 0
            while true {
                let rows = try database.query(
                    """
                    SELECT
                        rowid AS fts_rowid,
                        item_id,
                        search_text
                    FROM clipboard_items_fts
                    WHERE rowid > ?
                      AND NOT EXISTS (
                          SELECT 1
                          FROM clipboard_items_pinyin_meta pm
                          WHERE pm.item_id = clipboard_items_fts.item_id
                      )
                    ORDER BY rowid ASC
                    LIMIT ?
                    """,
                    values: [.int(lastPinyinRowID), .int(batchLimit)]
                )
                guard !rows.isEmpty else {
                    break
                }

                try database.execute("BEGIN IMMEDIATE TRANSACTION")
                do {
                    for row in rows {
                        lastPinyinRowID = row.requiredInt("fts_rowid")
                        let itemID = row.requiredText("item_id")
                        let searchText = row.requiredText("search_text")
                        let payload = PinyinNormalizer.payload(for: searchText)
                        try database.execute(
                            """
                            INSERT OR REPLACE INTO clipboard_items_pinyin_meta (
                                item_id, pinyin_initials, pinyin_full
                            ) VALUES (?, ?, ?)
                            """,
                            values: [
                                .text(itemID),
                                .text(payload.initials),
                                .text(payload.fullPinyin)
                            ]
                        )
                        if hasPinyinFTS {
                            try database.execute(
                                """
                                INSERT INTO clipboard_items_pinyin_fts (
                                    item_id, pinyin_full, pinyin_initials
                                ) VALUES (?, ?, ?)
                                """,
                                values: [
                                    .text(itemID),
                                    .text(payload.fullPinyin),
                                    .text(payload.initials)
                                ]
                            )
                        }
                    }
                    try database.execute("COMMIT")
                } catch {
                    try? database.execute("ROLLBACK")
                    throw error
                }
            }
        }

        if hasPinyinFTS {
            let pinyinFTSCount = try database.queryInt("SELECT COUNT(*) FROM clipboard_items_pinyin_fts")
            if pinyinFTSCount != validIndexedCount {
                // 单事务内原子清空并按 pinyin_meta 一次性批量回填，彻底消除逐行 UNINDEXED DELETE 的 O(N²) 扫描。
                try database.execute("BEGIN IMMEDIATE TRANSACTION")
                do {
                    try database.execute("DELETE FROM clipboard_items_pinyin_fts")
                    try database.execute(
                        """
                        INSERT INTO clipboard_items_pinyin_fts (item_id, pinyin_full, pinyin_initials)
                        SELECT item_id, pinyin_full, pinyin_initials
                        FROM clipboard_items_pinyin_meta
                        """
                    )
                    try database.execute("COMMIT")
                } catch {
                    try? database.execute("ROLLBACK")
                    throw error
                }
            }
        }

        let now = Date().timeIntervalSince1970
        if !isCJKIndexReady(in: database) {
            try database.execute(
                """
                INSERT OR REPLACE INTO clipboard_search_index_state (key, value, updated_at)
                VALUES (?, '1', ?)
                """,
                values: [.text(cjkIndexReadyStateKey), .double(now)]
            )
        }
        if !isPinyinIndexReady(in: database) {
            try database.execute(
                """
                INSERT OR REPLACE INTO clipboard_search_index_state (key, value, updated_at)
                VALUES (?, '1', ?)
                """,
                values: [.text(pinyinIndexReadyStateKey), .double(now)]
            )
        }
        if isDirty {
            try database.execute(
                """
                INSERT OR REPLACE INTO clipboard_search_index_state (key, value, updated_at)
                VALUES (?, '0', ?)
                """,
                values: [.text(searchIndexDirtyStateKey), .double(now)]
            )
        }
    }

    private static func rebuiltSearchText(from row: SQLiteRow) -> String {
        let ocrEmails = row.optionalText("ocr_emails").map { SQLiteRowMapper.decodeList($0).joined(separator: " ") }
        let ocrPhoneNumbers = row.optionalText("ocr_phone_numbers").map { SQLiteRowMapper.decodeList($0).joined(separator: " ") }
        let ocrURLs = row.optionalText("ocr_urls").map { SQLiteRowMapper.decodeList($0).joined(separator: " ") }
        return [
            row.requiredText("plain_text"),
            row.optionalText("url"),
            row.optionalText("link_title"),
            row.optionalText("link_subtitle"),
            row.optionalText("file_search_text"),
            row.optionalText("ocr_recognized_text"),
            ocrEmails,
            ocrPhoneNumbers,
            ocrURLs
        ]
        .compactMap { $0 }
        .filter { !$0.isEmpty }
        .joined(separator: " ")
        .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
    }

    static func insert(_ item: ClipboardItem, in database: SQLiteDatabase) throws {
        try insertText(SQLiteRowMapper.searchText(for: item), for: item.id, in: database)
    }

    static func insertText(_ text: String, for id: ClipboardItem.ID, in database: SQLiteDatabase) throws {
        try delete(with: [id], in: database)
        let idText = id.uuidString
        try database.execute(
            "INSERT INTO clipboard_items_fts (item_id, search_text) VALUES (?, ?)",
            values: [
                .text(idText),
                .text(text)
            ]
        )
        try database.execute(
            "INSERT INTO clipboard_items_cjk_fts (rowid, item_id, cjk_tokens) VALUES (last_insert_rowid(), ?, ?)",
            values: [
                .text(idText),
                .text(SQLiteRowMapper.cjkSearchTokens(for: text))
            ]
        )
        let pinyin = PinyinNormalizer.payload(for: text)
        if SQLiteSchemaManager.hasPinyinMetaTable(in: database) {
            try database.execute(
                """
                INSERT OR REPLACE INTO clipboard_items_pinyin_meta (
                    item_id, pinyin_initials, pinyin_full
                ) VALUES (?, ?, ?)
                """,
                values: [
                    .text(idText),
                    .text(pinyin.initials),
                    .text(pinyin.fullPinyin)
                ]
            )
        }
        if SQLiteSchemaManager.hasPinyinFTSTable(in: database) {
            try database.execute(
                """
                INSERT INTO clipboard_items_pinyin_fts (
                    item_id, pinyin_full, pinyin_initials
                ) VALUES (?, ?, ?)
                """,
                values: [
                    .text(idText),
                    .text(pinyin.fullPinyin),
                    .text(pinyin.initials)
                ]
            )
        }
    }

    static func delete(with ids: Set<ClipboardItem.ID>, in database: SQLiteDatabase) throws {
        guard !ids.isEmpty else {
            return
        }

        let hasPinyinMeta = SQLiteSchemaManager.hasPinyinMetaTable(in: database)
        let hasPinyinFTS = SQLiteSchemaManager.hasPinyinFTSTable(in: database)
        let sortedIDStrings = ids.map(\.uuidString).sorted()
        var startIndex = 0
        while startIndex < sortedIDStrings.count {
            let endIndex = min(startIndex + deleteBatchSize, sortedIDStrings.count)
            let batch = sortedIDStrings[startIndex..<endIndex]
            let placeholders = Array(repeating: "?", count: batch.count).joined(separator: ",")
            let values = batch.map(SQLiteValue.text)
            try database.execute(
                "DELETE FROM clipboard_items_fts WHERE item_id IN (\(placeholders))",
                values: values
            )
            try database.execute(
                "DELETE FROM clipboard_items_cjk_fts WHERE item_id IN (\(placeholders))",
                values: values
            )
            if hasPinyinMeta {
                try database.execute(
                    "DELETE FROM clipboard_items_pinyin_meta WHERE item_id IN (\(placeholders))",
                    values: values
                )
            }
            if hasPinyinFTS {
                try database.execute(
                    "DELETE FROM clipboard_items_pinyin_fts WHERE item_id IN (\(placeholders))",
                    values: values
                )
            }
            startIndex = endIndex
        }
    }

    private struct SearchStatement {
        let sql: String
        let values: [SQLiteValue]
    }

    private struct TextMatchClause {
        let fromSQL: String
        let predicates: [String]
        let values: [SQLiteValue]
    }

    private enum SearchQueryToken: Sendable {
        case ftsPrefix(String)
        case literalSubstring(String)
        case cjkSubstring(String)
        case pinyinLetters(raw: String, variants: [String])
        case pinyinAlphaNumeric(raw: String, letterRuns: [String], digitRuns: [String])

        var usesPinyin: Bool {
            switch self {
            case .pinyinLetters, .pinyinAlphaNumeric:
                true
            case .ftsPrefix, .literalSubstring, .cjkSubstring:
                false
            }
        }
    }

    private static func classifyTokens(from rawQuery: String) -> [SearchQueryToken] {
        rawQuery
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .map { rawToken in
                if SQLiteRowMapper.requiresSubstringSearch(rawToken) {
                    let folded = rawToken.folding(
                        options: [.caseInsensitive, .diacriticInsensitive],
                        locale: .current
                    )
                    return .cjkSubstring(folded)
                }
                let lowercased = rawToken.lowercased()
                if PinyinNormalizer.isPureASCIILetters(lowercased) {
                    if lowercased.count >= 2 {
                        return .pinyinLetters(
                            raw: rawToken,
                            variants: PinyinNormalizer.queryVariants(for: lowercased)
                        )
                    }
                    return .ftsPrefix(rawToken)
                }
                if let runs = PinyinNormalizer.splitAlphaNumericRuns(lowercased),
                   !runs.digitRuns.isEmpty {
                    let eligibleLetters = runs.letterRuns.filter { $0.count >= 2 }
                    if !eligibleLetters.isEmpty {
                        return .pinyinAlphaNumeric(
                            raw: rawToken,
                            letterRuns: eligibleLetters,
                            digitRuns: runs.digitRuns
                        )
                    }
                }
                let hasAlphanumeric = rawToken.unicodeScalars.contains {
                    CharacterSet.alphanumerics.contains($0)
                }
                if !hasAlphanumeric {
                    let folded = rawToken.folding(
                        options: [.caseInsensitive, .diacriticInsensitive],
                        locale: .current
                    )
                    return .literalSubstring(folded)
                }
                return .ftsPrefix(rawToken)
            }
    }

    private static func escapedFTS5Term(_ term: String, prefix: Bool = false) -> String {
        let escaped = term.replacingOccurrences(of: "\"", with: "\"\"")
        return prefix ? "\"\(escaped)\"*" : "\"\(escaped)\""
    }

    private static func pinyinMatchSelectSQL(
        forLetterRun token: String,
        variants: [String],
        hasPinyinFTS: Bool
    ) -> (sql: String, values: [SQLiteValue]) {
        if token.count >= 3, hasPinyinFTS {
            let matchQuery = variants
                .map { escapedFTS5Term($0) }
                .joined(separator: " OR ")
            return (
                sql: """
                    SELECT item_id FROM clipboard_items_pinyin_fts
                    WHERE clipboard_items_pinyin_fts MATCH ?
                    """,
                values: [.text(matchQuery)]
            )
        }

        let instrClauses = variants.map { _ in
            "instr(pm.pinyin_initials, ?) > 0 OR instr(pm.pinyin_full, ?) > 0"
        }
        var values: [SQLiteValue] = []
        values.reserveCapacity(variants.count * 2)
        for variant in variants {
            values.append(.text(variant))
            values.append(.text(variant))
        }
        return (
            sql: """
                SELECT pm.item_id FROM clipboard_items_pinyin_meta pm
                WHERE pm.pinyin_initials != ''
                  AND (\(instrClauses.joined(separator: " OR ")))
                """,
            values: values
        )
    }

    private static func pinyinMatchPredicate(
        forLetterRun token: String,
        variants: [String],
        hasPinyinFTS: Bool
    ) -> (sql: String, values: [SQLiteValue]) {
        let select = pinyinMatchSelectSQL(
            forLetterRun: token,
            variants: variants,
            hasPinyinFTS: hasPinyinFTS
        )
        return (
            sql: "clipboard_items.id IN (\(select.sql))",
            values: select.values
        )
    }

    private static func pinyinMixedTextMatchClause(
        tokens: [SearchQueryToken],
        in database: SQLiteDatabase
    ) -> TextMatchClause {
        let hasPinyinFTS = SQLiteSchemaManager.hasPinyinFTSTable(in: database)
        let cjkReady = isCJKIndexReady(in: database)
        var predicates: [String] = []
        var values: [SQLiteValue] = []

        for token in tokens {
            switch token {
            case .ftsPrefix(let raw):
                predicates.append(
                    """
                    clipboard_items.id IN (
                        SELECT item_id FROM clipboard_items_fts
                        WHERE clipboard_items_fts MATCH ?
                    )
                    """
                )
                values.append(.text(escapedFTS5Term(raw, prefix: true)))

            case .literalSubstring(let folded):
                predicates.append(
                    """
                    clipboard_items.id IN (
                        SELECT item_id FROM clipboard_items_fts
                        WHERE instr(clipboard_items_fts.search_text, ?) > 0
                    )
                    """
                )
                values.append(.text(folded))

            case .cjkSubstring(let folded):
                if cjkReady,
                   let cjkQuery = SQLiteRowMapper.escapedCJKFTS5Query(for: [folded]) {
                    predicates.append(
                        """
                        clipboard_items.id IN (
                            SELECT clipboard_items_cjk_fts.item_id
                            FROM clipboard_items_cjk_fts
                            INNER JOIN clipboard_items_fts
                                ON clipboard_items_fts.rowid = clipboard_items_cjk_fts.rowid
                               AND clipboard_items_fts.item_id = clipboard_items_cjk_fts.item_id
                            WHERE clipboard_items_cjk_fts MATCH ?
                              AND instr(clipboard_items_fts.search_text, ?) > 0
                        )
                        """
                    )
                    values.append(.text(cjkQuery))
                    values.append(.text(folded))
                } else {
                    predicates.append(
                        """
                        clipboard_items.id IN (
                            SELECT item_id FROM clipboard_items_fts
                            WHERE instr(clipboard_items_fts.search_text, ?) > 0
                        )
                        """
                    )
                    values.append(.text(folded))
                }

            case .pinyinLetters(let raw, let variants):
                let pinyinSelect = pinyinMatchSelectSQL(
                    forLetterRun: variants.first ?? raw.lowercased(),
                    variants: variants,
                    hasPinyinFTS: hasPinyinFTS
                )
                predicates.append(
                    """
                    clipboard_items.id IN (
                        SELECT item_id FROM clipboard_items_fts
                        WHERE clipboard_items_fts MATCH ?
                        UNION
                        \(pinyinSelect.sql)
                    )
                    """
                )
                values.append(.text(escapedFTS5Term(raw, prefix: true)))
                values.append(contentsOf: pinyinSelect.values)

            case .pinyinAlphaNumeric(let raw, let letterRuns, let digitRuns):
                var splitPredicates: [String] = []
                var splitValues: [SQLiteValue] = []
                for letterRun in letterRuns {
                    let variants = PinyinNormalizer.queryVariants(for: letterRun)
                    let pinyinPredicate = pinyinMatchPredicate(
                        forLetterRun: letterRun,
                        variants: variants,
                        hasPinyinFTS: hasPinyinFTS
                    )
                    splitPredicates.append(pinyinPredicate.sql)
                    splitValues.append(contentsOf: pinyinPredicate.values)
                }
                for digitRun in digitRuns {
                    splitPredicates.append(
                        """
                        clipboard_items.id IN (
                            SELECT item_id FROM clipboard_items_fts
                            WHERE instr(clipboard_items_fts.search_text, ?) > 0
                        )
                        """
                    )
                    splitValues.append(.text(digitRun))
                }
                predicates.append(
                    """
                    (
                        clipboard_items.id IN (
                            SELECT item_id FROM clipboard_items_fts
                            WHERE clipboard_items_fts MATCH ?
                        )
                        OR (\(splitPredicates.joined(separator: " AND ")))
                    )
                    """
                )
                values.append(.text(escapedFTS5Term(raw, prefix: true)))
                values.append(contentsOf: splitValues)
            }
        }

        return TextMatchClause(
            fromSQL: "clipboard_items",
            predicates: predicates,
            values: values
        )
    }

    private static func textMatchClause(
        rawQuery: String,
        in database: SQLiteDatabase
    ) -> TextMatchClause {
        let tokens = classifyTokens(from: rawQuery)
        if tokens.contains(where: \.usesPinyin),
           isPinyinIndexReady(in: database),
           SQLiteSchemaManager.hasPinyinMetaTable(in: database) {
            return pinyinMixedTextMatchClause(tokens: tokens, in: database)
        }

        let substringTokens = SQLiteRowMapper.requiresSubstringSearch(rawQuery)
            ? SQLiteRowMapper.substringSearchTokens(rawQuery)
            : []
        let usesSubstringSearch = !substringTokens.isEmpty
        let usesFTS = !rawQuery.isEmpty && !usesSubstringSearch
        return textMatchClause(
            rawQuery: rawQuery,
            substringTokens: substringTokens,
            usesFTS: usesFTS,
            usesSubstringSearch: usesSubstringSearch,
            in: database
        )
    }

    private static func textMatchClause(
        rawQuery: String,
        substringTokens: [String],
        usesFTS: Bool,
        usesSubstringSearch: Bool,
        in database: SQLiteDatabase
    ) -> TextMatchClause {
        if usesFTS {
            return TextMatchClause(
                fromSQL: """
                    clipboard_items_fts
                    INNER JOIN clipboard_items
                        ON clipboard_items.id = clipboard_items_fts.item_id
                    """,
                predicates: ["clipboard_items_fts MATCH ?"],
                values: [.text(SQLiteRowMapper.escapedFTS5Query(rawQuery))]
            )
        }

        if usesSubstringSearch {
            let instrPredicates = substringTokens.map { _ in
                "instr(clipboard_items_fts.search_text, ?) > 0"
            }
            let instrValues = substringTokens.map(SQLiteValue.text)

            if isCJKIndexReady(in: database),
               let cjkQuery = SQLiteRowMapper.escapedCJKFTS5Query(for: substringTokens) {
                return TextMatchClause(
                    fromSQL: """
                        clipboard_items_cjk_fts
                        INNER JOIN clipboard_items_fts
                            ON clipboard_items_fts.rowid = clipboard_items_cjk_fts.rowid
                           AND clipboard_items_fts.item_id = clipboard_items_cjk_fts.item_id
                        INNER JOIN clipboard_items
                            ON clipboard_items.id = clipboard_items_cjk_fts.item_id
                        """,
                    predicates: ["clipboard_items_cjk_fts MATCH ?"] + instrPredicates,
                    values: [.text(cjkQuery)] + instrValues
                )
            }

            return TextMatchClause(
                fromSQL: """
                    clipboard_items_fts
                    INNER JOIN clipboard_items
                        ON clipboard_items.id = clipboard_items_fts.item_id
                    """,
                predicates: instrPredicates,
                values: instrValues
            )
        }

        return TextMatchClause(
            fromSQL: "clipboard_items",
            predicates: [],
            values: []
        )
    }

    /// The compatibility `searchItems` API does not expose a cursor. Keep its
    /// projection narrow and avoid materializing the cursor columns in a CTE;
    /// cursor-aware callers use `searchStatement` below.
    private static func searchItemsStatement(
        _ query: ClipboardSearchQuery,
        in database: SQLiteDatabase
    ) -> SearchStatement? {
        let boundedLimit = max(0, query.limit)
        guard boundedLimit > 0 else {
            return nil
        }

        let rawQuery = query.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawQuery.isEmpty || hasDatabaseFilters(query.filters) else {
            return nil
        }

        let filter = searchFilterSQL(for: query.filters)
        let textMatch = textMatchClause(rawQuery: rawQuery, in: database)
        var predicates = ["clipboard_items.is_deleted = 0"]
        predicates.append(contentsOf: textMatch.predicates)
        predicates.append(contentsOf: filter.predicates)
        var values = textMatch.values
        values.append(contentsOf: filter.values)
        values.append(.int(boundedLimit))
        values.append(.int(max(0, query.offset)))
        let orderSQL = """
            clipboard_items.is_pinned DESC,
            clipboard_items.created_at DESC,
            COALESCE(clipboard_items.pinned_at, clipboard_items.created_at) DESC,
            clipboard_items.id DESC
            """

        return SearchStatement(
            sql: """
                SELECT clipboard_items.id
                FROM \(textMatch.fromSQL)
                WHERE \(predicates.joined(separator: "\n                  AND "))
                ORDER BY \(orderSQL)
                LIMIT ? OFFSET ?
                """,
            values: values
        )
    }

    private static func searchStatement(
        _ query: ClipboardSearchQuery,
        after cursor: SQLiteSearchCursor?,
        offset: Int,
        in database: SQLiteDatabase
    ) -> SearchStatement? {
        let boundedLimit = max(0, query.limit)
        guard boundedLimit > 0 else {
            return nil
        }

        let rawQuery = query.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawQuery.isEmpty || hasDatabaseFilters(query.filters) else {
            return nil
        }

        let filter = searchFilterSQL(for: query.filters)
        let textMatch = textMatchClause(rawQuery: rawQuery, in: database)
        var basePredicates = ["clipboard_items.is_deleted = 0"]
        basePredicates.append(contentsOf: textMatch.predicates)
        basePredicates.append(contentsOf: filter.predicates)
        var values = textMatch.values
        values.append(contentsOf: filter.values)
        let fromSQL = textMatch.fromSQL
        let rankSQL = "CAST(NULL AS REAL)"

        let cursorPredicate = searchCursorPredicate(after: cursor)
        let orderSQL = """
            is_pinned DESC,
            created_at DESC,
            pinned_sort_at DESC,
            id DESC
            """
        values.append(contentsOf: cursorPredicate.values)
        values.append(.int(boundedLimit))
        values.append(.int(max(0, offset)))

        return SearchStatement(
            sql: """
                WITH search_candidates AS (
                    SELECT
                        clipboard_items.id AS id,
                        \(rankSQL) AS match_rank,
                        clipboard_items.is_pinned AS is_pinned,
                        clipboard_items.created_at AS created_at,
                        COALESCE(
                            clipboard_items.pinned_at,
                            clipboard_items.created_at
                        ) AS pinned_sort_at
                    FROM \(fromSQL)
                    WHERE \(basePredicates.joined(separator: "\n                      AND "))
                )
                SELECT
                    id,
                    match_rank,
                    is_pinned,
                    created_at,
                    pinned_sort_at
                FROM search_candidates
                \(cursorPredicate.sql)
                ORDER BY \(orderSQL)
                LIMIT ? OFFSET ?
                """,
            values: values
        )
    }

    private static func page(from rows: [SQLiteRow]) -> SQLiteSearchIDPage {
        let itemIDs = rows.compactMap { UUID(uuidString: $0.requiredText("id")) }
        let nextCursor = rows.last.flatMap { row -> SQLiteSearchCursor? in
            guard let id = UUID(uuidString: row.requiredText("id")) else {
                return nil
            }
            return SQLiteSearchCursor(
                rank: row.optionalDouble("match_rank"),
                isPinned: row.requiredBool("is_pinned"),
                createdAt: Date(timeIntervalSince1970: row.requiredDouble("created_at")),
                pinnedOrCreatedAt: Date(timeIntervalSince1970: row.requiredDouble("pinned_sort_at")),
                id: id
            )
        }
        return SQLiteSearchIDPage(itemIDs: itemIDs, nextCursor: nextCursor)
    }

    private static func searchCursorPredicate(
        after cursor: SQLiteSearchCursor?
    ) -> (sql: String, values: [SQLiteValue]) {
        guard let cursor else {
            return ("", [])
        }

        let pinned = cursor.isPinned ? 1 : 0
        let createdAt = cursor.createdAt.timeIntervalSince1970
        let pinnedOrCreatedAt = cursor.pinnedOrCreatedAt.timeIntervalSince1970
        let id = cursor.id.uuidString

        return (
            sql: """
                WHERE (
                    is_pinned < ?
                    OR (
                        is_pinned = ?
                        AND created_at < ?
                    )
                    OR (
                        is_pinned = ?
                        AND created_at = ?
                        AND pinned_sort_at < ?
                    )
                    OR (
                        is_pinned = ?
                        AND created_at = ?
                        AND pinned_sort_at = ?
                        AND id < ?
                    )
                )
                """,
            values: [
                .int(pinned),
                .int(pinned), .double(createdAt),
                .int(pinned), .double(createdAt), .double(pinnedOrCreatedAt),
                .int(pinned), .double(createdAt), .double(pinnedOrCreatedAt), .text(id)
            ]
        )
    }

    private static func hasDatabaseFilters(
        _ filters: ClipboardSearchQueryFilters
    ) -> Bool {
        !filters.types.isEmpty
            || !filters.sourceAppNames.isEmpty
            || filters.requiresPinned
            || !filters.requiredGroupIDs.isEmpty
            || !filters.groupCriteria.isEmpty
    }

    private static func searchFilterSQL(
        for filters: ClipboardSearchQueryFilters
    ) -> (predicates: [String], values: [SQLiteValue]) {
        var predicates: [String] = []
        var values: [SQLiteValue] = []

        if !filters.types.isEmpty {
            let types = filters.types.map(\.rawValue).sorted()
            predicates.append("clipboard_items.type IN (\(placeholders(count: types.count)))")
            values.append(contentsOf: types.map(SQLiteValue.text))
        }

        if !filters.sourceAppNames.isEmpty {
            let sourceAppNames = filters.sourceAppNames.sorted()
            predicates.append("clipboard_items.source_app_name IN (\(placeholders(count: sourceAppNames.count)))")
            values.append(contentsOf: sourceAppNames.map(SQLiteValue.text))
        }

        if filters.requiresPinned {
            predicates.append("clipboard_items.is_pinned = 1")
        }

        if !filters.requiredGroupIDs.isEmpty {
            predicates.append(groupMembershipPredicate(alias: "required_group_items", count: filters.requiredGroupIDs.count))
            values.append(contentsOf: sortedUUIDValues(filters.requiredGroupIDs))
        }

        if !filters.groupCriteria.isEmpty {
            var groupPredicates: [String] = []
            if filters.groupCriteria.includesPinned {
                groupPredicates.append("clipboard_items.is_pinned = 1")
            }
            if !filters.groupCriteria.groupIDs.isEmpty {
                groupPredicates.append(groupMembershipPredicate(alias: "criteria_group_items", count: filters.groupCriteria.groupIDs.count))
                values.append(contentsOf: sortedUUIDValues(filters.groupCriteria.groupIDs))
            }
            predicates.append("(\(groupPredicates.joined(separator: " OR ")))")
        }

        return (predicates, values)
    }

    private static func groupMembershipPredicate(alias: String, count: Int) -> String {
        """
        EXISTS (
            SELECT 1 FROM group_items \(alias)
            WHERE \(alias).item_id = clipboard_items.id
              AND \(alias).group_id IN (\(placeholders(count: count)))
        )
        """
    }

    private static func placeholders(count: Int) -> String {
        Array(repeating: "?", count: count).joined(separator: ",")
    }

    private static func sortedUUIDValues(_ ids: Set<UUID>) -> [SQLiteValue] {
        ids.map(\.uuidString).sorted().map(SQLiteValue.text)
    }
}
