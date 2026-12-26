import SwiftUI
import AppKit

// Standards (choice standards-shape A: one gallery for Recipes + Standards, with categories, tags and search).
// A recipe starts a new project; a standard adds something to the project you have, installed by a briefed Claude
// session. Each standard is a folder in the steerify skill: standards/<id>/standard.json (what the card shows) +
// INSTALL.md (what Claude follows). The app ships them and copies them to ~/.claude/skills/steerify/standards.

struct Standard: Decodable, Identifiable, Equatable {
    let id: String
    let name: String
    var line: String = ""
    var category: String = "Other"
    var tags: [String] = []
    var icon: String? = nil
    var youGet: [String] = []
    var changes: [String] = []
    var steps: [String] = []
    /// A key path in steerify.json that exists once it is installed (e.g. "feedback.inbox").
    var installed: String? = nil
    var page: String? = nil
    /// A mockup the standard hosts on the board once installed (e.g. "design-system": the design system's gallery).
    var mockup: String? = nil
    var folder: URL = URL(fileURLWithPath: "/")
    enum CodingKeys: String, CodingKey { case id, name, line, category, tags, icon, youGet, changes, steps, installed, page, mockup }

    /// The installed standard's own page on the board (its mockup), when it exists.
    func hostedMockup(in p: Project) -> String? {
        guard let m = mockup, FileManager.default.fileExists(atPath: (p.boardDir as NSString).appendingPathComponent("mockups/\(m)/mockup.json")) else { return nil }
        return m
    }

    /// The guide Claude follows: the copy in ~/.claude (what sessions read), else the shipped one.
    var guide: String {
        let home = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/skills/steerify/standards/\(id)/INSTALL.md")
        return FileManager.default.fileExists(atPath: home.path) ? home.path : folder.appendingPathComponent("INSTALL.md").path
    }

    func isInstalled(in p: Project) -> Bool {
        guard let key = installed, let d = FileManager.default.contents(atPath: p.manifest),
              var o: Any = try? JSONSerialization.jsonObject(with: d) else { return false }
        for k in key.split(separator: ".") {
            guard let next = (o as? [String: Any])?[String(k)] else { return false }
            o = next
        }
        return !((o as? String)?.isEmpty ?? false)
    }

    var haystack: String { ([name, line, category] + tags + youGet + changes).joined(separator: " ").lowercased() }
}

enum StandardLibrary {
    /// Shipped in the app (Resources/skills/steerify/standards); STEERIFY_STANDARDS points a test copy at a folder;
    /// a development build reads the repo's copy.
    static var root: URL? {
        if let e = ProcessInfo.processInfo.environment["STEERIFY_STANDARDS"] { return URL(fileURLWithPath: e) }
        if let b = Bundle.main.url(forResource: "standards", withExtension: nil, subdirectory: "skills/steerify") { return b }
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("skills/steerify/standards")
        if FileManager.default.fileExists(atPath: repo.path) { return repo }
        let home = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/skills/steerify/standards")
        return FileManager.default.fileExists(atPath: home.path) ? home : nil
    }

    static func all() -> [Standard] {
        guard let root else { return [] }
        struct Index: Decodable { struct Item: Decodable { let id: String }; let standards: [Item] }
        let ids = (try? Data(contentsOf: root.appendingPathComponent("index.json"))).flatMap { try? JSONDecoder().decode(Index.self, from: $0) }?.standards.map(\.id)
            ?? ((try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []).sorted()
        return ids.compactMap { id in
            let f = root.appendingPathComponent(id, isDirectory: true)
            guard let d = try? Data(contentsOf: f.appendingPathComponent("standard.json")), var s = try? JSONDecoder().decode(Standard.self, from: d) else { return nil }
            s.folder = f
            return s
        }
    }
}

extension AppModel {
    /// Install = a request on the board ("Install: Feedback from your users") + a Claude session briefed with the guide.
    func installStandard(_ s: Standard, in p: Project) {
        let id = RequestLog.newId() + "-std"
        RequestLog.edit(p.boardDir, id: id, create: true) { r in
            r["at"] = RequestLog.now(); r["text"] = "Install the \(s.name) standard"; r["title"] = "Install: \(s.name)"
            r["kind"] = "feature"; r["status"] = "working"; r["became"] = [String](); r["client"] = "standard"; r["source"] = "standard:" + s.id
        }
        var item = ItemRef(ref: "request:" + id)!
        item.title = "Install: " + s.name
        let brief = """
            INSTALL THE STANDARD "\(s.name)" in this project (request \(id); the user pressed Install in Steerify's Standards gallery, so it is approved: do not draft a chapter).
            Follow \(s.guide) step by step, in order. Check what is already there before each step; skip what does not apply and say why.
            What the user was told they get: \(s.youGet.joined(separator: "; ")).
            What you may change: \(s.changes.joined(separator: "; ")).
            Questions only the user can answer (where a button goes, which chapters are public) go on the board as choices. Finish with one To test card and update_request \(id).
            """
        if CommandLine.arguments.contains("--dry-sessions") { FileHandle.standardError.write(("BRIEF\n" + brief + "\n").data(using: .utf8)!) }
        recipesOpen = false
        start(projectId: p.id, item: item, intent: .install, dry: CommandLine.arguments.contains("--dry-sessions"), extraBrief: brief)
    }
}

// MARK: - Cards

struct StandardCard: View {
    @EnvironmentObject var model: AppModel
    let standard: Standard
    let project: Project?
    @State private var hover = false

