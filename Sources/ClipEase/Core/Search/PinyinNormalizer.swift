import CoreFoundation
import Foundation

struct PinyinIndexPayload: Equatable, Sendable {
    let fullPinyin: String
    let initials: String

    static let empty = PinyinIndexPayload(fullPinyin: "", initials: "")
}

enum PinyinNormalizer {
    /// 单条文本最多转写的汉字数量，防止超大 PDF OCR 文本拖慢冷启动与膨胀索引。
    static let maxHanCharacterCount = 4_000
    /// 原字高亮默认最大扫描字符数，避免卡片渲染时扫描超长文本。
    static let defaultMaxHighlightScanLength = 500

    /// 常用多音字词典（严格按汉字数与音节数 1:1 对齐，最长匹配优先）。
    /// 所有含 `ü` 的音节在索引端统一归一为 `u`。
    private static let polyphonePhrases: [String: [String]] = [
        "银行": ["yin", "hang"],
        "行业": ["hang", "ye"],
        "航行": ["hang", "xing"],
        "行走": ["xing", "zou"],
        "行动": ["xing", "dong"],
        "行为": ["xing", "wei"],
        "重庆": ["chong", "qing"],
        "重要": ["zhong", "yao"],
        "重量": ["zhong", "liang"],
        "重复": ["chong", "fu"],
        "重新": ["chong", "xin"],
        "重叠": ["chong", "die"],
        "长沙": ["chang", "sha"],
        "长短": ["chang", "duan"],
        "长度": ["chang", "du"],
        "长期": ["chang", "qi"],
        "成长": ["cheng", "zhang"],
        "校长": ["xiao", "zhang"],
        "部长": ["bu", "zhang"],
        "院长": ["yuan", "zhang"],
        "增长": ["zeng", "zhang"],
        "生长": ["sheng", "zhang"],
        "成都": ["cheng", "du"],
        "首都": ["shou", "du"],
        "都市": ["du", "shi"],
        "厦门": ["xia", "men"],
        "调解": ["tiao", "jie"],
        "调整": ["tiao", "zheng"],
        "调节": ["tiao", "jie"],
        "调试": ["tiao", "shi"],
        "调查": ["diao", "cha"],
        "调研": ["diao", "yan"],
        "便宜": ["pian", "yi"],
        "方便": ["fang", "bian"],
        "便利": ["bian", "li"],
        "乐器": ["yue", "qi"],
        "音乐": ["yin", "yue"],
        "快乐": ["kuai", "le"],
        "娱乐": ["yu", "le"],
        "乐观": ["le", "guan"],
        "会计": ["kuai", "ji"],
        "会议": ["hui", "yi"],
        "会员": ["hui", "yuan"],
        "处理": ["chu", "li"],
        "到处": ["dao", "chu"],
        "处方": ["chu", "fang"],
        "朝阳": ["chao", "yang"],
        "朝向": ["chao", "xiang"],
        "下载": ["xia", "zai"],
        "记载": ["ji", "zai"],
        "转载": ["zhuan", "zai"],
        "负载": ["fu", "zai"],
        "载入": ["zai", "ru"],
        "解决": ["jie", "jue"],
        "解释": ["jie", "shi"],
        "了解": ["liao", "jie"],
        "传真": ["chuan", "zhen"],
        "传说": ["chuan", "shuo"],
        "传输": ["chuan", "shu"],
        "传递": ["chuan", "di"],
        "传记": ["zhuan", "ji"],
        "单据": ["dan", "ju"],
        "单位": ["dan", "wei"],
        "订单": ["ding", "dan"],
        "西藏": ["xi", "zang"],
        "藏族": ["zang", "zu"],
        "隐藏": ["yin", "cang"],
        "收藏": ["shou", "cang"],
        "头发": ["tou", "fa"],
        "发现": ["fa", "xian"],
        "发送": ["fa", "song"],
        "发展": ["fa", "zhan"],
        "出差": ["chu", "chai"],
        "差旅": ["chai", "lu"],
        "差别": ["cha", "bie"],
        "差距": ["cha", "ju"],
        "参与": ["can", "yu"],
        "参加": ["can", "jia"],
        "参考": ["can", "kao"],
        "参数": ["can", "shu"],
        "人参": ["ren", "shen"],
        "给予": ["ji", "yu"],
        "大夫": ["dai", "fu"],
        "率领": ["shuai", "ling"],
        "效率": ["xiao", "lu"],
        "频率": ["pin", "lu"],
        "概率": ["gai", "lu"],
        "速率": ["su", "lu"]
    ]

