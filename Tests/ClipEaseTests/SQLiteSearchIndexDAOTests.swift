import Foundation
import Testing
@testable import ClipEase

@Test func sqliteSearchIndexDAOFindsIDsUsingExistingSortAndPagination() throws {
    let fixture = try SQLiteSearchIndexDAOFixture.make()
    defer { fixture.remove() }

    let database = try SQLiteDatabase(url: fixture.databaseURL)
    defer { database.close() }
    try fixture.store.initialize()

    var older = ClipboardItem.debugText(
        "match shared",
        createdAt: Date(timeIntervalSince1970: 100),
        sourceApp: .clipease
    )
    var newer = ClipboardItem.debugText(
        "match shared",
        createdAt: Date(timeIntervalSince1970: 200),
        sourceApp: .clipease
    )
    newer.isPinned = true
    newer.pinnedAt = Date(timeIntervalSince1970: 300)
    older.isPinned = false

    try SQLiteItemDAO.insert(older, in: database)
    try SQLiteSearchIndexDAO.insert(older, in: database)
    try SQLiteItemDAO.insert(newer, in: database)
    try SQLiteSearchIndexDAO.insert(newer, in: database)

    let firstPage = try SQLiteSearchIndexDAO.searchItemIDs(
        ClipboardSearchQuery(text: "match", limit: 1, offset: 0),
        in: database
    )
    let secondPage = try SQLiteSearchIndexDAO.searchItemIDs(
        ClipboardSearchQuery(text: "match", limit: 1, offset: 1),
        in: database
    )

    #expect(firstPage == [newer.id])
    #expect(secondPage == [older.id])
}

@Test func sqliteSearchIndexDAOFindsChineseSubstringsInsideContinuousText() throws {
    let fixture = try SQLiteSearchIndexDAOFixture.make()
    defer { fixture.remove() }

    let database = try SQLiteDatabase(url: fixture.databaseURL)
    defer { database.close() }
    try fixture.store.initialize()

    let matching = ClipboardItem.debugText(
        "侧悬浮窗口、迷你窗口、主窗口\" 目标语言默认是自动选择！",
        createdAt: Date(timeIntervalSince1970: 200),
        sourceApp: .clipease
    )
    let unrelated = ClipboardItem.debugText(
        "这是一张无关卡片",
        createdAt: Date(timeIntervalSince1970: 100),
        sourceApp: .clipease
    )
    try SQLiteItemDAO.insert(matching, in: database)
    try SQLiteSearchIndexDAO.insert(matching, in: database)
    try SQLiteItemDAO.insert(unrelated, in: database)
    try SQLiteSearchIndexDAO.insert(unrelated, in: database)

    for query in ["窗口", "窗", "口"] {
        #expect(try SQLiteSearchIndexDAO.searchItemIDs(
            ClipboardSearchQuery(text: query, limit: 10),
            in: database
        ) == [matching.id])
    }
}

@Test func sqliteSearchIndexDAOPaginatesChineseSubstringResultsWithCursor() throws {
    let fixture = try SQLiteSearchIndexDAOFixture.make()
    defer { fixture.remove() }

    let database = try SQLiteDatabase(url: fixture.databaseURL)
    defer { database.close() }
    try fixture.store.initialize()

    var newer = ClipboardItem.debugText(
        "主窗口设置",
        createdAt: Date(timeIntervalSince1970: 200),
        sourceApp: .clipease
    )
    let older = ClipboardItem.debugText(
        "迷你窗口设置",
        createdAt: Date(timeIntervalSince1970: 100),
        sourceApp: .clipease
    )
    newer.isPinned = true
    newer.pinnedAt = Date(timeIntervalSince1970: 300)
    try SQLiteItemDAO.insert(newer, in: database)
    try SQLiteSearchIndexDAO.insert(newer, in: database)
    try SQLiteItemDAO.insert(older, in: database)
    try SQLiteSearchIndexDAO.insert(older, in: database)

    let query = ClipboardSearchQuery(text: "窗口", limit: 1)
    let firstPage = try SQLiteSearchIndexDAO.searchPage(query, after: nil, in: database)
    let secondPage = try SQLiteSearchIndexDAO.searchPage(query, after: firstPage.nextCursor, in: database)

    #expect(firstPage.itemIDs == [newer.id])
    #expect(secondPage.itemIDs == [older.id])
}

@Test func sqliteSearchIndexDAODeletesExistingIndexRows() throws {
    let fixture = try SQLiteSearchIndexDAOFixture.make()
    defer { fixture.remove() }

    let database = try SQLiteDatabase(url: fixture.databaseURL)
    defer { database.close() }
    try fixture.store.initialize()

    let item = ClipboardItem.debugText(
        "delete token",
        createdAt: Date(timeIntervalSince1970: 100),
        sourceApp: .clipease
    )

    try SQLiteItemDAO.insert(item, in: database)
    try SQLiteSearchIndexDAO.insert(item, in: database)
    #expect(try SQLiteSearchIndexDAO.searchItemIDs(ClipboardSearchQuery(text: "delete", limit: 10), in: database) == [item.id])

    try SQLiteSearchIndexDAO.delete(with: [item.id], in: database)

    #expect(try SQLiteSearchIndexDAO.searchItemIDs(ClipboardSearchQuery(text: "delete", limit: 10), in: database).isEmpty)
}

