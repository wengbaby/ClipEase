import AppKit
import Foundation
import Testing
@testable import ClipEase

@Test @MainActor func timedPausePublishesPresetAndCountdown() {
    let defaults = UserDefaults(suiteName: "RecordingControllerTests.timedPause")!
    defaults.removePersistentDomain(forName: "RecordingControllerTests.timedPause")
    defer { defaults.removePersistentDomain(forName: "RecordingControllerTests.timedPause") }

    let controller = RecordingController(userDefaults: defaults)
    controller.pause(for: 15 * 60, preset: .fifteenMinutes)

    #expect(controller.isPaused)
    #expect(controller.activePausePreset == .fifteenMinutes)
    #expect(controller.pauseCountdownText == "00:15:00")
    #expect(controller.pauseMenuPrimaryTitle().hasSuffix(" · 00:15:00"))

    controller.setPaused(false)
}

@Test @MainActor func hourlyPauseUsesHourMinuteSecondCountdown() {
    let defaults = UserDefaults(suiteName: "RecordingControllerTests.hourlyPause")!
    defaults.removePersistentDomain(forName: "RecordingControllerTests.hourlyPause")
    defer { defaults.removePersistentDomain(forName: "RecordingControllerTests.hourlyPause") }

    let controller = RecordingController(userDefaults: defaults)
    controller.pause(for: 60 * 60, preset: .oneHour)

    #expect(controller.activePausePreset == .oneHour)
    #expect(controller.pauseCountdownText == "01:00:00")
    controller.setPaused(false)
}

@Test @MainActor func pauseMenuCountdownUpdatesWhileOpenAndStopsOnClose() async {
    let suiteName = "RecordingControllerTests.pauseMenuCountdown"
    let defaults = UserDefaults(suiteName: suiteName)!
    defaults.removePersistentDomain(forName: suiteName)
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let recordingController = RecordingController(userDefaults: defaults)
    recordingController.pause(for: 10, preset: nil)
    defer { recordingController.setPaused(false) }

    let menu = NSMenu()
    let item = NSMenuItem(title: "stale", action: nil, keyEquivalent: "")
    let delegate = PauseMenuCountdownController(
        item: item,
        recordingController: recordingController,
        action: {}
    )
    menu.delegate = delegate
    menu.addItem(item)

    delegate.menuWillOpen(menu)
    let initialTitle = item.title
    #expect(initialTitle != "stale")
    #expect(initialTitle.contains("00:00:"))

    // 等待 Timer 在 RunLoop.main 上触发一次以上，验证倒计时真实递减。
    try? await Task.sleep(nanoseconds: 1_250_000_000)
    let updatedTitle = item.title
    #expect(updatedTitle != initialTitle)

    delegate.menuDidClose(menu)
    let afterCloseTitle = item.title
    try? await Task.sleep(nanoseconds: 1_150_000_000)
    #expect(item.title == afterCloseTitle)
}

@Test @MainActor func resumeIfPauseExpiredResumesImmediatelyWhenPastEndDate() {
    let suiteName = "RecordingControllerTests.resumeIfPauseExpired"
    let defaults = UserDefaults(suiteName: suiteName)!
    defaults.removePersistentDomain(forName: suiteName)
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let controller = RecordingController(userDefaults: defaults)
    controller.pause(for: 60, preset: nil)
    #expect(controller.isPaused)

    #expect(!controller.resumeIfPauseExpired(now: Date()))
    #expect(controller.isPaused)

    let future = Date().addingTimeInterval(120)
    #expect(controller.resumeIfPauseExpired(now: future))
    #expect(!controller.isPaused)
    #expect(controller.pauseEndsAt == nil)
}

@Test @MainActor func pauseWithExtremeIntervalDoesNotOverflow() {
    let suiteName = "RecordingControllerTests.extremeInterval"
    let defaults = UserDefaults(suiteName: suiteName)!
    defaults.removePersistentDomain(forName: suiteName)
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let controller = RecordingController(userDefaults: defaults)
    controller.pause(for: TimeInterval.greatestFiniteMagnitude / 2, preset: nil)
    #expect(controller.isPaused)
    controller.setPaused(false)
}
