import SwiftUI
import AppKit

// MARK: - Test Mac: small pieces (design system: Test Mac)

/// The steps of a job as segments: done dim green, the one being tested blue.
struct JobSteps: View {
    let job: TestJob
    var body: some View {
        HStack(spacing: 3) {
            ForEach(0..<job.steps.count, id: \.self) { i in
                RoundedRectangle(cornerRadius: 1).fill(fill(i)).frame(maxWidth: .infinity).frame(height: 5)
            }
        }
        .accessibilityElement().accessibilityLabel(job.state == .running ? "Step \(max(job.step, 1)) of \(job.steps.count)" : job.state.rawValue)
    }
    private func fill(_ i: Int) -> Color {
        switch job.state {
        case .done: return i < (job.passed ?? 0) ? Brand.green : Brand.red
        case .running: return i < job.step - 1 ? Brand.green.opacity(0.45) : i == max(job.step - 1, 0) ? Brand.blue : Brand.line
        default: return Brand.line
        }
    }
}

/// "Step 3 of 5 · 1:12", moving every second only while it runs.
struct JobTime: View {
    let job: TestJob
    var steps = true
    var body: some View {
        if job.state == .running, let s = job.started {
            TimelineView(.periodic(from: .now, by: 1)) { tl in
                let sec = max(0, Int(tl.date.timeIntervalSince1970 - s))
                Text((steps ? (job.step == 0 ? "Getting ready · " : "Step \(job.step) of \(job.steps.count) · ") : "") + String(format: "%d:%02d", sec / 60, sec % 60)).monospacedDigit()
            }
        }
    }
}

/// Six digits, as shown on the Test Mac and as you type them.
struct PairCode: View {
    let code: String
    var body: some View {
        let d = Array(code)
        HStack(spacing: 6) {
            ForEach(0..<TestMacPairing.digits, id: \.self) { i in
                if i == 3 { Rectangle().fill(Brand.line2).frame(width: 8, height: 2) }
                Text(i < d.count ? String(d[i]) : "·").font(.custom(LabelFont.name, fixedSize: 24)).foregroundStyle(i < d.count ? Brand.amber : Brand.line2)
                    .frame(width: 34, height: 44)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Brand.bg)).overlay(RoundedRectangle(cornerRadius: 8).stroke(Brand.line2))
            }
        }
        .accessibilityElement().accessibilityLabel("Code " + d.map(String.init).joined(separator: " "))
    }
}

@MainActor private func words(_ t: TestMac) -> (String, Color) {
    guard t.connected else { return ("off", Brand.mute) }
    switch t.station {
    case .paused: return ("paused", Brand.amber)
    case .locked: return ("locked", Brand.amber)
    case .busy: return ("testing", Brand.green)
    case .idle: return ("ready", Brand.green)
    }
}

// MARK: - On your Mac: the chip, the job on its session, the live picture (choice second-mac-live A)

struct TestMacChip: View {
    @ObservedObject private var t = TestMac.shared
    var compact = false
    var body: some View {
        if t.role == .desk, let p = t.peer {
            let (word, color) = words(t)
            Button { t.panelOpen.toggle() } label: {
                HStack(spacing: 6) {
                    PixelIcon(name: "test", size: S(10)).foregroundStyle(color)
                    if !compact { Text(p.name).font(.system(size: S(11.5), weight: .semibold)).foregroundStyle(t.connected ? Brand.ink : Brand.mute).lineLimit(1) }
                    Text(word.uppercased()).font(Brand.label(8)).tracking(0.6).foregroundStyle(color)
                    if !t.waiting.isEmpty { Text("+\(t.waiting.count)").font(.system(size: S(10.5)).monospacedDigit()).foregroundStyle(Brand.mute) }
                }
                .padding(.horizontal, 9).padding(.vertical, 3)
                .background(Capsule().fill(Brand.panel2)).overlay(Capsule().stroke(t.connected ? Brand.green : Brand.line2)).contentShape(Capsule())
            }
            .buttonStyle(.plain).pointerStyle(.link)
            .help("Test Mac: \(p.name) is \(word)")
            .popover(isPresented: $t.panelOpen, arrowEdge: .bottom) { TestMacPanel().environment(\.colorScheme, .dark) }
        }
    }
}