@Test func sqliteSearchIndexDAOEnsureReadyIndexesMissingRowsAndPrunesDeletedRows() throws {
    let fixture = try SQLiteSearchIndexDAOFixture.make()
    defer { fixture.remove() }

    let database = try SQLiteDatabase(url: fixture.databaseURL)
    defer { database.close() }
    try fixture.store.initialize()

    let live = ClipboardItem.debugText(
        "live token",
        createdAt: Date(timeIntervalSince1970: 100),
        sourceApp: .clipease
    )
    let deleted = ClipboardItem.debugText(
        "deleted token",
        createdAt: Date(timeIntervalSince1970: 200),
        sourceApp: .clipease
    )

    try SQLiteItemDAO.insert(live, in: database)
    try SQLiteItemDAO.insert(deleted, in: database)
    try SQLiteSearchIndexDAO.insertText("deleted token", for: deleted.id, in: database)
    try database.execute(
        "UPDATE clipboard_items SET is_deleted = 1 WHERE id = ?",
        values: [.text(deleted.id.uuidString)]
    )

    try SQLiteSearchIndexDAO.ensureReady(in: database)

    #expect(try SQLiteSearchIndexDAO.searchItemIDs(ClipboardSearchQuery(text: "live", limit: 10), in: database) == [live.id])
    #expect(try SQLiteSearchIndexDAO.searchItemIDs(ClipboardSearchQuery(text: "deleted", limit: 10), in: database).isEmpty)
    #expect(try database.queryInt("SELECT COUNT(*) FROM clipboard_search_index_state WHERE key = 'last_rebuild_count'") == 1)
}

@Test func sqliteSearchIndexDAOKeysetTailPlanHasNoCandidateMaterialization() throws {
    let fixture = try SQLiteSearchIndexDAOFixture.make()
    defer { fixture.remove() }

    let database = try SQLiteDatabase(url: fixture.databaseURL)
    defer { database.close() }
    try fixture.store.initialize()

    let item = ClipboardItem.debugText(
        "tail plan token",
        createdAt: Date(timeIntervalSince1970: 100),
        sourceApp: .clipease
    )
    try SQLiteItemDAO.insert(item, in: database)
    try SQLiteSearchIndexDAO.insert(item, in: database)

    let firstPage = try SQLiteSearchIndexDAO.searchPage(
        ClipboardSearchQuery(text: "tail", limit: 1),
        after: nil,
        in: database
    )
    let plan = try SQLiteSearchIndexDAO.explainQueryPlan(
        ClipboardSearchQuery(text: "tail", limit: 50),
        after: firstPage.nextCursor,
        in: database
    )
    #expect(!plan.contains { $0.localizedCaseInsensitiveContains("MATERIALIZE search_candidates") }, "\(plan)")
    #expect(!plan.contains { $0.localizedCaseInsensitiveContains("CO-ROUTINE search_candidates") }, "\(plan)")
}

@Test func sqliteSearchIndexDAOCompatibilityPagesUseStableIDTieBreaker() throws {
    let fixture = try SQLiteSearchIndexDAOFixture.make()
    defer { fixture.remove() }

    let database = try SQLiteDatabase(url: fixture.databaseURL)
    defer { database.close() }
    try fixture.store.initialize()

    let timestamp = Date(timeIntervalSince1970: 500)
    let first = ClipboardItem.debugText(
        "same rank token",
        createdAt: timestamp,
        sourceApp: .clipease
    )
    let second = ClipboardItem.debugText(
        "same rank token",
        createdAt: timestamp,
        sourceApp: .clipease
    )
    try SQLiteItemDAO.insert(second, in: database)
    try SQLiteSearchIndexDAO.insert(second, in: database)
    try SQLiteItemDAO.insert(first, in: database)
    try SQLiteSearchIndexDAO.insert(first, in: database)

    let expected = [first.id, second.id].sorted { $0.uuidString > $1.uuidString }
    let firstPage = try SQLiteSearchIndexDAO.searchItemIDs(
        ClipboardSearchQuery(text: "same rank", limit: 1, offset: 0),
        in: database
    )
    let secondPage = try SQLiteSearchIndexDAO.searchItemIDs(
        ClipboardSearchQuery(text: "same rank", limit: 1, offset: 1),
        in: database
    )

    #expect(firstPage == [expected[0]])
    #expect(secondPage == [expected[1]])
}

@Test func sqliteSearchIndexDAOFTSOrdersByPinnedThenNewestIgnoringTermFrequencyRank() throws {
    let fixture = try SQLiteSearchIndexDAOFixture.make()
    defer { fixture.remove() }

    let database = try SQLiteDatabase(url: fixture.databaseURL)
    defer { database.close() }
    try fixture.store.initialize()

    let olderHighFrequency = ClipboardItem.debugText(
        "swift swift swift swift swift",
        createdAt: Date(timeIntervalSince1970: 100),
        sourceApp: .clipease
    )
    let newerLowFrequency = ClipboardItem.debugText(
        "swift note",
        createdAt: Date(timeIntervalSince1970: 300),
        sourceApp: .clipease
    )
    var pinnedOldest = ClipboardItem.debugText(
        "swift pinned",
        createdAt: Date(timeIntervalSince1970: 50),
        sourceApp: .clipease
    )
    pinnedOldest.isPinned = true
    pinnedOldest.pinnedAt = Date(timeIntervalSince1970: 60)

    for item in [olderHighFrequency, newerLowFrequency, pinnedOldest] {
        try SQLiteItemDAO.insert(item, in: database)
        try SQLiteSearchIndexDAO.insert(item, in: database)
    }

    let query = ClipboardSearchQuery(text: "swift", limit: 10, offset: 0)
    let compatIDs = try SQLiteSearchIndexDAO.searchItemIDs(query, in: database)
    #expect(compatIDs == [pinnedOldest.id, newerLowFrequency.id, olderHighFrequency.id])

    let page1 = try SQLiteSearchIndexDAO.searchPage(
        ClipboardSearchQuery(text: "swift", limit: 2, offset: 0),
        after: nil,
        in: database
    )
    let page2 = try SQLiteSearchIndexDAO.searchPage(
        ClipboardSearchQuery(text: "swift", limit: 2, offset: 0),
        after: page1.nextCursor,
        in: database
    )
    #expect(page1.itemIDs == [pinnedOldest.id, newerLowFrequency.id])
    #expect(page2.itemIDs == [olderHighFrequency.id])
    #expect(page1.nextCursor?.rank == nil)
}

