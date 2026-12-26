import SwiftUI

// MARK: - Sessions mode: the sessions as cards, the terminal on demand (choice session-ui-mode, A; request r261204-133837)
//
// A third layout beside "tabs on top" and "list beside": the right side shows no terminal, only the sessions, grouped by
// state. Sessions that need you or are rowing are big cards (what it does now, its last action); the rest are compact
// rows (ready to release, waits on To test, idle, done). Every card and row opens its terminal in a drawer that slides
// up from the bottom (⌃`); ✕ goes back to the cards. Read from what Steerify already knows: hooks (status + last tool),
// the transcript's last reply (SessionOutlook) and the board (BoardTurn). No polling, no tokens.

/// The last tool call of a session, from the PreToolUse hook (status/<session>.act: tool \t time \t detail).
struct SessionActivity: Equatable {
    let tool: String
    let detail: String
    let at: Date

    static func read(_ id: UUID) -> SessionActivity? {
        let url = SessionHooks.dir.appendingPathComponent(id.uuidString + ".act")
        guard let s = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        let p = s.trimmingCharacters(in: .newlines).components(separatedBy: "\t")
        guard p.count >= 2, let t = Double(p[1]), !p[0].isEmpty else { return nil }
        return SessionActivity(tool: p[0], detail: p.count > 2 ? p[2] : "", at: Date(timeIntervalSince1970: t))
    }

    /// "Edit · SessionCards.swift", "Bash · Build the app", "steerify · deliver".
    var line: String {
        var name = tool
        if tool.hasPrefix("mcp__") {
            let parts = tool.split(separator: "_", omittingEmptySubsequences: true)
            name = parts.count >= 3 ? "\(parts[1]) · \(parts.dropFirst(2).joined(separator: "_"))" : tool
        }
        var d = detail.replacingOccurrences(of: "\\n", with: " ")
        if d.hasPrefix("/") { d = (d as NSString).lastPathComponent }
        return d.isEmpty ? name : name + " · " + d
    }
}

/// The groups of the Sessions mode, in the order they are shown.
enum SessionGroup: Int, CaseIterable {
    case needsYou, working, release, test, idle, done
    var title: String { ["Needs you", "Working", "Ready to release", "Waits on To test", "Idle", "Done"][rawValue] }
    var color: Color { [Brand.amber, Brand.green, Brand.violet, Brand.blue, Brand.cream.opacity(0.8), Brand.mute][rawValue] }
    var big: Bool { self == .needsYou || self == .working }
}

extension AppModel {
    func sessionGroup(_ s: TerminalSession) -> SessionGroup {
        if isWrapped(s) || !s.running { return .done }
        if s.kind != .claude { return .idle }
        if let t = yourTurn(s) {
            switch t.tab { case .release: return .release; case .test: return .test; default: return .needsYou }
        }
        if handedOff(s) { return .release }
        switch s.status {
        case .waiting: return .needsYou
        case .working, .starting: return .working
        default: break
        }
        switch outlook(s) {
        case .ask?, .next?: return .needsYou
        case .shells?: return .working
        default: return .idle
        }
    }
}