    var body: some View {
        let done = project.map { standard.isInstalled(in: $0) } ?? false
        VStack(alignment: .leading, spacing: 0) {
            StandardCover(icon: standard.icon, steps: standard.steps).frame(height: S(150)).clipped()
            VStack(alignment: .leading, spacing: S(6)) {
                HStack {
                    Text(standard.category.uppercased()).font(Brand.label(9.5)).tracking(1).foregroundStyle(Brand.amber)
                    Spacer()
                    if done { Text("INSTALLED").font(Brand.label(8.5)).foregroundStyle(Brand.green)
                        .padding(.horizontal, 5).padding(.vertical, 1).overlay(RoundedRectangle(cornerRadius: 4).stroke(Brand.green.opacity(0.6))) }
                }
                Text(standard.name).font(.system(size: S(15), weight: .bold)).foregroundStyle(.white)
                Text(standard.line).font(.system(size: S(11.5))).foregroundStyle(Brand.mute).lineLimit(3).fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(standard.youGet.prefix(4), id: \.self) { g in
                        HStack(alignment: .firstTextBaseline, spacing: 5) {
                            Image(systemName: "checkmark").font(.system(size: S(8), weight: .bold)).foregroundStyle(Brand.green)
                            Text(g).font(.system(size: S(11))).foregroundStyle(Brand.ink.opacity(0.85)).lineLimit(1)
                        }
                    }
                }
                TagRow(tags: standard.tags)
                Spacer(minLength: 0)
                HStack {
                    if let p = project {
                        Button { model.installStandard(standard, in: p) } label: {
                            HStack(spacing: 4) { ClaudeSpark(size: S(10), color: done ? Brand.claude : .black); Text(done ? "Check with Claude" : "Install with Claude") }
                                .font(.system(size: S(11.5), weight: .semibold))
                        }
                        .buttonStyle(SteerButton()).foregroundStyle(done ? Brand.claude : .black)
                        .padding(.horizontal, done ? 0 : 8).padding(.vertical, done ? 0 : 4)
                        .background(RoundedRectangle(cornerRadius: 9).fill(done ? Color.clear : Brand.claude))
                        .help(done ? "Already in \(p.name): Claude checks every step and fixes what is missing" : "Claude adds it to \(p.name), step by step, and puts it on To test")
                    } else {
                        Text("Open a project to install it").font(.system(size: S(10.5))).foregroundStyle(Brand.mute)
                    }
                    Spacer()
                    if done, let p = project, let m = standard.hostedMockup(in: p) {
                        Button { model.recipesOpen = false; model.mockupOpen = MockupOpen(projectId: p.id, mockup: m) } label: {
                            Text("Open").font(.system(size: S(11.5), weight: .semibold)).foregroundStyle(.black)
                                .padding(.horizontal, 10).padding(.vertical, 4)
                                .background(RoundedRectangle(cornerRadius: 9).fill(Brand.amber))
                        }.buttonStyle(SteerButton()).help("See it in \(p.name)")
                    } else {
                        Text("Claude changes: \(standard.changes.count)").font(.system(size: S(10))).foregroundStyle(Brand.mute)
                            .help(standard.changes.joined(separator: "\n"))
                    }
                }
            }
            .padding(S(12))
            .frame(maxWidth: .infinity, minHeight: S(200), alignment: .topLeading)
        }
        .background(Brand.panel2)
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(hover ? Brand.amber : Brand.line))
        .onHover { hover = $0 }
    }
}

