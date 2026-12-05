import AppKit
import QuartzCore

/// The pixel loader in the middle of the window while a project switch is built (request r261121-233129).
///
/// Switching builds the new board on the main thread (~0.2–0.3 s on a big board), so a SwiftUI animation would freeze
/// for exactly that time. This one is plain Core Animation: it is committed to the window before the switch starts,
/// and the render server keeps the wheel turning and the dots blinking while the main thread is busy.
@MainActor
final class SwitchLoader {
    static let shared = SwitchLoader()

    private var view: LoaderView?
    private var shownAt = Date.distantPast
    private var hideWork: DispatchWorkItem?
    /// Shown at least this long, so a fast switch reads as a beat, not a flicker.
    private let minimum: TimeInterval = 0.4

    /// Off for test runs that time the switch itself (perf-check measures the board, not the loader).
    static var enabled = !CommandLine.arguments.contains("--no-switch-loader")

    func show(_ name: String, hold: Bool = false) {
        guard Self.enabled, view?.startup != true, let w = Self.window(),
              let host = w.contentView else { return }
        let v: LoaderView
        if let existing = view, existing.superview === host { v = existing }
        else {
            view?.removeFromSuperview()
            v = LoaderView(frame: host.bounds)
            v.autoresizingMask = [.width, .height]
            host.addSubview(v)
            view = v
            shownAt = Date()
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        v.layout(name: name)
        v.layer?.removeAnimation(forKey: "out")
        v.layer?.opacity = 1
        CATransaction.commit()
        CATransaction.flush()          // on screen now, before SwiftUI starts on the new board
        hideWork?.cancel()
        if hold { return }
        let work = DispatchWorkItem { [weak self] in self?.hide() }
        hideWork = work
        // A timer fires only once the main thread is free again, i.e. after the new board has been built.
        DispatchQueue.main.asyncAfter(deadline: .now() + minimum, execute: work)
    }

    private func hide() {
        guard let v = view, let l = v.layer else { return }
        // One more turn of the run loop: the new board's first frame is drawn before the loader lifts.
        DispatchQueue.main.async {
            CATransaction.begin()
            CATransaction.setCompletionBlock { [weak self] in
                if self?.view === v, v.layer?.opacity == 0 { v.removeFromSuperview(); self?.view = nil }
            }
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 1; fade.toValue = 0; fade.duration = 0.18
            l.opacity = 0
            l.add(fade, forKey: "out")
            CATransaction.commit()
        }
    }

    /// The window the board is in: the test window when there is one (test runs also keep a hidden SwiftUI one).
    private static func window() -> NSWindow? {
        NSApp.windows.first { $0.identifier?.rawValue == "main-test" && $0.isVisible }
            ?? NSApp.windows.first { $0.identifier?.rawValue.hasPrefix("main") == true && $0.isVisible }
    }

    // MARK: Startup mode (choice startup-ux, option B): the same card, grown into the 4-phase checklist

    private var pendingRows: [Startup.Row]?
    private var startupName = ""

    /// At launch: the card with the 4 phases. The window may not be on screen yet at onAppear: tried again shortly.
    func showStartup(_ name: String, rows: [Startup.Row], tries: Int = 40) {
        guard Self.enabled else { return }
        startupName = name; pendingRows = rows
        guard let w = Self.window(), let host = w.contentView else {
            if tries > 0 { DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                guard let self, self.pendingRows != nil, !Startup.shared.ready else { return }
                self.showStartup(self.startupName, rows: self.pendingRows ?? rows, tries: tries - 1) } }
            return
        }
        NSLog("startup: card on window \(w.identifier?.rawValue ?? "?") \(Int(host.bounds.width))×\(Int(host.bounds.height))")
        view?.removeFromSuperview()
        let v = LoaderView(frame: host.bounds, startup: true)
        v.autoresizingMask = [.width, .height]
        host.addSubview(v)
        view = v
        shownAt = Date()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        v.layout(name: name)
        v.setRows(rows)
        CATransaction.commit()
        CATransaction.flush()
    }