struct SessionCardsPane: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject private var hub = ProcessHub.shared
    let project: Project
    let terminal: (TerminalSession?) -> AnyView
    let leave: () -> Void
    @State private var drawer = false

    var body: some View {
        let all = model.orderedSessions(of: project.id)
        let groups = Dictionary(grouping: all) { model.sessionGroup($0) }
        let current = model.current(of: project.id)
        let shown = hub.shownShell(project) ?? current
        VStack(spacing: 0) {
            header(count: all.count)
            ZStack(alignment: .bottom) {
                ScrollView {
                    VStack(alignment: .leading, spacing: S(16)) {
                        if !all.isEmpty { OnbFirstCard(kind: .gallery, width: 460) }
                        if all.isEmpty {
                            Text("No sessions yet. Start one from an item, or with +.").font(.system(size: S(12))).foregroundStyle(Brand.mute)
                        }
                        ForEach(SessionGroup.allCases, id: \.self) { g in
                            if let list = groups[g], !list.isEmpty { group(g, list) }
                        }
                    }
                    .padding(S(14))
                    .padding(.bottom, drawer ? S(40) : 0)
                }
                .opacity(drawer ? 0.55 : 1)
                // Click outside the open terminal closes it (request r261204-182202).
                if drawer, shown != nil {
                    Color.black.opacity(0.001).contentShape(Rectangle())
                        .onTapGesture { withAnimation(.easeOut(duration: 0.2)) { drawer = false } }
                        .help("Click to close the terminal")
                }
                if drawer, let shown { drawerView(shown) }
            }
            if !project.processes.isEmpty { ProcessesSection(project: project, compact: drawer).padding(.horizontal, S(14)).padding(.bottom, S(drawer ? 6 : 8)) }
        }
        .background(Color(hex: 0x060708))
        .background { Button("") { withAnimation(.easeOut(duration: 0.2)) { drawer.toggle() } }.keyboardShortcut("`", modifiers: .control).opacity(0) }
        // Test hook: `--cards-drawer` opens the terminal drawer at once (screenshots of the on-demand terminal).
        .onAppear { if CommandLine.arguments.contains("--cards-drawer") { drawer = true } }
        .onChange(of: hub.shown[project.id]) { _, v in if v != nil { withAnimation(.easeOut(duration: 0.2)) { drawer = true } } }
        .onReceive(NotificationCenter.default.publisher(for: .steerifyBoardReloaded)) { _ in tick += 1 }
        .onReceive(NotificationCenter.default.publisher(for: .steerifyShowTerminal)) { n in
            if n.object as? String == project.id { hub.shown[project.id] = nil; withAnimation(.easeOut(duration: 0.2)) { drawer = true } }
        }
    }
    @State private var tick = 0

    private func open(_ s: TerminalSession) {
        hub.shown[project.id] = nil
        model.selectedSession[project.id] = s.id
        withAnimation(.easeOut(duration: 0.2)) { drawer = true }
    }

    // MARK: header

    private func header(count: Int) -> some View {
        HStack(spacing: S(8)) {
            Text("SESSIONS").font(Brand.label(9)).tracking(0.8).foregroundStyle(Brand.mute)
            Text("\(count)").font(Brand.label(9)).foregroundStyle(Brand.cream.opacity(0.8))
                .padding(.horizontal, 5).padding(.vertical, 1).background(RoundedRectangle(cornerRadius: 3).fill(Brand.panel2))
            Spacer()
            Button { withAnimation(.easeOut(duration: 0.2)) { drawer.toggle() } } label: {
                Text("⌃`").font(.system(size: S(10), design: .monospaced)).foregroundStyle(Brand.mute)
                    .padding(.horizontal, 4).padding(.vertical, 1).overlay(RoundedRectangle(cornerRadius: 3).stroke(Brand.line2))
            }
            .buttonStyle(SteerButton())
            .help("Open / close the terminal of the selected session (⌃`)")
            SessionModeSwitch(gallery: true, toGallery: {}, toTerminal: leave)
            NewSessionButton(project: project)
        }
        .padding(.horizontal, S(14)).padding(.vertical, S(9))
        .overlay(alignment: .bottom) { Rectangle().fill(Brand.line).frame(height: 1) }
    }

    // MARK: groups

    @ViewBuilder private func group(_ g: SessionGroup, _ list: [TerminalSession]) -> some View {
        VStack(alignment: .leading, spacing: S(7)) {
            HStack(spacing: S(7)) {
                Text(g.title.uppercased()).font(Brand.label(9)).tracking(0.8).foregroundStyle(g.color).fixedSize()
                Text("\(list.count)").font(Brand.label(9)).foregroundStyle(Brand.mute)
                Rectangle().fill(Brand.line).frame(height: 1).frame(minWidth: 8).layoutPriority(-1)
                if g == .release {
                    ForEach(model.groupShips(list, in: project)) { ship in
                        Button(action: ship.act) {
                            Text(ship.title + (ship.shipping ? "" : " →")).font(.system(size: S(11), weight: .semibold)).lineLimit(1).truncationMode(.middle)
                                .foregroundStyle(ship.shipping ? Brand.blue : Brand.violet)
                                .padding(.horizontal, 8).padding(.vertical, 2)
                                .background(Capsule().fill((ship.shipping ? Brand.blue : Brand.violet).opacity(0.12)))
                                .overlay(Capsule().stroke((ship.shipping ? Brand.blue : Brand.violet).opacity(0.45)))
                        }.buttonStyle(SteerButton()).pointerStyle(.link).help(ship.help)
                    }
                }
                if g == .done {
                    Button("Close all") { model.closeWrapped(projectId: project.id) }
                        .buttonStyle(SteerButton()).font(.system(size: S(11))).foregroundStyle(Brand.mute).fixedSize()
                }
            }
            if g.big && list.count == 1 {
                BigSessionCard(session: list[0], group: g, open: { open(list[0]) })
            } else if g.big {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: S(290)), spacing: S(9), alignment: .top)], alignment: .leading, spacing: S(9)) {
                    ForEach(list) { s in BigSessionCard(session: s, group: g, open: { open(s) }) }
                }
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: S(230)), spacing: S(8))], alignment: .leading, spacing: S(6)) {
                    ForEach(list) { s in CompactSessionRow(session: s, group: g, open: { open(s) }) }
                }
            }
        }
    }

    // MARK: terminal drawer

    private func drawerView(_ s: TerminalSession) -> some View {
        // The terminal reads as its own thing over the cards (request r261206-211528): a coloured frame, a lit header
        // with a TERMINAL label and the session's icon on a tile. Claude's colour for a Claude session, cream for a shell.
        let accent = s.kind == .claude ? Brand.claude : Brand.cream
        let frame = UnevenRoundedRectangle(topLeadingRadius: S(10), topTrailingRadius: S(10))
        return DrawerResize(accent: accent) {
            VStack(spacing: 0) {
                Rectangle().fill(accent).frame(height: 2)
                HStack(spacing: S(8)) {
                    HeaderPill(text: s.kind == .claude ? "TERMINAL" : hub.spec(of: s, in: project) != nil ? "PROCESS" : "SHELL", systemImage: "terminal.fill", color: accent)
                    AutoIcon(title: s.item?.title ?? s.title, size: S(20), tile: true)
                    Text(s.title).font(.system(size: S(13), weight: .semibold)).foregroundStyle(Brand.cream).lineLimit(1)
                    // A process shell gets its controls here: restart, stop, free its port (request r261209-174811).
                    if let spec = hub.spec(of: s, in: project) {
                        ProcessControls(spec: spec, project: project)
                        Spacer(minLength: 4)
                    } else {
                        Text(s.moodWord).font(.system(size: S(11))).foregroundStyle(s.moodColor)
                        Spacer()
                    }
                    SessionRefTiles(session: s, project: project)
                    CloseTile(size: 22, help: "Back to the cards (⌃`)") { withAnimation(.easeOut(duration: 0.2)) { drawer = false } }
                }
                .padding(.horizontal, S(12)).padding(.vertical, S(6))
                .background(ZStack { Brand.panel2; accent.opacity(0.13) })
                .overlay(alignment: .bottom) { Rectangle().fill(accent.opacity(0.45)).frame(height: 1) }
                if let spec = hub.spec(of: s, in: project) { ProcessPortBanner(spec: spec, project: project) }
                terminal(s).environment(\.compactTerminal, true)
            }
            .background(Color(nsColor: Theme.terminalBg))
            .clipShape(frame)
            .overlay { frame.strokeBorder(accent.opacity(0.6), lineWidth: 1) }
        }
        .shadow(color: .black.opacity(0.6), radius: 18, y: -8)
        .transition(.move(edge: .bottom))
    }
}

