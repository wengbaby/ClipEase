import AppKit
import SwiftUI

final class HistoryCardCollectionViewItem: NSCollectionViewItem {
    static let reuseIdentifier = NSUserInterfaceItemIdentifier("HistoryCardCollectionViewItem")

    let viewModel = HistoryCardCellViewModel()
    var callbacksProvider: (() -> HistoryCardRailCallbacks?)?
    private var hostingView: NSHostingView<HistoryCardCellHostView>?

    var hostingViewIdentity: ObjectIdentifier? {
        hostingView.map(ObjectIdentifier.init)
    }

    override func loadView() {
        let containerView = NSView(
            frame: NSRect(
                origin: .zero,
                size: NSSize(
                    width: HistoryWindowPanelMetrics.cardWidth,
                    height: HistoryWindowPanelMetrics.cardHeight
                )
            )
        )
        containerView.wantsLayer = true
        containerView.layer?.backgroundColor = NSColor.clear.cgColor
        containerView.layer?.masksToBounds = false

        let hostView = NSHostingView(
            rootView: HistoryCardCellHostView(
                viewModel: viewModel,
                callbacksProvider: { [weak self] in
                    self?.callbacksProvider?()
                }
            )
        )
        hostView.translatesAutoresizingMaskIntoConstraints = false
        hostView.wantsLayer = true
        hostView.layer?.backgroundColor = NSColor.clear.cgColor
        hostView.layer?.masksToBounds = false

        containerView.addSubview(hostView)
        NSLayoutConstraint.activate([
            hostView.leadingAnchor.constraint(equalTo: containerView.leadingAnchor),
            hostView.trailingAnchor.constraint(equalTo: containerView.trailingAnchor),
            hostView.topAnchor.constraint(equalTo: containerView.topAnchor),
            hostView.bottomAnchor.constraint(equalTo: containerView.bottomAnchor)
        ])

        self.hostingView = hostView
        self.view = containerView
    }

    func syncLayerZPosition() {
        let zPosition: CGFloat
        if viewModel.isPressed {
            zPosition = 4
        } else if viewModel.isHovered {
            zPosition = 3
        } else if viewModel.isCardFocused {
            zPosition = 2
        } else {
            zPosition = 0
        }
        view.layer?.zPosition = zPosition
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        if let layer = view.layer {
            HistoryMotionLayerAnimator.resetLayer(layer, restoreCenterAnchor: true)
        }
        view.alphaValue = 1
        viewModel.resetForReuse()
        syncLayerZPosition()
    }
}

private struct HistoryCardCellHostView: View {
    @ObservedObject var viewModel: HistoryCardCellViewModel
    let callbacksProvider: () -> HistoryCardRailCallbacks?

    var body: some View {
        if let item = viewModel.item {
            let spec = viewModel.motionSpec
            let presentation = HistoryCardPresentationPolicy.resolve(viewModel.visualState, motionSpec: spec)
            let isShowingEntranceSheen = viewModel.isShowingEntranceSheen
                && presentation.showsEntranceSheen
                && spec.cardEntranceSheenDuration > 0
            let cardScale = CGFloat(presentation.scale)
            let allowsTransition = !viewModel.isReuseTransitionSuppressed

            HistoryCardView(
                item: item,
                searchQuery: viewModel.searchQuery,
                shortcutNumber: viewModel.shortcutNumber,
                isShortcutOverlayVisible: viewModel.isShortcutOverlayVisible,
                isHovered: viewModel.isHovered,
                isPressed: viewModel.isPressed,
                isEnteringLatestItem: viewModel.isEnteringLatestItem,
                isSelected: viewModel.isSelected,
                visualState: viewModel.visualState,
                groupIconName: viewModel.groupIconName,
                groupColorHex: viewModel.groupColorHex,
                motionSpec: spec,
                suppressesMicroTransitions: viewModel.isReuseTransitionSuppressed,
                onClick: {
                    callbacksProvider()?.onClick(item)
                },
                onDoubleClick: {
                    callbacksProvider()?.onDoubleClick(item)
                },
                onPreview: {
                    callbacksProvider()?.onPreview(item)
                },
                onRightMouseDown: {
                    callbacksProvider()?.onRightMouseDown(item)
                },
                onMenu: {
                    callbacksProvider()?.onMenu(item) ?? NSMenu()
                },
                onFileDragStatus: { message in
                    callbacksProvider()?.onFileDragStatus(message)
                },
                onHoverChanged: { isHovered in
                    callbacksProvider()?.onHoverChanged(item.id, isHovered)
                },
                onPressChanged: { isPressed in
                    callbacksProvider()?.onPressChanged(item.id, isPressed)
                },
                onMouseExitedWindow: {
                    callbacksProvider()?.onMouseExitedWindow()
                }
            )
            .equatable()
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(
                        viewModel.visualState.isKeyboardFocused
                            ? Color(red: 0.08, green: 0.38, blue: 0.90)
                            : (viewModel.isSelected ? Color(red: 0.18, green: 0.55, blue: 1.0).opacity(0.92) : Color.black.opacity(0.08)),
                        lineWidth: presentation.borderWidth
                    )
                    .animation(
                        allowsTransition ? .easeOut(duration: spec.cardFocusTransitionDuration) : nil,
                        value: viewModel.isSelected
                    )
                    .allowsHitTesting(false)
            }
            .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(Color(red: 0.08, green: 0.38, blue: 0.90), lineWidth: max(presentation.focusRingWidth, 3))
                    .padding(-4)
                    .overlay {
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .stroke(Color.white.opacity(0.92), lineWidth: 1)
                            .padding(2)
                    }
                    .opacity(presentation.focusRingWidth > 0 ? 1 : 0)
                    .animation(
                        allowsTransition ? .easeOut(duration: spec.cardFocusTransitionDuration) : nil,
                        value: presentation.focusRingWidth > 0
                    )
                    .allowsHitTesting(false)
            }
            .overlay {
                if isShowingEntranceSheen {
                    HistoryCardEntranceSheenLayerView(
                        startTime: viewModel.entranceSheenStartTime,
                        duration: viewModel.entranceSheenDuration
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .allowsHitTesting(false)
                }
            }
            .scaleEffect(cardScale, anchor: .center)
            .animation(
                allowsTransition
                    ? (viewModel.isPressed
                        ? .easeOut(duration: spec.cardPressDownDuration)
                        : spec.cardPressReleaseAnimation)
                    : nil,
                value: viewModel.isPressed
            )
            .contentShape(Rectangle())
        } else {
            Color.clear
                .frame(
                    width: HistoryWindowPanelMetrics.cardWidth,
                    height: HistoryWindowPanelMetrics.cardHeight
                )
        }
    }
}
