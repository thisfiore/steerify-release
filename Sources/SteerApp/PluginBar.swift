import SwiftUI
import AppKit

// Plug-ins in the tab bar (choice plugin-icons, pick C): one pixel icon per installed standard, left of the phone,
// with its news as a badge and its own menu (open, check / remove with Claude); "+" opens the Standards gallery.
// Design system pieces: "Icon button" + "Popover menu" (design/design.json, group Plug-ins).

/// A standard's sprite (crab = Feedback, palette = Design system), drawn on a pixel grid.
struct StandardSprite: View {
    let icon: String?
    var px: CGFloat = 2
    private var rows: [String] { icon == "palette" ? StandardCover.palette : StandardCover.crab }
    private var colors: [Character: Color] {
        icon == "palette"
            ? ["p": Color(hex: 0xc9a36b), "1": Brand.amber, "2": Brand.blue, "3": Brand.green, "4": Brand.violet, "b": Brand.cream]
            : ["r": Color(hex: 0xe0533d), "c": Brand.cream]
    }
    var body: some View {
        let w = CGFloat(rows.map(\.count).max() ?? 0), h = CGFloat(rows.count)
        Canvas { ctx, _ in
            for (y, row) in rows.enumerated() { for (x, ch) in row.enumerated() {
                if let c = colors[ch] { ctx.fill(Path(CGRect(x: CGFloat(x) * px, y: CGFloat(y) * px, width: px, height: px)), with: .color(c)) }
            } }
        }
        .frame(width: w * px, height: h * px)
    }
}

@MainActor
extension Standard {
    /// News worth a badge: Feedback = reports from your users not picked up yet.
    func news(in p: Project) -> Int {
        guard id == "feedback" else { return 0 }
        return RequestLog.cached(p.boardDir).filter { $0.fromFeedback && $0.status == "filed" }.count
    }
    /// Links the installed standard offers in its menu.
    func links(in p: Project) -> [(String, URL)] {
        guard id == "feedback", let c = FeedbackInbox.config(p) else { return [] }
        return [("Public roadmap", "\(c.url)/roadmap/\(c.slug)"), ("Feedback form", "\(c.url)/f/\(c.slug)")]
            .compactMap { t, u in URL(string: u).map { (t, $0) } }
    }
}

struct PluginBar: View {
    @EnvironmentObject var model: AppModel
    let project: Project
    var body: some View {
        let installed = StandardLibrary.all().filter { $0.isInstalled(in: project) }
        HStack(spacing: S(6)) {
            ForEach(installed) { s in PluginIcon(standard: s, project: project) }
            Button { model.galleryTab = "standards"; model.recipesOpen = true } label: {
                Text("+").font(.system(size: S(14), weight: .semibold)).foregroundStyle(Brand.mute)
                    .frame(width: S(30), height: S(28))
                    .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Brand.line2, style: StrokeStyle(lineWidth: 1, dash: [3, 3])))
                    .contentShape(Rectangle())
            }.buttonStyle(SteerButton()).help("Add a plug-in (a standard Claude installs)")
            Rectangle().fill(Brand.line2).frame(width: 1, height: S(18)).padding(.horizontal, S(2))
        }
    }
}

struct PluginIcon: View {
    @EnvironmentObject var model: AppModel
    let standard: Standard
    let project: Project
    @State private var open = false
    var body: some View {
        let n = standard.news(in: project)
        Button { open.toggle() } label: {
            StandardSprite(icon: standard.icon, px: S(2))
                .frame(width: S(34), height: S(28))
                .background(RoundedRectangle(cornerRadius: 9).fill(open ? Brand.panel2 : .clear))
                .overlay(RoundedRectangle(cornerRadius: 9).stroke(open ? Brand.line2 : .clear))
                .overlay(alignment: .topTrailing) {
                    if n > 0 {
                        Text("\(n)").font(.system(size: S(9), weight: .bold, design: .monospaced)).foregroundStyle(.black)
                            .padding(.horizontal, 4).background(RoundedRectangle(cornerRadius: 6).fill(Brand.red)).offset(x: 3, y: -3)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(SteerButton())
        .help(standard.name + (n > 0 ? " · \(n) new" : ""))
        .popover(isPresented: $open, arrowEdge: .bottom) { menu(n) }
    }

    private func menu(_ n: Int) -> some View {
        VStack(alignment: .leading, spacing: S(2)) {
            HStack(spacing: S(8)) {
                StandardSprite(icon: standard.icon, px: S(2))
                Text(standard.name).font(.system(size: S(13), weight: .semibold)).foregroundStyle(.white)
                Spacer()
                if n > 0 { Pill(text: "\(n) new", color: Brand.red) }
            }.padding(.bottom, S(4))
            if let m = standard.hostedMockup(in: project) {
                row("Open") { model.mockupOpen = MockupOpen(projectId: project.id, mockup: m) }
            }
            ForEach(standard.links(in: project), id: \.0) { t, u in row(t, external: true) { NSWorkspace.shared.open(u) } }
            row("Check with Claude", claude: true) { model.installStandard(standard, in: project) }
            Rectangle().fill(Brand.line).frame(height: 1).padding(.vertical, S(3))
            row("Remove with Claude…", muted: true) { model.removeStandard(standard, in: project) }
        }
        .padding(S(10)).frame(width: S(240))
        .background(Brand.panel)
    }

    private func row(_ title: String, claude: Bool = false, external: Bool = false, muted: Bool = false, _ run: @escaping () -> Void) -> some View {
        Button { open = false; run() } label: {
            HStack(spacing: S(6)) {
                if claude { ClaudeSpark(size: S(10), color: Brand.claude) }
                Text(title).font(.system(size: S(12.5))).foregroundStyle(muted ? Brand.mute : claude ? Brand.claude : Brand.ink)
                Spacer()
                if external { Image(systemName: "arrow.up.right").font(.system(size: S(9))).foregroundStyle(Brand.mute) }
            }
            .padding(.horizontal, S(6)).padding(.vertical, S(6)).contentShape(Rectangle())
        }.buttonStyle(SteerButton())
    }
}

extension AppModel {
    /// Remove = a request on the board + a Claude session briefed to undo what the standard's install changed.
    func removeStandard(_ s: Standard, in p: Project) {
        let id = RequestLog.newId() + "-std"
        RequestLog.edit(p.boardDir, id: id, create: true) { r in
            r["at"] = RequestLog.now(); r["text"] = "Remove the \(s.name) standard"; r["title"] = "Remove: \(s.name)"
            r["kind"] = "task"; r["status"] = "working"; r["became"] = [String](); r["client"] = "standard"; r["source"] = "standard:" + s.id
        }
        var item = ItemRef(ref: "request:" + id)!
        item.title = "Remove: " + s.name
        let brief = """
            REMOVE THE STANDARD "\(s.name)" from this project (request \(id); the user chose Remove with Claude on its plug-in icon).
            What its install changed: \(s.changes.joined(separator: "; ")). Guide it followed: \(s.guide).
            First list what you would remove and ask with one choice (keep data / remove all); never delete user content without that answer.
            Then undo it so `\(s.installed ?? "its key")` is gone from steerify.json, deliver one To test card and update_request \(id).
            """
        start(projectId: p.id, item: item, intent: .install, dry: CommandLine.arguments.contains("--dry-sessions"), extraBrief: brief)
    }
}
