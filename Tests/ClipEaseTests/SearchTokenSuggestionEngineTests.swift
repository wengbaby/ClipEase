import Foundation
import Testing
@testable import ClipEase

@Test func searchTokenSuggestionEngineMatchesVisibleTitleAndPinyinPrefixOnly() {
    let customGroup = ClipboardGroup(
        id: UUID(),
        name: "代码片段",
        colorHex: "#6366F1",
        iconName: "folder.fill",
        sortOrder: 0,
        createdAt: Date(timeIntervalSince1970: 1),
        updatedAt: Date(timeIntervalSince1970: 1)
    )
    let apps = [
        HistorySourceAppFilterOption(name: "微信", iconFileName: nil),
        HistorySourceAppFilterOption(name: "Workbuddy", iconFileName: nil),
        HistorySourceAppFilterOption(name: "Safari", iconFileName: nil),
        HistorySourceAppFilterOption(name: "旅行助手", iconFileName: nil)
    ]
    let candidates = SearchTokenSuggestionEngine.candidates(
        sourceAppFilterOptions: apps,
        customGroups: [customGroup]
    )

    // 用户典型前缀收敛序列：w 只匹配可见标题/拼音以 w 开头的项（绝不包含链接、最近 7 天）
    let wMatches = SearchTokenSuggestionEngine.match(query: "w", candidates: candidates).map(\.kind)
    #expect(wMatches.contains(.sourceApp("微信")))
    #expect(wMatches.contains(.sourceApp("Workbuddy")))
    #expect(wMatches.contains(.type(.text))) // wenzi
    #expect(wMatches.contains(.type(.file))) // wenjian
    #expect(!wMatches.contains(.type(.link)))
    #expect(!wMatches.contains(.date(.last7Days)))

    // t 不再被隐藏英文别名 text / top / thirty 污染
    let tMatches = SearchTokenSuggestionEngine.match(query: "t", candidates: candidates).map(\.kind)
    #expect(tMatches.contains(.type(.image))) // tupian / tp
    #expect(!tMatches.contains(.type(.text)))
    #expect(!tMatches.contains(.group(.pinned)))
    #expect(!tMatches.contains(.date(.last30Days)))

    #expect(SearchTokenSuggestionEngine.match(query: "wo", candidates: candidates).map(\.kind) == [.sourceApp("Workbuddy")])
    #expect(SearchTokenSuggestionEngine.match(query: "workbuddy", candidates: candidates).map(\.kind) == [.sourceApp("Workbuddy")])
    #expect(SearchTokenSuggestionEngine.match(query: "workbuddya", candidates: candidates).isEmpty)

    // 拼音前缀、拼音首字母前缀、英文 App 前缀、v -> u 变体
    #expect(SearchTokenSuggestionEngine.match(query: "tup", candidates: candidates).first?.kind == .type(.image))
    #expect(SearchTokenSuggestionEngine.match(query: "tp", candidates: candidates).first?.kind == .type(.image))
    #expect(SearchTokenSuggestionEngine.match(query: "saf", candidates: candidates).first?.kind == .sourceApp("Safari"))
    #expect(SearchTokenSuggestionEngine.match(query: "dm", candidates: candidates).first?.kind == .group(.group(customGroup.id)))
    #expect(SearchTokenSuggestionEngine.match(query: "lvx", candidates: candidates).first?.kind == .sourceApp("旅行助手"))

    // 已彻底移除隐藏英文别名与 rawValue
    #expect(SearchTokenSuggestionEngine.match(query: "img", candidates: candidates).isEmpty)
    #expect(SearchTokenSuggestionEngine.match(query: "url", candidates: candidates).isEmpty)
    #expect(SearchTokenSuggestionEngine.match(query: "today", candidates: candidates).isEmpty)
    #expect(SearchTokenSuggestionEngine.match(query: "web", candidates: candidates).isEmpty)
    #expect(SearchTokenSuggestionEngine.match(query: "week", candidates: candidates).isEmpty)

    // 英文界面下，标题本身为英文即可自然命中
    let englishCandidates = [
        SearchTokenSuggestionCandidate(kind: .type(.image), title: "Image", category: .type, iconName: "photo", iconFileName: nil),
        SearchTokenSuggestionCandidate(kind: .type(.link), title: "Link", category: .type, iconName: "link", iconFileName: nil)
    ]
    #expect(SearchTokenSuggestionEngine.match(query: "im", candidates: englishCandidates).map(\.kind) == [.type(.image)])

    // 严格前缀匹配：中间子串一律不匹配
    #expect(SearchTokenSuggestionEngine.match(query: "buddy", candidates: candidates).isEmpty)
    #expect(SearchTokenSuggestionEngine.match(query: "信", candidates: candidates).isEmpty)
    #expect(SearchTokenSuggestionEngine.match(query: "fari", candidates: candidates).isEmpty)
}

