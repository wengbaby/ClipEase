import AppKit
import Foundation

extension NSAttributedString.Key {
    static let searchTokenKind = NSAttributedString.Key("ClipEase.SearchTokenKind")
}

@MainActor
final class SearchTokenIconStore {
    static let shared = SearchTokenIconStore()

    private var inFlightFileNames: Set<String> = []
    private var waiters: [String: [ObjectIdentifier: () -> Void]] = [:]

    private init() {}

    func cachedIcon(fileName: String?) -> NSImage? {
        guard let fileName else {
            return nil
        }
        return ImageMemoryCache.shared.cachedImage(for: "app-icon:\(fileName)")
    }

    func loadIconIfNeeded(
        fileName: String?,
        ownerID: ObjectIdentifier,
        onLoaded: @escaping @MainActor () -> Void
    ) {
        guard let fileName, cachedIcon(fileName: fileName) == nil else {
            return
        }
        waiters[fileName, default: [:]][ownerID] = onLoaded
        guard inFlightFileNames.insert(fileName).inserted else {
            return
        }

        guard let request = HistoryImageAssetRequest.sourceIcon(
            fileName: fileName,
            priority: .visible
        ) else {
            finish(fileName: fileName)
            return
        }

        Task { @MainActor [weak self] in
            _ = try? await HistoryImageAssetLoader.shared.loadVisible(request)
            self?.finish(fileName: fileName)
        }
    }

    private func finish(fileName: String) {
        inFlightFileNames.remove(fileName)
        let callbacks = waiters.removeValue(forKey: fileName) ?? [:]
        for callback in callbacks.values {
            callback()
        }
    }
}

@MainActor
final class SearchTokenAttachment: NSTextAttachment {
    let token: HistorySearchToken
    var isSelected: Bool
    var textFont: NSFont

    init(token: HistorySearchToken, isSelected: Bool, textFont: NSFont) {
        self.token = token
        self.isSelected = isSelected
        self.textFont = textFont
        super.init(data: nil, ofType: nil)
        self.attachmentCell = SearchTokenAttachmentCell(attachment: self)
    }

    required init?(coder: NSCoder) {
        nil
    }
}

@MainActor
final class SearchTokenAttachmentCell: NSTextAttachmentCell {
    static let capsuleHeight: CGFloat = 22
    static let horizontalOuterSpacing: CGFloat = 3
    static let leadingPadding: CGFloat = 7
    static let trailingPadding: CGFloat = 5
    static let iconSize: CGFloat = 13
    static let iconTitleSpacing: CGFloat = 4
    static let titleCloseSpacing: CGFloat = 3
    static let closeHitWidth: CGFloat = 14
    static let selectedBlue = NSColor(srgbRed: 0.18, green: 0.55, blue: 1.0, alpha: 1.0)
    static let unselectedFill = NSColor.labelColor.withAlphaComponent(0.09)
    static let unselectedBorder = NSColor.labelColor.withAlphaComponent(0.06)

    private weak var owningAttachment: SearchTokenAttachment?
    private let titleFont = NSFont.systemFont(ofSize: 11.5, weight: .medium)

    init(attachment: SearchTokenAttachment) {
        self.owningAttachment = attachment
        super.init(textCell: attachment.token.title)
    }