struct TestMacPanel: View {
    @ObservedObject private var t = TestMac.shared
    var body: some View {
        let (word, color) = words(t)
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text((t.current != nil && t.connected ? "Live on " : "") .uppercased() + (t.peer?.name ?? "").uppercased()).font(Brand.label(8)).tracking(0.8).foregroundStyle(color)
                Spacer()
                if let j = t.current { JobTime(job: j).font(.system(size: S(11))).foregroundStyle(Brand.mute) }
                else { Text(word).font(.system(size: S(11))).foregroundStyle(Brand.mute) }
            }
            if let j = t.current {
                Text(j.title).font(.system(size: S(13), weight: .semibold)).foregroundStyle(Brand.cream).lineLimit(1)
                LivePicture()
                if let l = t.line { Text(l).font(.system(size: S(11))).foregroundStyle(Brand.mute).lineLimit(1) }
                HStack(spacing: 8) {
                    Button("Stop") { t.stop(j.id) }.buttonStyle(CardButton())
                    Button("Run it here") { t.runHere(j.id) }.buttonStyle(CardButton()).help("The session tests it on this Mac, in the background")
                    Spacer()
                    if t.frame != nil { Button("Open big") { t.panelOpen = false; t.bigOpen = true }.buttonStyle(.plain).font(.system(size: S(11.5))).foregroundStyle(Brand.amber).pointerStyle(.link) }
                }
            } else if t.waiting.isEmpty {
                Text(t.connected ? "Tests from your sessions run there." : "Open Steerify on it. Until then tests run here, in the background.")
                    .font(.system(size: S(12))).foregroundStyle(Brand.ink).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(t.waiting) { j in
                HStack(spacing: 8) {
                    Circle().fill(Brand.amber).frame(width: 6, height: 6)
                    Text(j.title).font(.system(size: S(12))).foregroundStyle(Brand.ink).lineLimit(1)
                    Spacer()
                    Text(t.available ? "next" : "waits").font(.system(size: S(11))).foregroundStyle(Brand.mute)
                    Button("Run it here") { t.runHere(j.id) }.buttonStyle(CardButton())
                }
            }
        }
        .padding(14).frame(width: S(400), alignment: .leading).background(Brand.panel)
    }
}

struct LivePicture: View {
    @ObservedObject private var t = TestMac.shared
    var body: some View {
        ZStack {
            Brand.bg
            if let f = t.frame { Image(nsImage: f).resizable().scaledToFit() }
            else { Text(t.connected ? "Waiting for the picture" : "Connection lost: it goes on there").font(.system(size: S(11.5))).foregroundStyle(Brand.mute) }
        }
        .aspectRatio(t.frame.map { $0.size.width / max($0.size.height, 1) } ?? 1.6, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 8)).overlay(RoundedRectangle(cornerRadius: 8).stroke(Brand.line2))
    }
}

/// The live picture over the whole window; a click outside or Esc closes it.
struct TestMacBig: View {
    @ObservedObject private var t = TestMac.shared
    var body: some View {
        if t.bigOpen {
            ZStack {
                Color.black.opacity(0.75).ignoresSafeArea().onTapGesture { t.bigOpen = false }
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text(t.current?.title ?? "The test is over").font(.system(size: S(14), weight: .semibold)).foregroundStyle(Brand.cream)
                        if let j = t.current { JobTime(job: j).font(.system(size: S(12))).foregroundStyle(Brand.mute) }
                        Spacer()
                        Button("Close") { t.bigOpen = false }.buttonStyle(CardButton()).keyboardShortcut(.cancelAction)
                    }
                    LivePicture()
                }
                .padding(16).background(RoundedRectangle(cornerRadius: 18).fill(Brand.panel)).overlay(RoundedRectangle(cornerRadius: 18).stroke(Brand.line2))
                .padding(40)
            }
        }
    }
}

