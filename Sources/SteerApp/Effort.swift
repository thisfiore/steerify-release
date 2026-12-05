import SwiftUI

/// How hard Claude thinks in a request's sessions (`claude --effort`). Picked in the request sheet before Go and kept
/// on the request (requests.json → effort), so the very first message and every resume run at it, instead of whatever
/// the session happened to be set to (request r261202-174315-fbd3c3cb, choice request-effort-default).
enum Effort: String, CaseIterable, Identifiable {
    case low, medium, high, xhigh, max
    var id: String { rawValue }
    var label: String { self == .xhigh ? "x-high" : rawValue }

    /// What Steerify suggests: thinking work (a feature to plan, a question, a root cause) high, the rest medium.
    static func suggested(kind: RequestKind, text: String) -> Effort {
        let t = text.lowercased()
        let deep = ["plan", "root cause", "root-cause", "analy", "why does", "why is", "investigat", "architect", "design"]
        if deep.contains(where: { t.contains($0) }) { return .high }
        switch kind {
        case .feature, .question: return .high
        case .fix, .refine, .task: return .medium
        }
    }

    /// Settings → Behaviour: what the sheet starts on before you touch it.
    enum Start: String, CaseIterable, Identifiable {
        case suggest, last
        var id: String { rawValue }
        var title: String { self == .suggest ? "Suggested by kind" : "Last one you used" }
    }
    static var start: Start { Start(rawValue: Prefs.store.string(forKey: Prefs.effortStart) ?? "") ?? .suggest }
    static var last: Effort? { Effort(rawValue: Prefs.store.string(forKey: Prefs.lastEffort) ?? "") }

    /// The level the sheet starts on.
    static func initial(kind: RequestKind, text: String) -> Effort {
        start == .last ? (last ?? suggested(kind: kind, text: text)) : suggested(kind: kind, text: text)
    }

    /// The effort a session for this item runs at: its request's, or the request it came from (what it became).
    /// nil = no request behind it, or one filed without a level (phone, feedback form): Claude's own setting.
    static func of(ref: String?, also: [String] = [], boardDir: String) -> Effort? {
        let refs = ([ref].compactMap { $0 } + also)
        guard !refs.isEmpty else { return nil }
        let all = RequestLog.load(boardDir).filter { $0.effort != nil }
        guard !all.isEmpty else { return nil }
        for r in refs {
            if r.hasPrefix("request:"), let q = all.first(where: { "request:" + $0.id == r }) { return Effort(rawValue: q.effort!) }
        }
        for r in refs {
            if let q = all.first(where: { $0.became.contains(r) }) { return Effort(rawValue: q.effort!) }
        }
        return nil
    }

    /// `claude` arguments with the item's effort first (left alone when the command already names one).
    static func args(_ command: [String], ref: String?, also: [String], boardDir: String) -> [String] {
        guard !command.contains("--effort"), let e = of(ref: ref, also: also, boardDir: boardDir) else { return command }
        return ["--effort", e.rawValue] + command
    }
}

/// The effort row in the request sheet: five levels, the suggested one marked ✦.
struct EffortPicker: View {
    let value: Effort
    let suggested: Effort
    let why: String
    let pick: (Effort) -> Void

    var body: some View {
        HStack(spacing: 6) {
            Text("EFFORT").font(Brand.label(8.5)).tracking(0.8).foregroundStyle(Brand.mute)
            ForEach(Effort.allCases) { e in
                let on = e == value
                Button { pick(e) } label: {
                    Text((e == suggested ? "✦ " : "") + e.label.uppercased()).font(Brand.label(8.5)).tracking(0.5)
                        .foregroundStyle(on ? Color(hex: 0x1a1200) : Brand.cream)
                        .padding(.horizontal, 7).padding(.vertical, 2)
                        .background(Capsule().fill(on ? Brand.amber : .clear))
                        .overlay(Capsule().stroke(on ? Brand.amber : Brand.line2))
                }
                .buttonStyle(.plain).pointerStyle(.link)
                .help(e == suggested ? "Suggested: \(why)" : "Claude runs this request at \(e.label) effort, from the first message")
            }
            Text(why).font(.system(size: S(11))).foregroundStyle(Brand.mute).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 0)
        }
    }
}

/// Settings → Behaviour → Effort of a new request.
struct EffortStartRow: View {
    @AppStorage(Prefs.effortStart, store: Prefs.store) private var start = Effort.Start.suggest.rawValue
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ArtIcon(name: "gear", size: 28, tile: true)
            VStack(alignment: .leading, spacing: 3) {
                Text("Effort of a new request").font(.system(size: 13, weight: .semibold)).foregroundStyle(Brand.ink)
                Text("What the request sheet starts on. Suggested: a feature, a question or a plan high, a fix medium. Either way you can change it before Go; the request keeps it on every resume.")
                    .font(.system(size: 11.5)).foregroundStyle(Brand.mute).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            Picker("", selection: $start) {
                ForEach(Effort.Start.allCases) { s in Text(s.title).tag(s.rawValue) }
            }
            .labelsHidden().frame(width: 200)
        }
        .padding(12)
    }
}
