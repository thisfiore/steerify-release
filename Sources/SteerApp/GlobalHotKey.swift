import AppKit
import Carbon.HIToolbox

/// ⌃⌥N from any app: Steerify comes forward with the New request sheet open.
/// Carbon hot keys need no Accessibility permission and swallow the keystroke only for this combo.
enum GlobalHotKey {
    static let label = "⌃⌥N"
    private static var ref: EventHotKeyRef?
    private static var wheelRef: EventHotKeyRef?
    private static var handler: EventHandlerRef?

    @MainActor static func install(_ model: AppModel) {
        guard ref == nil else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var hk = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                              MemoryLayout<EventHotKeyID>.size, nil, &hk)
            let which = hk.id
            DispatchQueue.main.async { MainActor.assumeIsolated { which == 2 ? WheelPanel.shared.toggle() : GlobalHotKey.fire() } }
            return noErr
        }, 1, &spec, nil, &handler)
        let id = EventHotKeyID(signature: OSType(0x53_54_52_46), id: 1)   // 'STRF'
        RegisterEventHotKey(UInt32(kVK_ANSI_N), UInt32(controlKey | optionKey), id, GetApplicationEventTarget(), 0, &ref)
        // ⌥⌘S: the wheel's panel, floating, from any app (works when macOS hides the menu bar wheel).
        let wheel = EventHotKeyID(signature: OSType(0x53_54_52_46), id: 2)
        RegisterEventHotKey(UInt32(kVK_ANSI_S), UInt32(cmdKey | optionKey), wheel, GetApplicationEventTarget(), 0, &wheelRef)
        WheelPanel.shared.model = model
        DockBadge.start(model)
        // Test hook: `--wheel-panel`: opens the floating panel 5 s after launch, as ⌥⌘S does.
        if CommandLine.arguments.contains("--wheel-panel") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { WheelPanel.shared.show() }
        }
        Self.model = model
    }

    @MainActor private static weak var model: AppModel?

    /// Bring the main window up, then open the sheet in the project you last had open.
    @MainActor static func fire() {
        guard let m = model else { return }
        NSApp.activate(ignoringOtherApps: true)
        if let open = AppModel.reopenWindow { open() }
        else { NSApp.windows.first { $0.identifier?.rawValue.hasPrefix("main") == true }?.makeKeyAndOrderFront(nil) }
        if m.project == nil, let first = m.projects.first { m.selectedProjectId = first.id }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { m.requestOpen = true; m.requestPickProject = true }
    }
}
