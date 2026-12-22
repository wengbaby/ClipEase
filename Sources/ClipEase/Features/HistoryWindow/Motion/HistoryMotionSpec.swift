import AppKit
import QuartzCore
import SwiftUI

struct HistoryMotionCurve: Equatable, Sendable {
    let c1x: Float
    let c1y: Float
    let c2x: Float
    let c2y: Float

    var timingFunction: CAMediaTimingFunction {
        CAMediaTimingFunction(controlPoints: c1x, c1y, c2x, c2y)
    }

    func swiftUIAnimation(duration: TimeInterval) -> Animation {
        .timingCurve(Double(c1x), Double(c1y), Double(c2x), Double(c2y), duration: duration)
    }

    static let easeOutExpo = HistoryMotionCurve(c1x: 0.16, c1y: 1.0, c2x: 0.30, c2y: 1.0)
    static let easeOutCrisp = HistoryMotionCurve(c1x: 0.20, c1y: 0.90, c2x: 0.25, c2y: 1.0)
    static let easeInExit = HistoryMotionCurve(c1x: 0.32, c1y: 0.0, c2x: 0.67, c2y: 0.0)
    static let easeInPreviewExit = HistoryMotionCurve(c1x: 0.36, c1y: 0.0, c2x: 0.66, c2y: 1.0)
    static let springRailShift = HistoryMotionCurve(c1x: 0.22, c1y: 1.08, c2x: 0.36, c2y: 1.0)
    static let standardEaseOut = HistoryMotionCurve(c1x: 0.0, c1y: 0.0, c2x: 0.58, c2y: 1.0)
}

struct HistoryMotionSpring: Equatable, Sendable {
    let mass: Double
    let stiffness: Double
    let damping: Double
    let duration: TimeInterval
    let bounce: Double

    func makeCASpringAnimation(keyPath: String) -> CASpringAnimation {
        let animation = CASpringAnimation(keyPath: keyPath)
        animation.mass = CGFloat(mass)
        animation.stiffness = CGFloat(stiffness)
        animation.damping = CGFloat(damping)
        animation.initialVelocity = 0
        animation.duration = max(duration, animation.settlingDuration)
        return animation
    }

    var swiftUIAnimation: Animation {
        if #available(macOS 14.0, *) {
            return .spring(duration: duration, bounce: bounce)
        }
        return .interpolatingSpring(mass: mass, stiffness: stiffness, damping: damping)
    }
}

struct HistoryMotionSpec: Equatable, Sendable {
    let effectiveStyle: AppearanceMotionStyle
    let isReducedMotion: Bool

    // MARK: - 主窗口展开 / 收起
    let panelOpenBackdropDuration: TimeInterval
    let panelOpenBackdropCurve: HistoryMotionCurve
    let panelOpenOpacityDuration: TimeInterval
    let panelOpenInitialOpacity: Float
    let panelOpenContentSpring: HistoryMotionSpring?
    let panelOpenContentOvershootStartY: CGFloat
    let panelCloseDuration: TimeInterval
    let panelCloseCurve: HistoryMotionCurve
    let panelUsesSlideTranslation: Bool

    // MARK: - 卡片轨道离散操作（删 / 移 / 置顶 / 实时新增）
    let cardDeleteItemDuration: TimeInterval
    let cardDeleteScale: CGFloat
    let cardDeleteLiftY: CGFloat
    let cardRailReflowDuration: TimeInterval
    let cardRailReflowCurve: HistoryMotionCurve
    let cardInsertOffsetX: CGFloat
    let cardInsertScale: CGFloat
    let cardEntranceSheenDuration: TimeInterval

    // MARK: - 预览窗口展开 / 收起 / 切卡 / OCR / 独立窗
    let previewOpenDuration: TimeInterval
    let previewOpenSpring: HistoryMotionSpring?
    let previewOpenCurve: HistoryMotionCurve
    let previewOpenInitialScale: CGFloat
    let previewOpenInitialOffsetY: CGFloat
    let previewCloseDuration: TimeInterval
    let previewCloseCurve: HistoryMotionCurve
    let previewCloseTargetScale: CGFloat
    let previewCloseTargetOffsetY: CGFloat
    let previewRepositionDuration: TimeInterval
    let previewRepositionCurve: HistoryMotionCurve
    let previewContentFadeDuration: TimeInterval
    let detachedPreviewCloseDuration: TimeInterval
    let detachedPreviewCloseScale: CGFloat