@Test func sqliteRowMapperBuildsCJKUnigramsBigramsAndFTS5Queries() {
    #expect(SQLiteRowMapper.cjkSearchTokens(for: "悬浮窗口") == "悬 浮 窗 口 悬浮 浮窗 窗口")
    #expect(SQLiteRowMapper.cjkSearchTokens(for: "窗口123窗口") == "窗 口 窗口")
    #expect(SQLiteRowMapper.cjkSearchTokens(for: "swift 123") == "")

    #expect(SQLiteRowMapper.escapedCJKFTS5Query(for: ["窗"]) == "\"窗\"")
    #expect(SQLiteRowMapper.escapedCJKFTS5Query(for: ["窗口"]) == "\"窗口\"")
    #expect(SQLiteRowMapper.escapedCJKFTS5Query(for: ["悬浮窗口"]) == "\"悬浮\" \"浮窗\" \"窗口\"")
    #expect(SQLiteRowMapper.escapedCJKFTS5Query(for: ["窗口123"]) == "\"窗口\"")
    #expect(SQLiteRowMapper.escapedCJKFTS5Query(for: ["swift", "123"]) == nil)
    // 日文标点 0x30A0 / 0x30FB 不作为 CJK 字符进入倒排索引
    #expect(SQLiteRowMapper.cjkSearchTokens(for: "カ・タ゠ナ") == "カ タ ナ")
    #expect(SQLiteRowMapper.escapedCJKFTS5Query(for: ["カ・タ゠ナ"]) == "\"カ\" \"タ\" \"ナ\"")
    // 超长中文查询最多保留 32 个唯一 bigram
    let longQuery = "一二三四五六七八九十甲乙丙丁戊己庚辛壬癸子丑寅卯辰巳午未申酉戌亥天地玄黄宇宙洪荒"
    let capped = SQLiteRowMapper.escapedCJKFTS5Query(for: [longQuery])
    #expect(capped?.split(separator: " ").count == 32)
}

@Test func sqliteSearchIndexDAOCJKInvertedIndexMatchesSortsAndPaginates() throws {
    let fixture = try SQLiteSearchIndexDAOFixture.make()
    defer { fixture.remove() }

    let database = try SQLiteDatabase(url: fixture.databaseURL)
    defer { database.close() }
    try fixture.store.initialize()
    try SQLiteSearchIndexDAO.ensureReady(in: database)

    var pinnedMixed = ClipboardItem.debugText(
        "侧悬浮窗口123配置项",
        createdAt: Date(timeIntervalSince1970: 100),
        sourceApp: .clipease
    )
    pinnedMixed.isPinned = true
    pinnedMixed.pinnedAt = Date(timeIntervalSince1970: 400)

    let newestMulti = ClipboardItem.debugText(
        "顶部悬浮窗口与迷你窗口",
        createdAt: Date(timeIntervalSince1970: 300),
        sourceApp: .clipease
    )
    let middleTwoChar = ClipboardItem.debugText(
        "主窗口快捷键",
        createdAt: Date(timeIntervalSince1970: 200),
        sourceApp: .clipease
    )
    let oldestSingleChar = ClipboardItem.debugText(
        "开窗通风",
        createdAt: Date(timeIntervalSince1970: 150),
        sourceApp: .clipease
    )
    let unrelated = ClipboardItem.debugText(
        "完全不相关的内容",
        createdAt: Date(timeIntervalSince1970: 500),
        sourceApp: .clipease
    )

    for item in [pinnedMixed, newestMulti, middleTwoChar, oldestSingleChar, unrelated] {
        try SQLiteItemDAO.insert(item, in: database)
        try SQLiteSearchIndexDAO.insert(item, in: database)
    }

    #expect(SQLiteSearchIndexDAO.isCJKIndexReady(in: database))

    // 单字
    #expect(try SQLiteSearchIndexDAO.searchItemIDs(
        ClipboardSearchQuery(text: "窗", limit: 10),
        in: database
    ) == [pinnedMixed.id, newestMulti.id, middleTwoChar.id, oldestSingleChar.id])

    // 双字
    #expect(try SQLiteSearchIndexDAO.searchItemIDs(
        ClipboardSearchQuery(text: "窗口", limit: 10),
        in: database
    ) == [pinnedMixed.id, newestMulti.id, middleTwoChar.id])

    // 多字
    #expect(try SQLiteSearchIndexDAO.searchItemIDs(
        ClipboardSearchQuery(text: "悬浮窗口", limit: 10),
        in: database
    ) == [pinnedMixed.id, newestMulti.id])

    // 中英混合
    #expect(try SQLiteSearchIndexDAO.searchItemIDs(
        ClipboardSearchQuery(text: "窗口123", limit: 10),
        in: database
    ) == [pinnedMixed.id])

    // 游标分页无漏无重 + 执行计划命中 CJK FTS 且无 MATERIALIZE/CO-ROUTINE
    let pageQuery = ClipboardSearchQuery(text: "窗", limit: 2)
    let page1 = try SQLiteSearchIndexDAO.searchPage(pageQuery, after: nil, in: database)
    let page2 = try SQLiteSearchIndexDAO.searchPage(pageQuery, after: page1.nextCursor, in: database)
    let page3 = try SQLiteSearchIndexDAO.searchPage(pageQuery, after: page2.nextCursor, in: database)

    #expect(page1.itemIDs == [pinnedMixed.id, newestMulti.id])
    #expect(page2.itemIDs == [middleTwoChar.id, oldestSingleChar.id])
    #expect(page3.itemIDs.isEmpty)

    let plan = try SQLiteSearchIndexDAO.explainQueryPlan(
        ClipboardSearchQuery(text: "悬浮窗口", limit: 50),
        after: page1.nextCursor,
        in: database
    )
    #expect(plan.contains { $0.localizedCaseInsensitiveContains("clipboard_items_cjk_fts") }, "\(plan)")
    #expect(!plan.contains { $0.localizedCaseInsensitiveContains("MATERIALIZE search_candidates") }, "\(plan)")
    #expect(!plan.contains { $0.localizedCaseInsensitiveContains("CO-ROUTINE search_candidates") }, "\(plan)")
}