@Test func searchTokenSuggestionEngineEnforcesStrictSpaceWordBoundaries() {
    // 合法触发：开头或紧跟 ASCII / 全角空格 + 纯 ASCII 字母或数字 + 光标在词尾 + 折叠选区
    #expect(SearchTokenSuggestionEngine.extractTrailingQuery(from: "w", cursorUTF16Location: 1)?.query == "w")
    #expect(SearchTokenSuggestionEngine.extractTrailingQuery(from: "wx", cursorUTF16Location: 2)?.query == "wx")
    #expect(SearchTokenSuggestionEngine.extractTrailingQuery(from: "新 n", cursorUTF16Location: 3)?.query == "n")
    #expect(SearchTokenSuggestionEngine.extractTrailingQuery(from: "新\u{3000}n", cursorUTF16Location: 3)?.query == "n")
    let reportCtx = SearchTokenSuggestionEngine.extractTrailingQuery(from: "报告 wx", cursorUTF16Location: 5)
    #expect(reportCtx?.query == "wx")
    if let reportCtx {
        #expect(SearchTokenSuggestionEngine.removingTrailingQuery(from: "报告 wx", range: reportCtx.range) == "报告 ")
    }
    // Emoji 代理对 UTF-16 偏移正确（😀 占 2 units + 空格 1 unit = 3）
    let emojiCtx = SearchTokenSuggestionEngine.extractTrailingQuery(from: "😀 wx", cursorUTF16Location: 5)
    #expect(emojiCtx?.range == NSRange(location: 3, length: 2))

    // 拒绝触发：空、尾随空格、中文紧跟英文、标点/Tab/换行/符号/非折叠选区/光标非词尾/负偏移
    #expect(SearchTokenSuggestionEngine.extractTrailingQuery(from: "") == nil)
    #expect(SearchTokenSuggestionEngine.extractTrailingQuery(from: "wx ") == nil)
    #expect(SearchTokenSuggestionEngine.extractTrailingQuery(from: "wx\u{3000}") == nil)
    #expect(SearchTokenSuggestionEngine.extractTrailingQuery(from: "新") == nil)
    #expect(SearchTokenSuggestionEngine.extractTrailingQuery(from: "新n") == nil)
    #expect(SearchTokenSuggestionEngine.extractTrailingQuery(from: "新ni") == nil)
    #expect(SearchTokenSuggestionEngine.extractTrailingQuery(from: "新nian") == nil)
    #expect(SearchTokenSuggestionEngine.extractTrailingQuery(from: "新,wx") == nil)
    #expect(SearchTokenSuggestionEngine.extractTrailingQuery(from: "新\twx") == nil)
    #expect(SearchTokenSuggestionEngine.extractTrailingQuery(from: "新\nwx") == nil)
    #expect(SearchTokenSuggestionEngine.extractTrailingQuery(from: "a+b") == nil)
    #expect(SearchTokenSuggestionEngine.extractTrailingQuery(from: "http://wx") == nil)
    #expect(SearchTokenSuggestionEngine.extractTrailingQuery(from: "#ff0000") == nil)
    #expect(SearchTokenSuggestionEngine.extractTrailingQuery(from: "file.png") == nil)
    #expect(SearchTokenSuggestionEngine.extractTrailingQuery(from: "报告 wx", cursorUTF16Location: 3) == nil)
    #expect(SearchTokenSuggestionEngine.extractTrailingQuery(from: "报告 wx", cursorUTF16Location: 4) == nil)
    #expect(SearchTokenSuggestionEngine.extractTrailingQuery(from: "wx", cursorUTF16Location: 0, selectionLength: 2) == nil)
    #expect(SearchTokenSuggestionEngine.extractTrailingQuery(from: "wx", cursorUTF16Location: -1) == nil)
}

