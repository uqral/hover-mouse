import Carbon.HIToolbox

/// Sistem genelinde klavye kısayolu. Carbon'un RegisterEventHotKey API'sini kullanır;
/// ek izin gerektirmez. Nesne serbest bırakılınca kısayol da kaldırılır.
final class HotKey {
    private var hotKeyRef: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?
    private let action: () -> Void

    /// Kısayol başka bir uygulamada kayıtlıysa nil döner.
    init?(keyCode: Int, modifiers: Int, action: @escaping () -> Void) {
        self.action = action

        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let selfPointer = Unmanaged.passUnretained(self).toOpaque()
        let installStatus = InstallEventHandler(GetApplicationEventTarget(), { _, _, userData in
            guard let userData else { return OSStatus(eventNotHandledErr) }
            Unmanaged<HotKey>.fromOpaque(userData).takeUnretainedValue().action()
            return noErr
        }, 1, &spec, selfPointer, &handlerRef)
        guard installStatus == noErr else { return nil }

        let id = EventHotKeyID(signature: OSType(0x484D_4F55), id: 1)  // 'HMOU'
        let registerStatus = RegisterEventHotKey(UInt32(keyCode), UInt32(modifiers), id,
                                                 GetApplicationEventTarget(), 0, &hotKeyRef)
        guard registerStatus == noErr else {
            if let handlerRef { RemoveEventHandler(handlerRef) }
            handlerRef = nil
            return nil
        }
    }

    deinit {
        if let hotKeyRef { UnregisterEventHotKey(hotKeyRef) }
        if let handlerRef { RemoveEventHandler(handlerRef) }
    }

    static func register(_ shortcut: KeyShortcut, action: @escaping () -> Void) -> HotKey? {
        HotKey(keyCode: shortcut.keyCode, modifiers: shortcut.modifiers, action: action)
    }
}
