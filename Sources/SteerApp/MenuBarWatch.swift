import SwiftUI
import AppKit

/// Notices when macOS hides Steerify's menu bar wheel (macOS 26: System Settings › Menu Bar › Allow in the Menu Bar,
/// or a full menu bar). The status item still exists then, but its window is never on screen: occlusion says so.
@MainActor final class MenuBarWatch: ObservableObject {
    static let shared = MenuBarWatch()
    /// The wheel should be in the menu bar but macOS keeps it off screen.
    @Published private(set) var hidden = false
    /// Hidden because Steerify's row in System Settings › Menu Bar is off (listed as "Steerify", the program's name).
    @Published private(set) var switchedOff = false
    /// "Not now": no banner until the next launch.
    @Published var dismissed = false
    private var observer: NSObjectProtocol?
    private var started = false

    /// System Settings › Menu Bar (macOS 26; Control Centre on older systems, where the same list lives).
    static let settingsURL = URL(string: "x-apple.systempreferences:com.apple.ControlCenter-Settings.extension")!

    /// A test copy: a `--background` run, a bare executable (`swift run`, `.build/…/SteerApp`, listed by macOS as
    /// "SteerApp"), the test build (`build/test/Steerify.app`) or any copy in a temp / scratch folder. They all share
    /// your app's name and bundle id, so macOS mixes their menu bar rows up with yours.
    static let isTestCopy: Bool = {
        if CommandLine.arguments.contains("--background") { return true }
        if Bundle.main.bundleIdentifier == "com.frenkfiore.steerify.test" { return true }   // bundle.sh test builds
        let path = Bundle.main.bundleURL.resolvingSymlinksInPath().path
        guard path.hasSuffix(".app") else { return true }
        return path.contains("/build/test/") || ["/tmp/", "/private/tmp/", "/var/folders/", "/private/var/folders/"].contains { path.hasPrefix($0) }
    }()

    /// Only the app you use puts a wheel in the menu bar. Test copies never do, unless started with `--menubar` to
    /// test the wheel itself. Each copy that adds one gets its own row in System Settings › Menu Bar.
    static let allowed: Bool = CommandLine.arguments.contains("--menubar") || !isTestCopy

