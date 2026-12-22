import AppKit
import SwiftUI

enum SearchTokenSuggestionPanelLayoutPolicy {
    static let minimumWidth: CGFloat = 180
    static let maximumWidth: CGFloat = 360
    static let headerHeight: CGFloat = 24
    static let rowHeight: CGFloat = 28
    static let verticalPadding: CGFloat = 4
    static let maxVisibleRows = 8
    static let anchorGap: CGFloat = 6

    static func adaptiveWidth(contentMaxWidth: CGFloat) -> CGFloat {
        min(maximumWidth, max(minimumWidth, ceil(contentMaxWidth)))
    }

    static func panelHeight(itemCount: Int) -> CGFloat {
        let visibleRows = min(max(itemCount, 0), maxVisibleRows)
        guard visibleRows > 0 else {
            return 0
        }
        return headerHeight + verticalPadding * 2 + CGFloat(visibleRows) * rowHeight
    }

    static func resolveFrame(
        anchorScreenRect: CGRect,
        contentWidth: CGFloat,
        itemCount: Int,
        screenVisibleFrame: CGRect?
    ) -> CGRect {
        let width = adaptiveWidth(contentMaxWidth: contentWidth)
        let height = panelHeight(itemCount: itemCount)
        var originX = anchorScreenRect.minX
        var originY = anchorScreenRect.minY - anchorGap - height

        if let screenVisibleFrame {
            if originX + width > screenVisibleFrame.maxX - 8 {
                originX = screenVisibleFrame.maxX - 8 - width
            }
            if originX < screenVisibleFrame.minX + 8 {
                originX = screenVisibleFrame.minX + 8
            }
            if originY < screenVisibleFrame.minY + 8 {
                let aboveY = anchorScreenRect.maxY + anchorGap
                if aboveY + height <= screenVisibleFrame.maxY - 8 {
                    originY = aboveY
                } else {
                    originY = max(screenVisibleFrame.minY + 8, originY)
                }
            }
        }

        return CGRect(x: round(originX), y: round(originY), width: width, height: height)
    }
}

@MainActor
final class SearchTokenSuggestionPanelController {
    private final class NonActivatingSuggestionPanel: NSPanel {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    private var panel: NonActivatingSuggestionPanel?
    private weak var attachedParentWindow: NSWindow?
    private var hostingView: NSHostingView<SearchTokenSuggestionPopoverContent>?
    private var visibilityGeneration: UInt64 = 0
    private var isHiding = false

    private let titleFont = NSFont.systemFont(ofSize: 12.5, weight: .medium)
    private let categoryFont = NSFont.systemFont(ofSize: 11.5, weight: .regular)

    var isPanelVisibleForTesting: Bool {
        panel?.isVisible == true && !isHiding
    }

    func update(
        isVisible: Bool,
        items: [SearchTokenSuggestionItem],
        highlightedIndex: Int,
        anchorScreenRect: CGRect?,
        parentWindow: NSWindow?,
        onHover: @escaping (Int) -> Void,
        onSelect: @escaping (SearchTokenSuggestionItem) -> Void
    ) {
        guard isVisible,
              !items.isEmpty,
              let anchorScreenRect,
              anchorScreenRect.width > 0,
              anchorScreenRect.height > 0,
              let parentWindow,
              parentWindow.isVisible else {
            hide(animated: true)
            return
        }

        let contentWidth = measureMaxContentWidth(for: items)
        let screenVisibleFrame = parentWindow.screen?.visibleFrame
            ?? NSScreen.screens.first(where: { $0.frame.intersects(anchorScreenRect) })?.visibleFrame
            ?? NSScreen.main?.visibleFrame
        let targetFrame = SearchTokenSuggestionPanelLayoutPolicy.resolveFrame(
            anchorScreenRect: anchorScreenRect,
            contentWidth: contentWidth,
            itemCount: items.count,
            screenVisibleFrame: screenVisibleFrame
        )

        let rootView = SearchTokenSuggestionPopoverContent(
            items: items,
            highlightedIndex: highlightedIndex,
            onHover: onHover,
            onSelect: onSelect
        )

        let panel = ensurePanel(rootView: rootView)
        hostingView?.rootView = rootView
        panel.level = NSWindow.Level(rawValue: parentWindow.level.rawValue + 1)

        if attachedParentWindow !== parentWindow {
            detachFromParentWindow()
            parentWindow.addChildWindow(panel, ordered: .above)
            attachedParentWindow = parentWindow
        }

        let spec = HistoryMotionSpec.current
        let needsEntrance = !panel.isVisible || isHiding
        visibilityGeneration &+= 1
        let generation = visibilityGeneration
        isHiding = false

        if needsEntrance {
            panel.setFrame(targetFrame, display: true)
            panel.alphaValue = 1
            panel.contentView?.wantsLayer = true
            panel.orderFront(nil)
            if let layer = panel.contentView?.layer {
                HistoryMotionLayerAnimator.setAnchorPoint(CGPoint(x: 0.5, y: 1.0), on: layer)
                let startTransform = HistoryMotionLayerAnimator.makeTransform(
                    scale: spec.suggestionShowScale,
                    translateY: spec.suggestionShowOffsetY
                )
                HistoryMotionLayerAnimator.animateTransformAndOpacity(
                    on: layer,
                    fromTransform: startTransform,
                    toTransform: CATransform3DIdentity,
                    fromOpacity: 0,
                    toOpacity: 1,
                    duration: spec.suggestionShowDuration,
                    curve: .easeOutExpo,
                    keyPrefix: "suggestion.show"
                ) { [weak self, weak panel] in
                    guard let self, self.visibilityGeneration == generation else { return }
                    if let layer = panel?.contentView?.layer {
                        HistoryMotionLayerAnimator.resetLayer(layer, restoreCenterAnchor: true)
                    }
                }
            }
        } else if panel.frame != targetFrame {
            if spec.suggestionResizeDuration > 0 {
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = spec.suggestionResizeDuration
                    context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                    panel.animator().setFrame(targetFrame, display: true)
                }
            } else {
                panel.setFrame(targetFrame, display: true)
            }
        }
    }