/// The terminal drawer's height: drag its top edge, double-click for the standard one (request r261215-145002).
/// Remembered as a share of the pane for every project. Its own view, so a drag redraws the drawer and not the cards.
struct DrawerResize<Content: View>: View {
    let accent: Color
    @ViewBuilder let content: Content
    /// 0 = never dragged: the standard height.
    @AppStorage(Prefs.drawerFraction, store: Prefs.store) private var saved: Double = 0
    @State private var dragged: CGFloat?      // the height under the pointer, saved when the drag ends
    @State private var start: CGFloat?
    @State private var hover = false

    /// Most of the height for the terminal, a strip of cards above to click back to (request r261204-182202).
    static func standard(_ h: CGFloat) -> CGFloat { max(min(h - S(90), h * 0.86), h * 0.62) }
    /// Never so small the prompt is gone, never over the whole pane: a strip above stays to click back to the cards.
    static func clamp(_ v: CGFloat, in h: CGFloat) -> CGFloat {
        let top = max(h - S(36), 0)
        return min(max(v, min(S(200), top)), top)
    }

    var body: some View {
        GeometryReader { geo in
            let h = geo.size.height
            let height = dragged.map { Self.clamp($0, in: h) } ?? (saved > 0 ? Self.clamp(h * saved, in: h) : Self.standard(h))
            content
                .frame(height: height)
                .overlay(alignment: .top) { handle(height, h) }
                .frame(maxHeight: .infinity, alignment: .bottom)
        }
    }

