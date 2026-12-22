import Foundation
import Testing
@testable import ClipEase

@Test @MainActor func ocrCoordinatorCancelsSelectedAndAllTasks() {
    let coordinator = HistoryOCRCoordinator(
        limiter: ClipboardOCRConcurrencyLimiter(idleLimit: 0, interactiveLimit: 0)
    )
    let first = ClipboardItem.image(
        fileName: "first.png",
        width: 1,
        height: 1,
        hash: "first",
        sourceApp: .clipease
    )
    let second = ClipboardItem.image(
        fileName: "second.png",
        width: 1,
        height: 1,
        hash: "second",
        sourceApp: .clipease
    )

    coordinator.enqueue(
        item: first,
        sourceURL: URL(fileURLWithPath: "/tmp/first.png"),
        setProcessing: { _ in },
        applyResult: { _, _, _ in }
    )
    coordinator.enqueue(
        item: second,
        sourceURL: URL(fileURLWithPath: "/tmp/second.png"),
        setProcessing: { _ in },
        applyResult: { _, _, _ in }
    )

    #expect(coordinator.hasInFlightTask(for: first.id))
    #expect(coordinator.hasInFlightTask(for: second.id))

    coordinator.cancelTasks(for: [first.id])

    #expect(!coordinator.hasInFlightTask(for: first.id))
    #expect(coordinator.hasInFlightTask(for: second.id))

    coordinator.cancelAllTasks()

    #expect(!coordinator.hasInFlightTask(for: second.id))
}

@Test @MainActor func ocrCoordinatorAppliesFailedResultWhenSourceURLIsMissing() async {
    let coordinator = HistoryOCRCoordinator()
    let item = ClipboardItem.image(
        fileName: "missing.png",
        width: 1,
        height: 1,
        hash: "missing",
        sourceApp: .clipease
    )
    var appliedStatus: ClipboardOCRStatus?
    var appliedResult: ClipboardOCRMatch?

    coordinator.enqueue(
        item: item,
        sourceURL: nil,
        setProcessing: { _ in },
        applyResult: { result, status, _ in
            appliedResult = result
            appliedStatus = status
        }
    )

    for _ in 0..<20 where appliedStatus == nil {
        try? await Task.sleep(nanoseconds: 1_000_000)
    }

    #expect(appliedStatus == .failed)
    #expect(appliedResult == ClipboardOCRMatch(text: "", emails: [], phoneNumbers: [], urls: [], textRegions: []))
    #expect(!coordinator.hasInFlightTask(for: item.id))
}

@Test func ocrConcurrencyLimiterReturnsCancelledWhenTaskIsCancelledBeforeWaiting() async {
    let limiter = ClipboardOCRConcurrencyLimiter(idleLimit: 1, interactiveLimit: 1)
    let firstTurn = await limiter.waitForTurn()
    #expect(firstTurn == .acquired)

    let cancelledTask = Task {
        await limiter.waitForTurn()
    }
    cancelledTask.cancel()
    let cancelledTurn = await cancelledTask.value
    #expect(cancelledTurn == .cancelled)

    await limiter.finishTurn()
    let nextTurn = await limiter.waitForTurn()
    #expect(nextTurn == .acquired)
    await limiter.finishTurn()
}

@Test @MainActor func ocrCoordinatorPreservesSkippedOutcomeDistinctFromFailure() async {
    var unsupportedItem = ClipboardItem.text("plain", sourceApp: .clipease)
    unsupportedItem.ocrStatus = .pending
    let coordinator = HistoryOCRCoordinator(
        limiter: ClipboardOCRConcurrencyLimiter(idleLimit: 1, interactiveLimit: 1)
    )
    var capturedOutcome: ClipboardOCRExecutionOutcome?
    var capturedStatus: ClipboardOCRStatus?

    coordinator.enqueue(
        item: unsupportedItem,
        sourceURL: URL(fileURLWithPath: "/tmp/plain.txt"),
        setProcessing: { _ in },
        applyResult: { _, status, _ in capturedStatus = status },
        applyOutcome: { outcome, _ in capturedOutcome = outcome }
    )

    for _ in 0..<20 where capturedOutcome == nil {
        try? await Task.sleep(nanoseconds: 1_000_000)
    }

    #expect(capturedOutcome == .skipped(.unsupportedItem))
    #expect(capturedStatus == .failed)
}

@Test @MainActor func ocrCoordinatorRunsTwoRecognizersConcurrentlyWithinIdleLimit() async {
    let barrier = DualOCRStartBarrier()
    let limiter = ClipboardOCRConcurrencyLimiter(idleLimit: 2, interactiveLimit: 1)
    let coordinator = HistoryOCRCoordinator(
        limiter: limiter,
        imageRecognizer: { _ in
            await barrier.arriveAndWaitForPeer()
            return ClipboardOCRMatch(
                text: "ok",
                emails: [],
                phoneNumbers: [],
                urls: [],
                textRegions: []
            )
        },
        itemTimeoutNanoseconds: 2_000_000_000
    )

    let first = ClipboardItem.image(fileName: "a.png", width: 1, height: 1, hash: "a", sourceApp: .clipease)
    let second = ClipboardItem.image(fileName: "b.png", width: 1, height: 1, hash: "b", sourceApp: .clipease)
    var completedIDs = Set<ClipboardItem.ID>()

    coordinator.enqueue(
        item: first,
        sourceURL: URL(fileURLWithPath: "/tmp/a.png"),
        setProcessing: { _ in },
        applyResult: { _, status, id in
            if status == .completed { completedIDs.insert(id) }
        }
    )
    coordinator.enqueue(
        item: second,
        sourceURL: URL(fileURLWithPath: "/tmp/b.png"),
        setProcessing: { _ in },
        applyResult: { _, status, id in
            if status == .completed { completedIDs.insert(id) }
        }
    )

    for _ in 0..<200 where completedIDs.count < 2 {
        try? await Task.sleep(nanoseconds: 5_000_000)
    }

    #expect(await barrier.didBothArrive)
    #expect(completedIDs == Set([first.id, second.id]))
}

private actor DualOCRStartBarrier {
    private var arrivedCount = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private(set) var didBothArrive = false

    func arriveAndWaitForPeer() async {
        arrivedCount += 1
        if arrivedCount >= 2 {
            didBothArrive = true
            let current = waiters
            waiters.removeAll()
            current.forEach { $0.resume() }
            return
        }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }
}