@Test func searchTokenSuggestionEngineExcludesActiveTokensAndRespectsLimit() {
    let apps = (0..<15).map { _ in
        HistorySourceAppFilterOption(name: "App", iconFileName: nil)
    }
    let candidates = SearchTokenSuggestionEngine.candidates(
        sourceAppFilterOptions: apps,
        customGroups: []
    )
    #expect(SearchTokenSuggestionEngine.match(query: "app", candidates: candidates).count == SearchTokenSuggestionEngine.defaultLimit)

    let wxCandidates = SearchTokenSuggestionEngine.candidates(
        sourceAppFilterOptions: [HistorySourceAppFilterOption(name: "微信", iconFileName: nil)],
        customGroups: []
    )
    #expect(SearchTokenSuggestionEngine.match(query: "wx", candidates: wxCandidates).map(\.kind) == [.sourceApp("微信")])
    #expect(SearchTokenSuggestionEngine.match(
        query: "wx",
        candidates: wxCandidates,
        excludedKinds: [.sourceApp("微信")]
    ).isEmpty)
}

@Test func searchTokenSuggestionPanelLayoutAdaptsWidthAndFlipsWhenNearBottom() {
    #expect(SearchTokenSuggestionPanelLayoutPolicy.adaptiveWidth(contentMaxWidth: 110) == SearchTokenSuggestionPanelLayoutPolicy.minimumWidth)
    #expect(SearchTokenSuggestionPanelLayoutPolicy.adaptiveWidth(contentMaxWidth: 230) == 230)
    #expect(SearchTokenSuggestionPanelLayoutPolicy.adaptiveWidth(contentMaxWidth: 520) == SearchTokenSuggestionPanelLayoutPolicy.maximumWidth)
    #expect(SearchTokenSuggestionPanelLayoutPolicy.panelHeight(itemCount: 12) == SearchTokenSuggestionPanelLayoutPolicy.panelHeight(itemCount: 8))

    let screen = CGRect(x: 0, y: 0, width: 1280, height: 800)
    let nearBottom = SearchTokenSuggestionPanelLayoutPolicy.resolveFrame(
        anchorScreenRect: CGRect(x: 200, y: 20, width: 640, height: 34),
        contentWidth: 220,
        itemCount: 4,
        screenVisibleFrame: screen
    )
    #expect(nearBottom.minY > 54)
    #expect(nearBottom.width == 220)

    let nearRight = SearchTokenSuggestionPanelLayoutPolicy.resolveFrame(
        anchorScreenRect: CGRect(x: 1180, y: 400, width: 200, height: 34),
        contentWidth: 260,
        itemCount: 3,
        screenVisibleFrame: screen
    )
    #expect(nearRight.maxX <= screen.maxX - 8)
}

@Test func searchTokenSuggestionStateWrapsSelectionDismissesAndInputStateResets() {
    let items = [
        SearchTokenSuggestionItem(kind: .type(.text), title: "文字", category: .type, iconName: "doc.text", iconFileName: nil, score: 100),
        SearchTokenSuggestionItem(kind: .type(.image), title: "图片", category: .type, iconName: "photo", iconFileName: nil, score: 90)
    ]
    var state = SearchTokenSuggestionState(items: items, highlightedIndex: 0, activeQuery: "w")
    let movedUp = state.moveSelection(delta: -1)
    #expect(movedUp)
    #expect(state.highlightedIndex == 1)
    let movedDown = state.moveSelection(delta: 1)
    #expect(movedDown)
    #expect(state.highlightedIndex == 0)

    state.dismissCurrent()
    #expect(!state.isVisible)
    #expect(state.dismissedQuery == "w")

    let inputState = HistoryWindowInputState()
    inputState.setSearchTokenSuggestionMenuVisible(true)
    #expect(inputState.isSearchTokenSuggestionMenuVisibleSnapshot)
    inputState.resetTransientState()
    #expect(!inputState.isSearchTokenSuggestionMenuVisibleSnapshot)
}