@Test func sqliteSearchIndexDAOFallsBackToInstrWhenCJKIndexNotReadyAndBackfillsOnEnsureReady() throws {
    let fixture = try SQLiteSearchIndexDAOFixture.make()
    defer { fixture.remove() }

    let database = try SQLiteDatabase(url: fixture.databaseURL)
    defer { database.close() }
    try fixture.store.initialize()

    let item1 = ClipboardItem.debugText(
        "侧悬浮窗口123设置",
        createdAt: Date(timeIntervalSince1970: 200),
        sourceApp: .clipease
    )
    let item2 = ClipboardItem.debugText(
        "迷你窗口设置",
        createdAt: Date(timeIntervalSince1970: 100),
        sourceApp: .clipease
    )
    for item in [item1, item2] {
        try SQLiteItemDAO.insert(item, in: database)
        try SQLiteSearchIndexDAO.insert(item, in: database)
    }

    // 模拟旧库升级尚未完成 CJK 回填：清空 cjk_fts 与就绪标记
    try database.execute("DELETE FROM clipboard_items_cjk_fts")
    try database.execute(
        "DELETE FROM clipboard_search_index_state WHERE key = ?",
        values: [.text(SQLiteSearchIndexDAO.cjkIndexReadyStateKey)]
    )
    #expect(!SQLiteSearchIndexDAO.isCJKIndexReady(in: database))

    let fallbackPlan = try SQLiteSearchIndexDAO.explainQueryPlan(
        ClipboardSearchQuery(text: "窗口", limit: 10),
        after: nil,
        in: database
    )
    #expect(!fallbackPlan.contains { $0.localizedCaseInsensitiveContains("clipboard_items_cjk_fts") }, "\(fallbackPlan)")

    let fallbackTwoChar = try SQLiteSearchIndexDAO.searchItemIDs(
        ClipboardSearchQuery(text: "窗口", limit: 10),
        in: database
    )
    let fallbackMixed = try SQLiteSearchIndexDAO.searchItemIDs(
        ClipboardSearchQuery(text: "窗口123", limit: 10),
        in: database
    )
    #expect(fallbackTwoChar == [item1.id, item2.id])
    #expect(fallbackMixed == [item1.id])

    // 触发 ensureReady 回填 CJK 索引并置位就绪标志
    try SQLiteSearchIndexDAO.ensureReady(in: database)
    #expect(SQLiteSearchIndexDAO.isCJKIndexReady(in: database))
    #expect(try database.queryInt("SELECT COUNT(*) FROM clipboard_items_cjk_fts") == 2)

    let readyPlan = try SQLiteSearchIndexDAO.explainQueryPlan(
        ClipboardSearchQuery(text: "窗口", limit: 10),
        after: nil,
        in: database
    )
    #expect(readyPlan.contains { $0.localizedCaseInsensitiveContains("clipboard_items_cjk_fts") }, "\(readyPlan)")

    let readyTwoChar = try SQLiteSearchIndexDAO.searchItemIDs(
        ClipboardSearchQuery(text: "窗口", limit: 10),
        in: database
    )
    let readyMixed = try SQLiteSearchIndexDAO.searchItemIDs(
        ClipboardSearchQuery(text: "窗口123", limit: 10),
        in: database
    )
    #expect(readyTwoChar == fallbackTwoChar)
    #expect(readyMixed == fallbackMixed)
}

@Test func sqliteClipboardStoreUpgradesLegacyV5DatabaseMissingCJKFTSTable() throws {
    let fixture = try SQLiteSearchIndexDAOFixture.make()
    defer { fixture.remove() }

    let legacyItem = ClipboardItem.debugText(
        "老版本悬浮窗口记录",
        createdAt: Date(timeIntervalSince1970: 100),
        sourceApp: .clipease
    )

    // 构造已存在但无 clipboard_items_cjk_fts 的 v5 老库
    do {
        let legacyDB = try SQLiteDatabase(url: fixture.databaseURL)
        defer { legacyDB.close() }
        let schemaManager = SQLiteSchemaManager(currentSchemaVersion: SQLiteClipboardStore.currentSchemaVersion)
        try schemaManager.createSchema(in: legacyDB)
        try schemaManager.recordSchemaVersion(in: legacyDB)
        try legacyDB.execute("DROP TABLE clipboard_items_cjk_fts")
        try SQLiteItemDAO.insert(legacyItem, in: legacyDB)
        try legacyDB.execute(
            "INSERT INTO clipboard_items_fts (item_id, search_text) VALUES (?, ?)",
            values: [.text(legacyItem.id.uuidString), .text(SQLiteRowMapper.searchText(for: legacyItem))]
        )
    }

    let store = SQLiteClipboardStore(databaseURL: fixture.databaseURL)
    // 先读后写时序：验证只读打开不会提前缓存 readiness 而跳过后续建表
    let preReadHits = try store.searchItems(ClipboardSearchQuery(text: "悬浮窗口", limit: 10))
    #expect(preReadHits.map(\.id) == [legacyItem.id])
    let preReadItems = try store.loadItems(limit: 10, offset: 0)
    #expect(preReadItems.map(\.id) == [legacyItem.id])

    try store.prepareSearchIndex()

    let legacyHits = try store.searchItems(ClipboardSearchQuery(text: "悬浮窗口", limit: 10))
    #expect(legacyHits.map(\.id) == [legacyItem.id])

    let added = ClipboardItem.debugText(
        "升级后新增悬浮窗口条目",
        createdAt: Date(timeIntervalSince1970: 200),
        sourceApp: .clipease
    )
    try store.insertItems([added])
    let afterInsertHits = try store.searchItems(ClipboardSearchQuery(text: "悬浮窗口", limit: 10))
    #expect(afterInsertHits.map(\.id) == [added.id, legacyItem.id])

    _ = try store.deleteItems(with: [legacyItem.id], deletingGroups: [])
    let afterDeleteHits = try store.searchItems(ClipboardSearchQuery(text: "悬浮窗口", limit: 10))
    #expect(afterDeleteHits.map(\.id) == [added.id])
}