    required init(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private var token: HistorySearchToken? {
        owningAttachment?.token
    }

    private var isSelected: Bool {
        owningAttachment?.isSelected ?? false
    }

    private var textFont: NSFont {
        owningAttachment?.textFont ?? .systemFont(ofSize: 13)
    }

    private func titleSize(for title: String) -> NSSize {
        let attributes: [NSAttributedString.Key: Any] = [.font: titleFont]
        let measured = (title as NSString).size(withAttributes: attributes)
        return NSSize(width: ceil(measured.width), height: ceil(measured.height))
    }

    override func cellSize() -> NSSize {
        MainActor.assumeIsolated {
            guard let token else {
                return NSSize(width: 24, height: Self.capsuleHeight)
            }
            let measuredTitle = titleSize(for: token.title)
            let capsuleWidth = Self.leadingPadding
                + Self.iconSize
                + Self.iconTitleSpacing
                + measuredTitle.width
                + Self.titleCloseSpacing
                + Self.closeHitWidth
                + Self.trailingPadding
            return NSSize(
                width: ceil(capsuleWidth + Self.horizontalOuterSpacing * 2),
                height: Self.capsuleHeight
            )
        }
    }

    override func cellBaselineOffset() -> NSPoint {
        MainActor.assumeIsolated {
            // 让 22pt 高的胶囊相对当前文本字体中线垂直居中。
            let lineCenterOffset = (textFont.ascender + textFont.descender) / 2
            return NSPoint(x: 0, y: lineCenterOffset - Self.capsuleHeight / 2)
        }
    }

    func capsuleRect(in cellFrame: NSRect) -> NSRect {
        let insetRect = cellFrame.insetBy(dx: Self.horizontalOuterSpacing, dy: 0)
        return NSRect(
            x: insetRect.minX,
            y: cellFrame.midY - Self.capsuleHeight / 2,
            width: max(0, insetRect.width),
            height: Self.capsuleHeight
        )
    }

    func closeButtonRect(in cellFrame: NSRect) -> NSRect {
        let capsule = capsuleRect(in: cellFrame)
        let width = Self.closeHitWidth + Self.trailingPadding
        return NSRect(
            x: capsule.maxX - width,
            y: capsule.minY,
            width: width,
            height: capsule.height
        )
    }

    override func draw(withFrame cellFrame: NSRect, in controlView: NSView?) {
        draw(withFrame: cellFrame, in: controlView, visuallySelected: isSelected)
    }

    private func draw(withFrame cellFrame: NSRect, in controlView: NSView?, visuallySelected: Bool) {
        guard let token else {
            return
        }

        let drawContent = {
            let capsule = self.capsuleRect(in: cellFrame)
            let radius = capsule.height / 2
            let path = NSBezierPath(roundedRect: capsule, xRadius: radius, yRadius: radius)

            if visuallySelected {
                Self.selectedBlue.setFill()
                path.fill()
            } else {
                Self.unselectedFill.setFill()
                path.fill()
                Self.unselectedBorder.setStroke()
                path.lineWidth = 0.75
                path.stroke()
            }

            let foregroundColor: NSColor = visuallySelected ? .white : .labelColor
            let closeColor: NSColor = visuallySelected
                ? NSColor.white.withAlphaComponent(0.9)
                : NSColor.secondaryLabelColor

            // 图标（优先真实 App 图标，否则 SF Symbol）。
            let iconRect = NSRect(
                x: capsule.minX + Self.leadingPadding,
                y: capsule.midY - Self.iconSize / 2,
                width: Self.iconSize,
                height: Self.iconSize
            )
            let appIcon = SearchTokenIconStore.shared.cachedIcon(fileName: token.iconFileName)
            if let appIcon {
                appIcon.draw(in: iconRect)
            } else if let symbol = NSImage(
                systemSymbolName: token.kind.iconName,
                accessibilityDescription: token.title
            ) {
                let config = NSImage.SymbolConfiguration(pointSize: 10.5, weight: .medium)
                    .applying(NSImage.SymbolConfiguration(paletteColors: [foregroundColor]))
                let configured = symbol.withSymbolConfiguration(config) ?? symbol
                let symbolSize = configured.size
                let aspect = symbolSize.width > 0 && symbolSize.height > 0
                    ? min(Self.iconSize / symbolSize.width, Self.iconSize / symbolSize.height)
                    : 1
                let drawSize = NSSize(width: symbolSize.width * aspect, height: symbolSize.height * aspect)
                let drawRect = NSRect(
                    x: iconRect.midX - drawSize.width / 2,
                    y: iconRect.midY - drawSize.height / 2,
                    width: drawSize.width,
                    height: drawSize.height
                )
                configured.draw(in: drawRect)
            }

            // 标题文字。
            let titleAttributes: [NSAttributedString.Key: Any] = [
                .font: self.titleFont,
                .foregroundColor: foregroundColor
            ]
            let measuredTitle = (token.title as NSString).size(withAttributes: titleAttributes)
            let titleRect = NSRect(
                x: iconRect.maxX + Self.iconTitleSpacing,
                y: capsule.midY - measuredTitle.height / 2,
                width: ceil(measuredTitle.width),
                height: ceil(measuredTitle.height)
            )
            (token.title as NSString).draw(in: titleRect, withAttributes: titleAttributes)

            // 右侧 × 关闭图标。
            let closeCenter = NSPoint(
                x: capsule.maxX - Self.trailingPadding - Self.closeHitWidth / 2,
                y: capsule.midY
            )
            let closeHalf: CGFloat = 3.0
            let closePath = NSBezierPath()
            closePath.lineWidth = 1.4
            closePath.lineCapStyle = .round
            closePath.move(to: NSPoint(x: closeCenter.x - closeHalf, y: closeCenter.y - closeHalf))
            closePath.line(to: NSPoint(x: closeCenter.x + closeHalf, y: closeCenter.y + closeHalf))
            closePath.move(to: NSPoint(x: closeCenter.x - closeHalf, y: closeCenter.y + closeHalf))
            closePath.line(to: NSPoint(x: closeCenter.x + closeHalf, y: closeCenter.y - closeHalf))
            closeColor.setStroke()
            closePath.stroke()
        }

        if let appearance = controlView?.effectiveAppearance {
            appearance.performAsCurrentDrawingAppearance(drawContent)
        } else {
            drawContent()
        }
    }

    // 禁用 NSTextAttachmentCell 默认选中反色框，统一由胶囊蓝底表达选中或全选高亮。
    override func highlight(_ flag: Bool, withFrame cellFrame: NSRect, in controlView: NSView?) {
        draw(withFrame: cellFrame, in: controlView, visuallySelected: isSelected || flag)
    }

    override func draw(withFrame cellFrame: NSRect, in controlView: NSView?, characterIndex charIndex: Int) {
        draw(withFrame: cellFrame, in: controlView, characterIndex: charIndex, visuallyInSelection: controlView)
    }

    override func draw(
        withFrame cellFrame: NSRect,
        in controlView: NSView?,
        characterIndex charIndex: Int,
        layoutManager: NSLayoutManager
    ) {
        draw(withFrame: cellFrame, in: controlView, characterIndex: charIndex, visuallyInSelection: controlView)
    }

    private func draw(
        withFrame cellFrame: NSRect,
        in controlView: NSView?,
        characterIndex charIndex: Int,
        visuallyInSelection: NSView?
    ) {
        let inRangeSelection = (visuallyInSelection as? NSTextView).map {
            NSLocationInRange(charIndex, $0.selectedRange())
        } ?? false
        draw(withFrame: cellFrame, in: controlView, visuallySelected: isSelected || inRangeSelection)
    }
}