    // MARK: - 搜索栏与自动联想面板
    let searchExpandDuration: TimeInterval
    let searchExpandSpring: HistoryMotionSpring?
    let searchCollapseDuration: TimeInterval
    let searchFieldSlideOffsetX: CGFloat
    let searchControlTransitionDuration: TimeInterval
    let suggestionShowDuration: TimeInterval
    let suggestionShowOffsetY: CGFloat
    let suggestionShowScale: CGFloat
    let suggestionHideDuration: TimeInterval
    let suggestionResizeDuration: TimeInterval

    // MARK: - 全局 Toast
    let toastEnterDuration: TimeInterval
    let toastEnterSpring: HistoryMotionSpring?
    let toastEnterScale: CGFloat
    let toastEnterOffsetY: CGFloat
    let toastExitDuration: TimeInterval
    let toastExitScale: CGFloat

    // MARK: - 卡片微反馈与按钮
    let cardPressScale: Double
    let cardPressDownDuration: TimeInterval
    let cardPressReleaseDuration: TimeInterval
    let cardFocusTransitionDuration: TimeInterval
    let cardShortcutBadgeDuration: TimeInterval
    let cardShortcutBadgeHiddenScale: CGFloat
    let buttonPressScale: Double
    let buttonHoverScale: Double
    let buttonHoverDuration: TimeInterval
    let buttonPressDownDuration: TimeInterval
    let buttonPressReleaseDuration: TimeInterval

    // MARK: - 分组、空状态、滚轮与拖拽
    let groupSelectionDuration: TimeInterval
    let groupTrackScrollDuration: TimeInterval
    let emptyStateFadeDuration: TimeInterval
    let wheelScrollDuration: TimeInterval
    let programmaticScrollDuration: TimeInterval
    let dragPreviewResizeDuration: TimeInterval
    let dragPreviewDismissDuration: TimeInterval

    var allowsSpatialMotion: Bool {
        effectiveStyle != .minimalFade
    }

    var searchExpandAnimation: Animation {
        if let spring = searchExpandSpring {
            return spring.swiftUIAnimation
        }
        return .easeOut(duration: searchExpandDuration)
    }

    var searchCollapseAnimation: Animation {
        .easeOut(duration: searchCollapseDuration)
    }

    var previewArrowAnimation: Animation? {
        guard allowsSpatialMotion else {
            return nil
        }
        return previewRepositionCurve.swiftUIAnimation(duration: previewRepositionDuration)
    }

    var cardPressReleaseAnimation: Animation {
        if effectiveStyle == .springGlass {
            return HistoryMotionSpring(
                mass: 1,
                stiffness: 420,
                damping: 24,
                duration: cardPressReleaseDuration,
                bounce: 0.14
            ).swiftUIAnimation
        }
        return .easeOut(duration: cardPressReleaseDuration)
    }

    var buttonPressReleaseAnimation: Animation {
        if effectiveStyle == .springGlass {
            return HistoryMotionSpring(
                mass: 1,
                stiffness: 460,
                damping: 24,
                duration: buttonPressReleaseDuration,
                bounce: 0.14
            ).swiftUIAnimation
        }
        return .easeOut(duration: buttonPressReleaseDuration)
    }

    static func resolve(
        style: AppearanceMotionStyle,
        reduceMotion: Bool
    ) -> HistoryMotionSpec {
        let effectiveStyle: AppearanceMotionStyle = reduceMotion ? .minimalFade : style
        switch effectiveStyle {
        case .springGlass:
            return springGlassSpec
        case .crispNative:
            return crispNativeSpec
        case .minimalFade:
            return minimalFadeSpec(isReducedMotion: reduceMotion)
        }
    }

    @MainActor
    static var current: HistoryMotionSpec {
        resolve(
            style: AppearanceSettings.shared.motionStyle,
            reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        )
    }

