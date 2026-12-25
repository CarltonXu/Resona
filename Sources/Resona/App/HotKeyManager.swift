import Carbon
import Foundation

/// Global hot key (default Option+Space) toggling voice memo capture from
/// any app, via Carbon RegisterEventHotKey — no Accessibility permission
/// needed, unlike event taps. One hot key, one callback; key choice is a
/// settings toggle for now, rebinding can come later.
final class HotKeyManager {
    var onPressed: (() -> Void)?
    var onReleased: (() -> Void)?

    private var hotKeyRef: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?

    func register(keyCode: UInt32 = UInt32(kVK_Space),
                  modifiers: UInt32 = UInt32(optionKey)) {
        unregister()
        var eventTypes = [
            EventTypeSpec(
                eventClass: OSType(kEventClassKeyboard),
                eventKind: UInt32(kEventHotKeyPressed)
            ),
            EventTypeSpec(
                eventClass: OSType(kEventClassKeyboard),
                eventKind: UInt32(kEventHotKeyReleased)
            ),
        ]
        let context = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, context in
                guard let context, let event else { return noErr }
                let manager = Unmanaged<HotKeyManager>.fromOpaque(context)
                    .takeUnretainedValue()
                let kind = GetEventKind(event)
                if kind == UInt32(kEventHotKeyPressed) {
                    DispatchQueue.main.async { manager.onPressed?() }
                } else if kind == UInt32(kEventHotKeyReleased) {
                    DispatchQueue.main.async { manager.onReleased?() }
                }
                return noErr
            },
            eventTypes.count,
            &eventTypes,
            context,
            &handlerRef
        )
        let hotKeyID = EventHotKeyID(signature: OSType(0x52534E41), id: 1) // "RSNA"
        RegisterEventHotKey(
            keyCode,
            modifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &hotKeyRef
        )
    }

    func unregister() {
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
            self.hotKeyRef = nil
        }
        if let handlerRef {
            RemoveEventHandler(handlerRef)
            self.handlerRef = nil
        }
    }
}
