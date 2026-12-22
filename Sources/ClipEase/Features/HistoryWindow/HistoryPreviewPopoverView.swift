import AppKit
@preconcurrency import PDFKit
import SwiftUI
@preconcurrency import VisionKit

typealias PreviewHeaderDragCompletion = (_ initialMouseDownEvent: NSEvent, _ dragEvent: NSEvent) -> Void

enum PreviewOCRChromeMetrics {
    static let headerHeight: CGFloat = 41
    static let footerHeight: CGFloat = 41
    static let dividerHeight: CGFloat = 2
    static let ocrBarSingleRowHeight: CGFloat = 48
    static let ocrBarStatusOnlyHeight: CGFloat = 34

    static func hasDisplayableContent(
        item: ClipboardItem,
        ocrResult: ClipboardOCRMatch?,
        ocrStatus: ClipboardOCRStatus,
        ocrOutcome: ClipboardOCRExecutionOutcome?
    ) -> Bool {
        guard item.type == .image || item.type == .file else {
            return false
        }
        if let ocrResult,
           !ocrResult.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !ocrResult.emails.isEmpty
            || !ocrResult.phoneNumbers.isEmpty
            || !ocrResult.urls.isEmpty {
            return true
        }
        switch ocrStatus {
        case .pending, .processing, .failed:
            return true
        case .none, .completed:
            if case .skipped = ocrOutcome { return true }
            if case .failed = ocrOutcome { return true }
            return false
        }
    }

    static func ocrBarHeight(
        item: ClipboardItem,
        ocrResult: ClipboardOCRMatch?,
        ocrStatus: ClipboardOCRStatus,
        ocrOutcome: ClipboardOCRExecutionOutcome?
    ) -> CGFloat {
        guard hasDisplayableContent(
            item: item,
            ocrResult: ocrResult,
            ocrStatus: ocrStatus,
            ocrOutcome: ocrOutcome
        ) else {
            return 0
        }
        let hasEntities = ocrResult.map {
            !$0.emails.isEmpty || !$0.phoneNumbers.isEmpty || !$0.urls.isEmpty
        } ?? false
        let hasText = ocrResult.map {
            !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        } ?? false
        if hasEntities || hasText {
            return ocrBarSingleRowHeight
        }
        return ocrBarStatusOnlyHeight
    }

    static func totalChromeHeight(
        item: ClipboardItem,
        ocrResult: ClipboardOCRMatch?,
        ocrStatus: ClipboardOCRStatus,
        ocrOutcome: ClipboardOCRExecutionOutcome?
    ) -> CGFloat {
        headerHeight + footerHeight + dividerHeight + ocrBarHeight(
            item: item,
            ocrResult: ocrResult,
            ocrStatus: ocrStatus,
            ocrOutcome: ocrOutcome
        )
    }
}

struct HistoryPreviewPopoverView: View {
    @ObservedObject private var languageSettings = AppLanguageSettings.shared
    let item: ClipboardItem
    let ocrResult: ClipboardOCRMatch?
    let arrowX: CGFloat
    let size: CGSize
    let showsArrow: Bool
    let isContentReady: Bool
    let onClose: () -> Void
    let onCopy: () -> Void
    let onOpen: () -> Void
    let onReveal: () -> Void
    let onCopyURL: () -> Void
    let onCopyMarkdown: () -> Void
    let onCopyPath: () -> Void
    let onCopyRGB: () -> Void
    let onDetachDrag: () -> PreviewHeaderDragCompletion?
    let clipboardWriter: ClipboardWriteCoordinator
    var ocrStatus: ClipboardOCRStatus = .none
    var ocrOutcome: ClipboardOCRExecutionOutcome? = nil
    var onRetryOCR: (() -> Void)? = nil
    @ObservedObject private var appearanceSettings = AppearanceSettings.shared
    @Environment(\.displayScale) private var displayScale
    @State private var selectedFileReferenceID: ClipboardFileReference.ID?
    @State private var isOCRHighlightEnabled = false
    @State private var isLinkPreviewLoading = false
    @State private var linkPreviewError: String?
    @State private var ocrFeedbackMessage: String?
    @State private var ocrFeedbackTask: Task<Void, Never>?

    var body: some View {
        let _ = languageSettings.preference
        VStack(alignment: .leading, spacing: 0) {
            popoverBody

            if showsArrow {
                HStack(spacing: 0) {
                    Color.clear
                        .frame(width: max(0, min(size.width - 26, arrowX - 13)))
                    previewSurface
                        .clipShape(Triangle())
                        .frame(width: 26, height: 14)
                        .offset(y: -1)
                    Spacer(minLength: 0)
                }
                .frame(width: size.width, height: 14, alignment: .leading)
            }
        }
        .frame(width: size.width, height: size.height + (showsArrow ? 14 : 0), alignment: .topLeading)
        .preferredColorScheme(appearanceSettings.preferredColorScheme)
    }

    private var popoverBody: some View {
        VStack(alignment: .leading, spacing: 0) {
            header

            Divider()

            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
                .id(previewContentTransitionID)
                .transition(.opacity.combined(with: .scale(scale: 0.992)))
                .animation(.easeOut(duration: 0.14), value: previewContentTransitionID)

            Divider()

            ocrSection
            footer
        }
        .frame(width: size.width, height: size.height)
        .background { previewSurface }
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .transition(.opacity.combined(with: .scale(scale: 0.985)))
    }