    private static let springGlassSpec = HistoryMotionSpec(
        effectiveStyle: .springGlass,
        isReducedMotion: false,
        panelOpenBackdropDuration: 0.24,
        panelOpenBackdropCurve: .easeOutExpo,
        panelOpenOpacityDuration: 0.09,
        panelOpenInitialOpacity: 0.25,
        panelOpenContentSpring: HistoryMotionSpring(
            mass: 1,
            stiffness: 340,
            damping: 23,
            duration: 0.26,
            bounce: 0.14
        ),
        panelOpenContentOvershootStartY: -16,
        panelCloseDuration: 0.17,
        panelCloseCurve: .easeInExit,
        panelUsesSlideTranslation: true,
        cardDeleteItemDuration: 0.16,
        cardDeleteScale: 0.88,
        cardDeleteLiftY: 14,
        cardRailReflowDuration: 0.26,
        cardRailReflowCurve: .springRailShift,
        cardInsertOffsetX: -24,
        cardInsertScale: 0.92,
        cardEntranceSheenDuration: 0.75,
        previewOpenDuration: 0.28,
        previewOpenSpring: HistoryMotionSpring(
            mass: 1,
            stiffness: 320,
            damping: 22,
            duration: 0.28,
            bounce: 0.14
        ),
        previewOpenCurve: .easeOutExpo,
        previewOpenInitialScale: 0.86,
        previewOpenInitialOffsetY: -10,
        previewCloseDuration: 0.16,
        previewCloseCurve: .easeInPreviewExit,
        previewCloseTargetScale: 0.90,
        previewCloseTargetOffsetY: -6,
        previewRepositionDuration: 0.18,
        previewRepositionCurve: .easeOutCrisp,
        previewContentFadeDuration: 0.14,
        detachedPreviewCloseDuration: 0.15,
        detachedPreviewCloseScale: 0.95,
        searchExpandDuration: 0.26,
        searchExpandSpring: HistoryMotionSpring(
            mass: 1,
            stiffness: 360,
            damping: 24,
            duration: 0.26,
            bounce: 0.12
        ),
        searchCollapseDuration: 0.18,
        searchFieldSlideOffsetX: -8,
        searchControlTransitionDuration: 0.15,
        suggestionShowDuration: 0.16,
        suggestionShowOffsetY: 6,
        suggestionShowScale: 0.97,
        suggestionHideDuration: 0.11,
        suggestionResizeDuration: 0.12,
        toastEnterDuration: 0.18,
        toastEnterSpring: HistoryMotionSpring(
            mass: 1,
            stiffness: 400,
            damping: 24,
            duration: 0.18,
            bounce: 0.12
        ),
        toastEnterScale: 0.94,
        toastEnterOffsetY: -10,
        toastExitDuration: 0.13,
        toastExitScale: 0.96,
        cardPressScale: 0.975,
        cardPressDownDuration: 0.09,
        cardPressReleaseDuration: 0.18,
        cardFocusTransitionDuration: 0.12,
        cardShortcutBadgeDuration: 0.12,
        cardShortcutBadgeHiddenScale: 0.85,
        buttonPressScale: 0.96,
        buttonHoverScale: 1.015,
        buttonHoverDuration: 0.10,
        buttonPressDownDuration: 0.08,
        buttonPressReleaseDuration: 0.16,
        groupSelectionDuration: 0.14,
        groupTrackScrollDuration: 0.18,
        emptyStateFadeDuration: 0.14,
        wheelScrollDuration: 0.13,
        programmaticScrollDuration: 0.26,
        dragPreviewResizeDuration: 0.10,
        dragPreviewDismissDuration: 0.10
    )

    private static let crispNativeSpec = HistoryMotionSpec(
        effectiveStyle: .crispNative,
        isReducedMotion: false,
        panelOpenBackdropDuration: 0.19,
        panelOpenBackdropCurve: .easeOutExpo,
        panelOpenOpacityDuration: 0.07,
        panelOpenInitialOpacity: 0.40,
        panelOpenContentSpring: nil,
        panelOpenContentOvershootStartY: 0,
        panelCloseDuration: 0.14,
        panelCloseCurve: .easeInExit,
        panelUsesSlideTranslation: true,
        cardDeleteItemDuration: 0.13,
        cardDeleteScale: 0.92,
        cardDeleteLiftY: 0,
        cardRailReflowDuration: 0.20,
        cardRailReflowCurve: .easeOutExpo,
        cardInsertOffsetX: -16,
        cardInsertScale: 0.96,
        cardEntranceSheenDuration: 0.55,
        previewOpenDuration: 0.20,
        previewOpenSpring: nil,
        previewOpenCurve: .easeOutExpo,
        previewOpenInitialScale: 0.92,
        previewOpenInitialOffsetY: -6,
        previewCloseDuration: 0.13,
        previewCloseCurve: .easeInPreviewExit,
        previewCloseTargetScale: 0.94,
        previewCloseTargetOffsetY: -4,
        previewRepositionDuration: 0.15,
        previewRepositionCurve: .standardEaseOut,
        previewContentFadeDuration: 0.11,
        detachedPreviewCloseDuration: 0.12,
        detachedPreviewCloseScale: 0.97,
        searchExpandDuration: 0.20,
        searchExpandSpring: HistoryMotionSpring(
            mass: 1,
            stiffness: 440,
            damping: 36,
            duration: 0.20,
            bounce: 0
        ),
        searchCollapseDuration: 0.14,
        searchFieldSlideOffsetX: -4,
        searchControlTransitionDuration: 0.12,
        suggestionShowDuration: 0.13,
        suggestionShowOffsetY: 4,
        suggestionShowScale: 0.985,
        suggestionHideDuration: 0.09,
        suggestionResizeDuration: 0.10,
        toastEnterDuration: 0.14,
        toastEnterSpring: nil,
        toastEnterScale: 0.97,
        toastEnterOffsetY: -6,
        toastExitDuration: 0.11,
        toastExitScale: 0.98,
        cardPressScale: 0.985,
        cardPressDownDuration: 0.08,
        cardPressReleaseDuration: 0.13,
        cardFocusTransitionDuration: 0.10,
        cardShortcutBadgeDuration: 0.10,
        cardShortcutBadgeHiddenScale: 0.92,
        buttonPressScale: 0.975,
        buttonHoverScale: 1.01,
        buttonHoverDuration: 0.09,
        buttonPressDownDuration: 0.08,
        buttonPressReleaseDuration: 0.11,
        groupSelectionDuration: 0.12,
        groupTrackScrollDuration: 0.15,
        emptyStateFadeDuration: 0.12,
        wheelScrollDuration: 0.11,
        programmaticScrollDuration: 0.20,
        dragPreviewResizeDuration: 0.08,
        dragPreviewDismissDuration: 0.08
    )