/// The session's test, on its card.
struct TestJobRow: View {
    @ObservedObject var session: TerminalSession
    var narrow = false       // in the session list: no picture, the words need the width
    @ObservedObject private var t = TestMac.shared
    var body: some View {
        if t.role == .desk, let j = t.shown(session) {
            Button { t.panelOpen = true } label: {
                HStack(spacing: 10) {
                    if !narrow { ZStack {
                        Brand.panel2
                        if let i = t.thumbs[j.id] { Image(nsImage: i).resizable().scaledToFill() } else { PixelIcon(name: "test", size: 14).foregroundStyle(Brand.mute) }
                    }
                    .frame(width: 64, height: 40).clipShape(RoundedRectangle(cornerRadius: 4)).overlay(RoundedRectangle(cornerRadius: 4).stroke(Brand.line2)) }
                    VStack(alignment: .leading, spacing: 5) {
                        Text(j.title).font(.system(size: S(12))).foregroundStyle(Brand.ink).lineLimit(1)
                        JobSteps(job: j)
                        HStack(spacing: 0) {
                            Text(state(j)).foregroundStyle(color(j)).lineLimit(1)
                            if j.state == .running { Text(" · ").foregroundStyle(Brand.green); JobTime(job: j, steps: false).foregroundStyle(Brand.green) }
                        }.font(.system(size: S(10.5)))
                    }
                }
                .padding(.horizontal, 9).padding(.vertical, 7).frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 9).fill(Brand.bg)).overlay(RoundedRectangle(cornerRadius: 9).stroke(Brand.line))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).pointerStyle(.link).help(j.note ?? j.title)
        }
    }
    private func state(_ j: TestJob) -> String {
        let mac = t.peer?.name ?? "the Test Mac"
        switch j.state {
        case .waiting: return t.available ? "next on \(mac)" : "waits for \(mac)"
        case .running: return "on \(mac)"
        case .done: return "\(j.passed ?? 0) of \(j.steps.count) steps fine"
        case .failed: return "did not finish: " + (j.note ?? "no result")
        case .stopped: return "stopped"
        case .here: return "runs here, in the background"
        }
    }
    private func color(_ j: TestJob) -> Color {
        switch j.state {
        case .running: return Brand.green
        case .done: return j.passed == j.steps.count ? Brand.green : Brand.amber
        case .failed: return Brand.red
        default: return Brand.mute
        }
    }
}

/// The Test Mac is off: 10 s to say no, then the test runs here (choice second-mac-away C). Same look as every countdown.
struct TestMacCountdown: View {
    @ObservedObject private var t = TestMac.shared
    @Environment(\.accessibilityReduceMotion) private var still
    var body: some View {
        if let c = t.countdown, let j = t.jobs.first(where: { $0.id == c.job }) {
            VStack(alignment: .leading, spacing: 9) {
                PierCountdown(left: c.left, total: TestMac.Countdown.total, buoys: j.steps.count, still: still)
                    .frame(height: S(66)).clipShape(RoundedRectangle(cornerRadius: 9))
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(t.peer?.name ?? "The Test Mac") is \(words(t).0): testing here in \(c.left) s").font(.system(size: S(13.5), weight: .semibold)).foregroundStyle(Brand.cream)
                        Text("\(j.title) · in the background, no window in front").font(.system(size: S(11))).foregroundStyle(Brand.mute).lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    Button { t.keepWaiting() } label: { PixelGhost(title: "Cancel") }.buttonStyle(SteerButton()).help("Wait for the Test Mac")
                    ActionButton(title: "Now", icon: "test", primary: true) { t.runHere(j.id) }
                }
            }
            .padding(12).frame(width: S(500))
            .background(RoundedRectangle(cornerRadius: 14).fill(Brand.panel)).overlay(RoundedRectangle(cornerRadius: 14).stroke(Brand.amber.opacity(0.45)))
            .shadow(color: .black.opacity(0.55), radius: 18, y: 8)
        }
    }
}

// MARK: - Settings › Test Mac, and the first question on a new Mac (choice second-mac-connect A)

struct RolePicker: View {
    let role: TestMac.Role?
    let pick: (TestMac.Role) -> Void
    var body: some View {
        HStack(spacing: 10) { card(.desk, "My desk", "I work here"); card(.station, "Test Mac", "Claude tests here") }
    }
    private func card(_ r: TestMac.Role, _ title: String, _ sub: String) -> some View {
        let on = role == r
        return Button { pick(r) } label: {
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(on ? .white : Brand.ink)
                Text(sub).font(.system(size: 12)).foregroundStyle(on ? Brand.ink : Brand.mute)
            }
            .padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12).fill(on ? Brand.amberDim : Brand.panel2)).overlay(RoundedRectangle(cornerRadius: 12).stroke(on ? Brand.amber : Brand.line2))
            .contentShape(Rectangle())
        }.buttonStyle(SteerButton()).accessibilityAddTraits(on ? .isSelected : [])
    }
}