    private func handle(_ height: CGFloat, _ pane: CGFloat) -> some View {
        let lit = hover || start != nil
        return EdgeDragArea(
            moved: { up in
                let from = start ?? height
                if start == nil { start = from }
                dragged = Self.clamp(from + up, in: pane)
            },
            ended: {
                if let d = dragged, pane > 0 { saved = Double(d / pane) }
                dragged = nil; start = nil
            },
            doubleClicked: { withAnimation(.easeOut(duration: 0.2)) { saved = 0 } })
            .frame(height: 14)
            .overlay { Capsule().fill(lit ? Brand.cream : Brand.cream.opacity(0.75)).frame(width: lit ? 52 : 36, height: 4).allowsHitTesting(false) }
            .pointerStyle(.rowResize)
            .onHover { hover = $0 }
            .animation(.easeOut(duration: 0.12), value: lit)
            .help("Drag to resize · double-click: standard height")
            .offset(y: -6)
    }
}

/// The strip you grab on a horizontal edge: plain AppKit mouse events, so it also works on the first click of a window
/// that is not active. `moved` gets the distance from the press, up = +.
private struct EdgeDragArea: NSViewRepresentable {
    let moved: (CGFloat) -> Void
    let ended: () -> Void
    let doubleClicked: () -> Void

    final class Area: NSView {
        var area: EdgeDragArea?
        private var pressed: CGFloat?
        private var moving = false
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override var mouseDownCanMoveWindow: Bool { false }
        override func mouseDown(with e: NSEvent) {
            moving = false
            if e.clickCount == 2 { pressed = nil; area?.doubleClicked() } else { pressed = e.locationInWindow.y }
        }
        override func mouseDragged(with e: NSEvent) {
            guard let p = pressed else { return }
            moving = true
            area?.moved(e.locationInWindow.y - p)
        }
        override func mouseUp(with e: NSEvent) {
            if moving { area?.ended() }
            pressed = nil; moving = false
        }
    }

    func makeNSView(context: Context) -> Area { let v = Area(); v.area = self; return v }
    func updateNSView(_ v: Area, context: Context) { v.area = self }
}

// MARK: - Big card: needs you / working

