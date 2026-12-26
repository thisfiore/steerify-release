import SwiftUI

// MARK: - Session column: To ship and Done grouped and compact (request r261204-180748)
//
// The column beside the terminal used to give every session the same tall card: nine "Release" sessions each with its own
// "Ship Mac app · 13 →" pill filled the column with one repeated button. Now the sessions that only wait on their release
// sit in one "To ship" group, with one Ship pill per product, and the finished ones in one folded "Done" group; both list
// their sessions as one-line rows. The sessions still at work keep their full card on top.

enum ColumnBucket { case active, toShip, done }

extension AppModel {
    /// Where a session goes in the column: still at work, only its release left, or through its cycle.
    func columnBucket(_ s: TerminalSession, wrapped: Set<UUID>) -> ColumnBucket {
        if wrapped.contains(s.id) || !s.running { return .done }
        if handedOff(s) { return .toShip }
        if s.kind == .claude, s.status != .working, let t = yourTurn(s), t.ref.hasPrefix("release:") { return .toShip }
        return .active
    }

    /// The products the To ship sessions wait on, once each: "Ship Mac app · 13".
    func columnShips(_ list: [TerminalSession], in p: Project) -> [(product: ReleaseProduct, title: String, count: Int)] {
        var seen = Set<String>(), out: [(product: ReleaseProduct, title: String, count: Int)] = []
        let ships = board(for: p).ships
        for s in list {
            guard let t = yourTurn(s), t.ref.hasPrefix("release:"),
                  let item = ships.first(where: { $0.id == String(t.ref.dropFirst("release:".count)) }),
                  let l = shipLabel(item, in: p), seen.insert(l.product.id).inserted else { continue }
            out.append(l)
        }
        return out
    }
}

// MARK: - "Ship all" on the Ready to release row (request r261224-132518)

/// One button at the end of the row, as "Close all" on Done: "Ship all · 3", or one per product when several wait.
/// While a release has the items it says so ("Shipping Mac app…") instead of leaving the row without a button.
struct GroupShip: Identifiable {
    let id: String
    let title: String
    let help: String
    var shipping = false
    let act: @MainActor () -> Void
}

extension AppModel {
    func groupShips(_ list: [TerminalSession], in p: Project) -> [GroupShip] {
        let b = board(for: p), busy = shippingIds(p.id)
        // The item each session waits to ship. The board's own turn: the session's is nil once a release has the item.
        var ready: [ShipItem] = [], going: [ShipItem] = []
        for s in list {
            guard let item = s.item, let t = b.yourTurn(of: [item.ref] + s.alsoRefs), t.ref.hasPrefix("release:"),
                  let x = b.ships.first(where: { $0.id == String(t.ref.dropFirst("release:".count)) }) else { continue }
            if busy.contains(x.id) { going.append(x) } else { ready.append(x) }
        }
        var out: [GroupShip] = [], shipping = Set<String>()
        for x in going {
            let pr = product(of: x, in: p), key = pr?.id ?? "-"
            guard shipping.insert(key).inserted else { continue }
            out.append(GroupShip(id: "shipping:" + key, title: "Shipping \(pr?.name ?? "")".trimmingCharacters(in: .whitespaces) + "…",
                                 help: "A release has these items. Click to see it.", shipping: true) { [weak self] in
                self?.showRelease(of: x, product: pr, in: p)
            })
        }
        // A product already shipping takes no second release: its new items wait for the next one.
        var products: [ReleaseProduct] = [], loose: [ShipItem] = []
        for x in ready {
            guard let pr = product(of: x, in: p) else { loose.append(x); continue }
            if !shipping.contains(pr.id), !products.contains(where: { $0.id == pr.id }) { products.append(pr) }
        }
        let one = products.count == 1 && loose.isEmpty && shipping.isEmpty
        for pr in products {
            let n = max(readyItems(pr, in: p).count, 1)
            out.append(GroupShip(id: "ship:" + pr.id, title: one ? "Ship all · \(n)" : "Ship \(pr.name) · \(n)",
                                 help: "Ship \(pr.name) with its \(n) ready item\(n == 1 ? "" : "s"): you check the list first") { [weak self] in
                self?.askShip(projectId: p.id, product: pr.id)
            })
        }
        // No product owns them: the Release tab ships them.
        if let x = loose.first {
            out.append(GroupShip(id: "ship:-", title: products.isEmpty && shipping.isEmpty ? "Ship all · \(loose.count)" : "Ship others · \(loose.count)",
                                 help: "Open them on the Release tab") { [weak self] in
                self?.focusItem(projectId: p.id, ref: "release:" + x.id)
            })
        }
        return out
    }

    /// The release that has this item: its shipping window, else the Claude session doing it, else the Release tab.
    private func showRelease(of x: ShipItem, product pr: ReleaseProduct?, in p: Project) {
        if let pr, let r = ShipRuns.shared.active[p.id + "/" + pr.id], r.phase == .shipping { ShipRuns.shared.shown = r.key; return }
        if let s = sessions.first(where: { $0.projectId == p.id && $0.running && $0.item?.ref.hasPrefix("release:") == true
            && $0.alsoRefs.contains("test:" + x.id) }) {
            selectedSession[p.id] = s.id
            NotificationCenter.default.post(name: .steerifyShowTerminal, object: p.id)
            return
        }
        focusItem(projectId: p.id, ref: "release:" + x.id)
    }
}