    func updateStartup(_ rows: [Startup.Row]) {
        pendingRows = rows
        guard let v = view, v.startup else { return }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        v.setRows(rows)
        CATransaction.commit()
    }

    /// Ready: the card grows and fades (into "Back to it" when one opens). Returns how long that takes.
    @discardableResult
    func finishStartup() -> TimeInterval {
        pendingRows = nil
        guard let v = view, v.startup, let l = v.layer else { return 0 }
        let d = 0.28
        CATransaction.begin()
        CATransaction.setAnimationDuration(d)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeIn))
        CATransaction.setCompletionBlock { [weak self] in
            if self?.view === v { v.removeFromSuperview(); self?.view = nil }
        }
        v.grow()
        l.opacity = 0
        CATransaction.commit()
        return d
    }

    // MARK: The pixel wheel, turned in the raster (crisp pixels at every angle)

    /// Frames over one spoke step (45°): the wheel looks the same after it, so 6 frames loop seamlessly.
    static let frames: [CGImage] = (0..<6).compactMap { wheel(phase: Double($0) / 6 * .pi / 4, cell: 8) }

    /// The same raster as `PixelWheel` (TopBar.swift), with the spokes turned by `phase`.
    static func wheel(phase: Double, cell: Int) -> CGImage? {
        let n = 17, px = n * cell
        guard let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        let amber = CGColor(srgbRed: 1, green: 0.69, blue: 0.125, alpha: 1)
        let cream = CGColor(srgbRed: 0.949, green: 0.91, blue: 0.812, alpha: 1)
        let c = 8.0
        for y in 0..<n { for x in 0..<n {
            let dx = Double(x) - c, dy = Double(y) - c, r = hypot(dx, dy), a = atan2(dy, dx) - phase
            let k = (a / (.pi / 4)).rounded(), da = abs(a - k * .pi / 4) * r
            var col: CGColor? = nil
            if r <= 2.2 { col = amber }
            else if (r >= 4.6 && r <= 5.9) || (da < 0.55 && r <= 7.4) || (r > 7.4 && r <= 8.3 && da < 0.9) { col = cream }
            guard let col else { continue }
            ctx.setFillColor(col)
            // CG is bottom-up; the raster is top-down.
            ctx.fill(CGRect(x: x * cell, y: (n - 1 - y) * cell, width: cell - 1, height: cell - 1))
        } }
        return ctx.makeImage()
    }
}

/// The overlay: the board dims, a small card in the middle with the turning wheel, LOADING + three dots, the project name.
/// In startup mode the card is wider: wheel + GETTING READY + the project on top, then one row per phase
/// (pixel icon · what · live count).
private final class LoaderView: NSView {
    let startup: Bool
    private let card = CALayer(), wheel = CALayer(), title = CATextLayer(), name = CATextLayer()
    private let dots = (0..<3).map { _ in CALayer() }
    private var rows: [(icon: CALayer, label: CATextLayer, count: CATextLayer)] = []
    private var rowStates: [Startup.State] = []
    private let scale = NSScreen.main?.backingScaleFactor ?? 2

    private static let amber = CGColor(srgbRed: 1, green: 0.69, blue: 0.125, alpha: 1)
    private static let cream = CGColor(srgbRed: 0.949, green: 0.91, blue: 0.812, alpha: 1)
    private static let mute = CGColor(srgbRed: 0.561, green: 0.541, blue: 0.49, alpha: 1)
    private static let green = CGColor(srgbRed: 0.247, green: 0.749, blue: 0.498, alpha: 1)

