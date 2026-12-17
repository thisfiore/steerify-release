import AppKit

/// Test hook `--record <dir> <seconds> [fps] [start]`: the window as a film, for the landing clips.
/// From `start` s (default 3) it renders the window (titlebar included) `fps` times a second into
/// `<dir>/f0000.jpg`… and writes `<dir>/frames.txt` (each frame's time, for ffmpeg), then quits.
/// The other test hooks (`--click`, `--keys`, `--type-note`, `--request`…) act meanwhile: a scripted scene.
/// The window is moved off every screen (`--record-here` keeps it where you can watch it).
@MainActor
enum Recorder {
    static func start(_ w: NSWindow, dir: String, seconds: Double, fps: Double, at: Double, offscreen: Bool) {
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        if offscreen {
            // Off every screen but still on: AppKit keeps drawing it (an invisible window stops redrawing after a click).
            let far = NSScreen.screens.map(\.frame).reduce(NSRect.zero) { $0.union($1) }
            w.setFrameOrigin(NSPoint(x: far.maxX + 400, y: far.minY))
        }
        let io = DispatchQueue(label: "recorder", qos: .userInitiated)
        var times: [Double] = []
        var n = 0
        var t0 = 0.0
        DispatchQueue.main.asyncAfter(deadline: .now() + at) {
            t0 = ProcessInfo.processInfo.systemUptime
            let timer = Timer(timeInterval: 1 / fps, repeats: true) { timer in
                MainActor.assumeIsolated {
                    let t = ProcessInfo.processInfo.systemUptime - t0
                    if t > seconds {
                        timer.invalidate()
                        io.async {
                            // ffmpeg concat list: every frame held until the next one was taken (real timing, even when a frame came late)
                            var list = ""
                            for (i, ti) in times.enumerated() {
                                let d = i + 1 < times.count ? times[i + 1] - ti : 1 / fps
                                list += "file 'f\(String(format: "%04d", i)).jpg'\nduration \(String(format: "%.4f", d))\n"
                            }
                            if let last = times.indices.last { list += "file 'f\(String(format: "%04d", last)).jpg'\n" }
                            try? list.write(toFile: dir + "/frames.txt", atomically: true, encoding: .utf8)
                            NSLog("record: \(times.count) frames in \(String(format: "%.1f", seconds)) s → \(dir)")
                            DispatchQueue.main.async { NSApp.terminate(nil) }
                        }
                        return
                    }
                    let v = w.contentView?.superview ?? w.contentView!
                    // STEERIFY_RECORD_SCALE (default 1): pixels per point. 2× is sharper but draws ~4× slower.
                    let sc = Double(ProcessInfo.processInfo.environment["STEERIFY_RECORD_SCALE"] ?? "") ?? 1
                    guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(v.bounds.width * sc), pixelsHigh: Int(v.bounds.height * sc),
                                                     bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                     colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return }
                    rep.size = v.bounds.size
                    let c0 = ProcessInfo.processInfo.systemUptime
                    v.cacheDisplay(in: v.bounds, to: rep)
                    if n % 15 == 0 { NSLog("record: frame \(n) drew in \(Int((ProcessInfo.processInfo.systemUptime - c0) * 1000)) ms") }
                    let i = n; n += 1; times.append(t)
                    io.async {
                        let data = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.92])
                        try? data?.write(to: URL(fileURLWithPath: dir + "/f" + String(format: "%04d", i) + ".jpg"))
                    }
                }
            }
            RunLoop.main.add(timer, forMode: .common)
        }
    }
}