    private static func minimalFadeSpec(isReducedMotion: Bool) -> HistoryMotionSpec {
        HistoryMotionSpec(
            effectiveStyle: .minimalFade,
            isReducedMotion: isReducedMotion,
            panelOpenBackdropDuration: 0.11,
            panelOpenBackdropCurve: .standardEaseOut,
            panelOpenOpacityDuration: 0.11,
            panelOpenInitialOpacity: 0,
            panelOpenContentSpring: nil,
            panelOpenContentOvershootStartY: 0,
            panelCloseDuration: 0.09,
            panelCloseCurve: .standardEaseOut,
            panelUsesSlideTranslation: false,
            cardDeleteItemDuration: 0.10,
            cardDeleteScale: 1,
            cardDeleteLiftY: 0,
            cardRailReflowDuration: 0.11,
            cardRailReflowCurve: .standardEaseOut,
            cardInsertOffsetX: 0,
            cardInsertScale: 1,
            cardEntranceSheenDuration: 0,
            previewOpenDuration: 0.11,
            previewOpenSpring: nil,
            previewOpenCurve: .standardEaseOut,
            previewOpenInitialScale: 1,
            previewOpenInitialOffsetY: 0,
            previewCloseDuration: 0.09,
            previewCloseCurve: .standardEaseOut,
            previewCloseTargetScale: 1,
            previewCloseTargetOffsetY: 0,
            previewRepositionDuration: 0,
            previewRepositionCurve: .standardEaseOut,
            previewContentFadeDuration: 0.09,
            detachedPreviewCloseDuration: 0.09,
            detachedPreviewCloseScale: 1,
            searchExpandDuration: 0.11,
            searchExpandSpring: nil,
            searchCollapseDuration: 0.11,
            searchFieldSlideOffsetX: 0,
            searchControlTransitionDuration: 0.09,
            suggestionShowDuration: 0.09,
            suggestionShowOffsetY: 0,
            suggestionShowScale: 1,
            suggestionHideDuration: 0.09,
            suggestionResizeDuration: 0,
            toastEnterDuration: 0.10,
            toastEnterSpring: nil,
            toastEnterScale: 1,
            toastEnterOffsetY: 0,
            toastExitDuration: 0.09,
            toastExitScale: 1,
            cardPressScale: 1,
            cardPressDownDuration: 0.06,
            cardPressReleaseDuration: 0.08,
            cardFocusTransitionDuration: 0.08,
            cardShortcutBadgeDuration: 0.08,
            cardShortcutBadgeHiddenScale: 1,
            buttonPressScale: 1,
            buttonHoverScale: 1,
            buttonHoverDuration: 0.08,
            buttonPressDownDuration: 0.06,
            buttonPressReleaseDuration: 0.08,
            groupSelectionDuration: 0.09,
            groupTrackScrollDuration: 0,
            emptyStateFadeDuration: 0.09,
            wheelScrollDuration: 0,
            programmaticScrollDuration: 0,
            dragPreviewResizeDuration: 0,
            dragPreviewDismissDuration: 0
        )
    }
}
