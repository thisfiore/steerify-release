import SwiftUI

// MARK: - A roadmap that sorts itself (choice roadmap-shape: A, with B's themes from the local AI)
//
// Now     ★ focus, drafts, and chapters moving (wip / review / waiting on you, or touched in the last 7 days)
// Next    core still open, nothing moving
// Saved   every "later" key result, out of its chapter, in one shelf (Start when its time comes)
// Shipped core released and quiet for 7 days: folded, by week. Nothing is deleted; ⌘K finds everything.
// Themes stay the chips above the list, proposed by Apple Intelligence from the chapter names (SmartAreas).

enum RoadSegment: String, CaseIterable, Identifiable {
    case now, next, saved, shipped
    var id: String { rawValue }
    var title: String { ["now": "NOW", "next": "NEXT", "saved": "SAVED FOR LATER", "shipped": "SHIPPED"][rawValue]! }
    var rule: String {
        ["now": "★ focus, drafts, and work in progress touched in the last 3 days",
         "next": "core still open, nothing moving right now",
         "saved": "every “later” idea, out of its chapter",
         "shipped": "core released · by week · extras left stay inside"][rawValue]!
    }
    var color: Color { [.now: Brand.amber, .next: Brand.blue, .saved: Brand.violet, .shipped: Brand.green][self]! }
}

extension BoardStore {
    /// A "later" idea still open: it lives on the Saved shelf, not in its chapter's rows.
    static func isSaved(_ r: RoadItem) -> Bool { r.status != "done" && r.kind == "later" }

    /// Every chapter's segment, kept until the board changes (or the hour turns: "touched in the last 3 days"):
    /// sorting all of them again on each redraw made a roadmap change 7 ms slower.
    func segments() -> [String: RoadSegment] {
        let drafts = chapters.filter(\.draft).map(\.name).joined(separator: "\u{1f}")
        let key = "segments|\(Int(Date().timeIntervalSince1970 / 3600))|\(focus.joined(separator: "\u{1f}"))|\(drafts)"
        return memoized(key, durable: true) {
            Dictionary(grouping: roadmap, by: \.track).reduce(into: [:]) { $0[$1.key] = segment(of: $1.key, items: $1.value) }
        }
    }

    /// Where a chapter sits today. `items` = all its key results (any state).
    func segment(of track: String, items: [RoadItem], now: Date = Date()) -> RoadSegment {
        if focus.contains(track) || chapters.first(where: { $0.name == track })?.draft == true { return .now }
        // Moving = work in progress / in review / waiting on you, touched in the last 3 days. A young board has every
        // chapter "recent", so activity alone put 45 chapters in Now (first build of this choice).
        let busy = items.contains { ["wip", "review", "you"].contains($0.status) }
        let last = chapterActivity()[track].flatMap(Self.day)
        let fresh = last.map { now.timeIntervalSince($0) < 3 * 86400 } ?? false
        if track == RequestLog.fixesChapter { return busy && fresh ? .now : .next }
        if ChapterProgress(items).coreReleased { return .shipped }      // leftover extras stay inside, findable in ⌘K
        return busy && fresh ? .now : .next
    }

    /// The week a shipped chapter belongs to (its core release day, else its last activity).
    func shippedWeek(of track: String, items: [RoadItem]) -> String {
        let d = (ChapterProgress(items).releasedOn ?? chapterActivity()[track]).flatMap(Self.day)
        guard let d else { return "Earlier" }
        var cal = Calendar(identifier: .iso8601); cal.firstWeekday = 2
        let w = cal.component(.weekOfYear, from: d), thisWeek = cal.component(.weekOfYear, from: Date())
        return w == thisWeek ? "This week · \(w)" : "Week \(w)"
    }

    nonisolated static func day(_ s: String) -> Date? {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"
        return f.date(from: String(s.prefix(10)))
    }
}

