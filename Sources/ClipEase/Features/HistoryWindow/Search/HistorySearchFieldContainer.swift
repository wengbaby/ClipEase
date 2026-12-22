import SwiftUI
import AppKit

extension HistoryWindowView {
    var searchField: some View {
        HStack(alignment: .center, spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(toolbarSecondaryForeground)
                .frame(width: 16, height: 24)
                .opacity(searchUIState.isFieldVisualVisible ? 1 : 0)
                .contentShape(Rectangle())
                .onTapGesture {
                    searchUIState.selectedTokenKind = nil
                    focusSearchField()
                }

            SearchTextField(
                text: $searchUIState.text,
                isFocused: $isSearchFocused,
                isComposing: $isSearchTextComposing,
                pendingComposedInputEvent: $pendingComposedSearchInputEvent,
                tokens: searchTokens,
                focusRequestID: searchFocusRequestID,
                forceTextSyncRevision: searchForceTextSyncRevision,
                searchHasHandedOffFocusToCard: searchUIState.hasHandedOffFocusToCard,
                hasSearchResult: !filteredItems.isEmpty,
                selectedTokenKind: searchUIState.selectedTokenKind,
                isSuggestionMenuVisible: tokenSuggestionState.isVisible && !searchUIState.isFilterPanelPresented,
                textColor: toolbarPrimaryNSColor,
                font: searchTypography.nsFont,
                onFocusChanged: synchronizeSearchTextFieldFocus,
                onEnterFirstResult: enterFirstSearchResultFromSearchField,
                onDeleteLastToken: handleSearchTokenBackspace,
                onRemoveToken: removeSearchToken,
                onSelectToken: selectSearchTokenKind,
                onClearAll: {
                    clearSearchTextAndFilters()
                },
                onReplaceAllWithText: replaceAllSearchWithText,
                onMoveToPreviousToken: { moveSearchTokenSelection(.left) },
                onMoveToNextToken: { moveSearchTokenSelection(.right) },
                onCancel: handleSearchCancel,
                onMoveSuggestionSelection: moveSearchTokenSuggestionSelection(delta:),
                onAcceptSuggestion: acceptHighlightedSearchTokenSuggestion,
                onDismissSuggestions: dismissSearchTokenSuggestions,
                onSuggestionContextChanged: updateSearchTokenSuggestions(trailingText:cursorUTF16:selectionLength:hasMarkedText:)
            )
            .font(searchTypography.swiftUIFont)
            .frame(maxWidth: .infinity, minHeight: 28, maxHeight: 28, alignment: .center)
            .id("search-text-field")

            Button(action: {
                clearSearchTextAndFilters()
            }) {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 12, weight: .semibold))
            }
            .buttonStyle(.plain)
            .foregroundStyle(toolbarSecondaryForeground)
            .help(L("清空搜索"))
            .scaleEffect(isSearchActive || !motionSpec.allowsSpatialMotion ? 1 : 0.85)
            .opacity(isSearchActive ? 1 : 0)
            .animation(.easeOut(duration: motionSpec.searchControlTransitionDuration), value: isSearchActive)
            .allowsHitTesting(isSearchActive)

            Button(action: toggleSearchFilterPanel) {
                Image(systemName: searchUIState.criteria.hasActiveFilters ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                    .font(.system(size: 13, weight: .semibold))
            }
            .buttonStyle(.plain)
            .foregroundStyle(searchUIState.criteria.hasActiveFilters ? Color(red: 0.18, green: 0.55, blue: 1.0) : toolbarSecondaryForeground)
            .help(L("搜索筛选"))
            .popover(isPresented: $searchUIState.isFilterPanelPresented, arrowEdge: .bottom) {
                searchFilterPanel
                    .fixedSize()
                    .background(SearchPanelWindowReader(onWindowChange: { _ in
                        refreshSearchInteractionScreenFrames()
                    }))
            }
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, minHeight: 34, maxHeight: 34)
        .background {
            RoundedRectangle(cornerRadius: searchGlassSurfaceStyle.cornerRadius + 2, style: .continuous)
                .fill(Color.white.opacity(
                    searchUIState.isFieldVisualVisible ? searchGlassSurfaceStyle.fillOpacity : 0
                ))
                .overlay {
                    RoundedRectangle(cornerRadius: searchGlassSurfaceStyle.cornerRadius + 2, style: .continuous)
                        .strokeBorder(
                            Color(red: 0.18, green: 0.55, blue: 1.0)
                                .opacity(searchUIState.isFieldVisualVisible ? 0.86 : 0),
                            lineWidth: searchUIState.isFieldVisualVisible ? 2 : 0
                        )
                }
                .contentShape(Rectangle())
                .onTapGesture {
                    searchUIState.selectedTokenKind = nil
                    focusSearchField()
                }
        }
        .background(
            SearchInteractionLiveRegion(
                isActive: searchUIState.isVisible,
                onRegister: { view in
                    SearchInteractionRegionRegistry.shared.register(view)
                },
                onUnregister: { view in
                    SearchInteractionRegionRegistry.shared.unregister(view)
                }
            )
        )
        .background(
            SearchInteractionScreenFrameReader(isActive: searchUIState.isVisible) { frame in
                if viewportState.searchControlScreenFrame != frame {
                    viewportState.searchControlScreenFrame = frame
                }
            }
        )
        .opacity(searchUIState.isFieldVisualVisible ? 1 : 0)
        .offset(x: searchUIState.isFieldVisualVisible ? 0 : motionSpec.searchFieldSlideOffsetX)
        .foregroundStyle(toolbarPrimaryForeground)
        .allowsHitTesting(searchUIState.isVisible)
    }
}
