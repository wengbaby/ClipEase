import AppKit
import Foundation
import Testing
@testable import ClipEase

@MainActor
@Test func storeConsumesRegisteredClipboardTextOnce() {
    let store = ClipboardHistoryStore(
        persistence: ClipboardHistoryPersistence(repository: EmptyClipboardHistoryRepository())
    )

    store.registerSelfWrite(changeCount: 101, payload: .text("self copy"))

    #expect(store.consumeSelfWrite(changeCount: 101, payload: .text("self copy")))
    #expect(!store.consumeSelfWrite(changeCount: 101, payload: .text("self copy")))
}

@Test func clipboardSelfWriteGuardConsumesMatchingValuesOnce() {
    let guardStore = ClipboardSelfWriteGuard()
    let fileURL = URL(fileURLWithPath: "/tmp/clipease-guard.txt")

    guardStore.register(changeCount: 1, payload: .text("text"))
    guardStore.register(changeCount: 2, payload: .imageHash("image-hash"))
    guardStore.register(changeCount: 3, payload: .files([fileURL]))

    #expect(guardStore.consume(changeCount: 1, payload: .text("text")))
    #expect(!guardStore.consume(changeCount: 1, payload: .text("text")))
    #expect(guardStore.consume(changeCount: 2, payload: .imageHash("image-hash")))
    #expect(!guardStore.consume(changeCount: 2, payload: .imageHash("image-hash")))
    #expect(guardStore.consume(changeCount: 3, payload: .files([fileURL])))
    #expect(!guardStore.consume(changeCount: 3, payload: .files([fileURL])))
}

@Test func clipboardSelfWriteGuardConsumesPendingImageByExactChangeCountWhenPreviewIsSkipped() async {
    let release = DispatchSemaphore(value: 0)
    let guardStore = ClipboardSelfWriteGuard(imageFingerprint: { _ in
        release.wait()
        return nil
    })
    guardStore.registerPendingImage(
        changeCount: 42,
        payload: ClipboardEncodedImagePayload(
            data: Data([0x01]),
            declaredTypeIdentifier: "public.png"
        )
    )

    let matched = await guardStore.consumeImage(
        changeCount: 42,
        fingerprint: nil
    )
    release.signal()
    let duplicate = await guardStore.consumeImage(
        changeCount: 42,
        fingerprint: nil
    )

    #expect(matched)
    #expect(!duplicate)
}

@MainActor
@Test func pasteboardWriterKeepsRichTextPlainTextAndRegistersSelfWrite() {
    let pasteboard = NSPasteboard(name: NSPasteboard.Name("ClipEaseTests-\(UUID().uuidString)"))
    let richTextData = Data("{\\rtf1 rich}".utf8)
    var registeredPayload: ClipboardSelfWritePayload?

    let didWrite = PasteboardWriter.writeText(
        "rich",
        to: pasteboard,
        richTextData: richTextData,
        registerSelfWrite: { _, payload in registeredPayload = payload }
    )

    #expect(didWrite)
    #expect(registeredPayload == .richText("rich"))
    #expect(pasteboard.string(forType: .string) == "rich")
    #expect(pasteboard.data(forType: .rtf) == richTextData)
}

@MainActor
@Test func clipboardWriteCoordinatorWritesTextAndRegistersSelfWrite() {
    let pasteboard = NSPasteboard(name: NSPasteboard.Name("ClipEaseTests-\(UUID().uuidString)"))
    var registeredPayload: ClipboardSelfWritePayload?
    let coordinator = ClipboardWriteCoordinator(
        pasteboard: pasteboard,
        registerSelfWrite: { _, payload in registeredPayload = payload }
    )

    let didWrite = coordinator.writeText("  self copy  ")

    #expect(didWrite)
    #expect(registeredPayload == .text("  self copy  "))
    #expect(pasteboard.string(forType: .string) == "  self copy  ")
}

@MainActor
@Test func clipboardWriteCoordinatorWritesFilesAndRegistersSelfWrite() {
    let pasteboard = NSPasteboard(name: NSPasteboard.Name("ClipEaseTests-\(UUID().uuidString)"))
    let url = URL(fileURLWithPath: "/tmp/clipease-test-\(UUID().uuidString).txt")
    var registeredPayload: ClipboardSelfWritePayload?
    let coordinator = ClipboardWriteCoordinator(
        pasteboard: pasteboard,
        registerSelfWrite: { _, payload in registeredPayload = payload }
    )

    let didWrite = coordinator.writeFileURLs([url])

    #expect(didWrite)
    #expect(registeredPayload == .files([url]))
}

