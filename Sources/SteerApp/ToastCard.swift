import SwiftUI

// Notifications as a small card at the bottom left of the board (choice toast-look, pick B): a pixel scene for its
// kind, a verb in the pixel face and up to 2 lines of words, → to the item. The full message stays on hover.
// The card is tinted with its kind's colour (request r261203-191732: plain dark cards went unnoticed).
// UX pattern "Done → toast with a jump" (design/design.json).

extension View {
    /// Room under a page's last card so a toast (bottom left, ~2 lines tall) never covers its buttons: you can always
    /// scroll the last CTA above it (request r261210-111954). On the content inside a board page's main vertical scroll.
    /// Plain padding, not `contentMargins`: on macOS the margin band swallowed clicks on the cards scrolled under it
    /// (OK / Refine / Broken / Discuss dead until you reached the bottom, request r261210-175601).
    func toastRoom() -> some View { padding(.bottom, S(96) + Brand.canvasGap + 16) }
}

struct ToastLook: Equatable {
    enum Kind { case delivered, shipped, chosen, approved, problem, info }
    let kind: Kind
    let verb: String
    let subject: String?

    var color: Color {
        switch kind {
        case .delivered: return Brand.blue
        case .shipped: return Brand.claude
        case .chosen: return Brand.amber
        case .approved: return Brand.green
        case .problem: return Brand.red
        case .info: return Brand.cream
        }
    }
    var icon: String {
        switch kind {
        case .delivered: return "boat"
        case .shipped: return "rocket"
        case .chosen: return "choice"
        case .approved: return "check"
        case .problem: return "term"
        case .info: return "claude"
        }
    }

    /// Short words from any message: a verb (from the message or its item's kind) + the quoted name or the next words.
    static func of(_ message: String, ref: String?) -> ToastLook {
        let m = message.trimmingCharacters(in: .whitespaces)
        let lower = m.lowercased()
        let quoted: String? = {
            for (o, c) in [("“", "”"), ("\"", "\"")] {
                if let a = m.range(of: o), let b = m.range(of: c, range: a.upperBound..<m.endIndex), a.upperBound < b.lowerBound {
                    return String(m[a.upperBound..<b.lowerBound])
                }
            }
            return nil
        }()
        let kind: Kind = {
            if ["couldn't", "couldn’t", "wasn't", "didn't", "failed", "error", "can't"].contains(where: lower.contains) { return .problem }
            if lower.hasPrefix("delivered") || ref?.hasPrefix("test:") == true { return .delivered }
            if ["shipped", "released", "deploy", "live"].contains(where: lower.contains) || ref?.hasPrefix("release") == true { return .shipped }
            if lower.hasPrefix("you chose") || lower.contains("decided") || lower.contains("picked") || ref?.hasPrefix("choice:") == true { return .chosen }
            if lower.contains("approved") || lower.contains("done") || lower.contains("confirmed") { return .approved }
            return .info
        }()
        let words = m.replacingOccurrences(of: "“", with: "").replacingOccurrences(of: "”", with: "")
            .split(whereSeparator: { $0 == " " || $0 == "·" || $0 == ":" }).map(String.init).filter { !$0.isEmpty && $0 != "→" && $0 != "->" }
        let known = ["delivered", "shipped", "released", "approved", "decided", "updated", "saved", "added", "removed", "fixed", "done", "picked"]
        let verb: String
        var rest: [String]
        if let f = words.first, known.contains(f.lowercased()) { verb = f; rest = Array(words.dropFirst()) }
        else {
            switch kind {
            case .delivered: verb = "Delivered"
            case .shipped: verb = "Shipped"
            case .chosen: verb = "Chosen"
            case .approved: verb = "Done"
            case .problem: verb = "Problem"
            case .info: verb = words.first ?? "Note"
            }
            rest = kind == .info ? Array(words.dropFirst()) : words
        }
        func short(_ s: [String]) -> String? {
            guard !s.isEmpty else { return nil }
            return s.prefix(14).joined(separator: " ") + (s.count > 14 ? "…" : "")
        }
        let subject = (quoted.map { short($0.split(separator: " ").map(String.init)) ?? $0 } ?? short(rest))
            .map { $0.prefix(1).uppercased() + $0.dropFirst() }
        return ToastLook(kind: kind, verb: verb, subject: subject)
    }
}

