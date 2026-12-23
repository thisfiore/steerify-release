import SwiftUI
import AppKit

/// The main window's top bar (title bar + toolbar): black, with the Mac's blur of what is behind the window.
/// SwiftUI has no behind-window blur for the toolbar, so this reaches the window's title bar view and puts a dark
/// vibrancy view (+ a black tint) under the toolbar items. Attach once with `.blackTitleBar()`.
extension View {
    func blackTitleBar() -> some View { background(BlackTitleBar()) }

    /// On each toolbar item: when it changes size (another project, a narrower window, a new count) the bar is laid
    /// out again. macOS keeps the old positions otherwise, until the mouse passes over them: the project name ended
    /// up over the window's buttons, the right group past the edge (request r261223-162518).
    func keepsTopBarAligned() -> some View {
        fixedSize().onGeometryChange(for: CGSize.self) { $0.size } action: { _ in TopBarLayout.settle() }
    }
}

@MainActor enum TopBarLayout {
    fileprivate static weak var window: NSWindow?
    private static var pending = false

    /// Once the change has reached the toolbar, and again when it has finished moving its items.
    static func settle() {
        guard !pending else { return }
        pending = true
        DispatchQueue.main.async { layout() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { pending = false; layout() }
    }

    private static func layout() {
        guard let bar = window?.standardWindowButton(.closeButton)?.superview?.superview else { return }
        func visit(_ v: NSView) {
            let kind = String(describing: type(of: v))
            let item = kind.contains("ToolbarItemHostingView")
            if item || kind.contains("NSToolbar") { v.invalidateIntrinsicContentSize(); v.needsUpdateConstraints = true; v.needsLayout = true }
            if !item { v.subviews.forEach(visit) }
        }
        visit(bar)
        bar.layoutSubtreeIfNeeded()
    }
}

private struct BlackTitleBar: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { Probe() }
    func updateNSView(_ v: NSView, context: Context) { (v as? Probe)?.apply() }

    final class Probe: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { TopBarLayout.window = window }
            apply()
            // The toolbar is rebuilt when the window first lays out: apply again once it has settled.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.apply() }
        }

        func apply() {
            guard let w = window, let bar = w.standardWindowButton(.closeButton)?.superview?.superview else { return }
            w.titlebarSeparatorStyle = .none
            // `bar` is the title bar container; the system paints its gray in NSTitlebarView's background view (and
            // any material it adds): hidden, ours below replaces them (again whenever the toolbar is rebuilt).
            for v in bar.subviews where v.identifier != Self.blurId {
                if v is NSVisualEffectView { v.isHidden = true }
                for sub in v.subviews where sub is NSVisualEffectView || String(describing: type(of: sub)).contains("BackgroundView") {
                    sub.isHidden = true
                }
            }
            if bar.subviews.contains(where: { $0.identifier == Self.blurId }) { return }

            let blur = NSVisualEffectView(frame: bar.bounds)
            blur.identifier = Self.blurId
            blur.material = .hudWindow             // the darkest of the system materials
            blur.blendingMode = .behindWindow      // blurs the desktop / windows behind
            blur.state = .active                   // stays blurred when the window is in the background
            blur.appearance = NSAppearance(named: .darkAqua)
            blur.autoresizingMask = [.width, .height]

            let tint = NSView(frame: blur.bounds)
            tint.wantsLayer = true
            tint.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.8).cgColor
            tint.autoresizingMask = [.width, .height]
            blur.addSubview(tint)

            // No hairline under the bar: it runs straight into the black canvas (request r261128-112248).

            bar.addSubview(blur, positioned: .below, relativeTo: bar.subviews.first)
        }

        static let blurId = NSUserInterfaceItemIdentifier("steerify-black-titlebar")
    }
}