@Test func sqliteClipboardStoreDeleteAllItemsClearsCJKIndexAndAllowsFreshChineseInserts() throws {
    let fixture = try SQLiteSearchIndexDAOFixture.make()
    defer { fixture.remove() }

    let store = fixture.store
    try store.initialize()
    try store.prepareSearchIndex()

    let oldItem = ClipboardItem.debugText(
        "清空前的悬浮窗口记录",
        createdAt: Date(timeIntervalSince1970: 100),
        sourceApp: .clipease
    )
    try store.insertItems([oldItem])
    #expect(try store.searchItems(ClipboardSearchQuery(text: "窗口", limit: 10)).map(\.id) == [oldItem.id])

    try store.deleteAllItems(preserving: [])

    let freshItem = ClipboardItem.debugText(
        "清空后的迷你窗口记录",
        createdAt: Date(timeIntervalSince1970: 200),
        sourceApp: .clipease
    )
    try store.insertItems([freshItem])
    try store.prepareSearchIndex()

    let hits = try store.searchItems(ClipboardSearchQuery(text: "窗口", limit: 10))
    #expect(hits.map(\.id) == [freshItem.id])
}

@Test func sqliteClipboardStoreReplaceAllItemsClearsCJKIndexAndAllowsFreshChineseInserts() throws {
    let fixture = try SQLiteSearchIndexDAOFixture.make()
    defer { fixture.remove() }

    let store = fixture.store
    try store.initialize()
    try store.prepareSearchIndex()

    let original = ClipboardItem.debugText(
        "初始主窗口记录",
        createdAt: Date(timeIntervalSince1970: 100),
        sourceApp: .clipease
    )
    try store.insertItems([original])

    let replaced = ClipboardItem.debugText(
        "替换后的悬浮窗口记录",
        createdAt: Date(timeIntervalSince1970: 200),
        sourceApp: .clipease
    )
    try store.replaceAllItems(with: [replaced])

    let appended = ClipboardItem.debugText(
        "替换后新增的迷你窗口记录",
        createdAt: Date(timeIntervalSince1970: 300),
        sourceApp: .clipease
    )
    try store.insertItems([appended])
    try store.prepareSearchIndex()

    let hits = try store.searchItems(ClipboardSearchQuery(text: "窗口", limit: 10))
    #expect(hits.map(\.id) == [appended.id, replaced.id])
}

@Test func sqliteSearchIndexDAOEnsureReadyFastPathSkipsFullScanAndRespectsDirtyFlag() throws {
    let fixture = try SQLiteSearchIndexDAOFixture.make()
    defer { fixture.remove() }

    let database = try SQLiteDatabase(url: fixture.databaseURL)
    defer { database.close() }
    try fixture.store.initialize()

    let baseTimestamp = Date().timeIntervalSince1970
    let seededItems = (0..<600).map { index in
        ClipboardItem.debugText(
            "快速路径校验条目\(index) 悬浮窗口",
            createdAt: Date(timeIntervalSince1970: baseTimestamp - Double(index)),
            sourceApp: .clipease
        )
    }
    try database.execute("BEGIN IMMEDIATE TRANSACTION")
    for item in seededItems {
        try SQLiteItemDAO.insert(item, in: database)
        try SQLiteSearchIndexDAO.insert(item, in: database)
    }
    try database.execute("COMMIT")

    // 首次 ensureReady 置位 cjk_index_ready
    try SQLiteSearchIndexDAO.ensureReady(in: database)
    #expect(SQLiteSearchIndexDAO.isCJKIndexReady(in: database))

    // 再次 ensureReady 命中 O(1) 快速路径
    try SQLiteSearchIndexDAO.ensureReady(in: database)
    #expect(try database.queryInt("SELECT COUNT(*) FROM clipboard_items_fts") == 600)
    #expect(try database.queryInt("SELECT COUNT(*) FROM clipboard_items_cjk_fts") == 600)

    // 模拟外部删 1 增 1（行数巧合相等）+ 脏标记，ensureReady 必须能清理孤儿并补齐缺失项
    let removed = seededItems[599]
    let unindexed = ClipboardItem.debugText(
        "外部直写未入索引的新窗口",
        createdAt: Date(timeIntervalSince1970: baseTimestamp + 10),
        sourceApp: .clipease
    )
    try database.execute(
        "UPDATE clipboard_items SET is_deleted = 1 WHERE id = ?",
        values: [.text(removed.id.uuidString)]
    )
    try SQLiteItemDAO.insert(unindexed, in: database)
    try SQLiteSearchIndexDAO.markDirty(in: database)

    try SQLiteSearchIndexDAO.ensureReady(in: database)
    #expect(try SQLiteSearchIndexDAO.searchItemIDs(
        ClipboardSearchQuery(text: "外部直写", limit: 10),
        in: database
    ) == [unindexed.id])
    #expect(try SQLiteSearchIndexDAO.searchItemIDs(
        ClipboardSearchQuery(text: "快速路径校验条目599", limit: 10),
        in: database
    ).isEmpty)
}

@MainActor
@Test func clipboardHistoryStoreLoadNextItemPageAppendsInBackgroundWithoutDuplicatesAndBumpsGeneration() async throws {
    let fixture = try SQLiteSearchIndexDAOFixture.make()
    defer { fixture.remove() }

    let totalCount = ClipboardHistoryStore.startupItemPageSize + 40
    let now = Date()
    let seededItems = (0..<totalCount).map { index in
        ClipboardItem.debugText(
            "后台分页条目 \(index)",
            createdAt: now.addingTimeInterval(-Double(index)),
            sourceApp: .clipease
        )
    }
    try fixture.store.initialize()
    try fixture.store.replaceAllItems(with: seededItems)

    let suiteName = "clipease-paging-test-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defaults.set(HistoryRetentionPolicy.forever.rawValue, forKey: "history.retentionPolicy")
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let store = ClipboardHistoryStore(
        persistence: ClipboardHistoryPersistence(repository: fixture.store),
        userDefaults: defaults
    )
    #expect(store.items.count == ClipboardHistoryStore.startupItemPageSize)
    let generationBeforePage = store.itemsMutationGeneration

    // 并发触发两次翻页，第二次必须被 isLoadingNextPage 防重入拦截
    let firstTask = store.loadMoreItemsIfNeeded(visibleUpperBound: store.items.count)
    let duplicateTask = store.loadMoreItemsIfNeeded(visibleUpperBound: store.items.count)
    #expect(firstTask != nil)
    #expect(duplicateTask == nil)

    await firstTask?.value

    #expect(store.items.count == totalCount)
    #expect(Set(store.items.map(\.id)).count == totalCount)
    #expect(store.itemsMutationGeneration == generationBeforePage + 1)
    #expect(store.hasLoadedAllPersistedItems)
}