    @ViewBuilder
    private var previewSurface: some View {
#if compiler(>=6.2)
        if #available(macOS 26.0, *),
           appearanceSettings.usesLiquidGlass,
           !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
            ZStack {
                Color.clear
                    .glassEffect(.regular, in: .rect(cornerRadius: 8))
                if appearanceSettings.materialTheme != .liquidGlass {
                    appearanceSettings.materialTheme.gradient
                        .opacity(appearanceSettings.windowEffectOpacity * 0.35)
                }
            }
        } else {
            compatibilityPreviewSurface
        }
#else
        compatibilityPreviewSurface
#endif
    }

    private var compatibilityPreviewSurface: some View {
        ZStack {
            Color(nsColor: .windowBackgroundColor)
            appearanceSettings.materialTheme.gradient
                .opacity(appearanceSettings.windowEffectOpacity * 0.62)
        }
    }

    private var ocrEntities: [PreviewOCREntity] {
        guard let ocrResult else {
            return []
        }
        var result: [PreviewOCREntity] = []
        var seenEmails = Set<String>()
        for email in ocrResult.emails {
            let trimmed = email.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, seenEmails.insert(trimmed.lowercased()).inserted else {
                continue
            }
            result.append(.email(trimmed))
        }
        var seenPhones = Set<String>()
        for phone in ocrResult.phoneNumbers {
            let trimmed = phone.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, seenPhones.insert(trimmed).inserted else {
                continue
            }
            result.append(.phone(trimmed))
        }
        var seenURLs = Set<String>()
        for url in ocrResult.urls {
            let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, seenURLs.insert(trimmed).inserted else {
                continue
            }
            result.append(.url(trimmed))
        }
        return result
    }

    private var trimmedOCRText: String {
        ocrResult?.text.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    private var hasPDFReference: Bool {
        item.fileReferences.contains(where: \.isOCRCandidate)
    }

    private var ocrSection: some View {
        let shouldShow = PreviewOCRChromeMetrics.hasDisplayableContent(
            item: item,
            ocrResult: ocrResult,
            ocrStatus: ocrStatus,
            ocrOutcome: ocrOutcome
        )
        let entities = ocrEntities
        let hasText = !trimmedOCRText.isEmpty
        return Group {
            if shouldShow {
                HStack(spacing: 8) {
                    if !entities.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(entities, id: \.self) { entity in
                                    ocrEntityChip(entity)
                                }
                            }
                            .padding(.vertical, 1)
                        }
                    } else if let statusView = ocrStatusSummaryText {
                        statusView
                        Spacer(minLength: 0)
                    } else if let feedback = ocrFeedbackMessage {
                        Text(feedback)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    } else {
                        Spacer(minLength: 0)
                    }

                    if !entities.isEmpty, let statusView = ocrStatusSummaryText {
                        statusView
                    } else if !entities.isEmpty, let feedback = ocrFeedbackMessage {
                        Text(feedback)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    if hasRetryableOCRFailure, let onRetryOCR {
                        Button(L("重试")) {
                            onRetryOCR()
                        }
                        .font(.system(size: 11, weight: .semibold))
                        .buttonStyle(PreviewBadgeButtonStyle())
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(
                            Capsule()
                                .fill(Color.primary.opacity(0.08))
                        )
                        .overlay(
                            Capsule()
                                .strokeBorder(Color.primary.opacity(0.14), lineWidth: 1)
                        )
                        .foregroundStyle(.primary)
                    }

                    if hasText {
                        Button {
                            Self.copyOCRBadge(trimmedOCRText, using: clipboardWriter)
                            ClipEaseSoundPlayer.shared.playCopyFeedback()
                            showOCRFeedback(L("已复制识别文字"))
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "doc.on.doc")
                                    .font(.system(size: 11, weight: .semibold))
                                Text(L("复制识别文字"))
                                    .font(.system(size: 11, weight: .semibold))
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(
                                Capsule()
                                    .fill(Color.primary.opacity(0.08))
                            )
                            .overlay(
                                Capsule()
                                    .strokeBorder(Color.primary.opacity(0.14), lineWidth: 1)
                            )
                            .foregroundStyle(.primary)
                        }
                        .buttonStyle(PreviewBadgeButtonStyle())
                        .fixedSize()
                    }
                }
                .padding(.horizontal, 14)
                .frame(
                    height: PreviewOCRChromeMetrics.ocrBarHeight(
                        item: item,
                        ocrResult: ocrResult,
                        ocrStatus: ocrStatus,
                        ocrOutcome: ocrOutcome
                    )
                )
            }
        }
    }

    private func ocrEntityChip(_ entity: PreviewOCREntity) -> some View {
        let safeURL = PreviewOCRActionURLBuilder.safeURL(for: entity)
        return Button {
            openOrCopyEntity(entity, safeURL: safeURL)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: entity.symbolName)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                Text(entity.displayText)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(
                Capsule()
                    .fill(Color.primary.opacity(0.08))
            )
            .overlay(
                Capsule()
                    .strokeBorder(Color.primary.opacity(0.14), lineWidth: 1)
            )
        }
        .buttonStyle(PreviewBadgeButtonStyle())
        .help(safeURL != nil ? L("点击打开，右键复制或分享") : L("点击复制"))
        .contextMenu {
            if let safeURL {
                Button(L("打开")) {
                    if !NSWorkspace.shared.open(safeURL) {
                        Self.copyOCRBadge(entity.displayText, using: clipboardWriter)
                        ClipEaseSoundPlayer.shared.playCopyFeedback()
                        showOCRFeedback(L("已复制（无法直接打开）"))
                    }
                }
            }
            Button(L("复制")) {
                Self.copyOCRBadge(entity.displayText, using: clipboardWriter)
                ClipEaseSoundPlayer.shared.playCopyFeedback()
                showOCRFeedback(L("已复制"))
            }
            Button(L("分享")) {
                let shareItem: Any = safeURL ?? entity.displayText
                PreviewSharingPickerPresenter.present(item: shareItem)
            }
        }
    }

    private var ocrStatusSummaryText: AnyView? {
        if case .skipped(let reason) = ocrOutcome {
            return AnyView(
                Text(Self.skipReasonMessage(reason))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            )
        }
        switch ocrStatus {
        case .pending, .processing:
            return AnyView(
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.mini)
                    Text(L("正在识别文字…"))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            )
        case .failed:
            return AnyView(
                Text(Self.failureReasonMessage(for: ocrOutcome))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            )
        case .none, .completed:
            if case .failed = ocrOutcome {
                return AnyView(
                    Text(Self.failureReasonMessage(for: ocrOutcome))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                )
            }
            return nil
        }
    }

    private var hasRetryableOCRFailure: Bool {
        if case .skipped = ocrOutcome {
            return false
        }
        if ocrStatus == .failed {
            return true
        }
        if case .failed = ocrOutcome {
            return true
        }
        return false
    }

    private func openOrCopyEntity(_ entity: PreviewOCREntity, safeURL: URL?) {
        if let safeURL, NSWorkspace.shared.open(safeURL) {
            return
        }
        Self.copyOCRBadge(entity.displayText, using: clipboardWriter)
        ClipEaseSoundPlayer.shared.playCopyFeedback()
        showOCRFeedback(L("已复制（无法直接打开）"))
    }

    private func showOCRFeedback(_ message: String) {
        ocrFeedbackTask?.cancel()
        ocrFeedbackMessage = message
        ocrFeedbackTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            guard !Task.isCancelled else {
                return
            }
            ocrFeedbackMessage = nil
        }
    }

    private static func skipReasonMessage(_ reason: ClipboardOCRSkipReason) -> String {
        switch reason {
        case .pdfPageLimit:
            return L("PDF 超过 25 页，已跳过识别")
        case .pdfByteLimit:
            return L("PDF 超过 50MB，已跳过识别")
        case .imageByteLimit:
            return L("图片超过 32MB，已跳过识别")
        case .imagePixelLimit:
            return L("图片分辨率超限，已跳过识别")
        case .unsupportedItem:
            return L("此项目不支持文字识别")
        }
    }

    private static func failureReasonMessage(for outcome: ClipboardOCRExecutionOutcome?) -> String {
        guard case .failed(let reason) = outcome else {
            return L("识别失败")
        }
        switch reason {
        case .sourceUnavailable:
            return L("原文件不可用")
        case .timedOut, .pageTimedOut:
            return L("识别超时")
        case .recognitionFailed:
            return L("识别失败")
        }
    }

    @discardableResult
    static func copyOCRBadge(
        _ badge: String,
        using clipboardWriter: ClipboardWriteCoordinator
    ) -> Bool {
        clipboardWriter.writeText(badge)
    }

    private var header: some View {
        HStack(spacing: 10) {
            Button(action: onClose) {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(PreviewIconButtonStyle())

            ZStack(alignment: .leading) {
                PreviewHeaderDragRegion(onDragStarted: onDetachDrag)
                    .frame(maxWidth: .infinity, minHeight: 22, maxHeight: 22)

                HStack(spacing: 10) {
                    Text(item.kind)
                        .font(.system(size: 15, weight: .semibold))

                    Text(L("来自 \(item.sourceAppName)"))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)

                    Spacer()
                }
                .allowsHitTesting(false)
            }
            .frame(maxWidth: .infinity, minHeight: 22, maxHeight: 22)

            Button(action: onCopy) {
                Image(systemName: "doc.on.doc")
                    .font(.system(size: 15, weight: .medium))
            }
            .buttonStyle(PreviewIconButtonStyle())
            .help(L("复制"))

            if item.type != .text {
                actionMenu
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var actionMenu: some View {
        Menu {
            switch item.type {
            case .link:
                Button(L("打开链接"), action: onOpen)
                Button(L("复制链接地址"), action: onCopyURL)
                Button(L("复制为 Markdown 链接"), action: onCopyMarkdown)
            case .image:
                Button(L("打开图片"), action: onOpen)
                Button(L("复制图片")) {
                    onCopy()
                }
                Button(L("在 Finder 中显示"), action: onReveal)
                Button(L("复制图片路径"), action: onCopyPath)
            case .color:
                Button(L("复制 HEX"), action: onCopy)
                Button(L("复制 RGB"), action: onCopyRGB)
            case .file:
                Button(L("打开文件"), action: onOpen)
                Button(L("复制文件")) {
                    onCopy()
                }
                Button(L("在 Finder 中显示"), action: onReveal)
                Button(L("复制路径"), action: onCopyPath)
            case .text:
                EmptyView()
            }
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(.system(size: 15, weight: .medium))
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help(L("更多操作"))
    }

    @ViewBuilder
    private var content: some View {
        switch item.type {
        case .text:
            if isContentReady {
                LazyPreviewTextView(
                    text: item.text,
                    isReady: isContentReady,
                    richTextFileName: item.richTextFileName
                )
                    .background(Color.white)
            } else {
                previewPlaceholder
            }
        case .file:
            filePreviewContent
                .overlay(alignment: .bottomTrailing) {
                    ocrToggleButton
                        .padding(12)
                }
        case .color:
            colorContent
        case .link:
            ZStack(alignment: .bottomTrailing) {
                if isContentReady {
                    LinkPreviewWebView(
                        url: item.url,
                        onLoadingStateChange: { isLinkPreviewLoading = $0 },
                        onLoadFailure: { linkPreviewError = $0 }
                    )
                        .background(Color.white)

                    linkPreviewOverlay
                } else {
                    previewPlaceholder
                }

                Button(action: onOpen) {
                    Image(systemName: "arrow.up.right.square")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 30, height: 30)
                        .background(Color.black.opacity(0.62))
                        .clipShape(Circle())
                }
                .buttonStyle(PreviewIconButtonStyle())
                .padding(12)
            }
        case .image:
            imageContent
                .overlay(alignment: .bottomTrailing) {
                    ocrToggleButton
                        .padding(12)
                }
        }
    }

    private var imageContent: some View {
        ZStack {
            HistoryPreviewImageLoadView(
                request: historyImageLoadRequest,
                isActive: isContentReady,
                isHighlighted: isOCRHighlightEnabled,
                placeholderStyle: .history
            )
            .frame(width: imageContentSize.width, height: imageContentSize.height)
            .transition(.opacity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .background(Color.white)
    }

    private var imageContentSize: CGSize {
        CGSize(
            width: size.width,
            height: max(1, size.height - previewChromeHeight)
        )
    }

    private var previewChromeHeight: CGFloat {
        PreviewOCRChromeMetrics.totalChromeHeight(
            item: item,
            ocrResult: ocrResult,
            ocrStatus: ocrStatus,
            ocrOutcome: ocrOutcome
        )
    }

    private var historyImageLoadRequest: HistoryPreviewImageLoadRequest? {
        guard let fileName = item.imageFileName else {
            return nil
        }
        let preferredPointSize: NSSize?
        if let width = item.imageWidth,
           let height = item.imageHeight,
           width > 0,
           height > 0 {
            preferredPointSize = NSSize(width: width, height: height)
        } else {
            preferredPointSize = nil
        }
        return HistoryPreviewImageLoadRequestBuilder.historyImage(
            fileName: fileName,
            contentPointSize: imageContentSize,
            displayScale: displayScale,
            preferredPointSize: preferredPointSize,
            isActive: isContentReady
        )
    }

    private var ocrToggleButton: some View {
        Group {
            if item.type == .image || hasPDFReference || !trimmedOCRText.isEmpty {
                Button {
                    isOCRHighlightEnabled.toggle()
                } label: {
                    Image(systemName: isOCRHighlightEnabled ? "sparkles.rectangle.stack.fill" : "sparkles.rectangle.stack")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 30, height: 30)
                        .background(Color.black.opacity(0.62))
                        .clipShape(Circle())
                }
                .buttonStyle(PreviewIconButtonStyle())
                .help(L("识别文字"))
            }
        }
    }

    private var previewContentTransitionID: String {
        if item.type == .file {
            return [
                item.id.uuidString,
                item.type.rawValue
            ].joined(separator: ":")
        }

        return [
            item.id.uuidString,
            item.type.rawValue,
            selectedFileReferenceID?.uuidString ?? "none",
            isContentReady ? "ready" : "shell"
        ].joined(separator: ":")
    }

    @ViewBuilder
    private var linkPreviewOverlay: some View {
        if let linkPreviewError {
            VStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(Color.orange)

                Text(L("无法加载链接预览"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color(red: 0.18, green: 0.19, blue: 0.22))

                Text(linkPreviewError)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
            }
            .padding(14)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.white)
        } else if isLinkPreviewLoading {
            VStack(spacing: 8) {
                ProgressView()

                Text(L("正在加载链接预览"))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.white.opacity(0.86))
        }
    }

    private func fittedImageSize(_ imageSize: CGSize, in containerSize: CGSize) -> CGSize {
        guard imageSize.width > 0,
              imageSize.height > 0,
              containerSize.width > 0,
              containerSize.height > 0 else {
            return containerSize
        }

        let scale = min(containerSize.width / imageSize.width, containerSize.height / imageSize.height)
        return CGSize(
            width: floor(imageSize.width * scale),
            height: floor(imageSize.height * scale)
        )
    }

    private var previewPlaceholder: some View {
        ZStack {
            Color.white

            ProgressView()
                .controlSize(.small)
        }
        .transition(.opacity)
    }

    private var colorContent: some View {
        let components = ClipEaseColorComponents(hex: item.text)

        return ZStack {
            Color.clipeaseHex(item.text)

            VStack(spacing: 10) {
                Text(item.text)
                    .font(.system(size: 36, weight: .bold))
                    .textSelection(.enabled)

                if let components {
                    Text(rgbText(from: components))
                        .font(.system(size: 16, weight: .semibold))
                        .textSelection(.enabled)
                }
            }
            .foregroundStyle(components?.readableTextColor ?? .white)
        }
    }

    private var filePreviewContent: some View {
        let references = item.fileReferences
        let selectedReference = selectedFileReference(from: references)

        return ZStack(alignment: .bottomTrailing) {
            HStack(spacing: 0) {
                filePreviewPane(for: selectedReference)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                Divider()

                fileReferenceList(references)
                    .frame(width: fileReferenceSidebarWidth)
            }

            if isOCRHighlightEnabled {
                Color.gray.opacity(0.18)
                    .allowsHitTesting(false)
            }
        }
        .background(Color.white)
        .onAppear {
            synchronizeSelectedFileReference(with: references)
        }
        .onChange(of: item.id) { _ in
            selectedFileReferenceID = nil
            synchronizeSelectedFileReference(with: references)
        }
        .onChange(of: references.map(\.id)) { _ in
            synchronizeSelectedFileReference(with: references)
        }
    }

    @ViewBuilder
    private func filePreviewPane(for reference: ClipboardFileReference?) -> some View {
        if let reference,
           fileIsPreviewable(reference),
           FileManager.default.isReadableFile(atPath: reference.path) {
            switch filePreviewKind(for: reference) {
            case .text:
                FileTextPreviewView(url: URL(fileURLWithPath: reference.path))
            case .pdf:
                FilePDFPreviewView(url: URL(fileURLWithPath: reference.path))
            case .image:
                fileImagePreview(reference)
            case .quickLook:
                HistoryFileQuickLookPreviewView(url: URL(fileURLWithPath: reference.path))
            }
        } else {
            fileFallbackPreview(reference)
        }
    }

    private func fileImagePreview(_ reference: ClipboardFileReference) -> some View {
        HistoryPreviewImageLoadView(
            request: fileImageLoadRequest(reference),
            isActive: isContentReady,
            isHighlighted: isOCRHighlightEnabled,
            placeholderStyle: .file
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var fileReferenceSidebarWidth: CGFloat {
        min(240, max(180, size.width * 0.32))
    }

    private var fileImageContentPointSize: CGSize {
        CGSize(
            width: max(1, size.width - fileReferenceSidebarWidth - 1),
            height: imageContentSize.height
        )
    }

    private func fileImageLoadRequest(
        _ reference: ClipboardFileReference
    ) -> HistoryPreviewImageLoadRequest? {
        let modifiedIdentity = reference.modifiedAt.map {
            String($0.timeIntervalSinceReferenceDate.bitPattern, radix: 16)
        } ?? "none"
        let cacheIdentity = [
            reference.id.uuidString,
            reference.fileSize.map(String.init) ?? "none",
            modifiedIdentity
        ].joined(separator: ":")
        return HistoryPreviewImageLoadRequestBuilder.fileImage(
            url: URL(fileURLWithPath: reference.path),
            cacheIdentity: cacheIdentity,
            contentPointSize: fileImageContentPointSize,
            displayScale: displayScale,
            isActive: isContentReady
        )
    }

    private func fileReferenceList(_ references: [ClipboardFileReference]) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 10) {
                if references.isEmpty {
                    missingFileReferenceRow
                } else {
                    ForEach(references) { reference in
                        Button {
                            selectedFileReferenceID = reference.id
                        } label: {
                            fileReferenceRow(
                                reference: reference,
                                isSelected: selectedFileReferenceID == reference.id
                            )
                        }
                        .buttonStyle(PreviewFileReferenceButtonStyle())
                    }
                }
            }
            .padding(12)
        }
        .background(Color(red: 0.97, green: 0.98, blue: 1.0))
    }

    private var missingFileReferenceRow: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "questionmark.document")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(Color(red: 0.18, green: 0.55, blue: 1.0))
                .frame(width: 24, height: 24)

            VStack(alignment: .leading, spacing: 4) {
                Text(L("文件路径不可用"))
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)

                Text(item.text.isEmpty ? L("剪贴板记录没有可预览路径") : item.text)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .textSelection(.enabled)

                Text(L("缺少路径"))
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func fileReferenceRow(reference: ClipboardFileReference, isSelected: Bool) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: reference.isDirectory ? "folder.fill" : "doc.fill")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(isSelected ? Color.white : Color(red: 0.18, green: 0.55, blue: 1.0))
                .frame(width: 24, height: 24)

            VStack(alignment: .leading, spacing: 4) {
                Text(fileDisplayName(reference))
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .foregroundStyle(isSelected ? Color.white : Color.primary)

                Text(reference.path)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(isSelected ? Color.white.opacity(0.82) : Color.secondary)
                    .lineLimit(2)
                    .truncationMode(.middle)

                Text(fileStatusText(reference))
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(isSelected ? Color.white.opacity(0.82) : Color.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(isSelected ? Color(red: 0.18, green: 0.55, blue: 1.0) : Color.clear)
        )
        .animation(.easeOut(duration: 0.10), value: isSelected)
    }

    private func fileFallbackPreview(_ reference: ClipboardFileReference?) -> some View {
        VStack(spacing: 14) {
            if let reference {
                Image(nsImage: ClipEaseAppIcon.roundedImage(NSWorkspace.shared.icon(forFile: reference.path), size: NSSize(width: 72, height: 72)))
                    .resizable()
                    .frame(width: 72, height: 72)

                VStack(spacing: 6) {
                    Text(fileDisplayName(reference))
                        .font(.system(size: 18, weight: .semibold))
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                        .truncationMode(.middle)
                        .textSelection(.enabled)

                    Text(reference.path)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                        .multilineTextAlignment(.center)
                        .truncationMode(.middle)
                        .textSelection(.enabled)

                    Text(fileStatusText(reference))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 24)
            } else {
                Image(systemName: "questionmark.document")
                    .font(.system(size: 56, weight: .regular))
                    .foregroundStyle(Color(red: 0.18, green: 0.55, blue: 1.0))

                Text(L("文件路径不可用"))
                    .font(.system(size: 18, weight: .semibold))

                Text(item.text.isEmpty ? L("剪贴板记录没有可预览路径") : item.text)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                    .multilineTextAlignment(.center)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                    .padding(.horizontal, 24)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.white)
    }

    private func previewableFileReference(from references: [ClipboardFileReference]) -> ClipboardFileReference? {
        references.first(where: fileIsPreviewable) ?? references.first
    }

    private func selectedFileReference(from references: [ClipboardFileReference]) -> ClipboardFileReference? {
        if let selectedFileReferenceID,
           let selectedReference = references.first(where: { $0.id == selectedFileReferenceID }) {
            return selectedReference
        }

        return previewableFileReference(from: references)
    }

    private func synchronizeSelectedFileReference(with references: [ClipboardFileReference]) {
        guard !references.isEmpty else {
            selectedFileReferenceID = nil
            return
        }

        if let selectedFileReferenceID,
           references.contains(where: { $0.id == selectedFileReferenceID }) {
            return
        }

        selectedFileReferenceID = previewableFileReference(from: references)?.id
    }

    private func fileIsPreviewable(_ reference: ClipboardFileReference) -> Bool {
        guard !reference.path.isEmpty,
              !reference.isDirectory,
              reference.pathStatus == .available || reference.pathStatus == .unknown else {
            return false
        }

        return FileManager.default.fileExists(atPath: reference.path)
    }

    private func filePreviewKind(for reference: ClipboardFileReference) -> FilePreviewKind {
        let ext = (reference.fileExtension ?? URL(fileURLWithPath: reference.path).pathExtension)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let contentType = reference.contentType?.lowercased() ?? ""

        if ext == "pdf" || contentType.contains("pdf") {
            return .pdf
        }

        if ["png", "jpg", "jpeg", "heic", "heif", "webp", "gif", "tiff", "bmp"].contains(ext) ||
            contentType.hasPrefix("image/") {
            return .image
        }

        if officeLikeFileExtensions.contains(ext) ||
            contentType.contains("officedocument") ||
            contentType.contains("openxmlformats") ||
            contentType.contains("ms-excel") ||
            contentType.contains("msword") ||
            contentType.contains("powerpoint") ||
            contentType.contains("spreadsheet") ||
            contentType.contains("presentation") ||
            contentType.contains("comma-separated-values") ||
            contentType.contains("rtf") {
            return .quickLook
        }

        if contentType.hasPrefix("text/") ||
            plainTextFileExtensions.contains(ext) {
            return .text
        }

        return .quickLook
    }

    private var officeLikeFileExtensions: Set<String> {
        [
            "doc", "docx", "docm", "dot", "dotx", "dotm",
            "xls", "xlsx", "xlsm", "xlsb", "xlt", "xltx", "xltm",
            "ppt", "pptx", "pptm", "pot", "potx", "potm", "pps", "ppsx", "ppsm",
            "csv", "rtf", "numbers", "pages", "key"
        ]
    }

    private var plainTextFileExtensions: Set<String> {
        [
            "txt", "md", "markdown", "json", "xml", "log", "swift", "js", "ts", "tsx", "jsx",
            "html", "css", "py", "sh", "zsh", "yaml", "yml", "toml", "plist"
        ]
    }

    private func fileDisplayName(_ reference: ClipboardFileReference) -> String {
        if !reference.displayName.isEmpty {
            return reference.displayName
        }

        let lastPathComponent = URL(fileURLWithPath: reference.path).lastPathComponent
        return lastPathComponent.isEmpty ? reference.path : lastPathComponent
    }

    private func fileStatusText(_ reference: ClipboardFileReference) -> String {
        if reference.path.isEmpty {
            return L("缺少路径")
        }

        switch reference.pathStatus {
        case .available:
            return reference.isDirectory ? L("文件夹") : L("可预览")
        case .missing:
            return L("路径缺失")
        case .permissionDenied:
            return L("权限不足")
        case .placeholder:
            return L("占位文件")
        case .unknown:
            if FileManager.default.fileExists(atPath: reference.path) {
                return reference.isDirectory ? L("文件夹") : L("状态未确认")
            }
            return L("路径未确认")
        }
    }

    private var footer: some View {
        HStack {
            if item.type != .file {
                Text(item.footer)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.secondary)

                Spacer()
            }

            Text(item.relativeTime)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)

            if item.type == .file {
                Spacer()
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private func rgbText(from components: ClipEaseColorComponents) -> String {
        let red = Int(round(components.red * 255))
        let green = Int(round(components.green * 255))
        let blue = Int(round(components.blue * 255))
        return "rgb(\(red), \(green), \(blue))"
    }
}

private struct Triangle: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let tipRadius: CGFloat = min(4, rect.height / 3.5)
        let baseY = rect.minY
        let tipY = rect.maxY
        let tipX = rect.midX

        path.move(to: CGPoint(x: rect.minX, y: baseY))
        path.addLine(to: CGPoint(x: tipX - tipRadius, y: tipY - tipRadius))
        path.addQuadCurve(to: CGPoint(x: tipX + tipRadius, y: tipY - tipRadius),
                          control: CGPoint(x: tipX, y: tipY))
        path.addLine(to: CGPoint(x: rect.maxX, y: baseY))
        path.closeSubpath()
        return path
    }
}

