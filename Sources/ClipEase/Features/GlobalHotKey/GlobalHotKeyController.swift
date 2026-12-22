import Carbon
import Combine
import Foundation

@MainActor
final class GlobalHotKeyController {
    private static let hotKeySignature: OSType = fourCharacterCode("CLPE")
    private static weak var activeController: GlobalHotKeyController?

    private weak var historyWindowController: HistoryWindowController?
    private let shortcutSettings: GlobalShortcutSettings
    private let carbonHandles = GlobalHotKeyCarbonHandles()
    private var shortcutCancellable: AnyCancellable?

    init(
        historyWindowController: HistoryWindowController,
        shortcutSettings: GlobalShortcutSettings
    ) {
        self.historyWindowController = historyWindowController
        self.shortcutSettings = shortcutSettings
    }

    deinit {
        carbonHandles.unregisterAll()
    }

    func start() {
        Self.activeController = self
        installEventHandlerIfNeeded()
        registerHotKey()
        shortcutCancellable = shortcutSettings.$shortcut
            .dropFirst()
            .sink { [weak self] _ in
                Task { @MainActor in
                    self?.reregisterHotKey()
                }
            }
    }

    func stop() {
        carbonHandles.unregisterAll()
        shortcutSettings.setRegistrationFailureReason(nil)
        shortcutCancellable = nil
    }

    private func installEventHandlerIfNeeded() {
        guard !carbonHandles.hasEventHandler else {
            return
        }

        var eventSpec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        var installedRef: EventHandlerRef?
        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            Self.hotKeyHandler,
            1,
            &eventSpec,
            nil,
            &installedRef
        )
        carbonHandles.setEventHandler(installedRef)

        if status != noErr {
            NSLog("ClipEase failed to install global hotkey handler: \(status)")
            shortcutSettings.setRegistrationFailureReason(L("全局快捷键监听注册失败"))
        }
    }

    private func registerHotKey() {
        guard !carbonHandles.hasHotKey else {
            return
        }

        let hotKeyID = EventHotKeyID(
            signature: Self.hotKeySignature,
            id: 1
        )
        let shortcut = shortcutSettings.shortcut
        var installedHotKey: EventHotKeyRef?
        let status = RegisterEventHotKey(
            UInt32(shortcut.keyCode),
            shortcut.modifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &installedHotKey
        )
        carbonHandles.setHotKey(installedHotKey)

        if status != noErr {
            NSLog("ClipEase failed to register \(shortcut.displayText) hotkey: \(status)")
            shortcutSettings.setRegistrationFailureReason(
                L("快捷键 \(shortcut.displayText) 可能已被其他应用占用")
            )
        } else {
            shortcutSettings.setRegistrationFailureReason(nil)
        }
    }

    private func unregisterHotKey() {
        carbonHandles.unregisterHotKey()
    }

    private func reregisterHotKey() {
        unregisterHotKey()
        registerHotKey()
    }

    static func matchesRegisteredHotKey(_ hotKeyID: EventHotKeyID) -> Bool {
        hotKeyID.signature == hotKeySignature && hotKeyID.id == 1
    }

    private static let hotKeyHandler: EventHandlerUPP = { _, eventRef, _ in
        guard let eventRef else {
            return OSStatus(eventNotHandledErr)
        }

        var hotKeyID = EventHotKeyID()
        let status = GetEventParameter(
            eventRef,
            EventParamName(kEventParamDirectObject),
            EventParamType(typeEventHotKeyID),
            nil,
            MemoryLayout<EventHotKeyID>.size,
            nil,
            &hotKeyID
        )
        guard status == noErr, matchesRegisteredHotKey(hotKeyID) else {
            return OSStatus(eventNotHandledErr)
        }

        Task { @MainActor in
            activeController?.historyWindowController?.toggle()
        }
        return noErr
    }

    private static func fourCharacterCode(_ string: String) -> OSType {
        string.utf8.reduce(0) { partialResult, character in
            (partialResult << 8) + OSType(character)
        }
    }
}

private final class GlobalHotKeyCarbonHandles: @unchecked Sendable {
    private let lock = NSLock()
    private var hotKeyRef: EventHotKeyRef?
    private var eventHandlerRef: EventHandlerRef?

    var hasHotKey: Bool {
        lock.withLock { hotKeyRef != nil }
    }

    var hasEventHandler: Bool {
        lock.withLock { eventHandlerRef != nil }
    }

    func setHotKey(_ ref: EventHotKeyRef?) {
        lock.withLock { hotKeyRef = ref }
    }

    func setEventHandler(_ ref: EventHandlerRef?) {
        lock.withLock { eventHandlerRef = ref }
    }

    func unregisterHotKey() {
        let ref = lock.withLock { () -> EventHotKeyRef? in
            defer { hotKeyRef = nil }
            return hotKeyRef
        }
        if let ref {
            UnregisterEventHotKey(ref)
        }
    }

    func unregisterAll() {
        let (hotKey, handler) = lock.withLock { () -> (EventHotKeyRef?, EventHandlerRef?) in
            defer {
                hotKeyRef = nil
                eventHandlerRef = nil
            }
            return (hotKeyRef, eventHandlerRef)
        }
        if let hotKey {
            UnregisterEventHotKey(hotKey)
        }
        if let handler {
            RemoveEventHandler(handler)
        }
    }
}