@Test func sqliteSearchIndexDAOEnsureReadyIndexesOCRFilesAndSkipsInvalidUUIDWithoutLooping() throws {
    let fixture = try SQLiteSearchIndexDAOFixture.make()
    defer { fixture.remove() }

    let database = try SQLiteDatabase(url: fixture.databaseURL)
    defer { database.close() }
    try fixture.store.initialize()

    // 插入一条非法 UUID 行，确保 ensureReady 不会死循环
    try database.execute(
        """
        INSERT INTO clipboard_items (
            id, type, plain_text, source_app_name, source_icon_name, header_color,
            created_at, updated_at, is_pinned, is_deleted
        ) VALUES ('not-a-valid-uuid', 'text', 'dirty row', 'ClipEase', 'doc', '#000000', 100, 100, 0, 0)
        """
    )

    let fileItemID = UUID()
    let fileRef = ClipboardFileReference(
        itemID: fileItemID,
        orderIndex: 0,
        path: "/tmp/QuarterlyReport.pdf",
        displayName: "QuarterlyReport.pdf",
        createdAt: Date(timeIntervalSince1970: 200)
    )
    let fileItem = ClipboardItem(
        id: fileItemID,
        type: .file,
        text: "file item",
        url: nil,
        linkTitle: nil,
        linkSubtitle: nil,
        imageFileName: nil,
        imageWidth: nil,
        imageHeight: nil,
        imageHash: nil,
        richTextFileName: nil,
        fileReferences: [fileRef],
        createdAt: Date(timeIntervalSince1970: 200),
        sourceAppName: "Finder",
        sourceBundleID: "com.apple.finder",
        iconName: "doc",
        iconFileName: nil,
        headerColorHex: "#0A84FF",
        isPinned: false,
        pinnedAt: nil,
        groupID: nil,
        groupedAt: nil,
        ocrStatus: .completed,
        ocrText: "ocrsecretphrase",
        ocrEmails: ["qa@example.com"],
        ocrPhoneNumbers: [],
        ocrURLs: [],
        ocrTextRegions: [],
        ocrUpdatedAt: Date(timeIntervalSince1970: 200)
    )
    try SQLiteItemDAO.insert(fileItem, in: database)
    try SQLiteSearchIndexDAO.markDirty(in: database)

    try SQLiteSearchIndexDAO.ensureReady(in: database)

    #expect(try SQLiteSearchIndexDAO.searchItemIDs(
        ClipboardSearchQuery(text: "QuarterlyReport", limit: 10),
        in: database
    ) == [fileItem.id])
    #expect(try SQLiteSearchIndexDAO.searchItemIDs(
        ClipboardSearchQuery(text: "ocrsecretphrase", limit: 10),
        in: database
    ) == [fileItem.id])
    #expect(try SQLiteSearchIndexDAO.searchItemIDs(
        ClipboardSearchQuery(text: "qa@example.com", limit: 10),
        in: database
    ) == [fileItem.id])
}

@Test func sqliteClipboardStoreKeepsCJKIndexReadyAfterReplaceAndDeleteAll() throws {
    let fixture = try SQLiteSearchIndexDAOFixture.make()
    defer { fixture.remove() }

    let store = fixture.store
    try store.initialize()

    let item = ClipboardItem.debugText(
        "测试中文索引就绪状态",
        createdAt: Date(timeIntervalSince1970: 100),
        sourceApp: .clipease
    )
    try store.replaceAllItems(with: [item])

    let database = try SQLiteDatabase(url: fixture.databaseURL)
    defer { database.close() }
    #expect(SQLiteSearchIndexDAO.isCJKIndexReady(in: database))

    _ = try store.deleteAllItems(preserving: [])
    #expect(SQLiteSearchIndexDAO.isCJKIndexReady(in: database))
    #expect(SQLiteSearchIndexDAO.isPinyinIndexReady(in: database))
}