    init(frame: NSRect, startup: Bool = false) {
        self.startup = startup
        super.init(frame: frame)
        let root = CALayer()
        root.backgroundColor = CGColor(srgbRed: 0.027, green: 0.031, blue: 0.039, alpha: 0.62)
        layer = root          // layer-hosting: AppKit leaves these layers to us
        wantsLayer = true

        card.backgroundColor = CGColor(srgbRed: 0.067, green: 0.075, blue: 0.094, alpha: 1)
        card.borderColor = CGColor(srgbRed: 0.204, green: 0.224, blue: 0.267, alpha: 1)
        card.borderWidth = 1
        card.cornerRadius = 4
        // The hard pixel shadow of the app's buttons.
        card.shadowColor = CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)
        card.shadowOpacity = 0.9; card.shadowRadius = 0; card.shadowOffset = CGSize(width: 4, height: -4)
        root.addSublayer(card)

        wheel.magnificationFilter = .nearest
        wheel.contentsScale = scale
        wheel.contents = SwitchLoader.frames.first
        let turn = CAKeyframeAnimation(keyPath: "contents")
        turn.values = SwitchLoader.frames
        turn.calculationMode = .discrete
        turn.duration = 0.48
        turn.repeatCount = .infinity
        wheel.add(turn, forKey: "turn")
        card.addSublayer(wheel)

        for (l, size, color) in [(title, startup ? 13.0 : 16.0, Self.amber), (name, startup ? 15.0 : 12.0, startup ? Self.cream : Self.mute)] {
            text(l, size: size, color: color, pixel: !(startup && l === name))
            l.alignmentMode = startup ? .left : .center
            card.addSublayer(l)
        }
        title.string = startup ? "GETTING READY" : "LOADING"

        for (i, d) in dots.enumerated() {
            d.backgroundColor = Self.amber
            let blink = CAKeyframeAnimation(keyPath: "opacity")
            blink.values = [0.15, 1, 0.15, 0.15]
            blink.keyTimes = [0, 0.25, 0.5, 1]
            blink.calculationMode = .discrete
            blink.duration = 0.9
            blink.repeatCount = .infinity
            blink.beginTime = CACurrentMediaTime() + Double(i) * 0.15
            d.opacity = 0.15
            d.add(blink, forKey: "blink")
            if !startup { card.addSublayer(d) }
        }