    func hide(animated: Bool = true) {
        visibilityGeneration &+= 1
        let generation = visibilityGeneration

        guard let panel, panel.isVisible else {
            isHiding = false
            detachFromParentWindow()
            self.panel?.orderOut(nil)
            return
        }

        let spec = HistoryMotionSpec.current
        guard animated, spec.suggestionHideDuration > 0, let layer = panel.contentView?.layer else {
            isHiding = false
            detachFromParentWindow()
            panel.orderOut(nil)
            if let layer = panel.contentView?.layer {
                HistoryMotionLayerAnimator.resetLayer(layer, restoreCenterAnchor: true)
            }
            return
        }

        isHiding = true
        let startTransform = HistoryMotionLayerAnimator.currentTransform(of: layer)
        let startOpacity = HistoryMotionLayerAnimator.currentOpacity(of: layer)
        HistoryMotionLayerAnimator.setAnchorPoint(CGPoint(x: 0.5, y: 1.0), on: layer)
        let endTransform = HistoryMotionLayerAnimator.makeTransform(
            scale: spec.suggestionShowScale,
            translateY: spec.suggestionShowOffsetY * 0.65
        )
        HistoryMotionLayerAnimator.animateTransformAndOpacity(
            on: layer,
            fromTransform: startTransform,
            toTransform: endTransform,
            fromOpacity: startOpacity,
            toOpacity: 0,
            duration: spec.suggestionHideDuration,
            curve: .easeInPreviewExit,
            keyPrefix: "suggestion.hide"
        ) { [weak self, weak panel] in
            guard let self,
                  self.visibilityGeneration == generation else {
                return
            }
            self.isHiding = false
            self.detachFromParentWindow()
            panel?.orderOut(nil)
            if let layer = panel?.contentView?.layer {
                HistoryMotionLayerAnimator.resetLayer(layer, restoreCenterAnchor: true)
            }
        }
    }

