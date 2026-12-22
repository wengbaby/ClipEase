import Foundation

enum SearchTokenSuggestionCategory: String, Sendable {
    case type
    case date
    case group
    case sourceApp

    var label: String {
        switch self {
        case .type:
            L("类型")
        case .date:
            L("日期")
        case .group:
            L("分组")
        case .sourceApp:
            L("应用")
        }
    }

    var sortOrder: Int {
        switch self {
        case .type: 0
        case .date: 1
        case .group: 2
        case .sourceApp: 3
        }
    }
}

struct SearchTokenSuggestionCandidate: Identifiable, Equatable, Sendable {
    let kind: HistorySearchTokenKind
    let title: String
    let category: SearchTokenSuggestionCategory
    let iconName: String
    let iconFileName: String?

    var id: HistorySearchTokenKind { kind }
}

struct SearchTokenSuggestionItem: Identifiable, Equatable, Sendable {
    let kind: HistorySearchTokenKind
    let title: String
    let category: SearchTokenSuggestionCategory
    let iconName: String
    let iconFileName: String?
    let score: Int

    var id: HistorySearchTokenKind { kind }
}

struct SearchTokenSuggestionMatchContext: Equatable, Sendable {
    let query: String
    /// 相对于 `trailingText`（不包含前导 token 字符）的 UTF-16 区间。
    let range: NSRange
}

struct SearchTokenSuggestionState: Equatable, Sendable {
    var items: [SearchTokenSuggestionItem] = []
    var highlightedIndex = 0
    var activeQuery: String?
    var activeQueryRange: NSRange?
    var activeTrailingText: String?
    var dismissedQuery: String?

    var isVisible: Bool {
        !items.isEmpty
    }

    var highlightedItem: SearchTokenSuggestionItem? {
        guard items.indices.contains(highlightedIndex) else {
            return items.first
        }
        return items[highlightedIndex]
    }

    mutating func hideKeepingDismissed() {
        items = []
        highlightedIndex = 0
        activeQuery = nil
        activeQueryRange = nil
        activeTrailingText = nil
    }

    mutating func reset() {
        hideKeepingDismissed()
        dismissedQuery = nil
    }

    mutating func dismissCurrent() {
        if let activeQuery {
            dismissedQuery = activeQuery
        }
        hideKeepingDismissed()
    }

    mutating func moveSelection(delta: Int) -> Bool {
        guard !items.isEmpty else {
            return false
        }
        let count = items.count
        highlightedIndex = ((highlightedIndex + delta) % count + count) % count
        return true
    }
}

enum SearchTokenSuggestionEngine {
    static let defaultLimit = 8
    private static let maxPinyinCacheCount = 512

    private static let pinyinCacheLock = NSLock()
    private nonisolated(unsafe) static var pinyinCache: [String: PinyinIndexPayload] = [:]

    /// 仅将 ASCII 空格与全角空格视为触发联想的合法词分隔符（排除 Tab、换行与标点）。
    private static func isSpaceSeparator(_ scalar: Unicode.Scalar) -> Bool {
        scalar.value == 0x0020 || scalar.value == 0x3000
    }

    private static func isASCIILetterOrDigit(_ scalar: Unicode.Scalar) -> Bool {
        let value = scalar.value
        return (value >= 0x30 && value <= 0x39)
            || (value >= 0x41 && value <= 0x5A)
            || (value >= 0x61 && value <= 0x7A)
    }

    static func candidates(
        sourceAppFilterOptions: [HistorySourceAppFilterOption],
        customGroups: [ClipboardGroup]
    ) -> [SearchTokenSuggestionCandidate] {
        var result: [SearchTokenSuggestionCandidate] = []
        result.reserveCapacity(
            HistorySearchItemType.allCases.count
                + HistorySearchDateRange.allCases.count
                + 1
                + customGroups.count
                + sourceAppFilterOptions.count
        )

        for type in HistorySearchItemType.allCases {
            result.append(
                SearchTokenSuggestionCandidate(
                    kind: .type(type),
                    title: type.title,
                    category: .type,
                    iconName: type.iconName,
                    iconFileName: nil
                )
            )
        }

        for range in HistorySearchDateRange.allCases {
            result.append(
                SearchTokenSuggestionCandidate(
                    kind: .date(range),
                    title: range.title,
                    category: .date,
                    iconName: "calendar",
                    iconFileName: nil
                )
            )
        }

        result.append(
            SearchTokenSuggestionCandidate(
                kind: .group(.pinned),
                title: SystemHistoryGroup.pinned.title,
                category: .group,
                iconName: "pin.fill",
                iconFileName: nil
            )
        )

        for group in customGroups {
            result.append(
                SearchTokenSuggestionCandidate(
                    kind: .group(.group(group.id)),
                    title: group.name,
                    category: .group,
                    iconName: group.iconName,
                    iconFileName: nil
                )
            )
        }

        for option in sourceAppFilterOptions {
            result.append(
                SearchTokenSuggestionCandidate(
                    kind: .sourceApp(option.name),
                    title: option.name,
                    category: .sourceApp,
                    iconName: "app.fill",
                    iconFileName: option.iconFileName
                )
            )
        }

        return result
    }

    static func activeKinds(from criteria: HistorySearchCriteria) -> Set<HistorySearchTokenKind> {
        var kinds: Set<HistorySearchTokenKind> = []
        for type in criteria.types {
            kinds.insert(.type(type))
        }
        for appName in criteria.sourceAppNames {
            kinds.insert(.sourceApp(appName))
        }
        for range in criteria.dateRanges {
            kinds.insert(.date(range))
        }
        for group in criteria.groups {
            kinds.insert(.group(group))
        }
        return kinds
    }