private struct PreviewHeaderDragRegion: NSViewRepresentable {
    let onDragStarted: () -> PreviewHeaderDragCompletion?

    func makeNSView(context: Context) -> HeaderDragView {
        let view = HeaderDragView()
        view.onDragStarted = onDragStarted
        return view
    }

    func updateNSView(_ nsView: HeaderDragView, context: Context) {
        nsView.onDragStarted = onDragStarted
    }
}

private final class HeaderDragView: NSView {
    var onDragStarted: () -> PreviewHeaderDragCompletion? = { nil }
    private let dragActivationDistance: CGFloat = 4
    private var initialMouseDownLocation: CGPoint?
    private var initialMouseDownEvent: NSEvent?
    private var didStartWindowDrag = false

    override var acceptsFirstResponder: Bool {
        true
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .arrow)
    }

    override func mouseDown(with event: NSEvent) {
        guard event.clickCount == 1 else {
            super.mouseDown(with: event)
            return
        }

        initialMouseDownLocation = event.locationInWindow
        initialMouseDownEvent = event
        didStartWindowDrag = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard !didStartWindowDrag,
              let initialMouseDownLocation,
              let initialMouseDownEvent else {
            return
        }

        let location = event.locationInWindow
        let distance = hypot(location.x - initialMouseDownLocation.x, location.y - initialMouseDownLocation.y)
        guard distance >= dragActivationDistance else {
            return
        }

        didStartWindowDrag = true
        let dragCompletion = onDragStarted()
        dragCompletion?(initialMouseDownEvent, event)
    }

    override func mouseUp(with event: NSEvent) {
        initialMouseDownLocation = nil
        initialMouseDownEvent = nil
        didStartWindowDrag = false
    }
}