@Test func sqliteSearchIndexDAOPinyinSupportsFullInitialsMiddleMixedAndVVariants() throws {
    let fixture = try SQLiteSearchIndexDAOFixture.make()
    defer { fixture.remove() }

    let database = try SQLiteDatabase(url: fixture.databaseURL)
    defer { database.close() }
    try fixture.store.initialize()

    let alipayPassword = ClipboardItem.debugText(
        "支付宝登录密码",
        createdAt: Date(timeIntervalSince1970: 400),
        sourceApp: .clipease
    )
    let alipayWithDigits = ClipboardItem.debugText(
        "支付宝123收款码",
        createdAt: Date(timeIntervalSince1970: 300),
        sourceApp: .clipease
    )
    let travel = ClipboardItem.debugText(
        "周末旅行清单",
        createdAt: Date(timeIntervalSince1970: 200),
        sourceApp: .clipease
    )
    let englishOnly = ClipboardItem.debugText(
        "zoom meeting note",
        createdAt: Date(timeIntervalSince1970: 100),
        sourceApp: .clipease
    )

    for item in [alipayPassword, alipayWithDigits, travel, englishOnly] {
        try SQLiteItemDAO.insert(item, in: database)
        try SQLiteSearchIndexDAO.insert(item, in: database)
    }
    try SQLiteSearchIndexDAO.ensureReady(in: database)
    #expect(SQLiteSearchIndexDAO.isPinyinIndexReady(in: database))

    // 全拼 / 首字母 / 非前缀中间子串（>=3 走 trigram）
    #expect(try SQLiteSearchIndexDAO.searchItemIDs(
        ClipboardSearchQuery(text: "zhifubao", limit: 10),
        in: database
    ) == [alipayPassword.id, alipayWithDigits.id])
    #expect(try SQLiteSearchIndexDAO.searchItemIDs(
        ClipboardSearchQuery(text: "zfb", limit: 10),
        in: database
    ) == [alipayPassword.id, alipayWithDigits.id])
    #expect(try SQLiteSearchIndexDAO.searchItemIDs(
        ClipboardSearchQuery(text: "fubao", limit: 10),
        in: database
    ) == [alipayPassword.id, alipayWithDigits.id])

    // 2 字符拼音子串（走 pinyin_meta instr）
    #expect(try SQLiteSearchIndexDAO.searchItemIDs(
        ClipboardSearchQuery(text: "zf", limit: 10),
        in: database
    ) == [alipayPassword.id, alipayWithDigits.id])
    #expect(try SQLiteSearchIndexDAO.searchItemIDs(
        ClipboardSearchQuery(text: "fb", limit: 10),
        in: database
    ) == [alipayPassword.id, alipayWithDigits.id])

    // 拼音 + 中文混搜（AND 交集）
    #expect(try SQLiteSearchIndexDAO.searchItemIDs(
        ClipboardSearchQuery(text: "zfb 密码", limit: 10),
        in: database
    ) == [alipayPassword.id])

    // 拼音 + 数字混写
    #expect(try SQLiteSearchIndexDAO.searchItemIDs(
        ClipboardSearchQuery(text: "zhifubao123", limit: 10),
        in: database
    ) == [alipayWithDigits.id])

    // 单字符不触发拼音召回（只命中英文前缀）
    #expect(try SQLiteSearchIndexDAO.searchItemIDs(
        ClipboardSearchQuery(text: "z", limit: 10),
        in: database
    ) == [englishOnly.id])

    // v 替代 ü 变体查询
    #expect(try SQLiteSearchIndexDAO.searchItemIDs(
        ClipboardSearchQuery(text: "lvxing", limit: 10),
        in: database
    ) == [travel.id])

    // 游标分页保持统一时间顺序且无候选物化
    let page1 = try SQLiteSearchIndexDAO.searchPage(
        ClipboardSearchQuery(text: "zhifubao", limit: 1),
        after: nil,
        in: database
    )
    let page2 = try SQLiteSearchIndexDAO.searchPage(
        ClipboardSearchQuery(text: "zhifubao", limit: 1),
        after: page1.nextCursor,
        in: database
    )
    #expect(page1.itemIDs == [alipayPassword.id])
    #expect(page2.itemIDs == [alipayWithDigits.id])
    #expect(page1.nextCursor?.rank == nil)

    // 保持 clipboard_items_fts.search_text 原始语义不被污染
    let rawSearchText = try database.query(
        "SELECT search_text FROM clipboard_items_fts WHERE item_id = ?",
        values: [.text(alipayPassword.id.uuidString)]
    ).first?.requiredText("search_text")
    #expect(rawSearchText == alipayPassword.cardSearchText)
}

@Test func sqliteClipboardStoreBackfillsPinyinTablesForLegacyV5Database() throws {
    let fixture = try SQLiteSearchIndexDAOFixture.make()
    defer { fixture.remove() }

    let legacyItem = ClipboardItem.debugText(
        "老版本支付宝记录",
        createdAt: Date(timeIntervalSince1970: 100),
        sourceApp: .clipease
    )

    // 构造缺少拼音表的 v5 老库
    do {
        let legacyDB = try SQLiteDatabase(url: fixture.databaseURL)
        defer { legacyDB.close() }
        let schemaManager = SQLiteSchemaManager(currentSchemaVersion: SQLiteClipboardStore.currentSchemaVersion)
        try schemaManager.createSchema(in: legacyDB)
        try schemaManager.recordSchemaVersion(in: legacyDB)
        try legacyDB.execute("DROP TABLE IF EXISTS clipboard_items_pinyin_fts")
        try legacyDB.execute("DROP TABLE IF EXISTS clipboard_items_pinyin_meta")
        try legacyDB.execute(
            "DELETE FROM clipboard_search_index_state WHERE key = ?",
            values: [.text(SQLiteSearchIndexDAO.pinyinIndexReadyStateKey)]
        )
        try SQLiteItemDAO.insert(legacyItem, in: legacyDB)
        try legacyDB.execute(
            "INSERT INTO clipboard_items_fts (item_id, search_text) VALUES (?, ?)",
            values: [.text(legacyItem.id.uuidString), .text(SQLiteRowMapper.searchText(for: legacyItem))]
        )
    }

    let store = SQLiteClipboardStore(databaseURL: fixture.databaseURL)
    try store.prepareSearchIndex()

    #expect(try store.searchItems(ClipboardSearchQuery(text: "zfb", limit: 10)).map(\.id) == [legacyItem.id])
    #expect(try store.searchItems(ClipboardSearchQuery(text: "fubao", limit: 10)).map(\.id) == [legacyItem.id])
    #expect(try store.searchItems(ClipboardSearchQuery(text: "zf", limit: 10)).map(\.id) == [legacyItem.id])

    let database = try SQLiteDatabase(url: fixture.databaseURL)
    defer { database.close() }
    #expect(SQLiteSearchIndexDAO.isPinyinIndexReady(in: database))
    #expect(try database.queryInt("SELECT COUNT(*) FROM clipboard_items_pinyin_meta") == 1)
    #expect(try database.queryInt("SELECT COUNT(*) FROM clipboard_items_pinyin_fts") == 1)
}