/// One segment's header: its name, count and rule; Shipped (and any segment) folds on click, remembered per project.
struct RoadSegmentHeader: View {
    let segment: RoadSegment
    let count: Int
    @Binding var folded: Bool
    var body: some View {
        Button { withAnimation(.easeOut(duration: 0.15)) { folded.toggle() } } label: {
            HStack(spacing: 10) {
                Image(systemName: folded ? "chevron.right" : "chevron.down").font(.system(size: S(9), weight: .bold)).foregroundStyle(segment.color)
                Text(segment.title).font(Brand.label(10)).tracking(1).foregroundStyle(segment.color)
                Text("\(count)").font(.system(size: S(11.5), weight: .semibold).monospacedDigit()).foregroundStyle(Brand.cream)
                Text(segment.rule).font(.system(size: S(11))).foregroundStyle(Brand.mute).lineLimit(1)
                Rectangle().fill(segment.color.opacity(0.25)).frame(height: 1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.top, 14).padding(.bottom, 6)
        .help(folded ? "Show \(segment.title.lowercased())" : "Fold \(segment.title.lowercased())")
    }
}

/// The Saved-for-later shelf: one compact row per idea, its chapter in grey, Start when its time comes.
struct SavedShelf: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var board: BoardStore
    let items: [RoadItem]
    /// 8 ideas, the rest behind one row: the shelf keeps them without the noise (the list is newest chapter first).
    @State private var all = false
    var body: some View {
        let shown = all ? items : Array(items.prefix(8))
        VStack(alignment: .leading, spacing: 4) {
            ForEach(shown) { r in
                HStack(spacing: 10) {
                    Text(r.text.replacingOccurrences(of: "^Later:\\s*", with: "", options: .regularExpression))
                        .font(.system(size: S(12.5))).foregroundStyle(Brand.ink).lineLimit(1)
                    Text(r.track).font(.system(size: S(10.5))).foregroundStyle(Brand.mute).lineLimit(1)
                    Spacer(minLength: 8)
                    Button("Start") {
                        guard var x = ItemRef(ref: "road:" + r.id) else { return }
                        x.title = r.text; x.area = r.area
                        model.start(projectId: board.project.id, item: x, intent: .plan)
                    }
                    .buttonStyle(SteerButton()).font(.system(size: S(11), weight: .semibold)).foregroundStyle(Brand.violet)
                    .help("Its time has come: a session plans it")
                }
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: 7).fill(Brand.panel))
                .overlay(RoundedRectangle(cornerRadius: 7).stroke(Brand.line))
                .id("road:" + r.id)
            }
            if items.count > shown.count {
                Button { all = true } label: {
                    Text("+ \(items.count - shown.count) more saved").font(.system(size: S(12))).foregroundStyle(Brand.mute)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12).padding(.vertical, 7)
                        .overlay(RoundedRectangle(cornerRadius: 7).stroke(Brand.line2, style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
                }.buttonStyle(.plain)
            }
        }
    }
}

/// Which segments you folded, per project (Shipped starts folded).
@MainActor
final class SegmentFolds: ObservableObject {
    static let shared = SegmentFolds()
    @Published private var map: [String: Bool] = (Prefs.store.dictionary(forKey: "roadSegmentFolds") as? [String: Bool]) ?? [:]
    func folded(_ p: String, _ s: RoadSegment) -> Bool { map[p + "/" + s.rawValue] ?? (s == .shipped) }
    func set(_ p: String, _ s: RoadSegment, _ v: Bool) {
        map[p + "/" + s.rawValue] = v
        Prefs.store.set(map, forKey: "roadSegmentFolds")
    }
    func binding(_ p: String, _ s: RoadSegment) -> Binding<Bool> {
        Binding(get: { self.folded(p, s) }, set: { self.set(p, s, $0) })
    }
}

// MARK: - Rules in their chapter (choice requirements-tab, A: no tab; ⌘K still finds every requirement)

/// Which chapters show their rules unfolded (a jump to a requirement opens them).
@MainActor
final class RulesFolds: ObservableObject {
    static let shared = RulesFolds()
    @Published private var open = Set<String>()
    func isOpen(_ p: String, _ ch: String) -> Bool { open.contains(p + "/" + ch) }
    func open(_ p: String, _ ch: String) { open.insert(p + "/" + ch) }
    func toggle(_ p: String, _ ch: String) { if isOpen(p, ch) { open.remove(p + "/" + ch) } else { open.insert(p + "/" + ch) } }
}

/// "RULES · n" under a chapter's objective, folded: what Claude follows for this chapter, read when you want.
struct ChapterRules: View {
    @ObservedObject var board: BoardStore
    @ObservedObject private var folds = RulesFolds.shared
    let chapter: String
    var body: some View {
        let rules = board.requirements.filter { $0.group == chapter || BoardFiles.slug($0.group) == BoardFiles.slug(chapter) }
        if !rules.isEmpty {
            let open = folds.isOpen(board.project.id, chapter)
            let questions = rules.filter { $0.status == "question" && board.isOpen($0) }.count
            VStack(alignment: .leading, spacing: 4) {
                Button { withAnimation(.easeOut(duration: 0.12)) { folds.toggle(board.project.id, chapter) } } label: {
                    HStack(spacing: 6) {
                        Image(systemName: open ? "chevron.down" : "chevron.right").font(.system(size: S(8), weight: .bold))
                        Text("RULES · \(rules.count)").font(Brand.label(8.5)).tracking(0.7)
                        if questions > 0 { Text("\(questions) open").font(.system(size: S(10.5), weight: .semibold)).foregroundStyle(Brand.amber) }
                    }
                    .foregroundStyle(Brand.mute).contentShape(Rectangle())
                }
                .buttonStyle(.plain).help("What Claude follows for this chapter (the old Requirements tab)")
                if open {
                    ForEach(rules) { r in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(r.status == "question" ? "QUESTION" : r.status == "built" ? "BUILT" : "RULE")
                                .font(Brand.label(7.5)).tracking(0.6)
                                .foregroundStyle(r.status == "question" ? Brand.amber : r.status == "built" ? Brand.green : Brand.mute)
                                .frame(width: S(58), alignment: .leading)
                            Text(r.text).font(.system(size: S(11.5))).foregroundStyle(Brand.ink.opacity(0.85)).fixedSize(horizontal: false, vertical: true)
                        }
                        .id("req:" + r.id)
                    }
                }
            }
            .padding(.top, 4)
        }
    }
}
