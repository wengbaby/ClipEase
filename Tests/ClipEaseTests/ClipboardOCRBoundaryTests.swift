import Foundation
import PDFKit
import Testing
@testable import ClipEase

@Test func ocrInputPolicyEnforcesImageBytePixelAndEdgeLimits() {
    #expect(ClipboardOCRInputPolicy.imageDecision(
        byteCount: 32 * 1_024 * 1_024,
        pixelWidth: 4_096,
        pixelHeight: 4_096
    ) == .accepted)
    #expect(ClipboardOCRInputPolicy.imageDecision(
        byteCount: 32 * 1_024 * 1_024 + 1,
        pixelWidth: 1,
        pixelHeight: 1
    ) == .skipped(.imageByteLimit))
    #expect(ClipboardOCRInputPolicy.imageDecision(
        byteCount: 1,
        pixelWidth: 8_001,
        pixelHeight: 4_000
    ) == .skipped(.imagePixelLimit))
    #expect(ClipboardOCRInputPolicy.downsampleMaxPixelEdge == 4_096)
}

@Test func ocrInputPolicyEnforcesPDFByteAndPageLimits() {
    #expect(ClipboardOCRInputPolicy.pdfDecision(
        byteCount: 50 * 1_024 * 1_024,
        pageCount: 25
    ) == .accepted)
    #expect(ClipboardOCRInputPolicy.pdfDecision(
        byteCount: 50 * 1_024 * 1_024 + 1,
        pageCount: 1
    ) == .skipped(.pdfByteLimit))
    #expect(ClipboardOCRInputPolicy.pdfDecision(
        byteCount: 1,
        pageCount: 26
    ) == .skipped(.pdfPageLimit))
}

@MainActor
@Test func pdfTwentyFivePageBoundaryIsAcceptedWithoutUnboundedOCR() throws {
    let data = try makePayloadTestPDF(pageCount: 25)
    let document = PDFDocument(data: data)

    #expect(document?.pageCount == 25)
    #expect(ClipboardOCRInputPolicy.pdfDecision(
        byteCount: data.count,
        pageCount: document?.pageCount ?? 0
    ) == .accepted)
    #expect(ClipboardOCRInputPolicy.maximumPDFPages == 25)
    #expect(ClipboardOCRInputPolicy.pageTimeoutNanoseconds == 2_000_000_000)
    #expect(ClipboardOCRInputPolicy.itemTimeoutNanoseconds == 10_000_000_000)
}

@Test func ocrLimiterUsesBoundedProductionDefaultsAndDefersWhenQueueIsFull() async {
    #expect(ClipboardOCRConcurrencyLimiter.defaultInteractiveLimit == 1)
    #expect(ClipboardOCRConcurrencyLimiter.defaultIdleLimit == 2)
    #expect(ClipboardOCRConcurrencyLimiter.defaultMaximumWaitingCount == 64)

    let limiter = ClipboardOCRConcurrencyLimiter(
        idleLimit: 0,
        interactiveLimit: 0,
        maximumWaitingCount: 0
    )
    #expect(await limiter.waitForTurn() == .deferred)
}

@MainActor
@Test func ocrCoordinatorPublishesTimeoutOutcomeAndFinishesTask() async {
    let item = ClipboardItem.image(
        fileName: "slow.png",
        width: 1,
        height: 1,
        hash: "slow",
        sourceApp: .clipease
    )
    let coordinator = HistoryOCRCoordinator(
        limiter: ClipboardOCRConcurrencyLimiter(idleLimit: 1, interactiveLimit: 1),
        imageRecognizer: { _ in
            try? await Task.sleep(nanoseconds: 100_000_000)
            return ClipboardOCRMatch(
                text: "late",
                emails: [],
                phoneNumbers: [],
                urls: [],
                textRegions: []
            )
        },
        itemTimeoutNanoseconds: 1_000_000
    )
    var outcome: ClipboardOCRExecutionOutcome?

    coordinator.enqueue(
        item: item,
        sourceURL: URL(fileURLWithPath: "/tmp/slow.png"),
        setProcessing: { _ in },
        applyResult: { _, _, _ in },
        applyOutcome: { value, _ in
            outcome = value
        }
    )

    for _ in 0..<100 where outcome == nil {
        try? await Task.sleep(nanoseconds: 1_000_000)
    }

    #expect(outcome == .failed(.timedOut))
    #expect(!coordinator.hasInFlightTask(for: item.id))
}

