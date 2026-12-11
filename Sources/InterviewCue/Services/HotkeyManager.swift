import Carbon
import Foundation

/// Thread-safe Carbon hotkey registration storage so `deinit` can clean up
/// `EventHotKeyRef` and `EventHandlerRef` without violating `@MainActor` isolation.
private final class CarbonHotKeyStorage: @unchecked Sendable {
    var hotKeyRefs: [EventHotKeyRef] = []
    var eventHandlerRef: EventHandlerRef?
    weak var manager: HotkeyManager?

    func handleHotKey(id: UInt32) {
        Task { @MainActor [weak self] in
            self?.manager?.dispatchHotKey(id: id)
        }
    }

    func unregister() {
        for ref in hotKeyRefs {
            UnregisterEventHotKey(ref)
        }
        hotKeyRefs.removeAll()

        if let handler = eventHandlerRef {
            RemoveEventHandler(handler)
            eventHandlerRef = nil
        }
    }

    deinit {
        unregister()
    }
}

private func interviewCueHotKeyCallback(
    _ nextHandler: EventHandlerCallRef?,
    _ event: EventRef?,
    _ userData: UnsafeMutableRawPointer?
) -> OSStatus {
    guard let event, let userData else {
        return OSStatus(eventNotHandledErr)
    }

    var hotKeyID = EventHotKeyID()
    let status = GetEventParameter(
        event,
        EventParamName(kEventParamDirectObject),
        EventParamType(typeEventHotKeyID),
        nil,
        MemoryLayout<EventHotKeyID>.size,
        nil,
        &hotKeyID
    )

    guard status == noErr, hotKeyID.signature == HotkeyManager.signature else {
        return OSStatus(eventNotHandledErr)
    }

    let storage = Unmanaged<CarbonHotKeyStorage>.fromOpaque(userData).takeUnretainedValue()
    storage.handleHotKey(id: hotKeyID.id)
    return noErr
}

/// Manages global Carbon hotkeys for toggling the floating overlay (`⌥Space`),
/// triggering an immediate answer (`⌘⇧Return`), and toggling audio listening (`⌘⇧L`).
@MainActor
public final class HotkeyManager {
    nonisolated fileprivate static let signature: OSType = 0x49435545 // 'ICUE'

    private enum HotKeyID: UInt32 {
        case toggleOverlay = 1
        case triggerAnswer = 2
        case toggleListening = 3
    }

    public var onToggleOverlay: (() -> Void)?
    public var onTriggerAnswer: (() -> Void)?
    public var onToggleListening: (() -> Void)?

    private let storage = CarbonHotKeyStorage()

    public init() {
        storage.manager = self
    }

    deinit {
        storage.unregister()
    }

    public func registerDefaultHotkeys() {
        unregisterAll()

        var eventSpec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )

        var handlerRef: EventHandlerRef?
        let userData = Unmanaged.passUnretained(storage).toOpaque()
        let installStatus = InstallEventHandler(
            GetApplicationEventTarget(),
            interviewCueHotKeyCallback,
            1,
            &eventSpec,
            userData,
            &handlerRef
        )
        guard installStatus == noErr else { return }
        storage.eventHandlerRef = handlerRef

        // ⌥Space (Option + Space, keyCode 49)
        registerHotKey(keyCode: 49, modifiers: UInt32(optionKey), id: .toggleOverlay)
        // ⌘⇧Return (Cmd + Shift + Return, keyCode 36)
        registerHotKey(keyCode: 36, modifiers: UInt32(cmdKey | shiftKey), id: .triggerAnswer)
        // ⌘⇧L (Cmd + Shift + L, keyCode 37)
        registerHotKey(keyCode: 37, modifiers: UInt32(cmdKey | shiftKey), id: .toggleListening)
    }

    public func unregisterAll() {
        storage.unregister()
    }

    private func registerHotKey(keyCode: UInt32, modifiers: UInt32, id: HotKeyID) {
        var hotKeyRef: EventHotKeyRef?
        let hotKeyID = EventHotKeyID(signature: Self.signature, id: id.rawValue)
        let status = RegisterEventHotKey(
            keyCode,
            modifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &hotKeyRef
        )
        if status == noErr, let hotKeyRef {
            storage.hotKeyRefs.append(hotKeyRef)
        }
    }

    fileprivate func dispatchHotKey(id: UInt32) {
        guard let hotKey = HotKeyID(rawValue: id) else { return }
        switch hotKey {
        case .toggleOverlay:
            onToggleOverlay?()
        case .triggerAnswer:
            onTriggerAnswer?()
        case .toggleListening:
            onToggleListening?()
        }
    }
}