struct BigSessionCard: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var session: TerminalSession
    let group: SessionGroup
    let open: () -> Void
    @State private var hover = false
    @State private var renaming = false

    var body: some View {
        let you = group == .needsYou
        let outlook = model.outlook(session)
        let turn = model.yourTurn(session)
        let act = SessionActivity.read(session.id)
        let step = model.step(session)
        VStack(alignment: .leading, spacing: S(8)) {
            HStack(alignment: .top, spacing: S(10)) {
                ZStack(alignment: .bottomTrailing) {
                    AutoIcon(title: session.item?.title ?? session.title, size: S(30))
                    PulseDot(color: session.moodColor, pulsing: session.status == .working).scaleEffect(0.8).offset(x: 4, y: 4)
                }
                VStack(alignment: .leading, spacing: 3) {
                    if let step { StepWord(step: step) }
                    if renaming {
                        SessionRenameField(session: session, editing: $renaming, size: 15)
                    } else {
                        HStack(alignment: .firstTextBaseline, spacing: 5) {
                            if session.pinned { PinMark() }
                            Text(session.title).font(.system(size: S(15), weight: .semibold)).foregroundStyle(Brand.cream)
                                .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                Spacer(minLength: 4)
                Text(stateLine(outlook, turn)).font(.system(size: S(11))).foregroundStyle(you ? Brand.amber : Brand.blue).lineLimit(1).fixedSize()
            }
            if let step { StepStrip(step: step) }
            TestJobRow(session: session)
            if let now = nowLine(outlook, turn) {
                Text(now).font(.system(size: S(12.5))).foregroundStyle(Brand.ink).lineLimit(3).fixedSize(horizontal: false, vertical: true)
            }
            if let act, session.status == .working || !you {
                HStack(spacing: 6) {
                    Text("●").foregroundStyle(Brand.claude)
                    Text(act.line).foregroundStyle(Brand.ink.opacity(0.7)).lineLimit(1).truncationMode(.middle)
                }
                .font(.system(size: S(10.5), design: .monospaced))
                .padding(.horizontal, 8).padding(.vertical, 5).frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color(hex: 0x08090b)))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Brand.line))
            }
            HStack(spacing: S(7)) {
                if let turn { TurnButton(session: session, turn: turn) }
                if case .next? = outlook {
                    Button("Go on") { model.goOn(session) }.buttonStyle(CardButton(primary: turn == nil)).help("Tell the session to take the next step it named")
                }
                Button("Terminal") { open() }.buttonStyle(CardButton(primary: false)).help("Open its terminal (⌃`)")
                Spacer()
                Text(session.repo.name).font(.system(size: S(10.5))).foregroundStyle(Brand.mute).lineLimit(1)
            }
        }
        .padding(S(12))
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 11).fill(Color(hex: 0x0e1014)))
        .background(RoundedRectangle(cornerRadius: 11).fill(LinearGradient(colors: [Brand.amber.opacity(you ? 0.09 : 0), .clear], startPoint: .top, endPoint: .center)))
        .overlay(RoundedRectangle(cornerRadius: 11).stroke(you ? Brand.amber : hover ? Brand.line2 : Brand.line))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture(perform: open)
        .contextMenu { SessionLabelMenu(session: session, renaming: $renaming) { model.close(session) } }
        .onReceive(NotificationCenter.default.publisher(for: .steerifyRenameSession)) { n in if n.object as? UUID == session.id { renaming = true } }
    }

    private func stateLine(_ o: SessionOutlook?, _ turn: BoardTurn?) -> String {
        let since = session.statusAt.map { Int(-$0.timeIntervalSinceNow / 60) } ?? 0
        let t = since < 1 ? "now" : since < 60 ? "\(since) min" : "\(since / 60) h"
        if session.status == .waiting { return "● needs you · \(t)" }
        switch o {
        case .ask?: return "● asks you · \(t)"
        case .next?: return "● next step · \(t)"
        default:
            if turn != nil { return "● your turn · \(t)" }
            return session.status == .idle ? session.moodWord : "\(session.moodWord) · \(t)"     // "idle 10m" has its time already
        }
    }

    /// What it does now, or what it waits on, in one or two lines.
    private func nowLine(_ o: SessionOutlook?, _ turn: BoardTurn?) -> String? {
        if session.status == .waiting {
            if let p = PendingPermission.read(session.id) { return "Asks to run \(p.tool): " + (p.description ?? String(p.body.prefix(90))) }
            return "Waits for you in its terminal"
        }
        if let turn { return "Your turn on \(turn.tab.title.capitalized.replacingOccurrences(of: "To Test", with: "To test"))" }
        switch o {
        case .ask(let t)?: return "Asks: " + t
        case .next(let t)?: return "Next: " + t
        case .shells(let n)?: return "\(n) background shell\(n == 1 ? "" : "s") still running"
        default: return nil
        }
    }
}

// MARK: - Compact row: ready to release / to test / idle / done