    private func ensurePanel(rootView: SearchTokenSuggestionPopoverContent) -> NonActivatingSuggestionPanel {
        if let panel {
            return panel
        }

        let panel = NonActivatingSuggestionPanel(
            contentRect: CGRect(x: 0, y: 0, width: SearchTokenSuggestionPanelLayoutPolicy.minimumWidth, height: 100),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.ignoresMouseEvents = false
        panel.collectionBehavior = [.transient, .ignoresCycle, .fullScreenAuxiliary]

        let hosting = NSHostingView(rootView: rootView)
        hosting.wantsLayer = true
        hosting.layer?.backgroundColor = NSColor.clear.cgColor
        panel.contentView = hosting

        self.panel = panel
        self.hostingView = hosting
        return panel
    }

    private func detachFromParentWindow() {
        if let panel, let attachedParentWindow {
            attachedParentWindow.removeChildWindow(panel)
        }
        attachedParentWindow = nil
    }

    private func measureMaxContentWidth(for items: [SearchTokenSuggestionItem]) -> CGFloat {
        // 左右 padding (10 + 10) + 图标 (14) + 间距 (7) + 标题与分类最小间距 (20) + 额外余量 (6)
        let chromeWidth: CGFloat = 10 + 14 + 7 + 20 + 10 + 6
        let headerText = L("筛选建议") as NSString
        let countText = "\(items.count)" as NSString
        let headerWidth = 10 + headerText.size(withAttributes: [.font: categoryFont]).width
            + 16
            + countText.size(withAttributes: [.font: categoryFont]).width
            + 10
        var maxWidth = headerWidth

        for item in items {
            let titleWidth = (item.title as NSString).size(withAttributes: [.font: titleFont]).width
            let categoryWidth = (item.category.label as NSString).size(withAttributes: [.font: categoryFont]).width
            maxWidth = max(maxWidth, chromeWidth + titleWidth + categoryWidth)
        }
        return ceil(maxWidth)
    }
}

private struct SuggestionSurfaceBackground: View {
    var body: some View {
#if compiler(>=6.2)
        if #available(macOS 26.0, *),
           AppearanceSettings.shared.usesLiquidGlass,
           !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
            Color.clear
                .glassEffect(.regular, in: .rect(cornerRadius: 10))
        } else {
            SuggestionVisualEffectBackground()
        }
#else
        SuggestionVisualEffectBackground()
#endif
    }
}

private struct SuggestionVisualEffectBackground: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .popover
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

struct SearchTokenSuggestionPopoverContent: View {
    let items: [SearchTokenSuggestionItem]
    let highlightedIndex: Int
    let onHover: (Int) -> Void
    let onSelect: (SearchTokenSuggestionItem) -> Void

    private var maxListHeight: CGFloat {
        CGFloat(SearchTokenSuggestionPanelLayoutPolicy.maxVisibleRows) * SearchTokenSuggestionPanelLayoutPolicy.rowHeight
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Text(L("筛选建议"))
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                Spacer(minLength: 8)

                Text("\(items.count)")
                    .font(.system(size: 11, weight: .regular))
                    .monospacedDigit()
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 10)
            .frame(height: SearchTokenSuggestionPanelLayoutPolicy.headerHeight)

            Divider()

            ScrollViewReader { scrollProxy in
                ScrollView(.vertical, showsIndicators: items.count > SearchTokenSuggestionPanelLayoutPolicy.maxVisibleRows) {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                            let isHighlighted = index == highlightedIndex
                            SearchTokenSuggestionRow(
                                item: item,
                                isHighlighted: isHighlighted,
                                onHover: { onHover(index) },
                                onSelect: { onSelect(item) }
                            )
                            .id(item.id)
                        }
                    }
                    .padding(.vertical, SearchTokenSuggestionPanelLayoutPolicy.verticalPadding)
                }
                .frame(height: min(maxListHeight, CGFloat(items.count) * SearchTokenSuggestionPanelLayoutPolicy.rowHeight) + SearchTokenSuggestionPanelLayoutPolicy.verticalPadding * 2)
                .onChange(of: highlightedIndex) { nextIndex in
                    guard items.indices.contains(nextIndex) else {
                        return
                    }
                    scrollProxy.scrollTo(items[nextIndex].id)
                }
            }
        }
        .background(SuggestionSurfaceBackground())
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor).opacity(0.65), lineWidth: 0.75)
        }
    }
}

private struct SearchTokenSuggestionRow: View {
    let item: SearchTokenSuggestionItem
    let isHighlighted: Bool
    let onHover: () -> Void
    let onSelect: () -> Void

    var body: some View {
        HStack(spacing: 7) {
            SearchFilterChipIcon(
                systemImage: item.iconName,
                iconFileName: item.iconFileName,
                fallbackSystemImage: item.iconName
            )
            .frame(width: 14, height: 14)

            Text(item.title)
                .font(.system(size: 12.5, weight: .medium))
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer(minLength: 16)

            Text(item.category.label)
                .font(.system(size: 11.5, weight: .regular))
                .foregroundStyle(isHighlighted ? Color.white.opacity(0.85) : Color.secondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .frame(height: SearchTokenSuggestionPanelLayoutPolicy.rowHeight)
        .foregroundStyle(isHighlighted ? Color.white : Color(nsColor: .labelColor))
        .background(isHighlighted ? Color(red: 0.18, green: 0.55, blue: 1.0) : Color.clear)
        .contentShape(Rectangle())
        .onHover { hovering in
            if hovering {
                onHover()
            }
        }
        .onTapGesture {
            onSelect()
        }
    }
}