@Test func htmlPlainTextExtractorStripsScriptsTagsAndDecodesEntitiesWithoutWebKit() {
    let html = Data(
        """
        <html>
          <head><style>.hidden{display:none}</style></head>
          <body>
            <!-- secret comment -->
            <script>alert('xss')</script>
            <img src="http://127.0.0.1:9999/probe.png" alt="probe">
            <p>Hello &amp; <b>world</b> &lt;1&gt;</p>
            <div>Line&#39;s &quot;two&quot;&nbsp;&#x4E2D;&#25991;</div>
          </body>
        </html>
        """.utf8
    )

    let extracted = ClipboardPayloadImporter.extractPlainText(fromHTMLData: html)
    #expect(extracted == "Hello & world <1>\nLine's \"two\" 中文")

    // 验证 UTF-16 与 GB18030 编码回退
    let utf16Data = "<p>UTF16 中文测试</p>".data(using: .utf16)!
    #expect(ClipboardPayloadImporter.extractPlainText(fromHTMLData: utf16Data) == "UTF16 中文测试")

    let gb18030Encoding = String.Encoding(
        rawValue: CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
        )
    )
    if let gbData = "<div>GB18030 中文网页</div>".data(using: gb18030Encoding) {
        #expect(ClipboardPayloadImporter.extractPlainText(fromHTMLData: gbData) == "GB18030 中文网页")
    }
}

@MainActor
@Test func clipboardMonitorPreservesPendingImageSelfWriteTokenDuringPollNow() async {
    let store = ClipboardHistoryStore(
        persistence: ClipboardHistoryPersistence(repository: EmptyClipboardHistoryRepository())
    )
    let changeCount = 202
    let pngData = Data([
        0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
        0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
        0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
        0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
        0x89, 0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41,
        0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
        0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00,
        0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE,
        0x42, 0x60, 0x82
    ])
    store.registerPendingImageSelfWrite(
        changeCount: changeCount,
        payload: ClipboardEncodedImagePayload(
            data: pngData,
            declaredTypeIdentifier: "public.png"
        )
    )

    let pngType = NSPasteboard.PasteboardType("public.png")
    final class ChangeCountBox: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Int
        init(_ value: Int) { self.value = value }
        func get() -> Int { lock.withLock { value } }
        func set(_ newValue: Int) { lock.withLock { value = newValue } }
    }
    let currentCount = ChangeCountBox(201)
    let monitor = ClipboardMonitor(
        store: store,
        pasteboard: NSPasteboard(name: NSPasteboard.Name("ClipEaseTests-\(UUID().uuidString)")),
        sourceAppProvider: {
            SourceAppInfo(
                name: "Test",
                bundleID: "com.example.test",
                iconName: "app",
                iconFileName: nil,
                headerColorHex: "#000000"
            )
        },
        isPaused: { false },
        isIgnored: { _ in false },
        pasteboardChangeCountProvider: { currentCount.get() },
        pasteboardSnapshotProvider: {
            ClipboardMonitorPasteboardReadSnapshot(
                changeCount: changeCount,
                types: [pngType],
                strings: [:],
                data: [pngType: pngData],
                fileURLs: []
            )
        },
        payloadImporter: { _ in
            .image(
                ClipboardImportedImage(
                    storedImage: StoredClipboardImage(
                        fileName: "ignored.png",
                        width: 1,
                        height: 1,
                        hash: "ignored"
                    ),
                    fingerprint: nil
                )
            )
        },
        observesSystemLifecycle: false
    )
    monitor.start()
    defer { monitor.stop() }

    currentCount.set(changeCount)
    let task = monitor.pollNow()
    await task?.value
    await monitor.stopAndDrainPayloads()

    #expect(store.items.isEmpty)
}

struct EmptyClipboardHistoryRepository: ClipboardHistoryRepository {
    func loadSnapshot() throws -> ClipboardHistorySnapshot {
        ClipboardHistorySnapshot(items: [], groups: [])
    }

    func saveSnapshot(_ snapshot: ClipboardHistorySnapshot) throws {}
}
