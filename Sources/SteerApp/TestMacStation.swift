import SwiftUI
import AppKit

// MARK: - Test Mac: what it shows while it tests (choice second-mac-station A: a test station)
//
// A window over the whole screen, just above the desktop and below every app: the harbour scene, and a bar with the job.
// What is tested opens on top of it, so screenshots and films have a calm background and nobody wonders what runs.

@MainActor
final class TestMacStation {
    static let shared = TestMacStation()
    private var window: NSWindow?

    func update() {
        // Test copies never put a window on screen (their pictures are rendered off screen).
        guard !CommandLine.arguments.contains("--background") else { return }
        let t = TestMac.shared
        guard t.role == .station, t.peer != nil, !t.paused else {
            if let w = window { w.orderOut(nil); window = nil; NSApp.presentationOptions = [] }
            return
        }
        if window == nil, let s = NSScreen.screens.first {
            let w = NSWindow(contentRect: s.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            w.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
            w.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
            w.isReleasedWhenClosed = false
            let v = FirstClickView(rootView: AnyView(StationView().environment(\.colorScheme, .dark).tint(Brand.amber)))
            v.sizingOptions = []
            w.contentView = v
            w.setFrame(s.frame, display: true)
            w.orderFront(nil)
            window = w
        }
        // Steerify's own window makes room for the app being tested.
        if t.running != nil { for w in NSApp.windows where w !== window && w.isVisible && w.styleMask.contains(.miniaturizable) { w.miniaturize(nil) } }
    }
    /// A test starts on a clean screen: what was open there is hidden, not closed, so it is not in the pictures and the film.
    func clear() {
        guard window != nil else { return }
        for a in NSWorkspace.shared.runningApplications where a.activationPolicy == .regular && a != .current { a.hide() }
    }
    /// Pause works on the first click, even with another app in front.
    private final class FirstClickView: NSHostingView<AnyView> { override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true } }
}

struct StationView: View {
    @ObservedObject private var t = TestMac.shared
    @ObservedObject private var ready = TestMacReady.shared
    /// How much of the bottom the Dock covers: the bar sits above it.
    private var dock: CGFloat { NSScreen.screens.first.map { max(0, $0.visibleFrame.minY - $0.frame.minY) } ?? 0 }

    var body: some View {
        ZStack(alignment: .bottom) {
            StationScene().ignoresSafeArea()
            // While it waits: does it have everything? A test gets the calm background back.
            if t.running == nil {
                TestMacReadyList()
                    .padding(18).frame(width: 470)
                    .background(RoundedRectangle(cornerRadius: 14).fill(Brand.panel)).overlay(RoundedRectangle(cornerRadius: 14).stroke(Brand.line2))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing).padding(.top, 70).padding(.trailing, 60)
            }
            bar.padding(.bottom, CommandLine.arguments.contains("--background") ? 0 : dock)
        }
        .background(Brand.bg)
    }

    private var bar: some View {
        HStack(spacing: 22) {
            VStack(alignment: .leading, spacing: 7) {
                Text((t.connected ? "Testing for " : "Waiting for ") .uppercased() + (t.peer?.name ?? "").uppercased())
                    .font(Brand.label(8)).tracking(0.8).foregroundStyle(t.connected ? Brand.blue : Brand.mute)
                Text(t.running?.title ?? (t.connected ? (ready.missing.isEmpty ? "Ready for a test" : "Something is missing: see the list") : "Steerify is not open there")).font(.system(size: 14, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
            }
            if let j = t.running {
                VStack(alignment: .leading, spacing: 6) {
                    JobSteps(job: j).frame(width: 220)
                    if let l = t.runLine { Text(l).font(.system(size: 11)).foregroundStyle(Brand.mute).lineLimit(1).frame(width: 220, alignment: .leading) }
                }
                JobTime(job: j).font(.system(size: 13)).foregroundStyle(Brand.mute)
            }
            Spacer()
            if let n = t.next.first {
                Text("NEXT").font(Brand.label(8)).tracking(0.8).foregroundStyle(Brand.mute)
                Text(n).font(.system(size: 13)).foregroundStyle(Brand.ink).lineLimit(1)
                if t.next.count > 1 { Text("+\(t.next.count - 1)").font(.system(size: 13)).foregroundStyle(Brand.mute) }
            }
            Button { t.setPaused(true); NSApp.activate(); NSApp.windows.first { $0.isMiniaturized }?.deminiaturize(nil) } label: { PixelGhost(title: "Pause · I need this Mac") }
                .buttonStyle(SteerButton())
        }
        .padding(.horizontal, 28).frame(height: 92)
        .background(Brand.panel)
        .overlay(alignment: .top) { Rectangle().fill(Brand.line2).frame(height: 1) }
    }
}

/// The lighthouse at night: 300 × 188 pixels, about 6 frames a second; still with Reduce Motion.
struct StationScene: View {
    @Environment(\.accessibilityReduceMotion) private var still
    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 6, paused: still)) { tl in
            let t = still ? 0 : Int(tl.date.timeIntervalSinceReferenceDate * 6) % 100_000
            Canvas { ctx, size in Self.draw(ctx, size, t) }
        }
        .accessibilityHidden(true)
    }
    static func draw(_ ctx: GraphicsContext, _ size: CGSize, _ t: Int) {
        let W = 300, px = size.width / CGFloat(W), H = Int((size.height / px).rounded(.up))
        func r(_ c: Color, _ x: Int, _ y: Int, _ w: Int, _ h: Int) {
            ctx.fill(Path(CGRect(x: CGFloat(x) * px, y: CGFloat(y) * px, width: CGFloat(w) * px, height: CGFloat(h) * px)), with: .color(c))
        }
        let sea = H * 136 / 188, ly = sea - 66, lx = 34, T = Double(t) * 2
        for i in 0..<46 where (i * 7 + t / 2) % 9 != 0 { r(i % 5 == 0 ? Brand.mute : Brand.line2, (i * 67 + 13) % W, (i * 29 + 5) % max(sea - 24, 1), 1, 1) }
        let a = sin(T / 26)
        for i in stride(from: 0, to: W, by: 2) {
            let w = 2 + Double(i) * 0.13
            r(Brand.amber.opacity(0.16), lx + 8 + i, Int(Double(ly) + 4 + a * Double(i) * 0.16 - w / 2), 2, Int(w))
        }
        r(Brand.cream, lx, ly + 10, 10, 52)
        for k in 0..<3 { r(Brand.red, lx, ly + 18 + k * 16, 10, 7) }
        r(Brand.mute, lx - 2, ly + 8, 14, 2); r(Brand.amber, lx + 2, ly + 1, 6, 7); r(Brand.mute, lx + 1, ly - 2, 8, 3); r(Brand.line2, lx - 14, ly + 60, 40, 6)
        for y in stride(from: sea, to: H, by: 4) {
            for i in stride(from: 0, to: W, by: 6) { r((i + y) % 5 == 0 ? Brand.line2 : Brand.line, i + Int((sin((Double(i + y * 3) + T) / 14) * 2).rounded()), y, 4, 1) }
        }
        let b = Int(sin(T / 16).rounded()) + 4      // it sits in the water
        r(Brand.amber, 206, sea - 8 + b, 30, 4); r(Brand.amber, 209, sea - 4 + b, 24, 2); r(Brand.cream, 220, sea - 28 + b, 10, 16); r(Brand.mute, 219, sea - 30 + b, 1, 22)
    }
}