private enum FilePreviewKind {
    case text
    case pdf
    case image
    case quickLook
}

private struct PreviewIconButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        PreviewIconButtonBody(configuration: configuration)
    }
}

private struct PreviewIconButtonBody: View {
    let configuration: PreviewIconButtonStyle.Configuration
    @State private var isHovered = false

    var body: some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.985 : (isHovered ? 1.01 : 1))
            .overlay {
                Circle()
                    .fill(Color.white.opacity(configuration.isPressed ? 0.14 : (isHovered ? 0.08 : 0)))
                    .allowsHitTesting(false)
            }
            .onHover { hovering in
                isHovered = hovering
            }
            .animation(.easeOut(duration: 0.10), value: isHovered)
            .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
    }
}

private struct PreviewBadgeButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        PreviewBadgeButtonBody(configuration: configuration)
    }
}

@MainActor
private enum PreviewSharingPickerPresenter {
    static func present(item: Any) {
        let mouseLocation = NSEvent.mouseLocation
        let window = NSApp.windows.reversed().first(where: { $0.isVisible && $0.frame.contains(mouseLocation) })
            ?? NSApp.keyWindow
            ?? NSApp.mainWindow
        guard let window,
              let contentView = window.contentView else {
            return
        }
        let picker = NSSharingServicePicker(items: [item])
        let point = contentView.convert(window.mouseLocationOutsideOfEventStream, from: nil)
        let anchorRect = NSRect(x: point.x, y: point.y, width: 1, height: 1)
        picker.show(relativeTo: anchorRect, of: contentView, preferredEdge: .minY)
    }
}