struct TagRow: View {
    let tags: [String]
    var body: some View {
        if !tags.isEmpty {
            HStack(spacing: 4) {
                ForEach(tags.prefix(5), id: \.self) { t in
                    Text(t).font(.system(size: S(9.5), weight: .medium)).foregroundStyle(Brand.mute)
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .overlay(Capsule().stroke(Brand.line2))
                }
            }.lineLimit(1)
        }
    }
}

/// The picture on a standard's card: a small, readable sample of what you get (request r261224-123335: both cards
/// showed the same beach). Feedback = a report in the form and the roadmap page it lands on; Design system = colours,
/// type and components. Built from the app's own pieces, so it stays sharp at every text size.
struct StandardCover: View {
    let icon: String?
    var steps: [String] = []     // a standard without a picture of its own shows its steps
    static let crab = [".c.....c.", "rr.....rr", "rr.rrr.rr", ".rrrrrrr.", "..rrrrr..", ".r.r.r.r."]
    static let palette = ["..ppppp...", ".ppppppp..", "pp1pp2ppp.", "ppppppp3pp", "pp..pppppp", "pp...pp4pp", "ppp..ppppb", ".pppppppb.", "..ppppbb..", "......b..."]
    static let mac = ["ffffffffff", "f........f", "f.......gf", "f......g.f", "f.g...g..f", "f..g.g...f", "f...g....f", "ffffffffff", "...ssss...", "..ssssss.."]

    var body: some View {
        ZStack {
            Color(hex: 0x0d1016)
            Group { if icon == "palette" { design } else if icon == "crab" { feedback } else if icon == "mac" { testing } else { plain } }.padding(S(10))
        }
        .accessibilityHidden(true)
    }

    // MARK: Feedback: what your user sends → what they follow

