import SwiftUI
import AppKit

/// What the menu bar wheel shows, without the menu bar (choice menubar-fallback, A): macOS 26 sometimes shows no new
/// menu bar icon from any app, so Steerify never depends on it.
/// - the Dock icon carries the wheel's count (things waiting on you + sessions raising a hand);
/// - ⌥⌘S (GlobalHotKey) opens the wheel's panel as a floating window from any app.
enum DockBadge {
    @MainActor private static var timer: Timer?
    @MainActor private static var shown: String?

    /// Same number as the wheel's label (MenuBarLabel), checked every 3 s.
    @MainActor static func start(_ model: AppModel) {
        guard timer == nil else { return }
        // `--fake-dock-badge <n>`: the badge as it looks with n things waiting (screenshots).
        let a = CommandLine.arguments
        let fake = a.firstIndex(of: "--fake-dock-badge").flatMap { $0 + 1 < a.count ? a[$0 + 1] : nil }
        // Set too early at launch, the Dock drops the label: start once the app has settled.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            if let fake { NSApp.dockTile.badgeLabel = fake; return }
            update(model)
            timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak model] _ in
                MainActor.assumeIsolated { if let model { update(model) } }
            }
        }
    }

    @MainActor static func update(_ model: AppModel) {
        let n = model.mood == .yourTurn ? model.waitingOnYou + model.raisingHands : 0
        let label: String? = n > 0 ? "\(n)" : nil
        // Compare with the Dock's own label too: it can drop one set before the app settled.
        guard label != shown || NSApp.dockTile.badgeLabel != label else { return }
        shown = label
        NSApp.dockTile.badgeLabel = label
    }
}

/// The wheel's panel (MenuBarPanel) in a small floating window: ⌥⌘S toggles it, clicking elsewhere closes it.
@MainActor final class WheelPanel: NSObject, NSWindowDelegate {
    static let shared = WheelPanel()
    static let label = "⌥⌘S"
    private var panel: NSPanel?
    weak var model: AppModel?

    func toggle() {
        if let p = panel, p.isVisible { close(); return }
        show()
    }

    func show() {
        guard let model else { return }
        let p = panel ?? make(model)
        panel = p
        place(p)
        NSApp.activate(ignoringOtherApps: true)
        p.makeKeyAndOrderFront(nil)
        // SwiftUI sizes the content after it is on screen: place it again once it has its real size.
        DispatchQueue.main.async { self.place(p) }
    }

    func close() { panel?.orderOut(nil) }

    private func make(_ model: AppModel) -> NSPanel {
        let host = NSHostingController(rootView: MenuBarPanel(onAction: { [weak self] in self?.close() }).environmentObject(model))
        host.sizingOptions = [.preferredContentSize]
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 320, height: 560),
                        styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        p.titleVisibility = .hidden
        p.titlebarAppearsTransparent = true
        p.isFloatingPanel = true
        p.level = .floating
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.isMovableByWindowBackground = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.backgroundColor = NSColor(Brand.bg)
        p.identifier = NSUserInterfaceItemIdentifier("wheel-panel")
        p.contentViewController = host
        p.delegate = self
        return p
    }

    /// Top right of the screen with the mouse, under the menu bar: where the wheel would be.
    private func place(_ p: NSPanel) {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        guard let f = screen?.visibleFrame else { return }
        p.contentView?.layoutSubtreeIfNeeded()
        let w = max(p.frame.width, 320)
        p.setFrameTopLeftPoint(NSPoint(x: f.maxX - w - 12, y: f.maxY - 8))
    }

    func windowDidResignKey(_ notification: Notification) { close() }
}