    /// 严格词边界提取：
    /// 1. 选区必须折叠且位于文字区内（`selectionLength == 0` 且 `cursorUTF16Location >= 0`）；
    /// 2. 光标必须位于当前末尾词的结尾；
    /// 3. 当前词起始位置必须为 0（搜索框开头/紧跟 token）或紧邻前字符为空格（ASCII 或全角）；
    /// 4. 整词必须为纯 ASCII 字母或数字（含中文、标点、Tab、换行、符号、Emoji 一律拒绝）。
    static func extractTrailingQuery(
        from trailingText: String,
        cursorUTF16Location: Int? = nil,
        selectionLength: Int = 0
    ) -> SearchTokenSuggestionMatchContext? {
        guard selectionLength == 0 else {
            return nil
        }

        let scalars = Array(trailingText.unicodeScalars)
        guard !scalars.isEmpty else {
            return nil
        }

        let totalUTF16Length = trailingText.utf16.count
        if let cursorUTF16Location {
            guard cursorUTF16Location == totalUTF16Length else {
                return nil
            }
        }

        guard let lastScalar = scalars.last, !isSpaceSeparator(lastScalar) else {
            return nil
        }

        var wordStartScalarIndex = scalars.count
        var wordUTF16Length = 0
        while wordStartScalarIndex > 0 {
            let scalar = scalars[wordStartScalarIndex - 1]
            if isSpaceSeparator(scalar) {
                break
            }
            wordStartScalarIndex -= 1
            wordUTF16Length += scalar.utf16.count
        }

        guard wordUTF16Length > 0 else {
            return nil
        }

        let wordScalars = scalars[wordStartScalarIndex..<scalars.count]
        guard wordScalars.allSatisfy(isASCIILetterOrDigit) else {
            return nil
        }

        var query = ""
        query.unicodeScalars.append(contentsOf: wordScalars)
        let wordStartUTF16 = totalUTF16Length - wordUTF16Length
        return SearchTokenSuggestionMatchContext(
            query: query,
            range: NSRange(location: wordStartUTF16, length: wordUTF16Length)
        )
    }

    /// 移除指定末尾词区间，保留前面已输入的关键词及分隔空格。
    static func removingTrailingQuery(from trailingText: String, range: NSRange) -> String {
        let nsText = trailingText as NSString
        guard range.location != NSNotFound,
              range.location >= 0,
              range.location + range.length <= nsText.length else {
            return trailingText
        }
        return nsText.replacingCharacters(in: range, with: "")
    }

    static func match(
        query rawQuery: String,
        candidates: [SearchTokenSuggestionCandidate],
        excludedKinds: Set<HistorySearchTokenKind> = [],
        limit: Int = defaultLimit
    ) -> [SearchTokenSuggestionItem] {
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, limit > 0 else {
            return []
        }

        let variants = PinyinNormalizer.queryVariants(for: trimmed)
        var matched: [(item: SearchTokenSuggestionItem, order: Int)] = []

        for (index, candidate) in candidates.enumerated() {
            if excludedKinds.contains(candidate.kind) {
                continue
            }
            let score = matchScore(for: candidate, variants: variants)
            guard score > 0 else {
                continue
            }
            matched.append((
                SearchTokenSuggestionItem(
                    kind: candidate.kind,
                    title: candidate.title,
                    category: candidate.category,
                    iconName: candidate.iconName,
                    iconFileName: candidate.iconFileName,
                    score: score
                ),
                index
            ))
        }

        matched.sort { lhs, rhs in
            if lhs.item.score != rhs.item.score {
                return lhs.item.score > rhs.item.score
            }
            if lhs.item.category.sortOrder != rhs.item.category.sortOrder {
                return lhs.item.category.sortOrder < rhs.item.category.sortOrder
            }
            return lhs.order < rhs.order
        }

        return matched.prefix(limit).map(\.item)
    }

    /// 所见即所匹配：仅基于当前显示的 `candidate.title` 做严格前缀匹配（标题 / 完整拼音 / 拼音首字母），
    /// 移除所有隐藏英文别名与 `rawValue`，不做中间子串匹配。
    private static func matchScore(
        for candidate: SearchTokenSuggestionCandidate,
        variants: [String]
    ) -> Int {
        let titleLower = candidate.title.lowercased()
        let pinyin = cachedPinyinPayload(for: candidate.title)
        let compactFull = pinyin.fullPinyin.replacingOccurrences(of: " ", with: "")
        let compactInitials = pinyin.initials.replacingOccurrences(of: " ", with: "")

        var bestScore = 0
        for query in variants {
            if titleLower == query {
                bestScore = max(bestScore, 100)
            } else if titleLower.hasPrefix(query) {
                bestScore = max(bestScore, 90)
            } else if !compactFull.isEmpty && compactFull == query {
                bestScore = max(bestScore, 85)
            } else if !compactFull.isEmpty && compactFull.hasPrefix(query) {
                bestScore = max(bestScore, 75)
            } else if !compactInitials.isEmpty && compactInitials == query {
                bestScore = max(bestScore, 70)
            } else if !compactInitials.isEmpty && compactInitials.hasPrefix(query) {
                bestScore = max(bestScore, 60)
            }
        }
        return bestScore
    }

    private static func cachedPinyinPayload(for text: String) -> PinyinIndexPayload {
        pinyinCacheLock.lock()
        if let cached = pinyinCache[text] {
            pinyinCacheLock.unlock()
            return cached
        }
        pinyinCacheLock.unlock()

        let payload = PinyinNormalizer.payload(for: text)
        pinyinCacheLock.lock()
        if pinyinCache.count >= maxPinyinCacheCount {
            pinyinCache.removeAll(keepingCapacity: true)
        }
        pinyinCache[text] = payload
        pinyinCacheLock.unlock()
        return payload
    }
}
