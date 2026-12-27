import Carbon
import Foundation

/// Hot key identifier namespace for Carbon RegisterEventHotKey.
enum AppHotKeySlot: UInt32, CaseIterable {
    case memo = 1
    case petSummon = 2
}

/// Global hot keys registered via Carbon RegisterEventHotKey (no
/// Accessibility permission needed, unlike event taps). Supports multiple
/// independent slots (memo capture + instant pet summon/re-attach) via one
/// event handler.
final class HotKeyManager {
    struct Callbacks {
        var onPressed: (() -> Void)?
        var onReleased: (() -> Void)?
    }

    private var slots: [AppHotKeySlot: EventHotKeyRef] = [:]
    private var callbacks: [AppHotKeySlot: Callbacks] = [:]
    private var handlerRef: EventHandlerRef?
    private static let signature: OSType = 0x52534E41 // "RSNA"

    func setCallbacks(
        for slot: AppHotKeySlot,
        onPressed: (() -> Void)?,
        onReleased: (() -> Void)? = nil
    ) {
        callbacks[slot] = Callbacks(onPressed: onPressed, onReleased: onReleased)
    }

    func register(
        slot: AppHotKeySlot,
        keyCode: UInt32,
        modifiers: UInt32
    ) {
        unregister(slot: slot)
        installHandlerIfNeeded()
        let hotKeyID = EventHotKeyID(signature: Self.signature, id: slot.rawValue)
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            keyCode,
            modifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &ref
        )
        if status == noErr, let ref {
            slots[slot] = ref
        }
    }

    func unregister(slot: AppHotKeySlot) {
        if let ref = slots.removeValue(forKey: slot) {
            UnregisterEventHotKey(ref)
        }
    }

    func unregisterAll() {
        for (_, ref) in slots {
            UnregisterEventHotKey(ref)
        }
        slots.removeAll()
        if let handlerRef {
            RemoveEventHandler(handlerRef)
            self.handlerRef = nil
        }
    }

    private func installHandlerIfNeeded() {
        guard handlerRef == nil else { return }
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
                var hkID = EventHotKeyID()
                let err = GetEventParameter(
                    event,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hkID
                )
                guard err == noErr,
                      let slot = AppHotKeySlot(rawValue: hkID.id) else {
                    return noErr
                }
                let manager = Unmanaged<HotKeyManager>.fromOpaque(context)
                    .takeUnretainedValue()
                let kind = GetEventKind(event)
                if kind == UInt32(kEventHotKeyPressed) {
                    DispatchQueue.main.async {
                        manager.callbacks[slot]?.onPressed?()
                    }
                } else if kind == UInt32(kEventHotKeyReleased) {
                    DispatchQueue.main.async {
                        manager.callbacks[slot]?.onReleased?()
                    }
                }
                return noErr
            },
            eventTypes.count,
            &eventTypes,
            context,
            &handlerRef
        )
    }

    deinit {
        unregisterAll()
    }
}
