import Carbon

/// Register a single chord with the window server. Handling release gives one
/// toggle per keystroke even if the user holds Space long enough to repeat.
@MainActor
final class GlobalPanelShortcut {
    private static let identifier = EventHotKeyID(signature: 0x43426172, id: 1) // CBar
    private var hotKey: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private let toggle: () -> Void

    init(toggle: @escaping () -> Void) {
        self.toggle = toggle
    }

    func register() -> OSStatus {
        guard hotKey == nil else { return noErr }
        let target = GetApplicationEventTarget()
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                 eventKind: UInt32(kEventHotKeyReleased))
        let status = InstallEventHandler(target, { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            var id = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                           EventParamType(typeEventHotKeyID), nil,
                                           MemoryLayout<EventHotKeyID>.size, nil, &id)
            guard status == noErr else { return status }
            return MainActor.assumeIsolated {
                guard id.signature == GlobalPanelShortcut.identifier.signature,
                      id.id == GlobalPanelShortcut.identifier.id else { return OSStatus(eventNotHandledErr) }
                Unmanaged<GlobalPanelShortcut>.fromOpaque(context).takeUnretainedValue().toggle()
                return noErr
            }
        }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), &handler)
        guard status == noErr else { return status }
        let registration = RegisterEventHotKey(UInt32(kVK_Space), UInt32(controlKey | optionKey),
                                              Self.identifier, target, OptionBits(kEventHotKeyExclusive), &hotKey)
        if registration != noErr { unregister() }
        return registration
    }

    func unregister() {
        if let hotKey { UnregisterEventHotKey(hotKey) }
        if let handler { RemoveEventHandler(handler) }
        hotKey = nil
        handler = nil
    }
}
