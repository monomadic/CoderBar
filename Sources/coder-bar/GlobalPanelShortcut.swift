import Carbon

/// The panel chord fires on release. The temporary hover shortcut fires on press.
@MainActor
final class GlobalPanelShortcut {
    private let identifier: EventHotKeyID
    private let slash: Bool
    private var hotKey: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private let toggle: () -> Void

    init(slash: Bool = false, toggle: @escaping () -> Void) {
        self.slash = slash
        identifier = EventHotKeyID(signature: 0x43426172, id: slash ? 2 : 1)
        self.toggle = toggle
    }

    func register() -> OSStatus {
        guard hotKey == nil else { return noErr }
        let target = GetApplicationEventTarget()
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                 eventKind: UInt32(slash ? kEventHotKeyPressed : kEventHotKeyReleased))
        let status = InstallEventHandler(target, { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            var id = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                           EventParamType(typeEventHotKeyID), nil,
                                           MemoryLayout<EventHotKeyID>.size, nil, &id)
            guard status == noErr else { return status }
            return MainActor.assumeIsolated {
                let shortcut = Unmanaged<GlobalPanelShortcut>.fromOpaque(context).takeUnretainedValue()
                guard id.signature == shortcut.identifier.signature,
                      id.id == shortcut.identifier.id else { return OSStatus(eventNotHandledErr) }
                shortcut.toggle()
                return noErr
            }
        }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), &handler)
        guard status == noErr else { return status }
        let registration = RegisterEventHotKey(UInt32(slash ? kVK_ANSI_Slash : kVK_Space), slash ? 0 : UInt32(controlKey | optionKey),
                                              identifier, target, OptionBits(kEventHotKeyExclusive), &hotKey)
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
