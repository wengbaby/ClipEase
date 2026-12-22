import AppKit
import Foundation
import Testing
@testable import ClipEase

@MainActor
@Test func richTextEditorEscRoutesThroughRequestCloseWhenSaving() async {
    let continuationBox = ContinuationBox()
    let controller = RichTextEditorController(
        mode: .create,
        onCreate: { _, text, _ in
            await withCheckedContinuation { continuation in
                continuationBox.store(continuation)
            }
            return ClipboardItem.text(text, sourceApp: .clipease)
        }
    )

    controller.setDraftForTesting("保存中的内容")
    let saveTask = Task { @MainActor in
        await controller.saveForTesting()
    }
    while !continuationBox.isWaiting {
        await Task.yield()
    }

    #expect(controller.isSavingForTesting)
    #expect(controller.cancelOperationForTesting())
    #expect(!controller.didCloseAfterSaveForTesting)
    #expect(controller.errorMessageForTesting == L("正在保存，请稍候"))

    continuationBox.resume()
    await saveTask.value
    #expect(controller.closeCountForTesting == 1)
    #expect(controller.didCloseAfterSaveForTesting)
    #expect(controller.lastSavedItemForTesting?.text == "保存中的内容")
}

@MainActor
@Test func richTextEditorPlainTextSaveBlocksWhenRichTextCannotBeLoaded() async {
    var saveEditCalled = false
    let item = ClipboardItem.richText(
        plainText: "原始富文本",
        fileName: "missing-rich-text.rtf",
        sourceApp: .clipease
    )
    let controller = RichTextEditorController(
        mode: .edit(item),
        onSaveEdit: { _, _ in
            saveEditCalled = true
            return item
        },
        richTextDataProvider: { _ in nil }
    )

    controller.setDraftForTesting("尝试覆盖")
    await controller.savePlainTextForTesting()

    #expect(!saveEditCalled)
    #expect(controller.closeCountForTesting == 0)
    #expect(controller.errorMessageForTesting == L("无法读取原富文本，不能保存"))
}

@MainActor
@Test func richTextEditorPlainTextSaveValidatesLinkAndColor() async {
    let linkItem = ClipboardItem.link(
        URL(string: "https://example.com")!,
        originalText: "https://example.com",
        sourceApp: .clipease
    )
    var linkSaved = false
    let linkController = RichTextEditorController(
        mode: .edit(linkItem),
        onSaveEdit: { _, _ in
            linkSaved = true
            return linkItem
        }
    )
    linkController.setDraftForTesting("not-a-valid-url")
    await linkController.savePlainTextForTesting()
    #expect(!linkSaved)
    #expect(linkController.closeCountForTesting == 0)
    #expect(linkController.errorMessageForTesting == L("请输入 http:// 或 https:// 链接"))

    let colorItem = ClipboardItem.color("#112233", sourceApp: .clipease)
    var colorSaved = false
    let colorController = RichTextEditorController(
        mode: .edit(colorItem),
        onSaveEdit: { _, _ in
            colorSaved = true
            return colorItem
        }
    )
    colorController.setDraftForTesting("not-a-hex")
    await colorController.savePlainTextForTesting()
    #expect(!colorSaved)
    #expect(colorController.closeCountForTesting == 0)
    #expect(colorController.errorMessageForTesting == L("请输入有效 HEX 颜色"))

    var savedColorText: String?
    let validColorController = RichTextEditorController(
        mode: .edit(colorItem),
        onSaveEdit: { _, normalizedText in
            savedColorText = normalizedText
            return ClipboardItem.color(normalizedText, sourceApp: .clipease)
        }
    )
    validColorController.setDraftForTesting("#aabbcc")
    await validColorController.savePlainTextForTesting()
    #expect(savedColorText == "#AABBCC")
    #expect(validColorController.closeCountForTesting == 1)
    #expect(validColorController.lastSavedItemForTesting?.text == "#AABBCC")
}

@MainActor
@Test func richTextEditorEscClosesCleanDocument() {
    let controller = RichTextEditorController(mode: .create)

    #expect(controller.cancelOperationForTesting())
    #expect(controller.didCloseAfterSaveForTesting)
    #expect(controller.closeCountForTesting == 0)
}

@MainActor
@Test func richTextEditorEscClosesCorruptedRichTextWithoutSavePrompt() {
    let item = ClipboardItem.richText(
        plainText: "损坏富文本回退内容",
        fileName: "broken.rtf",
        sourceApp: .clipease
    )
    let controller = RichTextEditorController(
        mode: .edit(item),
        richTextDataProvider: { _ in nil }
    )

    #expect(controller.cancelOperationForTesting())
    #expect(controller.didCloseAfterSaveForTesting)
    #expect(controller.closeCountForTesting == 0)
}

@MainActor
@Test func richTextEditorCreatePlainTextUsesPlainTextCallbackWithoutRTFSerialization() async {
    var serializerCalled = false
    var createdPlainText: String?
    let controller = RichTextEditorController(
        mode: .create,
        onCreatePlainText: { text, _ in
            createdPlainText = text
            return ClipboardItem.text(text, sourceApp: .clipease)
        },
        richTextSerializer: { _ in
            serializerCalled = true
            return Data()
        }
    )

    controller.setDraftForTesting("纯文本新建内容")
    await controller.savePlainTextForTesting()

    #expect(!serializerCalled)
    #expect(createdPlainText == "纯文本新建内容")
    #expect(controller.lastSavedItemForTesting?.richTextFileName == nil)
    #expect(controller.closeCountForTesting == 1)
}

@MainActor
private final class ContinuationBox {
    private var continuation: CheckedContinuation<Void, Never>?

    var isWaiting: Bool {
        continuation != nil
    }

    func store(_ continuation: CheckedContinuation<Void, Never>) {
        self.continuation = continuation
    }

    func resume() {
        continuation?.resume()
        continuation = nil
    }
}
