import SwiftUI
import AppKit

extension HistoryWindowView {
    @ViewBuilder
    var historyRail: some View {
        let isCardFocusActive = HistoryCardFocusPolicy.isCardFocusActive(
            selectedItemID: selectedItemID,
            isSearchFieldFocused: isSearchFocused || inputState.isTextInputFocusedSnapshot,
            searchHasHandedOffFocusToCard: searchUIState.hasHandedOffFocusToCard
        )
        let groupAppearanceByID = Dictionary(
            uniqueKeysWithValues: store.groups.map { group in
                (
                    group.id,
                    HistoryCardGroupAppearance(
                        iconName: group.iconName,
                        colorHex: group.colorHex
                    )
                )
            }
        )
        let input = HistoryCardRailSnapshotInput(
            items: renderedItems,
            appliedSearchQuery: appliedSearchQuery,
            selectedItemID: selectedItemID,
            isCardFocusActive: isCardFocusActive,
            isShortcutOverlayVisible: isShortcutOverlayVisible,
            glassEnvironment: glassEnvironment,
            cardStyle: appearanceSettings.cardStyle,
            groupAppearanceByID: groupAppearanceByID,
            isSearchActive: isSearchActive,
            isOpenAnimationActive: inputState.isOpenAnimationActiveSnapshot,
            latestItemEntranceSheenDuration: latestItemEntranceSheenDuration,
            motionSpec: motionSpec,
            mutationToken: railMutationToken
        )
        let callbacks = HistoryCardRailCallbacks(
            onClick: { item in
                selectCardForPrimaryClick(item)
            },
            onDoubleClick: { item in
                blurSearchFieldForCardInteraction()
                pasteItem(item.id)
            },
            onPreview: { item in
                showPreview(item.id)
            },
            onRightMouseDown: { item in
                selectCardForContextMenu(item)
            },
            onMenu: { item in
                cardMenu(for: item)
            },
            onFileDragStatus: showStatus,
            onHoverChanged: { id, isHovered in
                setCardHover(id, isHovered: isHovered)
            },
            onPressChanged: { id, isPressed in
                setCardPress(id, isPressed: isPressed)
            },
            onMouseExitedWindow: closeWindowForCardDrag,
            onScrollViewBound: {
                handleCardRailScrollViewBound()
            },
            onVisibleRangeChanged: { range in
                handleHistoryRailVisibleRangeChanged(range)
            },
            onAnchorProviderReady: { provider in
                registerRailAnchorProvider(provider)
            }
        )

        HistoryCardRailRepresentable(
            input: input,
            interactionStore: cardRailInteractionStore,
            callbacks: callbacks
        )
        .frame(height: HistoryCardRailLayout.expectedRailHeight)
    }
}