    /// 按首字索引词组（按长度降序排列），便于 O(1) 首字过滤 + 最长匹配。
    private static let phrasesByFirstCharacter: [Character: [(characters: [Character], syllables: [String])]] = {
        var grouped: [Character: [(characters: [Character], syllables: [String])]] = [:]
        for (phrase, syllables) in polyphonePhrases {
            let chars = Array(phrase)
            guard !chars.isEmpty, chars.count == syllables.count else {
                continue
            }
            grouped[chars[0], default: []].append((chars, syllables))
        }
        for key in grouped.keys {
            grouped[key]?.sort { lhs, rhs in
                if lhs.characters.count != rhs.characters.count {
                    return lhs.characters.count > rhs.characters.count
                }
                return String(lhs.characters) < String(rhs.characters)
            }
        }
        return grouped
    }()

    static func payload(for text: String) -> PinyinIndexPayload {
        let segments = extractHanSegments(from: text, maxHanCharacters: maxHanCharacterCount)
        guard !segments.isEmpty else {
            return .empty
        }

        var fullSegments: [String] = []
        var initialSegments: [String] = []
        fullSegments.reserveCapacity(segments.count)
        initialSegments.reserveCapacity(segments.count)

        for segment in segments {
            let syllables = convertSegmentToSyllables(segment)
            var full = ""
            var initials = ""
            full.reserveCapacity(syllables.count * 4)
            initials.reserveCapacity(syllables.count)
            for syllable in syllables where !syllable.isEmpty {
                full.append(syllable)
                if let first = syllable.first {
                    initials.append(first)
                }
            }
            if !full.isEmpty {
                fullSegments.append(full)
                initialSegments.append(initials)
            }
        }

        guard !fullSegments.isEmpty else {
            return .empty
        }
        return PinyinIndexPayload(
            fullPinyin: fullSegments.joined(separator: " "),
            initials: initialSegments.joined(separator: " ")
        )
    }

    /// 为纯 ASCII 字母查询词生成规范化变体（处理 `v` 替代 `ü` -> `u`，如 `lvxing` -> `["lvxing", "luxing"]`）。
    /// 对包含数字或符号的词（如 `v2`）原样返回，避免误伤英文词。
    static func queryVariants(for rawToken: String) -> [String] {
        let lowercased = rawToken.lowercased()
        guard !lowercased.isEmpty else {
            return []
        }
        guard isPureASCIILetters(lowercased), lowercased.contains("v") else {
            return [lowercased]
        }
        let uVariant = lowercased.replacingOccurrences(of: "v", with: "u")
        if uVariant == lowercased {
            return [lowercased]
        }
        return [lowercased, uVariant]
    }

    static func isPureASCIILetters(_ text: String) -> Bool {
        guard !text.isEmpty else {
            return false
        }
        return text.unicodeScalars.allSatisfy { isASCIILetter($0) }
    }

    static func isPureASCIIDigits(_ text: String) -> Bool {
        guard !text.isEmpty else {
            return false
        }
        return text.unicodeScalars.allSatisfy { isASCIIDigit($0) }
    }