struct SessionColumnList: View {
    @EnvironmentObject var model: AppModel
    let project: Project
    let sessions: [TerminalSession]
    let wrapped: Set<UUID>
    let current: TerminalSession?
    let stage: (TerminalSession) -> BoardTab?
    /// Test hook only (`--session-column-shot`): fixed groups and ships instead of the board's.
    var fixedBucket: ((TerminalSession) -> ColumnBucket)? = nil
    var fixedShips: [(product: ReleaseProduct, title: String, count: Int)]? = nil
    @AppStorage("column.toShipOpen", store: Prefs.store) private var shipOpen = true
    @AppStorage("column.doneOpen", store: Prefs.store) private var doneOpen = false

    var body: some View {
        let buckets = Dictionary(grouping: sessions) { fixedBucket?($0) ?? model.columnBucket($0, wrapped: wrapped) }
        let active = buckets[.active] ?? [], toShip = buckets[.toShip] ?? [], done = buckets[.done] ?? []
        VStack(alignment: .leading, spacing: 3) {
            ForEach(active) { s in chip(s, compact: false) }
            if !toShip.isEmpty {
                header("TO SHIP", count: toShip.count, color: Brand.violet, open: $shipOpen)
                let ships = fixedShips ?? model.columnShips(toShip, in: project)
                if !ships.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(ships, id: \.product.id) { shipPill($0) }
                    }.padding(.horizontal, 6).padding(.bottom, 2)
                }
                rows(toShip, open: shipOpen)
            }
            if !done.isEmpty {
                header("DONE", count: done.count, color: Brand.green, open: $doneOpen) {
                    Button { model.closeWrapped(projectId: project.id) } label: {
                        Text("Close").font(.system(size: S(10), weight: .medium)).foregroundStyle(Brand.ink.opacity(0.7))
                    }
                    .buttonStyle(SteerButton()).pointerStyle(.link)
                    .help("Close the done sessions (pinned ones stay). Their conversations stay resumable from the item.")
                }
                rows(done, open: doneOpen)
            }
        }
    }

    /// Folded: only the selected session stays visible, so the terminal on the left always has its row.
    @ViewBuilder private func rows(_ list: [TerminalSession], open: Bool) -> some View {
        let shown = open ? list : list.filter { $0.id == current?.id }
        VStack(alignment: .leading, spacing: 0) {
            ForEach(shown) { s in chip(s, compact: true) }
        }
    }

    private func chip(_ s: TerminalSession, compact: Bool) -> some View {
        SessionChip2(session: s, selected: current?.id == s.id, wrapped: wrapped.contains(s.id), vertical: true,
                     stage: stage(s), compact: compact,
                     select: { model.selectedSession[project.id] = s.id }, close: { model.close(s) })
    }

    private func header(_ title: String, count: Int, color: Color, open: Binding<Bool>,
                        @ViewBuilder trailing: () -> some View = { EmptyView() }) -> some View {
        HStack(spacing: 5) {
            Button { withAnimation(.easeOut(duration: 0.15)) { open.wrappedValue.toggle() } } label: {
                HStack(spacing: 5) {
                    Image(systemName: open.wrappedValue ? "chevron.down" : "chevron.right").font(.system(size: S(7.5), weight: .bold))
                        .foregroundStyle(Brand.mute).frame(width: S(8))
                    Text(title).font(Brand.label(8.5)).tracking(0.7).foregroundStyle(color.opacity(0.9))
                    Text("\(count)").font(Brand.label(8.5)).foregroundStyle(Brand.cream.opacity(0.8))
                        .padding(.horizontal, 4).padding(.vertical, 1).background(RoundedRectangle(cornerRadius: 3).fill(Brand.panel2))
                }.contentShape(Rectangle())
            }
            .buttonStyle(SteerButton()).pointerStyle(.link)
            .help(open.wrappedValue ? "Fold" : "Show the \(count) session\(count == 1 ? "" : "s")")
            Spacer(minLength: 4)
            trailing()
        }
        .padding(.horizontal, 6).padding(.top, 10).padding(.bottom, 3)
        .overlay(alignment: .top) { Rectangle().fill(Brand.line).frame(height: 1).padding(.top, 4) }
    }

    /// One Ship button per product for the whole group (choice ship-by-product: the same ship sheet as everywhere).
    private func shipPill(_ l: (product: ReleaseProduct, title: String, count: Int)) -> some View {
        Button { model.askShip(projectId: project.id, product: l.product.id) } label: {
            HStack(spacing: 3) {
                Text(l.title).font(.system(size: S(10.5), weight: .semibold)).lineLimit(1).truncationMode(.middle)
                Image(systemName: "arrow.right").font(.system(size: S(8), weight: .bold)).fixedSize()
            }
            .padding(.horizontal, 7).padding(.vertical, 3)
            .background(Capsule().fill(Brand.violet.opacity(0.14)))
            .overlay(Capsule().stroke(Brand.violet.opacity(0.5)))
            .foregroundStyle(Brand.violet)
        }
        .buttonStyle(SteerButton()).pointerStyle(.link)
        .help("Ship \(l.product.name) with its \(l.count) ready item\(l.count == 1 ? "" : "s")")
    }
}