/// The scene: a dark square, a strip of sea, the kind's pixel sprite bobbing on it.
struct ToastScene: View {
    let look: ToastLook
    var body: some View {
        TimelineView(.animation(minimumInterval: 0.3)) { tl in
            let t = tl.date.timeIntervalSinceReferenceDate
            ZStack(alignment: .bottom) {
                RoundedRectangle(cornerRadius: 9).fill(Color(hex: 0x0d1016))
                Canvas { ctx, size in
                    let px: CGFloat = 3
                    for (i, (x, y)) in [(3, 2), (14, 4), (19, 1)].enumerated() where CGFloat(x) * px < size.width {
                        ctx.fill(Path(CGRect(x: CGFloat(x) * px, y: CGFloat(y) * px, width: px - 0.5, height: px - 0.5)),
                                 with: .color(Brand.cream.opacity((Int(t * 2) + i) % 3 == 0 ? 0.25 : 0.8)))
                    }
                    let ph = Int(t * 2)
                    for x in 0..<Int(size.width / px) where (x + ph) % 5 < 3 {
                        ctx.fill(Path(CGRect(x: CGFloat(x) * px, y: size.height - px * 3, width: px - 0.5, height: px - 0.5)), with: .color(Brand.line2))
                    }
                }
                PixelIcon(name: look.icon, size: S(22)).foregroundStyle(look.color)
                    .offset(y: -S(9) + (Int(t * 2) % 2 == 0 ? 0 : -1.5))
            }
            .frame(width: S(64), height: S(44))
            .clipShape(RoundedRectangle(cornerRadius: 9))
        }
    }
}

struct ToastCard: View {
    @EnvironmentObject var model: AppModel
    let toast: AppModel.Toast
    @State private var hover = false
    var body: some View {
        let look = ToastLook.of(toast.message, ref: toast.ref)
        let canOpen = toast.ref != nil && toast.projectId != nil
        HStack(spacing: S(12)) {
            ToastScene(look: look)
            VStack(alignment: .leading, spacing: S(3)) {
                HStack(spacing: S(6)) {
                    Text(look.verb.uppercased()).font(Brand.label(12)).tracking(1).foregroundStyle(look.color)
                    // About another project: its avatar, so you know it is not this one (you stay here).
                    if let pid = toast.projectId, pid != model.selectedProjectId, let p = model.projects.first(where: { $0.id == pid }) {
                        PixelAvatar(name: p.name, size: S(13), projectId: p.id)
                    }
                }
                if let s = look.subject {
                    Text(s).font(.system(size: S(14), weight: .semibold)).foregroundStyle(.white)
                        .lineLimit(2).truncationMode(.tail).fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: S(340), alignment: .leading)
                }
            }
            if let undo = toast.undo {
                Button(toast.undoLabel) { undo(); model.toast = nil }
                    .buttonStyle(SteerButton()).font(.system(size: S(12), weight: .semibold)).foregroundStyle(Brand.amber)
            }
            if canOpen {
                Image(systemName: "arrow.right").font(.system(size: S(12), weight: .heavy)).foregroundStyle(Color(hex: 0x1a1200))
                    .frame(width: S(26), height: S(26)).background(RoundedRectangle(cornerRadius: 7).fill(Brand.amber))
            }
        }
        .padding(.leading, S(10)).padding(.trailing, S(12)).padding(.vertical, S(10))
        .background(
            ZStack {
                RoundedRectangle(cornerRadius: 14).fill(Brand.panel)
                RoundedRectangle(cornerRadius: 14).fill(LinearGradient(colors: [look.color.opacity(0.34), look.color.opacity(0.16)],
                                                                       startPoint: .leading, endPoint: .trailing))
            }
        )
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(look.color.opacity(hover ? 0.9 : 0.55), lineWidth: 1.5))
        .overlay(alignment: .topTrailing) {
            if hover {
                Button { model.toast = nil } label: { Image(systemName: "xmark").font(.system(size: S(8), weight: .bold)) }
                    .buttonStyle(SteerButton()).foregroundStyle(Brand.mute).padding(S(5))
            }
        }
        .shadow(color: .black.opacity(0.55), radius: 18, y: 8)
        .contentShape(Rectangle())
        .onTapGesture {
            guard let ref = toast.ref, let pid = toast.projectId else { return }
            model.openCombo(projectId: pid, ref: ref, startNew: false); model.toast = nil
        }
        .onHover { hover = $0 }
        .help(toast.message)
    }
}