struct TestMacSettings: View {
    @ObservedObject private var t = TestMac.shared
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 8) {
                Text("WHAT IS THIS MAC FOR?").font(Brand.label(9)).tracking(0.8).foregroundStyle(Brand.mute)
                RolePicker(role: t.role) { t.setRole($0) }
            }
            if t.role == .desk { DeskSetup() } else { StationSetup() }
        }
    }
}

private struct Box<C: View>: View {
    var hot = false
    @ViewBuilder let content: C
    var body: some View {
        VStack(alignment: .leading, spacing: 12) { content }
            .padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 14).fill(Brand.panel)).overlay(RoundedRectangle(cornerRadius: 14).stroke(hot ? Brand.amber : Brand.line))
    }
}

/// Your Mac: find the Test Mac, type its code; once paired, how it is doing.
private struct DeskSetup: View {
    @ObservedObject private var t = TestMac.shared
    @State private var code = ""
    @State private var address = ""
    @State private var byAddress = false
    @FocusState private var typing: Bool

    var body: some View {
        Group {
            if let p = t.peer { paired(p) }
            else if let f = t.nearby.first { found(f) }
            else {
                Box {
                    Text("Add a Test Mac").font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
                    ForEach(Array(["Install Steerify on the other Mac", "Open it and pick Test Mac", "It shows up here: type its code"].enumerated()), id: \.offset) { i, s in
                        HStack(spacing: 10) {
                            Text("\(i + 1)").font(Brand.label(12)).foregroundStyle(Brand.amber).frame(width: 14)
                            Text(s).font(.system(size: 12.5)).foregroundStyle(Brand.ink)
                        }
                    }
                    HStack(spacing: 7) { PulseDot(color: Brand.blue, pulsing: true); Text("Looking on this network").font(.system(size: 11.5)).foregroundStyle(Brand.mute) }
                }
            }
        }
        .onAppear { t.findNearby(t.peer == nil && TestMac.enabled); address = t.peer?.address ?? "" }
        .onDisappear { t.findNearby(false) }
    }

    private func found(_ f: TestMacNet.Found) -> some View {
        Box(hot: true) {
            Text("\(f.name) is nearby").font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
            Text("It runs Steerify and wants to be your Test Mac. Type the code on its screen.").font(.system(size: 12)).foregroundStyle(Brand.mute)
            ZStack {
                PairCode(code: code)
                // The real field, invisible over the boxes: typing and paste work as anywhere.
                TextField("", text: $code).textFieldStyle(.plain).focused($typing).opacity(0.02).frame(width: 250, height: 44).accessibilityLabel("Code")
                    .onChange(of: code) { _, c in let d = String(c.filter { "0123456789".contains($0) }.prefix(TestMacPairing.digits)); if d != c { code = d } }
                    .onSubmit { connect(f) }
            }
            .frame(maxWidth: .infinity)
            HStack {
                if let e = t.pairError { Text(e).font(.system(size: 11.5)).foregroundStyle(Brand.red).fixedSize(horizontal: false, vertical: true) }
                else { Text("Both Macs on the same network. The code works once.").font(.system(size: 11)).foregroundStyle(Brand.mute) }
                Spacer()
                ActionButton(title: t.pairingWith == nil ? "Connect" : "Connecting", icon: "test", primary: true) { connect(f) }
                    .disabled(code.count < TestMacPairing.digits || t.pairingWith != nil)
            }
            if t.nearby.count > 1 { Text("Also nearby: " + t.nearby.dropFirst().map(\.name).joined(separator: ", ")).font(.system(size: 11)).foregroundStyle(Brand.mute) }
        }
        .onAppear { typing = true }
    }
    private func connect(_ f: TestMacNet.Found) {
        guard code.count == TestMacPairing.digits, t.pairingWith == nil else { return }
        t.pair(f.endpoint, name: f.name, code: code); code = ""
    }