@MainActor
@Test func ocrTimeoutReleasesLimiterSlotWhileUncooperativeRecognizerDrainsCleanly() async {
    let stalledRecognizer = ControlledUncooperativeOCRRecognizer()
    let stalledItem = ClipboardItem.image(
        fileName: "never.png",
        width: 1,
        height: 1,
        hash: "never",
        sourceApp: .clipease
    )
    let followingItem = ClipboardItem.image(
        fileName: "following.png",
        width: 1,
        height: 1,
        hash: "following",
        sourceApp: .clipease
    )
    let limiter = ClipboardOCRConcurrencyLimiter(
        idleLimit: 1,
        interactiveLimit: 1
    )
    let coordinator = HistoryOCRCoordinator(
        limiter: limiter,
        imageRecognizer: { url in
            if url.lastPathComponent == "never.png" {
                await stalledRecognizer.waitUntilReleased()
            }
            let result = ClipboardOCRMatch(
                text: url.lastPathComponent,
                emails: [],
                phoneNumbers: [],
                urls: [],
                textRegions: []
            )
            if url.lastPathComponent == "never.png" {
                stalledRecognizer.markFinished()
            }
            return result
        },
        itemTimeoutNanoseconds: 1_000_000
    )
    let followingCoordinator = HistoryOCRCoordinator(
        limiter: limiter,
        imageRecognizer: { url in
            ClipboardOCRMatch(
                text: url.lastPathComponent,
                emails: [],
                phoneNumbers: [],
                urls: [],
                textRegions: []
            )
        },
        itemTimeoutNanoseconds: 1_000_000_000
    )
    var stalledOutcome: ClipboardOCRExecutionOutcome?
    var followingStatus: ClipboardOCRStatus?

    coordinator.enqueue(
        item: stalledItem,
        sourceURL: URL(fileURLWithPath: "/tmp/never.png"),
        setProcessing: { _ in },
        applyResult: { _, _, _ in },
        applyOutcome: { value, _ in
            stalledOutcome = value
        }
    )

    for _ in 0..<100 where stalledOutcome == nil {
        try? await Task.sleep(nanoseconds: 1_000_000)
    }
    #expect(stalledOutcome == .failed(.timedOut))

    followingCoordinator.enqueue(
        item: followingItem,
        sourceURL: URL(fileURLWithPath: "/tmp/following.png"),
        setProcessing: { _ in },
        applyResult: { _, status, _ in
            followingStatus = status
        }
    )

    for _ in 0..<100 where followingStatus == nil {
        try? await Task.sleep(nanoseconds: 1_000_000)
    }

    #expect(followingStatus == .completed)
    #expect(!followingCoordinator.hasInFlightTask(for: followingItem.id))

    stalledRecognizer.release()
    for _ in 0..<100 where !stalledRecognizer.didFinish {
        try? await Task.sleep(nanoseconds: 1_000_000)
    }
    #expect(stalledRecognizer.didFinish)
}

@Test func extractMatchesCleansURLsDeduplicatesEmailsAndFiltersNonPhoneNumbers() {
    let sample = """
    访问 https://example.com/path?a=1）。还有 (https://en.wikipedia.org/wiki/Foo_(bar))!
    无协议 www.example.org/docs，以及换行 https://example.com/api/
    v1/users?active=1
    联系 Admin@Example.com 和 admin@example.com，不要匹配 foo@www.ignored.com
    日期 2026-12-22 与 2026/12/22，时间 14:30:00，短号 12345，长单号 123456789012345678
    电话 +86 138-0013-8000 和 010-12345678
    """

    let match = ClipboardOCRService.extractMatches(from: sample)

    #expect(match.urls.contains("https://example.com/path?a=1"))
    #expect(match.urls.contains("https://en.wikipedia.org/wiki/Foo_(bar)"))
    #expect(match.urls.contains("https://www.example.org/docs"))
    #expect(match.urls.contains("https://example.com/api/v1/users?active=1"))
    #expect(!match.urls.contains(where: { $0.contains("ignored.com") }))

    #expect(match.emails == ["Admin@Example.com", "foo@www.ignored.com"])

    #expect(match.phoneNumbers.contains("+86 138-0013-8000"))
    #expect(match.phoneNumbers.contains("010-12345678"))
    #expect(!match.phoneNumbers.contains("2026-12-22"))
    #expect(!match.phoneNumbers.contains("2026/12/22"))
    #expect(!match.phoneNumbers.contains("14:30:00"))
    #expect(!match.phoneNumbers.contains("12345"))
    #expect(!match.phoneNumbers.contains("123456789012345678"))
}