private struct PreviewBadgeButtonBody: View {
    let configuration: PreviewBadgeButtonStyle.Configuration
    @State private var isHovered = false

    var body: some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.985 : (isHovered ? 1.01 : 1))
            .overlay {
                Capsule()
                    .fill(Color.primary.opacity(configuration.isPressed ? 0.14 : (isHovered ? 0.08 : 0)))
                    .allowsHitTesting(false)
            }
            .onHover { hovering in
                isHovered = hovering
            }
            .animation(.easeOut(duration: 0.10), value: isHovered)
            .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
    }
}

private struct PreviewFileReferenceButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        PreviewFileReferenceButtonBody(configuration: configuration)
    }
}

private struct PreviewFileReferenceButtonBody: View {
    let configuration: PreviewFileReferenceButtonStyle.Configuration
    @State private var isHovered = false

    var body: some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.992 : 1, anchor: .center)
            .overlay {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.white.opacity(configuration.isPressed ? 0.10 : (isHovered ? 0.06 : 0)))
                    .allowsHitTesting(false)
            }
            .onHover { hovering in
                isHovered = hovering
            }
            .animation(.easeOut(duration: 0.10), value: isHovered)
            .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
    }
}

private struct FilePDFPreviewView: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.backgroundColor = .white
        context.coordinator.loadDocument(from: url, into: view)
        return view
    }

    func updateNSView(_ view: PDFView, context: Context) {
        guard context.coordinator.url != url else {
            return
        }

        context.coordinator.url = url
        view.document = nil
        context.coordinator.loadDocument(from: url, into: view)
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(url: url)
    }

    final class Coordinator: @unchecked Sendable {
        var url: URL
        private var loadTask: Task<Void, Never>?

        init(url: URL) {
            self.url = url
        }

        deinit {
            loadTask?.cancel()
        }

        @MainActor
        func loadDocument(from url: URL, into view: PDFView) {
            loadTask?.cancel()
            loadTask = Task { @MainActor [weak self, weak view] in
                guard let self,
                      let view,
                      !Task.isCancelled,
                      self.url == url else {
                    return
                }

                view.document = PDFDocument(url: url)
            }
        }
    }
}