    private func paired(_ p: TestMacPeer) -> some View {
        let (word, color) = words(t)
        return VStack(alignment: .leading, spacing: 12) {
            Box {
                HStack(spacing: 10) {
                    ArtIcon(name: "testmac", size: 30, tile: true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(p.name).font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
                        Text(word.uppercased()).font(Brand.label(8)).tracking(0.6).foregroundStyle(color)
                    }
                    Spacer()
                    Button("Disconnect") { t.forget(); t.findNearby(true) }.buttonStyle(CardButton())
                }
                Text(t.connected ? "Tests that open windows, screenshots and films run there. Results come back to the session that asked."
                                 : "Open Steerify on it, on the same network. Until then tests run here, in the background, after a 10 s countdown.")
                    .font(.system(size: 12)).foregroundStyle(Brand.mute).fixedSize(horizontal: false, vertical: true)
            }
            Button(byAddress ? "Hide the address" : "Not on the same network?") { byAddress.toggle() }.buttonStyle(.plain).font(.system(size: 11.5)).foregroundStyle(Brand.amber).pointerStyle(.link)
            if byAddress {
                HStack {
                    TextField("Its address on your VPN, e.g. studio.tail1234.ts.net", text: $address).textFieldStyle(.roundedBorder).onSubmit { t.setAddress(address) }
                    Button("Save") { t.setAddress(address) }.buttonStyle(CardButton())
                }
                Text("Used when the two Macs don't see each other. The connection is encrypted with the key of this pairing either way.").font(.system(size: 11)).foregroundStyle(Brand.mute)
            }
        }
    }
}

/// The Test Mac: its code, and what it still needs to test on its own.
struct StationSetup: View {
    @ObservedObject private var t = TestMac.shared
    @ObservedObject private var perms = PermissionStore.shared
    @State private var clicks = AXIsProcessTrusted()

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Box(hot: t.code != nil) {
                if let c = t.code {
                    Text("TYPE THIS ON YOUR MAC").font(Brand.label(8)).tracking(0.8).foregroundStyle(Brand.mute)
                    PairCode(code: c)
                    Text("On your Mac: Steerify › Settings › Test Mac. It works once.").font(.system(size: 11.5)).foregroundStyle(Brand.mute)
                } else if let p = t.peer {
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Tests for \(p.name)").font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
                            Text((t.paused ? "paused" : t.connected ? "connected" : "waiting for it").uppercased()).font(Brand.label(8)).foregroundStyle(t.connected && !t.paused ? Brand.green : Brand.amber)
                        }
                        Spacer()
                        Button("Disconnect") { t.forget() }.buttonStyle(CardButton())
                        ActionButton(title: t.paused ? "Test again" : "Pause", icon: "test", primary: t.paused) { t.setPaused(!t.paused) }
                    }
                } else {
                    ActionButton(title: "Show a code", icon: "test", primary: true) { t.pairError = nil; t.showCode() }
                }
                if let e = t.pairError { Text(e).font(.system(size: 11.5)).foregroundStyle(Brand.red) }
            }
            VStack(alignment: .leading, spacing: 0) {
                Text("READY TO TEST?").font(Brand.label(8)).tracking(0.8).foregroundStyle(Brand.mute).padding(.bottom, 6)
                row("Screen Recording", "pictures and films", perms.states[.screen] == .on, "Allow") { Task { await Permission.screen.request(); await perms.refresh() } }
                row("Accessibility", "Claude clicks and types", clicks, "Allow") {
                    clicks = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
                }
                row("Files", "Desktop, Documents, Downloads", perms.states[.files] == .on, "Allow") { Task { await Permission.files.request(); await perms.refresh() } }
                row("Claude Code signed in", t.claudeReady == nil ? "checking" : "it tests with this Mac's account", t.claudeReady == true, "Check again") { t.checkClaude() }
                row("Unlocked", "it stays awake by itself; turn off the lock in System Settings", !t.locked, "Open") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Lock-Screen-Settings.extension")!)
                }
            }
            Text("Projects are cloned here at their first test, with this Mac's own git sign-in. Files git ignores (.env, keys) never travel: put them in the project's folder once.")
                .font(.system(size: 11)).foregroundStyle(Brand.mute).fixedSize(horizontal: false, vertical: true)
            Button("Show the projects folder") {
                let d = TestMacStore.dir.appendingPathComponent("projects", isDirectory: true)
                try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
                NSWorkspace.shared.open(d)
            }.buttonStyle(.plain).font(.system(size: 11.5)).foregroundStyle(Brand.amber).pointerStyle(.link)
        }
        .task { await perms.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in clicks = AXIsProcessTrusted(); t.checkClaude(); Task { await perms.refresh() } }
    }

    private func row(_ title: String, _ sub: String, _ ok: Bool, _ action: String, _ go: @escaping () -> Void) -> some View {
        HStack(spacing: 9) {
            Text(ok ? "✓" : "!").font(.system(size: 13, weight: .bold)).foregroundStyle(ok ? Brand.green : Brand.amber).frame(width: 12)
            Text(title).font(.system(size: 12.5)).foregroundStyle(Brand.ink)
            Text(sub).font(.system(size: 11)).foregroundStyle(Brand.mute).lineLimit(1)
            Spacer()
            if ok { Text("on").font(.system(size: 11.5)).foregroundStyle(Brand.mute) }
            else { Button(action, action: go).buttonStyle(CardButton()) }
        }
        .padding(.vertical, 7)
        .overlay(alignment: .top) { Rectangle().fill(Brand.line).frame(height: 1) }
    }
}

