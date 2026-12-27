import Carbon.HIToolbox
import Foundation

/// Global shortcuts via Carbon (no Accessibility permission needed).
final class HotKeys {
    nonisolated(unsafe) static var handlers: [UInt32: () -> Void] = [:]
    private var refs: [EventHotKeyRef?] = []
    private var installed = false

    func register(keyCode: Int, modifiers: Int, id: UInt32, _ action: @escaping () -> Void) {
        if !installed {
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, ev, _ in
                var hk = EventHotKeyID()
                GetEventParameter(ev, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                                  MemoryLayout<EventHotKeyID>.size, nil, &hk)
                DispatchQueue.main.async { HotKeys.handlers[hk.id]?() }
                return noErr
            }, 1, &spec, nil, nil)
            installed = true
        }
        Self.handlers[id] = action
        var ref: EventHotKeyRef?
        RegisterEventHotKey(UInt32(keyCode), UInt32(modifiers), EventHotKeyID(signature: OSType(0x4D524543), id: id),
                            GetApplicationEventTarget(), 0, &ref)
        refs.append(ref)
    }

    /// Drops every shortcut registered so far (before registering changed ones).
    func unregisterAll() {
        for r in refs { if let r { UnregisterEventHotKey(r) } }
        refs = []
        Self.handlers = [:]
    }
}