    /// A test copy takes itself out of macOS's app list as it starts (LaunchServices registers every copy that runs),
    /// so System Settings › Menu Bar and "Open with" only know your Steerify. `scripts/clean-test-copies.sh` does the
    /// same for copies left from before.
    static func forgetTestCopy() {
        guard isTestCopy, Bundle.main.bundleURL.pathExtension == "app" else { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister")
        p.arguments = ["-u", Bundle.main.bundleURL.path]
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        // After launch: macOS registers the running app as it checks in, which would undo an earlier call.
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { try? p.run() }
    }

    /// The app you use forgets every other copy macOS knows under its own bundle id (a profiling or test copy made
    /// with `cp -R build/Steerify.app …`, whatever its name). Two apps with one identity is what makes macOS 26
    /// Control Centre hide the wheel for good (seen 22 Nov with the release id, 4 Dec with a "Prof.app" .dev copy).
    /// Runs off the main thread (the LaunchServices dump takes ~3 s); returns through `done` the paths it forgot.
    static func forgetTwins(done: (([String]) -> Void)? = nil) {
        guard !isTestCopy, let id = Bundle.main.bundleIdentifier else { return }
        let own = Bundle.main.bundleURL.resolvingSymlinksInPath().path
        let ls = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
        DispatchQueue.global(qos: .utility).async {
            let p = Process(), pipe = Pipe()
            p.executableURL = URL(fileURLWithPath: ls)
            p.arguments = ["-dump"]
            p.standardOutput = pipe; p.standardError = FileHandle.nullDevice
            guard (try? p.run()) != nil else { return }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            let twins = twinPaths(in: String(decoding: data, as: UTF8.self), id: id, own: own)
            for t in twins {
                let u = Process()
                u.executableURL = URL(fileURLWithPath: ls)
                u.arguments = ["-u", t]
                u.standardOutput = FileHandle.nullDevice; u.standardError = FileHandle.nullDevice
                try? u.run(); u.waitUntilExit()
                NSLog("menu bar: forgot a second copy of \(id) at \(t)")
            }
            if let done { DispatchQueue.main.async { done(twins) } }
        }
    }

    /// Paths of the bundles registered with `id` other than `own`, from an `lsregister -dump` (each record lists its
    /// `path:` before its `identifier:`).
    nonisolated static func twinPaths(in dump: String, id: String, own: String) -> [String] {
        var path: String?, out: [String] = []
        for line in dump.split(separator: "\n", omittingEmptySubsequences: true) {
            if line.hasPrefix("path:") {
                var v = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                if let r = v.range(of: " (0x", options: .backwards) { v = String(v[..<r.lowerBound]) }
                path = v
            } else if line.hasPrefix("identifier:"), let p = path {
                let v = line.dropFirst(11).trimmingCharacters(in: .whitespaces)
                if v == id, p.hasSuffix(".app"), URL(fileURLWithPath: p).resolvingSymlinksInPath().path != own, !out.contains(p) { out.append(p) }
                path = nil
            }
        }
        return out
    }

    /// `--fake-menubar-hidden`: the strip as it looks when macOS hides the wheel (screenshots of test copies).
    /// `--fake-menubar-off`: the same with Steerify's row switched off in Menu Bar settings.
    private init() {
        switchedOff = CommandLine.arguments.contains("--fake-menubar-off")
        hidden = switchedOff || CommandLine.arguments.contains("--fake-menubar-hidden")
    }

    func start() {
        guard !started, Self.allowed else { return }
        started = true
        // The status item's window appears a moment after launch; check once it has settled.
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.attach() }
        // Test hook: `--menubar-show-it`: presses the banner's Show it 6 s after launch.
        if CommandLine.arguments.contains("--menubar-show-it") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in self?.showWithRestart() }
        }
        // Another copy with this identity hid the wheel: forget it, then put the wheel back.
        Self.forgetTwins { [weak self] twins in
            guard let self, !twins.isEmpty else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { if self.hidden { self.showAgain() } }
        }
    }

    private func attach() {
        guard let w = NSApp.windows.first(where: { String(describing: type(of: $0)).contains("StatusBarWindow") }) else { return }
        update(w)
        observer = NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: w, queue: .main) { [weak self] n in
            guard let w = n.object as? NSWindow else { return }
            MainActor.assumeIsolated { self?.update(w) }
        }
    }

    private func update(_ w: NSWindow) {
        let shown = Prefs.store.object(forKey: "menuBarShown") as? Bool ?? true
        hidden = shown && !w.occlusionState.contains(.visible)
        // macOS writes the "hidden" flag back while the app runs when its row in Menu Bar settings is off:
        // then only that switch helps (Show it can't override it).
        switchedOff = hidden && UserDefaults.standard.dictionaryRepresentation()
            .contains { $0.key.hasPrefix("NSStatusItem VisibleCC") && ($0.value as? Bool) == false }
        if hidden { retryLater() } else { retries = 0 }
    }

    /// Self-repair: macOS can create the wheel off screen at a bad moment (Control Centre refusing new icons, or the
    /// Menu Bar row switched on only after launch) and never shows that item again. A new item shows once macOS
    /// takes icons again, so while hidden the wheel is re-made once a minute, 10 times at most per launch.
    private var retries = 0
    private var retryPending = false
    private func retryLater() {
        guard !retryPending, retries < 10, !CommandLine.arguments.contains("--fake-menubar-hidden") else { return }
        retryPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 60) { [weak self] in
            guard let self else { return }
            self.retryPending = false
            guard self.hidden, Prefs.store.object(forKey: "menuBarShown") as? Bool ?? true else { return }
            self.retries += 1
            NSLog("menu bar: wheel hidden, making it again (\(self.retries)/10)")
            self.showAgain()
        }
    }

    func openSettings() { NSWorkspace.shared.open(Self.settingsURL) }

    /// macOS 26 remembers a hidden status item per app ("NSStatusItem VisibleCC <name>" = 0 in the app's defaults) and
    /// creates it off screen from then on; switching the app on in Menu Bar settings does not clear it. Steerify's own
    /// setting (menuBarShown) decides: when it is on, every saved "hidden" goes back to visible before the item exists.
    static func clearHiddenFlag() {
        guard allowed,
              Prefs.store.object(forKey: "menuBarShown") as? Bool ?? true else { return }
        let d = UserDefaults.standard
        for (k, v) in d.dictionaryRepresentation() where k.hasPrefix("NSStatusItem Visible") && (v as? Bool) == false {
            d.set(true, forKey: k)
        }
    }

    /// "Show it": restarts Control Centre (macOS relaunches it at once), then puts the wheel back. On 5 Dec Control
    /// Centre had stopped taking any new menu bar item (a bare NSStatusItem test app stayed hidden too, as did
    /// Tailscale with its toggle on); after `killall ControlCenter` every new item appeared within seconds.
    func showWithRestart() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
        p.arguments = ["ControlCenter"]
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        try? p.run()
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { self.showAgain() }
    }

    /// Clears the flag and puts the wheel back now (out and in again, so AppKit makes a new, visible item).
    func showAgain() {
        Self.clearHiddenFlag()
        Prefs.store.set(false, forKey: "menuBarShown")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            Prefs.store.set(true, forKey: "menuBarShown")
            self.hidden = false
            if let o = self.observer { NotificationCenter.default.removeObserver(o); self.observer = nil }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self.attach() }
        }
    }
}

/// A slim strip under the tabs while macOS hides the wheel.
struct MenuBarHiddenStrip: View {
    @ObservedObject var watch = MenuBarWatch.shared
    var body: some View {
        if watch.hidden && !watch.dismissed {
            HStack(spacing: 10) {
                PixelWheel(size: 14)
                Text(watch.switchedOff
                     ? "The wheel is off in Menu Bar settings: switch on “Steerify” there"
                     : "macOS is hiding the Steerify wheel in the menu bar")
                    .font(.system(size: 12.5, weight: .medium)).foregroundStyle(Brand.cream)
                Text("· \(WheelPanel.label) opens it, the Dock shows its count").font(.system(size: 12)).foregroundStyle(Brand.mute)
                Spacer(minLength: 8)
                Button("Open it") { WheelPanel.shared.show() }
                    .buttonStyle(.bordered).controlSize(.small)
                Button("Show it") { watch.showWithRestart() }
                    .help("Restarts the macOS menu bar icons (Control Centre) and puts the wheel back")
                    .buttonStyle(.borderedProminent).controlSize(.small)
                Button("Menu Bar settings") { watch.openSettings() }
                    .buttonStyle(.bordered).controlSize(.small)
                Button("Not now") { watch.dismissed = true }
                    .buttonStyle(.plain).font(.system(size: 11.5)).foregroundStyle(Brand.mute)
            }
            .padding(.horizontal, 14).padding(.vertical, 7)
            .background(Brand.amber.opacity(0.14))
            .overlay(alignment: .bottom) { Rectangle().fill(Brand.amber.opacity(0.5)).frame(height: 1) }
        }
    }
}