/// First launch, before anything else: what is this Mac for?
struct MacRoleSheet: View {
    let done: (TestMac.Role) -> Void
    @ObservedObject private var t = TestMac.shared
    @State private var station = false
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("What is this Mac for?").font(.system(size: S(18), weight: .semibold)).foregroundStyle(.white)
            RolePicker(role: station ? .station : nil) { r in
                t.setRole(r)
                if r == .desk { done(.desk) } else { station = true }
            }
            if station {
                StationSetup()
                HStack { Spacer(); ActionButton(title: "Done", icon: "test", primary: true) { done(.station) } }
            }
        }
        .padding(S(22)).frame(width: S(560))
        .background(RoundedRectangle(cornerRadius: 24).fill(Brand.bg)).overlay(RoundedRectangle(cornerRadius: 24).stroke(Brand.line2))
    }
}

// MARK: - Release setup: the testing branch, on top of any flow (TestingBranch.swift)

struct TestingBranchRow: View {
    @Binding var config: TestingConfig
    let project: Project
    @State private var inTest: [(repo: String, feature: String)] = []
    var body: some View {
        let on = config.on ?? true
        VStack(alignment: .leading, spacing: 8) {
            Text("TESTING · WHAT THE TEST MAC BUILDS").font(Brand.label(9)).foregroundStyle(Brand.mute).padding(.top, 4)
            HStack(alignment: .top, spacing: 10) {
                card("Together", ["every feature in test, merged", "one branch: \(config.branch ?? "testing")", "finds what breaks between them"], on) { config.on = true }
                card("One by one", ["only the feature that asks", "a branch each: steer-test/<feature>", "nothing else can break it"], !on) { config.on = false }
            }
            if on, !inTest.isEmpty {
                HStack(spacing: 6) {
                    Text("In test now").font(.system(size: S(11))).foregroundStyle(Brand.mute)
                    ForEach(inTest, id: \.feature) { f in
                        HStack(spacing: 5) {
                            Text(f.feature).font(.system(size: S(10.5), design: .monospaced)).foregroundStyle(Brand.cream).lineLimit(1)
                            Button { TestingBranch(repo: f.repo, base: "").takeOut(f.feature); load() } label: { Image(systemName: "xmark").font(.system(size: S(8), weight: .bold)) }
                                .buttonStyle(SteerButton()).foregroundStyle(Brand.mute).help("Take it out of the testing branch")
                        }
                        .padding(.horizontal, 8).padding(.vertical, 3).background(Capsule().fill(Brand.panel2)).overlay(Capsule().stroke(Brand.line2))
                    }
                }
            }
        }
        .onAppear(perform: load)
    }
    private func load() {
        let repos = project.repos.filter(\.exists).map(\.path)
        DispatchQueue.global(qos: .userInitiated).async {
            let f = repos.flatMap { r in TestingBranch(repo: r, base: "").features().map { (repo: r, feature: $0) } }
            DispatchQueue.main.async { inTest = f }
        }
    }
    private func card(_ title: String, _ lines: [String], _ on: Bool, _ pick: @escaping () -> Void) -> some View {
        Button(action: pick) {
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(title.uppercased()).font(Brand.label(9)).tracking(0.6).foregroundStyle(on ? Brand.amber : Brand.mute)
                    Spacer()
                    if on { Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(Brand.amber) }
                }
                ForEach(lines, id: \.self) { Text("· " + $0).font(.system(size: S(11))).foregroundStyle(Brand.ink.opacity(0.85)).fixedSize(horizontal: false, vertical: true) }
            }
            .padding(10).frame(maxWidth: .infinity, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: 12).fill(Brand.panel2)).overlay(RoundedRectangle(cornerRadius: 12).stroke(on ? Brand.amber : Brand.line, lineWidth: on ? 2 : 1))
            .contentShape(Rectangle())
        }.buttonStyle(SteerButton())
    }
}
