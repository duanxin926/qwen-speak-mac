import Carbon
import Foundation
import QwenSpeakCore

/// Registers a system-wide macOS Carbon hotkey (`RegisterEventHotKey`) without requiring
/// invasive Input Monitoring permissions. Default is Option + R (`⌥R`), hot-swappable at runtime.
@MainActor
final class HotkeyManager {
    private static let signature: OSType = 0x51575350 // "QWSP"
    private static let hotKeyIDValue: UInt32 = 1

    private static var sharedHandler: (@MainActor () -> Void)?

    private var eventHandlerRef: EventHandlerRef?
    private var hotKeyRef: EventHotKeyRef?
    private(set) var currentDescriptor: HotkeyDescriptor = .defaultShortcut

    var onHotkeyPressed: (@MainActor () -> Void)? {
        didSet {
            Self.sharedHandler = onHotkeyPressed
        }
    }

    init() {
        installEventHandler()
    }

    @discardableResult
    func register(_ descriptor: HotkeyDescriptor) -> Bool {
        unregisterCurrentHotKey()
        currentDescriptor = descriptor

        let hkID = EventHotKeyID(signature: Self.signature, id: Self.hotKeyIDValue)
        var newRef: EventHotKeyRef?
        let status = RegisterEventHotKey(
            descriptor.keyCode,
            descriptor.carbonModifiers,
            hkID,
            GetApplicationEventTarget(),
            0,
            &newRef
        )
        if status == noErr, let newRef {
            hotKeyRef = newRef
            return true
        }
        return false
    }

    func unregister() {
        unregisterCurrentHotKey()
        if let handlerRef = eventHandlerRef {
            RemoveEventHandler(handlerRef)
            eventHandlerRef = nil
        }
    }

    private func unregisterCurrentHotKey() {
        if let ref = hotKeyRef {
            UnregisterEventHotKey(ref)
            hotKeyRef = nil
        }
    }

    private func installEventHandler() {
        var eventSpec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )

        let callback: EventHandlerUPP = { _, eventRef, _ -> OSStatus in
            guard let eventRef else { return OSStatus(eventNotHandledErr) }
            var hkID = EventHotKeyID()
            let err = GetEventParameter(
                eventRef,
                EventParamName(kEventParamDirectObject),
                EventParamType(typeEventHotKeyID),
                nil,
                MemoryLayout<EventHotKeyID>.size,
                nil,
                &hkID
            )
            if err == noErr && hkID.signature == HotkeyManager.signature && hkID.id == HotkeyManager.hotKeyIDValue {
                Task { @MainActor in
                    HotkeyManager.sharedHandler?()
                }
                return noErr
            }
            return OSStatus(eventNotHandledErr)
        }

        InstallEventHandler(
            GetApplicationEventTarget(),
            callback,
            1,
            &eventSpec,
            nil,
            &eventHandlerRef
        )
    }
}
