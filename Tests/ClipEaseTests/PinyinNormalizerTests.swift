import Foundation
import Testing
@testable import ClipEase

@Test func pinyinNormalizerBuildsFullPinyinAndInitialsForMixedContent() {
    let alipay = PinyinNormalizer.payload(for: "支付宝Alipay123")
    #expect(alipay.fullPinyin == "zhifubao")
    #expect(alipay.initials == "zfb")

    let wechat = PinyinNormalizer.payload(for: "微信支付 v2")
    #expect(wechat.fullPinyin == "weixinzhifu")
    #expect(wechat.initials == "wxzf")

    let multiSegment = PinyinNormalizer.payload(for: "支付宝 密码")
    #expect(multiSegment.fullPinyin == "zhifubao mima")
    #expect(multiSegment.initials == "zfb mm")

    let pureASCII = PinyinNormalizer.payload(for: "Alipay https://example.com 12345")
    #expect(pureASCII == .empty)
}

@Test func pinyinNormalizerAppliesPolyphoneDictionaryWithLongestMatch() {
    #expect(PinyinNormalizer.payload(for: "银行").fullPinyin == "yinhang")
    #expect(PinyinNormalizer.payload(for: "重庆").fullPinyin == "chongqing")
    #expect(PinyinNormalizer.payload(for: "长沙").fullPinyin == "changsha")
    #expect(PinyinNormalizer.payload(for: "厦门").fullPinyin == "xiamen")
    #expect(PinyinNormalizer.payload(for: "快乐").fullPinyin == "kuaile")
    #expect(PinyinNormalizer.payload(for: "音乐").fullPinyin == "yinyue")
    #expect(PinyinNormalizer.payload(for: "会计").fullPinyin == "kuaiji")
    #expect(PinyinNormalizer.payload(for: "效率").fullPinyin == "xiaolu")
    #expect(PinyinNormalizer.payload(for: "成长").fullPinyin == "chengzhang")
    #expect(PinyinNormalizer.payload(for: "出差").fullPinyin == "chuchai")
    #expect(PinyinNormalizer.payload(for: "调整").fullPinyin == "tiaozheng")
    #expect(PinyinNormalizer.payload(for: "调查").fullPinyin == "diaocha")
}

@Test func pinyinNormalizerNormalizesUmlautAndVVariantsWithoutHurtingEnglish() {
    let travel = PinyinNormalizer.payload(for: "旅行")
    #expect(travel.fullPinyin == "luxing")
    #expect(travel.initials == "lx")

    #expect(PinyinNormalizer.queryVariants(for: "lvxing") == ["lvxing", "luxing"])
    #expect(PinyinNormalizer.queryVariants(for: "luxing") == ["luxing"])
    // 含数字词（如 v2）不做 v->u 替换
    #expect(PinyinNormalizer.queryVariants(for: "v2") == ["v2"])
    #expect(PinyinNormalizer.splitAlphaNumericRuns("v2")?.letterRuns == ["v"])
    #expect(PinyinNormalizer.splitAlphaNumericRuns("zhifubao123")?.letterRuns == ["zhifubao"])
    #expect(PinyinNormalizer.splitAlphaNumericRuns("zhifubao123")?.digitRuns == ["123"])
    #expect(PinyinNormalizer.splitAlphaNumericRuns("https://example.com") == nil)
}

@Test func pinyinNormalizerTruncatesAtMaxHanCharacterCount() {
    let longText = String(repeating: "中", count: PinyinNormalizer.maxHanCharacterCount + 250)
    let payload = PinyinNormalizer.payload(for: longText)
    #expect(payload.initials.count == PinyinNormalizer.maxHanCharacterCount)
}

@Test func pinyinNormalizerExcludesKanaPunctuationAndNonHanSymbols() {
    let payload = PinyinNormalizer.payload(for: "カ・タ゠ナ支付宝！")
    #expect(payload.fullPinyin == "zhifubao")
    #expect(payload.initials == "zfb")
}

@Test func pinyinNormalizerMapsHighlightRangesBackToOriginalCharacters() {
    let text = "打开支付宝支付账单"
    let fullMatches = PinyinNormalizer.highlightRanges(in: text, query: "zhifubao")
    #expect(fullMatches.map { String(text[$0]) } == ["支付宝"])

    let initialsMatches = PinyinNormalizer.highlightRanges(in: text, query: "zfb")
    #expect(initialsMatches.map { String(text[$0]) } == ["支付宝"])

    let middleMatches = PinyinNormalizer.highlightRanges(in: text, query: "fubao")
    #expect(middleMatches.map { String(text[$0]) } == ["付宝"])

    let travelText = "周末去旅行"
    let vMatches = PinyinNormalizer.highlightRanges(in: travelText, query: "lvxing")
    #expect(vMatches.map { String(travelText[$0]) } == ["旅行"])

    // 单字符不触发拼音高亮
    #expect(PinyinNormalizer.highlightRanges(in: text, query: "z").isEmpty)

    // 超出 maxScanLength 的汉字不参与高亮扫描
    let farText = String(repeating: "a", count: 510) + "支付宝"
    #expect(PinyinNormalizer.highlightRanges(in: farText, query: "zfb", maxScanLength: 500).isEmpty)
}