        if startup {
            for p in Startup.Phase.allCases {
                let icon = CALayer(), label = CATextLayer(), count = CATextLayer()
                icon.magnificationFilter = .nearest
                icon.contentsScale = scale
                text(label, size: 13.5, color: Self.mute, pixel: false, weight: .semibold)
                text(count, size: 11.5, color: Self.mute, pixel: false, mono: true)
                label.string = p.title
                count.alignmentMode = .right
                [icon, label, count].forEach(card.addSublayer)
                rows.append((icon, label, count))
                rowStates.append(.done)          // anything ≠ .wait: the first setRows draws every row
            }
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    private func text(_ l: CATextLayer, size: CGFloat, color: CGColor, pixel: Bool, weight: NSFont.Weight = .regular, mono: Bool = false) {
        let f: NSFont = pixel ? ((LabelFont.ready ? NSFont(name: LabelFont.name, size: size) : nil) ?? .monospacedSystemFont(ofSize: size, weight: .bold))
            : mono ? .monospacedSystemFont(ofSize: size, weight: .medium) : .systemFont(ofSize: size, weight: weight)
        l.font = f
        l.fontSize = size
        l.foregroundColor = color
        l.truncationMode = .end
        l.contentsScale = scale
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }   // clicks go through to the board
    override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); place() }

    func layout(name n: String) {
        name.string = startup ? n : n.uppercased()
        place()
    }

    /// Each phase: done = green tick, now = amber dots running, wait = a grey dot, late = amber dot ("later").
    func setRows(_ list: [Startup.Row]) {
        for (i, r) in list.enumerated() where i < rows.count {
            let row = rows[i]
            row.count.string = r.count
            row.label.foregroundColor = r.state == .done ? Self.cream : r.state == .now ? Self.amber : Self.mute
            row.count.foregroundColor = r.state == .done ? Self.green : Self.mute
            guard rowStates[i] != r.state else { continue }
            rowStates[i] = r.state
            row.icon.removeAnimation(forKey: "run")
            switch r.state {
            case .done: row.icon.contents = Self.icon(.done)
            case .wait: row.icon.contents = Self.icon(.wait)
            case .late: row.icon.contents = Self.icon(.late)
            case .now:
                let frames = (0..<3).compactMap { Self.icon(.now, frame: $0) }
                row.icon.contents = frames.first
                let run = CAKeyframeAnimation(keyPath: "contents")
                run.values = frames; run.calculationMode = .discrete; run.duration = 0.6; run.repeatCount = .infinity
                row.icon.add(run, forKey: "run")
            }
        }
    }

    /// Ready: the card opens up toward the size of the sheet that follows, as it fades.
    func grow() {
        let r = card.frame
        card.frame = r.insetBy(dx: -70, dy: -60)
    }

    private func place() {
        guard let root = layer else { return }
        root.frame = bounds
        if startup { placeStartup(); return }
        let w: CGFloat = 220, h: CGFloat = 168
        card.frame = CGRect(x: (bounds.width - w) / 2, y: (bounds.height - h) / 2, width: w, height: h).integral
        // Card sublayers: origin bottom-left (the layer is not flipped).
        wheel.frame = CGRect(x: (w - 68) / 2, y: h - 22 - 68, width: 68, height: 68)
        let titleW: CGFloat = 92
        title.frame = CGRect(x: (w - titleW - 20) / 2, y: 42, width: titleW, height: 20)
        for (i, d) in dots.enumerated() { d.frame = CGRect(x: title.frame.maxX + 2 + CGFloat(i) * 7, y: 46, width: 4, height: 4) }
        name.frame = CGRect(x: 14, y: 18, width: w - 28, height: 16)
    }

    private func placeStartup() {
        let w: CGFloat = 540, pad: CGFloat = 22, rowH: CGFloat = 30, labelW: CGFloat = 236
        let h = pad + 56 + 16 + CGFloat(rows.count) * rowH + pad - 6
        card.frame = CGRect(x: (bounds.width - w) / 2, y: (bounds.height - h) / 2, width: w, height: h).integral
        wheel.frame = CGRect(x: pad, y: h - pad - 56, width: 56, height: 56)
        title.frame = CGRect(x: pad + 56 + 14, y: h - pad - 24, width: w - pad * 2 - 70, height: 18)
        name.frame = CGRect(x: pad + 56 + 14, y: h - pad - 48, width: w - pad * 2 - 70, height: 20)
        for (i, r) in rows.enumerated() {
            let y = h - pad - 56 - 16 - CGFloat(i + 1) * rowH + 6
            r.icon.frame = CGRect(x: pad, y: y + 1, width: 22, height: 22)
            r.label.frame = CGRect(x: pad + 34, y: y + 3, width: labelW, height: 20)
            r.count.frame = CGRect(x: pad + 34 + labelW, y: y + 5, width: w - pad * 2 - 34 - labelW, height: 18)
        }
    }

    // MARK: 11×11 pixel icons (as in the prototype protos/startup-ux.html)

    private static func icon(_ s: Startup.State, frame: Int = 0) -> CGImage? {
        let cell = 4, n = 11
        guard let ctx = CGContext(data: nil, width: n * cell, height: n * cell, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        let dim = CGColor(srgbRed: 0.36, green: 0.29, blue: 0.125, alpha: 1)
        func px(_ x: Int, _ y: Int, _ w: Int, _ h: Int, _ c: CGColor) {
            ctx.setFillColor(c)
            ctx.fill(CGRect(x: x * cell, y: (n - y - h) * cell, width: w * cell, height: h * cell))   // top-down raster
        }
        switch s {
        case .done: for (x, y) in [(1, 5), (3, 7), (5, 5), (7, 3), (9, 1)] { px(x, y, 2, 2, green) }
        case .now: for (i, x) in [1, 5, 9].enumerated() { px(x, 5, 2, 2, i == frame ? amber : dim) }
        case .wait: px(4, 4, 3, 3, mute)
        case .late: px(4, 4, 3, 3, amber)
        }
        return ctx.makeImage()
    }
}