struct CompactSessionRow: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var session: TerminalSession
    let group: SessionGroup
    let open: () -> Void
    @State private var hover = false
    @State private var renaming = false

    var body: some View {
        let turn = group == .done ? nil : model.yourTurn(session)
        HStack(spacing: S(8)) {
            AutoIcon(title: session.item?.title ?? session.title, size: S(18)).opacity(group == .done ? 0.55 : 1)
            if renaming {
                SessionRenameField(session: session, editing: $renaming, size: 12.5)
            } else {
                if session.pinned { PinMark() }
                Text(session.title).font(.system(size: S(12.5), weight: .semibold))
                    .foregroundStyle(Brand.ink.opacity(group == .done ? 0.55 : 0.95)).lineLimit(1).truncationMode(.tail)
            }
            Spacer(minLength: 4)
            if hover, let turn { TurnButton(session: session, turn: turn) }
            else {
                let step = model.step(session)
                if let meta = meta(step) { Text(meta).font(.system(size: S(10.5))).foregroundStyle(Brand.mute).lineLimit(1) }
                if let step {
                    StepWord(step: step)
                    StepStrip(step: step, mini: true)
                }
            }
            // Every row can show its terminal too (pinned notes on the choice).
            Button(action: open) { Image(systemName: "terminal").font(.system(size: S(10.5))) }
                .buttonStyle(SteerButton()).foregroundStyle(hover ? Brand.cream : Brand.mute).help("Open its terminal")
            if group == .done || hover {
                Button { model.close(session) } label: { Image(systemName: "xmark").font(.system(size: S(8), weight: .bold)) }
                    .buttonStyle(SteerButton()).foregroundStyle(Brand.mute).help("Close session (the conversation stays resumable from its item)")
            }
        }
        .padding(.horizontal, S(10)).padding(.vertical, S(6))
        .background(RoundedRectangle(cornerRadius: 8).fill(hover ? Color(hex: 0x111318) : Color(hex: 0x0b0c0f)))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(hover ? Brand.line2 : Color(hex: 0x1b1e25)))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture(perform: open)
        .contextMenu { SessionLabelMenu(session: session, renaming: $renaming) { model.close(session) } }
        .onReceive(NotificationCenter.default.publisher(for: .steerifyRenameSession)) { n in if n.object as? UUID == session.id { renaming = true } }
    }

    /// What the step does not say: how long it is idle, why it is done. Without steps (free sessions, shells) the state.
    private func meta(_ step: SessionStep?) -> String? {
        switch group {
        case .done:
            if step?.who == .live { return nil }
            return model.isReleased(session) ? "released" : (model.outlook(session)?.line.replacingOccurrences(of: "done · ", with: "") ?? "done")
        case .release, .test: return step == nil ? session.moodWord : nil
        default: return step == nil ? session.moodWord : session.moodWord.replacingOccurrences(of: "idle ", with: "")
        }
    }
}

/// "Test →", "Answer →", "Ship Mac app · 3 →": opens the board item that waits on you (as on the session list).
struct TurnButton: View {
    @EnvironmentObject var model: AppModel
    let session: TerminalSession
    let turn: BoardTurn

    var body: some View {
        let ship = shipOf()
        Button {
            if let ship { model.selectedProjectId = session.projectId; model.askShip(projectId: session.projectId, product: ship.product.id, highlight: String(turn.ref.dropFirst("release:".count))) }
            else { model.focusItem(projectId: session.projectId, ref: turn.ref) }
        } label: {
            HStack(spacing: 3) {
                Text(ship?.title ?? (turn.verb + (turn.tab == .choice ? " on Choices" : ""))).font(.system(size: S(11), weight: .semibold)).lineLimit(1)
                Image(systemName: "arrow.right").font(.system(size: S(8), weight: .bold))
            }
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(Capsule().fill(Brand.violet.opacity(0.14))).overlay(Capsule().stroke(Brand.violet.opacity(0.5)))
            .foregroundStyle(Brand.violet)
        }
        .buttonStyle(SteerButton()).pointerStyle(.link).fixedSize()
    }

    private func shipOf() -> (product: ReleaseProduct, title: String, count: Int)? {
        guard turn.ref.hasPrefix("release:"), let p = model.projects.first(where: { $0.id == session.projectId }) else { return nil }
        let id = String(turn.ref.dropFirst("release:".count))
        guard let s = model.board(for: p).ships.first(where: { $0.id == id }) else { return nil }
        return model.shipLabel(s, in: p)
    }
}