@Test func sqliteSearchIndexDAOPinyinBackfillsIn500RowBatchesAndFastPathsWhenReady() throws {
    let fixture = try SQLiteSearchIndexDAOFixture.make()
    defer { fixture.remove() }

    let database = try SQLiteDatabase(url: fixture.databaseURL)
    defer { database.close() }
    try fixture.store.initialize()

    let baseTimestamp = Date().timeIntervalSince1970
    let seededItems = (0..<520).map { index in
        ClipboardItem.debugText(
            index == 519 ? "支付宝批量回填哨兵" : "批量条目 \(index)",
            createdAt: Date(timeIntervalSince1970: baseTimestamp - Double(index)),
            sourceApp: .clipease
        )
    }
    try database.execute("BEGIN IMMEDIATE TRANSACTION")
    for item in seededItems {
        try SQLiteItemDAO.insert(item, in: database)
        try SQLiteSearchIndexDAO.insert(item, in: database)
    }
    try database.execute("COMMIT")

    // 清空拼音表和就绪标志以验证超过单批 500 条的游标回填
    try SQLiteSearchIndexDAO.clearPinyinTables(in: database)
    try database.execute(
        "DELETE FROM clipboard_search_index_state WHERE key = ?",
        values: [.text(SQLiteSearchIndexDAO.pinyinIndexReadyStateKey)]
    )

    try SQLiteSearchIndexDAO.ensureReady(in: database)
    #expect(SQLiteSearchIndexDAO.isPinyinIndexReady(in: database))
    #expect(try database.queryInt("SELECT COUNT(*) FROM clipboard_items_pinyin_meta") == 520)
    #expect(try database.queryInt("SELECT COUNT(*) FROM clipboard_items_pinyin_fts") == 520)
    #expect(try SQLiteSearchIndexDAO.searchItemIDs(
        ClipboardSearchQuery(text: "zfb", limit: 10),
        in: database
    ) == [seededItems[519].id])

    // 再次调用走 O(1) 快速路径
    try SQLiteSearchIndexDAO.ensureReady(in: database)
    #expect(try database.queryInt("SELECT COUNT(*) FROM clipboard_items_pinyin_meta") == 520)
}

@Test func sqliteSearchIndexDAODeleteRemovesPinyinRows() throws {
    let fixture = try SQLiteSearchIndexDAOFixture.make()
    defer { fixture.remove() }

    let database = try SQLiteDatabase(url: fixture.databaseURL)
    defer { database.close() }
    try fixture.store.initialize()

    let item = ClipboardItem.debugText(
        "支付宝待删除条目",
        createdAt: Date(timeIntervalSince1970: 100),
        sourceApp: .clipease
    )
    try SQLiteItemDAO.insert(item, in: database)
    try SQLiteSearchIndexDAO.insert(item, in: database)
    try SQLiteSearchIndexDAO.ensureReady(in: database)
    #expect(try SQLiteSearchIndexDAO.searchItemIDs(ClipboardSearchQuery(text: "zfb", limit: 10), in: database) == [item.id])

    try SQLiteSearchIndexDAO.delete(with: [item.id], in: database)
    #expect(try database.queryInt("SELECT COUNT(*) FROM clipboard_items_pinyin_meta") == 0)
    #expect(try database.queryInt("SELECT COUNT(*) FROM clipboard_items_pinyin_fts") == 0)
    #expect(try SQLiteSearchIndexDAO.searchItemIDs(ClipboardSearchQuery(text: "zfb", limit: 10), in: database).isEmpty)
}

@Test func sqliteSearchIndexDAOHandlesDirtyUUIDFastPathPunctuationMixedSearchAndBatchedDelete() throws {
    let fixture = try SQLiteSearchIndexDAOFixture.make()
    defer { fixture.remove() }

    let database = try SQLiteDatabase(url: fixture.databaseURL)
    defer { database.close() }
    try fixture.store.initialize()

    let validItem = ClipboardItem.debugText(
        "支付宝 --- 账单",
        createdAt: Date(timeIntervalSince1970: 200),
        sourceApp: .clipease
    )
    try SQLiteItemDAO.insert(validItem, in: database)
    try SQLiteSearchIndexDAO.insert(validItem, in: database)
    // 注入一条非法 UUID 脏行，验证 ensureReady 不会永久退化或重复写 pinyin_fts
    try database.execute(
        """
        INSERT INTO clipboard_items (
            id, type, plain_text, source_app_name, source_icon_name, header_color,
            created_at, updated_at, is_pinned, is_deleted
        ) VALUES ('not-a-valid-uuid', 'text', 'dirty', 'App', 'doc', '#0A84FF', 100, 100, 0, 0)
        """
    )

    try SQLiteSearchIndexDAO.ensureReady(in: database)
    #expect(try database.queryInt("SELECT COUNT(*) FROM clipboard_items_fts") == 1)
    #expect(try database.queryInt("SELECT COUNT(*) FROM clipboard_items_pinyin_meta") == 1)
    #expect(try database.queryInt("SELECT COUNT(*) FROM clipboard_items_pinyin_fts") == 1)

    // 二次调用应直接走快路径且不产生重复行
    try SQLiteSearchIndexDAO.ensureReady(in: database)
    #expect(try database.queryInt("SELECT COUNT(*) FROM clipboard_items_pinyin_fts") == 1)

    // 纯标点与拼音混搜不抛 FTS5 语法错误且能命中
    let mixedHits = try SQLiteSearchIndexDAO.searchItemIDs(
        ClipboardSearchQuery(text: "zfb ---", limit: 10),
        in: database
    )
    #expect(mixedHits == [validItem.id])

    // ≥3 字符查询计划通过 UNION 使用索引查找 clipboard_items 主键
    let plan = try SQLiteSearchIndexDAO.explainQueryPlan(
        ClipboardSearchQuery(text: "zhifubao", limit: 10),
        after: nil,
        in: database
    )
    #expect(plan.contains { $0.localizedCaseInsensitiveContains("clipboard_items_pinyin_fts") }, "\(plan)")

    // 验证 DAO 内部 delete 分批支持超过单批 400 的大集合
    let largeIDs = Set((0..<900).map { _ in UUID() } + [validItem.id])
    try SQLiteSearchIndexDAO.delete(with: largeIDs, in: database)
    #expect(try database.queryInt("SELECT COUNT(*) FROM clipboard_items_fts") == 0)
    #expect(try database.queryInt("SELECT COUNT(*) FROM clipboard_items_pinyin_fts") == 0)
}

private struct SQLiteSearchIndexDAOFixture {
    let directory: URL
    let databaseURL: URL
    let store: SQLiteClipboardStore

    static func make() throws -> SQLiteSearchIndexDAOFixture {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("clipease-search-index-dao-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let databaseURL = directory.appendingPathComponent("ClipEase.sqlite")
        return SQLiteSearchIndexDAOFixture(
            directory: directory,
            databaseURL: databaseURL,
            store: SQLiteClipboardStore(databaseURL: databaseURL)
        )
    }

    func remove() {
        try? FileManager.default.removeItem(at: directory)
    }
}