    private var feedback: some View {
        HStack(spacing: S(8)) {
            VStack(alignment: .leading, spacing: S(8)) {
                caption("Your user writes")
                HStack(spacing: S(4)) { kind("Bug", Brand.red, on: true); kind("Feature", Brand.mute); kind("Question", Brand.mute) }
                Text("Export does nothing").font(.system(size: S(10.5))).foregroundStyle(Brand.ink)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).padding(S(7))
                    .background(RoundedRectangle(cornerRadius: 6).fill(Brand.bg)).overlay(RoundedRectangle(cornerRadius: 6).stroke(Brand.line2))
                button("Send", Brand.amber).frame(maxWidth: .infinity, alignment: .trailing)
            }
            .modifier(Sheet())
            StandardSprite(icon: "crab", px: S(2))
            VStack(alignment: .leading, spacing: S(8)) {
                caption("They follow it")
                step("Export button", "Live", Brand.green)
                step("Dark mode", "Building", Brand.amber)
                step("Shared lists", "Planned", Brand.blue)
                Spacer(minLength: 0)
            }
            .modifier(Sheet())
        }
    }

    private func kind(_ t: String, _ c: Color, on: Bool = false) -> some View {
        Text(t).font(.system(size: S(9), weight: .semibold)).foregroundStyle(c).fixedSize()
            .padding(.horizontal, S(5)).padding(.vertical, S(2))
            .background(Capsule().fill(on ? c.opacity(0.14) : .clear)).overlay(Capsule().stroke(on ? c.opacity(0.7) : Brand.line2))
    }

    private func step(_ t: String, _ state: String, _ c: Color) -> some View {
        HStack(spacing: S(5)) {
            Text(t).font(.system(size: S(10.5), weight: .medium)).foregroundStyle(Brand.ink).lineLimit(1)
            Spacer(minLength: 0)
            Circle().fill(c).frame(width: S(5), height: S(5))
            Text(state).font(.system(size: S(9.5), weight: .semibold)).foregroundStyle(c).fixedSize()
        }
        .padding(.vertical, S(2))
    }

    // MARK: Design system: colours, type, components

    private var design: some View {
        HStack(spacing: S(8)) {
            VStack(alignment: .leading, spacing: S(8)) {
                caption("Colours + type")
                HStack(spacing: S(4)) {
                    ForEach(Array([Brand.amber, Brand.blue, Brand.green, Brand.violet, Brand.red].enumerated()), id: \.offset) { _, c in
                        RoundedRectangle(cornerRadius: 5).fill(c).frame(maxWidth: .infinity).frame(height: S(24))
                    }
                }
                Spacer(minLength: 0)
                HStack(alignment: .firstTextBaseline, spacing: S(8)) {
                    Text("Aa").font(.system(size: S(34), weight: .bold)).foregroundStyle(Brand.cream)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Title").font(.system(size: S(12), weight: .bold)).foregroundStyle(.white)
                        Text("Body text").font(.system(size: S(10.5))).foregroundStyle(Brand.mute)
                    }
                }
            }
            .modifier(Sheet())
            VStack(alignment: .leading, spacing: S(8)) {
                HStack { caption("Components"); Spacer(minLength: 0); StandardSprite(icon: "palette", px: S(1.5)) }
                HStack(spacing: S(6)) {
                    button("Save", Brand.amber)
                    Text("Cancel").font(.system(size: S(10.5), weight: .semibold)).foregroundStyle(Brand.ink).fixedSize()
                        .padding(.horizontal, S(9)).padding(.vertical, S(4)).overlay(RoundedRectangle(cornerRadius: 6).stroke(Brand.line2))
                }
                HStack(spacing: S(4)) { Pill(text: "New", color: Brand.blue); Pill(text: "Done", color: Brand.green) }
                Spacer(minLength: 0)
                HStack(spacing: S(5)) {
                    Image(systemName: "magnifyingglass").font(.system(size: S(9)))
                    Text("Search…").font(.system(size: S(10.5)))
                    Spacer(minLength: 0)
                }
                .foregroundStyle(Brand.mute).padding(S(6))
                .background(RoundedRectangle(cornerRadius: 6).fill(Brand.bg)).overlay(RoundedRectangle(cornerRadius: 6).stroke(Brand.line2))
            }
            .modifier(Sheet())
        }
    }

    // MARK: Test Mac: what it tests → what a release waits for

    private var testing: some View {
        HStack(spacing: S(8)) {
            VStack(alignment: .leading, spacing: S(8)) {
                caption("What it tests")
                step("App", "Each feature", Brand.blue)
                step("Speed", "Before", Brand.amber)
                step("Update", "Released", Brand.green)
                Spacer(minLength: 0)
            }
            .modifier(Sheet())
            StandardSprite(icon: "mac", px: S(2))
            VStack(alignment: .leading, spacing: S(8)) {
                caption("Then it ships")
                step("Opens", "Passed", Brand.green)
                step("Speed", "Passed", Brand.green)
                Spacer(minLength: 0)
                button("Ship", Brand.green).frame(maxWidth: .infinity, alignment: .trailing)
            }
            .modifier(Sheet())
        }
    }

    // MARK: Any other standard: what Claude does, step by step

    private var plain: some View {
        VStack(alignment: .leading, spacing: S(6)) {
            caption("What Claude sets up")
            ForEach(Array(steps.prefix(5).enumerated()), id: \.offset) { i, t in
                HStack(spacing: S(7)) {
                    Text("\(i + 1)").font(.system(size: S(9.5), weight: .bold).monospacedDigit()).foregroundStyle(Brand.amber).frame(width: S(10))
                    Text(t).font(.system(size: S(11), weight: .medium)).foregroundStyle(Brand.ink).lineLimit(1)
                }
            }
        }
        .modifier(Sheet())
    }

    // MARK: Pieces

    private func caption(_ t: String) -> some View {
        Text(t).font(.system(size: S(9.5), weight: .semibold)).foregroundStyle(Brand.mute).lineLimit(1)
    }

    private func button(_ t: String, _ c: Color) -> some View {
        Text(t).font(.system(size: S(10.5), weight: .semibold)).foregroundStyle(.black).fixedSize()
            .padding(.horizontal, S(9)).padding(.vertical, S(4)).background(RoundedRectangle(cornerRadius: 6).fill(c))
    }

    private struct Sheet: ViewModifier {
        func body(content: Content) -> some View {
            content.padding(S(10)).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(RoundedRectangle(cornerRadius: 9).fill(Brand.panel2)).overlay(RoundedRectangle(cornerRadius: 9).stroke(Brand.line))
        }
    }
}