struct CardButton: ButtonStyle {
    var primary = false
    func makeBody(configuration: Configuration) -> some View { CardLabel(configuration: configuration, primary: primary) }
    private struct CardLabel: View {
        let configuration: Configuration
        let primary: Bool
        @State private var hover = false
        var body: some View {
            configuration.label
                .font(.system(size: S(11.5), weight: .semibold))
                .foregroundStyle(primary ? Color(hex: 0x1a1200) : (hover ? Brand.cream : Brand.ink))
                .padding(.horizontal, 10).padding(.vertical, 4)
                .background(RoundedRectangle(cornerRadius: 6).fill(primary ? Brand.amber : Color(hex: hover ? 0x1e232a : 0x14171c)))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(primary ? Brand.amber : (hover ? Brand.mute.opacity(0.7) : Brand.line2)))
                .brightness(primary && hover ? 0.08 : 0)
                .opacity(configuration.isPressed ? 0.8 : 1)
                .scaleEffect(configuration.isPressed ? 0.97 : 1)
                .contentShape(Rectangle())
                .pointerStyle(.link)
                .onHover { hover = $0 }
                .animation(.easeOut(duration: 0.12), value: hover)
        }
    }
}

/// A plain button that gets a soft pill behind it on hover (hand pointer, pressed feedback).
struct HoverPillButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { PillLabel(configuration: configuration) }
    private struct PillLabel: View {
        let configuration: Configuration
        @State private var hover = false
        var body: some View {
            configuration.label
                .foregroundStyle(hover ? Brand.cream : Brand.mute)
                .background(RoundedRectangle(cornerRadius: 5).fill(hover ? Color.white.opacity(0.08) : .clear))
                .opacity(configuration.isPressed ? 0.75 : 1)
                .contentShape(Rectangle())
                .pointerStyle(.link)
                .onHover { hover = $0 }
                .animation(.easeOut(duration: 0.12), value: hover)
        }
    }
}

/// Gallery ⇄ Terminal: the same two-icon switch in both session headers (choice gallery-terminal-switch, icons).
struct SessionModeSwitch: View {
    let gallery: Bool
    let toGallery: () -> Void
    let toTerminal: () -> Void
    var body: some View {
        HStack(spacing: 0) {
            seg("square.grid.2x2", on: gallery, help: "Gallery: sessions as cards (⌘⇧B)", action: toGallery)
            Rectangle().fill(Brand.line2).frame(width: 1)
            seg("terminal", on: !gallery, help: "Terminal: the terminal with the session list (⌘⇧B)", action: toTerminal)
        }
        .fixedSize()
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Brand.line2))
    }
    private func seg(_ icon: String, on: Bool, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: S(11), weight: on ? .semibold : .regular))
                .foregroundStyle(on ? Brand.cream : Brand.mute)
                .frame(width: S(26), height: S(19))
                .background(on ? Brand.panel2 : .clear)
        }
        .buttonStyle(SegHover(on: on)).help(help)
    }
    private struct SegHover: ButtonStyle {
        let on: Bool
        func makeBody(configuration: Configuration) -> some View { SegLabel(configuration: configuration, on: on) }
        struct SegLabel: View {
            let configuration: Configuration
            let on: Bool
            @State private var hover = false
            var body: some View {
                configuration.label
                    .overlay(Color.white.opacity(!on && hover ? 0.08 : 0))
                    .brightness(!on && hover ? 0.25 : 0)
                    .opacity(configuration.isPressed ? 0.75 : 1)
                    .contentShape(Rectangle())
                    .pointerStyle(on ? .default : .link)
                    .onHover { hover = $0 }
                    .animation(.easeOut(duration: 0.12), value: hover)
            }
        }
    }
}

/// The terminal shown in the Gallery's drawer: its overlay (recap, screenshots) is drawn compact.
private struct CompactTerminalKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    var compactTerminal: Bool {
        get { self[CompactTerminalKey.self] }
        set { self[CompactTerminalKey.self] = newValue }
    }
}