@available(macOS 13.0, *)
struct LiveTextImagePreview: NSViewRepresentable {
    let image: NSImage
    let url: URL
    let isHighlighted: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> LiveTextImagePreviewView {
        let view = LiveTextImagePreviewView(frame: .zero)
        view.configure(image: image, url: url, isHighlighted: isHighlighted, coordinator: context.coordinator)
        return view
    }

    func updateNSView(_ view: LiveTextImagePreviewView, context: Context) {
        view.configure(image: image, url: url, isHighlighted: isHighlighted, coordinator: context.coordinator)
    }

    static func dismantleNSView(
        _ view: LiveTextImagePreviewView,
        coordinator: Coordinator
    ) {
        view.dismantle()
        coordinator.containerView = nil
    }

    @MainActor
    final class Coordinator: NSObject, ImageAnalysisOverlayViewDelegate {
        weak var containerView: LiveTextImagePreviewView?

        func contentView(for overlayView: ImageAnalysisOverlayView) -> NSView? {
            containerView
        }
    }
}

@available(macOS 13.0, *)
@MainActor
final class LiveTextImagePreviewView: NSView {
    private let imageView = NSImageView()
    private let overlayDelegate: LiveTextOverlayDelegate
    private let overlayView: ImageAnalysisOverlayView
    private let analyzer: any LiveTextImageAnalyzing
    private let analysisLifecycle = LiveTextAnalysisLifecycle<LiveTextAnalysisValue>()
    private var representedURL: URL?
    private var isDismantled = false

