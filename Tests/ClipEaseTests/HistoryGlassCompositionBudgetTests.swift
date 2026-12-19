import Foundation
import Testing
@testable import ClipEase

@Test func nativeGlassCompositionEnforcesNoCardGlassOnGlass() {
    let composition = HistoryGlassSceneComposition(
        environment: nativeGlassEnvironment(),
        renderedCardCount: 20,
        selectedCardCount: 1,
        cardStyle: .liquidGlass
    )

    #expect(composition.panelNativeGlassSurfaceCount == 1)
    #expect(composition.controlsNativeGlassSurfaceCount == 1)
    #expect(composition.cardNativeGlassSurfaceCount == 0)
    #expect(composition.nativeGlassSurfaceCount == 2)
    #expect(composition.isWithinBudget)
}

@Test func nativeGlassCompositionKeepsZeroCardSurfacesForNonLiquidStyle() {
    let composition = HistoryGlassSceneComposition(
        environment: nativeGlassEnvironment(),
        renderedCardCount: 20,
        selectedCardCount: 1,
        cardStyle: .regular
    )

    #expect(composition.cardNativeGlassSurfaceCount == 0)
    #expect(composition.nativeGlassSurfaceCount == 2)
    #expect(composition.isWithinBudget)
}

@Test func compatibilityGlassCompositionCountsBackdropInsteadOfNativeSurfaces() {
    let composition = HistoryGlassSceneComposition(
        environment: nativeGlassEnvironment(supportsNativeGlass: false),
        renderedCardCount: 20,
        selectedCardCount: 1,
        cardStyle: .liquidGlass
    )

    #expect(composition.panelBackdropCount == 1)
    #expect(composition.controlsBackdropCount == 0)
    #expect(composition.nativeGlassSurfaceCount == 0)
    #expect(composition.actualGlassSurfaceCount == 1)
    #expect(composition.isWithinBudget)
}

private func nativeGlassEnvironment(supportsNativeGlass: Bool = true) -> HistoryGlassEnvironment {
    HistoryGlassEnvironment(
        supportsNativeGlass: supportsNativeGlass,
        reduceTransparency: false,
        reduceMotion: false,
        increaseContrast: false,
        isDarkMode: false,
        isWindowActive: true
    )
}