    /// 拆分纯字母/数字混写词（如 `zhifubao123` -> letters: `["zhifubao"]`, digits: `["123"]`）。
    /// 若包含非 ASCII 字母/数字字符（如 URL、邮箱、路径、连字符），返回 nil。
    static func splitAlphaNumericRuns(_ rawToken: String) -> (letterRuns: [String], digitRuns: [String])? {
        let lowercased = rawToken.lowercased()
        guard !lowercased.isEmpty else {
            return nil
        }

        var letterRuns: [String] = []
        var digitRuns: [String] = []
        var current = ""
        var currentIsDigit: Bool?

        func flush() {
            guard !current.isEmpty, let isDigit = currentIsDigit else {
                return
            }
            if isDigit {
                digitRuns.append(current)
            } else {
                letterRuns.append(current)
            }
            current.removeAll(keepingCapacity: true)
        }

        for scalar in lowercased.unicodeScalars {
            let isDigit = isASCIIDigit(scalar)
            let isLetter = isASCIILetter(scalar)
            guard isDigit || isLetter else {
                return nil
            }
            if let currentIsDigit, currentIsDigit != isDigit {
                flush()
            }
            currentIsDigit = isDigit
            current.unicodeScalars.append(scalar)
        }
        flush()

        return (letterRuns, digitRuns)
    }

    static func highlightRanges(
        in text: String,
        query: String,
        maxScanLength: Int = defaultMaxHighlightScanLength
    ) -> [Range<String.Index>] {
        let tokens = query
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
        return highlightRanges(in: text, queryTokens: tokens, maxScanLength: maxScanLength)
    }

    static func highlightRanges(
        in text: String,
        queryTokens: [String],
        maxScanLength: Int = defaultMaxHighlightScanLength
    ) -> [Range<String.Index>] {
        let boundedLength = max(0, maxScanLength)
        guard boundedLength > 0, !text.isEmpty else {
            return []
        }

        let eligibleQueries = expandedHighlightQueries(from: queryTokens)
        guard !eligibleQueries.isEmpty else {
            return []
        }

        let scanEnd = text.index(text.startIndex, offsetBy: boundedLength, limitedBy: text.endIndex) ?? text.endIndex
        let scanSlice = text[text.startIndex..<scanEnd]
        let segments = extractHanSegmentsWithRanges(from: scanSlice, maxHanCharacters: boundedLength)
        guard !segments.isEmpty else {
            return []
        }

        var matches: [Range<String.Index>] = []
        for segment in segments {
            let syllables = convertSegmentToSyllablesAligned(segment.characters)
            guard syllables.count == segment.ranges.count else {
                continue
            }

            var fullChars: [Character] = []
            var fullRanges: [Range<String.Index>] = []
            var initialChars: [Character] = []
            var initialRanges: [Range<String.Index>] = []
            fullChars.reserveCapacity(syllables.count * 4)
            fullRanges.reserveCapacity(syllables.count * 4)
            initialChars.reserveCapacity(syllables.count)
            initialRanges.reserveCapacity(syllables.count)

            for (index, syllable) in syllables.enumerated() where !syllable.isEmpty {
                let sourceRange = segment.ranges[index]
                let letters = Array(syllable)
                for letter in letters {
                    fullChars.append(letter)
                    fullRanges.append(sourceRange)
                }
                if let first = letters.first {
                    initialChars.append(first)
                    initialRanges.append(sourceRange)
                }
            }

            for queryChars in eligibleQueries {
                appendMatches(
                    needle: queryChars,
                    in: fullChars,
                    sourceRanges: fullRanges,
                    into: &matches
                )
                appendMatches(
                    needle: queryChars,
                    in: initialChars,
                    sourceRanges: initialRanges,
                    into: &matches
                )
            }
        }

        return mergeRanges(matches)
    }