    override convenience init(frame frameRect: NSRect) {
        self.init(
            frame: frameRect,
            analyzer: SystemLiveTextImageAnalyzer()
        )
    }

    init(
        frame frameRect: NSRect,
        analyzer: any LiveTextImageAnalyzing
    ) {
        self.analyzer = analyzer
        let delegate = LiveTextOverlayDelegate()
        overlayDelegate = delegate
        overlayView = ImageAnalysisOverlayView(delegate)
        super.init(frame: frameRect)
        delegate.containerView = self
        overlayView.delegate = delegate

        wantsLayer = true
        layer?.backgroundColor = NSColor.white.cgColor
        layer?.masksToBounds = true

        imageView.imageFrameStyle = .none
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.imageAlignment = .alignCenter
        imageView.allowsCutCopyPaste = true
        imageView.isEditable = false

        overlayView.preferredInteractionTypes = [.textSelection, .dataDetectors]
        overlayView.isSupplementaryInterfaceHidden = true
        overlayView.selectableItemsHighlighted = false
        overlayView.trackingImageView = imageView

        addSubview(imageView)
        addSubview(overlayView)
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override func layout() {
        super.layout()
        imageView.frame = aspectFitRect(for: imageView.image?.size ?? .zero, in: bounds)
        overlayView.frame = bounds
        overlayView.setContentsRectNeedsUpdate()
    }

    func configure(
        image: NSImage,
        url: URL,
        isHighlighted: Bool,
        coordinator: LiveTextImagePreview.Coordinator
    ) {
        guard !isDismantled else {
            return
        }
        coordinator.containerView = self
        if imageView.image !== image {
            imageView.image = image
            needsLayout = true
        }
        overlayView.selectableItemsHighlighted = isHighlighted
        overlayView.setContentsRectNeedsUpdate()

        guard representedURL != url else {
            return
        }
        representedURL = url
        overlayView.analysis = nil

        guard analyzer.isSupported else {
            analysisLifecycle.cancel()
            return
        }

        let analyzer = self.analyzer
        let request = LiveTextAnalysisRequest(
            image: image,
            locales: preferredOCRLocales()
        )
        analysisLifecycle.replace(
            operation: {
                try await analyzer.analyze(request)
            },
            apply: { [weak self] result in
                guard let self else {
                    return
                }
                switch result {
                case .success(let value):
                    self.overlayView.analysis = value.analysis
                    self.overlayView.setContentsRectNeedsUpdate()
                case .failure:
                    self.overlayView.analysis = nil
                }
            }
        )
    }

    func dismantle() {
        guard !isDismantled else {
            return
        }
        isDismantled = true
        representedURL = nil
        analysisLifecycle.dismantle()
        overlayView.analysis = nil
        overlayView.trackingImageView = nil
        overlayView.delegate = nil
        overlayDelegate.containerView = nil
        imageView.image = nil
    }

    private func preferredOCRLocales() -> [String] {
        let supported = Set(ImageAnalyzer.supportedTextRecognitionLanguages)
        return ["zh-Hans", "en-US"].filter { supported.contains($0) }
    }

    private func aspectFitRect(for imageSize: NSSize, in bounds: NSRect) -> NSRect {
        guard imageSize.width > 0,
              imageSize.height > 0,
              bounds.width > 0,
              bounds.height > 0 else {
            return bounds
        }

        let scale = min(bounds.width / imageSize.width, bounds.height / imageSize.height, 1)
        let width = floor(imageSize.width * scale)
        let height = floor(imageSize.height * scale)
        return NSRect(
            x: floor(bounds.midX - width / 2),
            y: floor(bounds.midY - height / 2),
            width: width,
            height: height
        )
    }
}

@available(macOS 13.0, *)
@MainActor
private final class LiveTextOverlayDelegate: NSObject, ImageAnalysisOverlayViewDelegate {
    weak var containerView: NSView?

    func contentView(for overlayView: ImageAnalysisOverlayView) -> NSView? {
        containerView
    }
}