@Test func previewOCRActionURLBuilderEnforcesStrictSchemeAllowlist() {
    #expect(PreviewOCRActionURLBuilder.safeURL(for: .url("https://example.com/a"))?.absoluteString == "https://example.com/a")
    #expect(PreviewOCRActionURLBuilder.safeURL(for: .url("http://example.com"))?.absoluteString == "http://example.com")
    #expect(PreviewOCRActionURLBuilder.safeURL(for: .url("www.example.com/x"))?.absoluteString == "https://www.example.com/x")
    #expect(PreviewOCRActionURLBuilder.safeURL(for: .url("file:///etc/passwd")) == nil)
    #expect(PreviewOCRActionURLBuilder.safeURL(for: .url("javascript:alert(1)")) == nil)
    #expect(PreviewOCRActionURLBuilder.safeURL(for: .url("data:text/html,<script>alert(1)</script>")) == nil)
    #expect(PreviewOCRActionURLBuilder.safeURL(for: .url("applescript://run")) == nil)

    #expect(PreviewOCRActionURLBuilder.safeURL(for: .email("user@example.com"))?.absoluteString == "mailto:user@example.com")
    #expect(PreviewOCRActionURLBuilder.safeURL(for: .email("not-an-email")) == nil)
    #expect(PreviewOCRActionURLBuilder.safeURL(for: .email("user@localhost")) == nil)

    #expect(PreviewOCRActionURLBuilder.safeURL(for: .phone("+86 138-0013-8000"))?.absoluteString == "tel:+8613800138000")
    #expect(PreviewOCRActionURLBuilder.safeURL(for: .phone("(010) 1234-5678"))?.absoluteString == "tel:01012345678")
    #expect(PreviewOCRActionURLBuilder.safeURL(for: .phone("1234567;foo=bar")) == nil)
    #expect(PreviewOCRActionURLBuilder.safeURL(for: .phone("12345")) == nil)
    #expect(PreviewOCRActionURLBuilder.safeURL(for: .phone("1234567890123456")) == nil)
}

@Test func ocrTimeoutCancelsSlowRecognizerAndCompletesPromptlyWhenValueWins() async {
    let cancellationProbe = OCRCancellationFlag()
    let slowTask = Task<Int, Never> {
        do {
            try await Task.sleep(nanoseconds: 5_000_000_000)
            return 1
        } catch {
            cancellationProbe.markCancelled()
            return 0
        }
    }

    let timeoutResult = await ClipboardOCRTimeout.wait(
        for: slowTask,
        nanoseconds: 15_000_000
    )
    switch timeoutResult {
    case .timedOut:
        break
    case .value, .cancelled:
        Issue.record("Expected .timedOut for slow task")
    }

    for _ in 0..<50 where !cancellationProbe.isCancelled {
        try? await Task.sleep(nanoseconds: 2_000_000)
    }
    #expect(cancellationProbe.isCancelled)

    let fastStart = CFAbsoluteTimeGetCurrent()
    let fastTask = Task<Int, Never> { 42 }
    let fastResult = await ClipboardOCRTimeout.wait(
        for: fastTask,
        nanoseconds: 5_000_000_000
    )
    let elapsed = CFAbsoluteTimeGetCurrent() - fastStart
    switch fastResult {
    case .value(let value):
        #expect(value == 42)
    case .timedOut, .cancelled:
        Issue.record("Expected .value(42) for fast task")
    }
    #expect(elapsed < 1.0)
}

private final class OCRCancellationFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    var isCancelled: Bool {
        lock.withLock { cancelled }
    }

    func markCancelled() {
        lock.withLock { cancelled = true }
    }
}

private final class ControlledUncooperativeOCRRecognizer: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Never>?
    private var wasReleased = false
    private var storedDidFinish = false

    var didFinish: Bool {
        lock.withLock { storedDidFinish }
    }

    func waitUntilReleased() async {
        await withCheckedContinuation { continuation in
            let shouldResume = lock.withLock {
                if wasReleased {
                    return true
                }
                self.continuation = continuation
                return false
            }
            if shouldResume {
                continuation.resume()
            }
        }
    }

    func markFinished() {
        lock.withLock {
            storedDidFinish = true
        }
    }

    func release() {
        let continuation = lock.withLock {
            wasReleased = true
            let continuation = self.continuation
            self.continuation = nil
            return continuation
        }
        continuation?.resume()
    }
}