    /// 仅匹配 CJK 统一表意文字及扩展区汉字，排除日文假名、韩文谚文与标点符号。
    static func isHanScalar(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x3400...0x4DBF,
             0x4E00...0x9FFF,
             0xF900...0xFAFF,
             0x20000...0x2FA1F:
            true
        default:
            false
        }
    }

    private struct HanSegment {
        let characters: [Character]
        let ranges: [Range<String.Index>]
    }

    private static func isASCIILetter(_ scalar: Unicode.Scalar) -> Bool {
        let value = scalar.value
        return (value >= 0x61 && value <= 0x7A) || (value >= 0x41 && value <= 0x5A)
    }

    private static func isASCIIDigit(_ scalar: Unicode.Scalar) -> Bool {
        let value = scalar.value
        return value >= 0x30 && value <= 0x39
    }

    private static func extractHanSegments(
        from text: String,
        maxHanCharacters: Int
    ) -> [[Character]] {
        guard maxHanCharacters > 0 else {
            return []
        }

        var segments: [[Character]] = []
        var current: [Character] = []
        var totalHanCount = 0

        for character in text {
            guard character.unicodeScalars.count == 1,
                  let scalar = character.unicodeScalars.first,
                  isHanScalar(scalar) else {
                if !current.isEmpty {
                    segments.append(current)
                    current.removeAll(keepingCapacity: true)
                }
                continue
            }

            if totalHanCount >= maxHanCharacters {
                break
            }
            current.append(character)
            totalHanCount += 1
        }
        if !current.isEmpty {
            segments.append(current)
        }
        return segments
    }

    private static func extractHanSegmentsWithRanges(
        from text: Substring,
        maxHanCharacters: Int
    ) -> [HanSegment] {
        guard maxHanCharacters > 0 else {
            return []
        }

        var segments: [HanSegment] = []
        var chars: [Character] = []
        var ranges: [Range<String.Index>] = []
        var totalHanCount = 0
        var index = text.startIndex

        while index < text.endIndex {
            let nextIndex = text.index(after: index)
            let character = text[index]
            let isHan = character.unicodeScalars.count == 1 &&
                character.unicodeScalars.first.map(isHanScalar) == true

            if isHan {
                if totalHanCount >= maxHanCharacters {
                    break
                }
                chars.append(character)
                ranges.append(index..<nextIndex)
                totalHanCount += 1
            } else if !chars.isEmpty {
                segments.append(HanSegment(characters: chars, ranges: ranges))
                chars.removeAll(keepingCapacity: true)
                ranges.removeAll(keepingCapacity: true)
            }
            index = nextIndex
        }
        if !chars.isEmpty {
            segments.append(HanSegment(characters: chars, ranges: ranges))
        }
        return segments
    }

    private static func convertSegmentToSyllables(_ characters: [Character]) -> [String] {
        var result: [String] = []
        result.reserveCapacity(characters.count)
        var unmatched: [Character] = []

        func flushUnmatched() {
            guard !unmatched.isEmpty else {
                return
            }
            let transformed = transformToSyllables(String(unmatched))
            result.append(contentsOf: transformed)
            unmatched.removeAll(keepingCapacity: true)
        }

        var index = 0
        while index < characters.count {
            if let matched = longestPhraseMatch(in: characters, at: index) {
                flushUnmatched()
                result.append(contentsOf: matched.syllables)
                index += matched.characters.count
            } else {
                unmatched.append(characters[index])
                index += 1
            }
        }
        flushUnmatched()
        return result
    }

    /// 逐字对齐版本（用于原字高亮区间反查），确保返回音节数与输入汉字数严格相等。
    private static func convertSegmentToSyllablesAligned(_ characters: [Character]) -> [String] {
        var result: [String] = []
        result.reserveCapacity(characters.count)
        var unmatched: [Character] = []

        func flushUnmatched() {
            guard !unmatched.isEmpty else {
                return
            }
            let transformed = transformToSyllables(String(unmatched))
            if transformed.count == unmatched.count {
                result.append(contentsOf: transformed)
            } else {
                for character in unmatched {
                    let single = transformToSyllables(String(character)).joined()
                    result.append(single)
                }
            }
            unmatched.removeAll(keepingCapacity: true)
        }

        var index = 0
        while index < characters.count {
            if let matched = longestPhraseMatch(in: characters, at: index) {
                flushUnmatched()
                result.append(contentsOf: matched.syllables)
                index += matched.characters.count
            } else {
                unmatched.append(characters[index])
                index += 1
            }
        }
        flushUnmatched()
        return result
    }

    private static func longestPhraseMatch(
        in characters: [Character],
        at startIndex: Int
    ) -> (characters: [Character], syllables: [String])? {
        guard let candidates = phrasesByFirstCharacter[characters[startIndex]] else {
            return nil
        }
        let remaining = characters.count - startIndex
        for candidate in candidates where candidate.characters.count <= remaining {
            var matched = true
            for offset in 1..<candidate.characters.count {
                if characters[startIndex + offset] != candidate.characters[offset] {
                    matched = false
                    break
                }
            }
            if matched {
                return candidate
            }
        }
        return nil
    }

    private static func transformToSyllables(_ hanText: String) -> [String] {
        guard !hanText.isEmpty else {
            return []
        }
        let mutable = NSMutableString(string: hanText) as CFMutableString
        _ = CFStringTransform(mutable, nil, kCFStringTransformToLatin, false)
        _ = CFStringTransform(mutable, nil, kCFStringTransformStripDiacritics, false)
        let latin = mutable as String
        return latin
            .components(separatedBy: .whitespacesAndNewlines)
            .compactMap { part in
                let normalized = normalizeASCIIPinyin(part)
                return normalized.isEmpty ? nil : normalized
            }
    }

    private static func normalizeASCIIPinyin(_ raw: String) -> String {
        var result = ""
        result.reserveCapacity(raw.utf8.count)
        for scalar in raw.lowercased().unicodeScalars {
            switch scalar.value {
            case 0x61...0x7A:
                result.unicodeScalars.append(scalar)
            case 0x00FC, 0x00FB, 0x00FA, 0x00F9, 0x01D6, 0x01D8, 0x01DA, 0x01DC:
                result.append("u")
            default:
                break
            }
        }
        return result
    }

    private static func expandedHighlightQueries(from tokens: [String]) -> [[Character]] {
        var seen: Set<String> = []
        var result: [[Character]] = []

        func appendVariants(for raw: String) {
            guard raw.count >= 2, isPureASCIILetters(raw) else {
                return
            }
            for variant in queryVariants(for: raw) where seen.insert(variant).inserted {
                result.append(Array(variant))
            }
        }

        for token in tokens {
            let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                continue
            }
            if isPureASCIILetters(trimmed) {
                appendVariants(for: trimmed)
            } else if let runs = splitAlphaNumericRuns(trimmed), !runs.digitRuns.isEmpty {
                for letterRun in runs.letterRuns where letterRun.count >= 2 {
                    appendVariants(for: letterRun)
                }
            }
        }
        return result
    }

    private static func appendMatches(
        needle: [Character],
        in haystack: [Character],
        sourceRanges: [Range<String.Index>],
        into matches: inout [Range<String.Index>]
    ) {
        let needleCount = needle.count
        guard needleCount >= 2, haystack.count >= needleCount else {
            return
        }
        var start = 0
        let lastStart = haystack.count - needleCount
        while start <= lastStart {
            var matched = true
            for offset in 0..<needleCount {
                if haystack[start + offset] != needle[offset] {
                    matched = false
                    break
                }
            }
            if matched {
                let lower = sourceRanges[start].lowerBound
                let upper = sourceRanges[start + needleCount - 1].upperBound
                matches.append(lower..<upper)
                start += needleCount
            } else {
                start += 1
            }
        }
    }

    private static func mergeRanges(_ ranges: [Range<String.Index>]) -> [Range<String.Index>] {
        guard ranges.count > 1 else {
            return ranges
        }
        let sorted = ranges.sorted { lhs, rhs in
            if lhs.lowerBound != rhs.lowerBound {
                return lhs.lowerBound < rhs.lowerBound
            }
            return lhs.upperBound < rhs.upperBound
        }
        var merged: [Range<String.Index>] = [sorted[0]]
        for range in sorted.dropFirst() {
            let lastIndex = merged.count - 1
            if range.lowerBound <= merged[lastIndex].upperBound {
                let upper = max(merged[lastIndex].upperBound, range.upperBound)
                merged[lastIndex] = merged[lastIndex].lowerBound..<upper
            } else {
                merged.append(range)
            }
        }
        return merged
    }
}
