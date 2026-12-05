import SwiftUI

// MARK: - Cards ↔ sessions (choice build loop, 29 Nov)
//
// · Hovering a To test card or a choice lights up the session(s) working on it in the list on the right.
// · Option (Settings › Behaviour): the terminal shows that session while you hover, and goes back when you leave.
// · When Steerify sends your pick to a session, the session's row says so ("Got your pick …"), and while it builds.

/// What the pointer is on: the sessions linked to it light up. Its own small store, so hovering never redraws the app.
@MainActor
final class HoverLink: ObservableObject {
    static let shared = HoverLink()
    @Published private(set) var ids: Set<UUID> = []
    private var ref: String?
    private var peekTask: Task<Void, Never>?
    private var restore: (project: String, previous: UUID?, shown: UUID)?

    static let peekKey = "hoverPeekTerminal"
    static var peekOn: Bool { Prefs.store.bool(forKey: peekKey) }

    func hover(_ on: Bool, ref: String, projectId: String, model: AppModel) {
        if on {
            self.ref = ref
            let ss = model.relatedSessions(ref, projectId: projectId)
            let new = Set(ss.map(\.id))
            if new != ids { ids = new }
            peekTask?.cancel()
            guard Self.peekOn, let s = ss.first else { return }
            peekTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(600))          // a pass-over never swaps the terminal
                guard !Task.isCancelled, self.ref == ref else { return }
                let prev = model.selectedSession[projectId]
                guard prev != s.id else { return }
                if self.restore == nil { self.restore = (projectId, prev, s.id) } else { self.restore?.shown = s.id }
                model.selectedSession[projectId] = s.id
            }
        } else if self.ref == ref {
            self.ref = nil
            peekTask?.cancel()
            if !ids.isEmpty { ids = [] }
            guard let r = restore else { return }
            peekTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(350))         // moving to the next card keeps the peek
                guard !Task.isCancelled, self.ref == nil else { return }
                // You clicked into the session meanwhile: it stays.
                if model.selectedSession[r.project] == r.shown, let p = r.previous { model.selectedSession[r.project] = p }
                self.restore = nil
            }
        }
    }
}

extension AppModel {
    /// The live sessions working on an item: its own, the one that asked it (a choice), the one on the same feature.
    func relatedSessions(_ ref: String, projectId: String) -> [TerminalSession] {
        guard let p = projects.first(where: { $0.id == projectId }) else { return [] }
        var out = sessions.filter { $0.projectId == projectId && $0.running && $0.covers(ref) }
        if let o = originSession(for: ref, in: p), !out.contains(where: { $0 === o }) { out.append(o) }
        if out.isEmpty, let t = liveThreadSession(projectId: projectId, ref: ref) { out.append(t) }
        return out
    }
}

/// On a card: hovering it lights up its sessions (and, with the option on, shows the first one's terminal).
struct LinksSessions: ViewModifier {
    @EnvironmentObject var model: AppModel
    let ref: String
    let projectId: String
    func body(content: Content) -> some View {
        content.onHover { HoverLink.shared.hover($0, ref: ref, projectId: projectId, model: model) }
    }
}
extension View {
    func linksSessions(_ ref: String, projectId: String) -> some View { modifier(LinksSessions(ref: ref, projectId: projectId)) }
}

/// Your answer reached this session (Nudges.swift): what it got, when.
struct PingNote: Equatable { let text: String; let at: Date }

/// On the session row: "Got your pick" for 15 minutes after Steerify sent it, "building it" while it works.
struct PingFlag: View {
    @ObservedObject var session: TerminalSession
    /// Narrow session column: the label never truncates mid-word ("Got your pi…"); the pick wraps below it.
    var vertical = false
    var body: some View {
        if let p = session.pinged, Date().timeIntervalSince(p.at) < 15 * 60 {
            let working = session.status == .working
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Image(systemName: working ? "hammer.fill" : "arrow.down.left.circle.fill").font(.system(size: S(9), weight: .bold))
                if vertical {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(working ? "Building your pick" : "Got your pick").font(.system(size: S(10), weight: .semibold)).lineLimit(1).fixedSize()
                        if !p.text.isEmpty {
                            Text(p.text).font(.system(size: S(10))).foregroundStyle(Brand.green.opacity(0.8))
                                .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                } else {
                    Text((working ? "Building your pick · " : "Got your pick · ") + p.text).font(.system(size: S(10), weight: .semibold)).lineLimit(1)
                }
            }
            .foregroundStyle(Brand.green)
            .help("Steerify sent your answer to this session \(Self.ago(p.at)): \(p.text)")
        }
    }
    static func ago(_ d: Date) -> String {
        let m = Int(Date().timeIntervalSince(d) / 60)
        return m < 1 ? "just now" : "\(m) min ago"
    }
}
