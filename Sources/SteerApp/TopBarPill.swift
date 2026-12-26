import SwiftUI

/// The top bar's status pill (choice topbar-pills B, design system "Bar pill"): one capsule, one part per thing (Claude
/// usage, Test Mac, users' bugs, ⌘J). Same height, text size and spacing for all; the state is on a part's icon and
/// value, never on a border of its own. A part that has nothing to say is not drawn.
struct TopBarPill<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        HStack(spacing: 0) { content }
            .padding(.leading, -1)      // the first part's divider falls outside the capsule: only the ones between parts show
            .background(Brand.panel2)
            .clipShape(Capsule())
            .overlay(Capsule().strokeBorder(Brand.line2).allowsHitTesting(false))
            .fixedSize()
    }
}

/// One part of the pill: its whole width clicks and lights up under the pointer. `fill` = ⌘J's amber.
struct PillPart: ButtonStyle {
    var fill: Color? = nil
    /// Icon size: 9 cells of whole Retina pixels (1.5 pt at medium text), so no seams show between them.
    @MainActor static var icon: CGFloat { 9 * (1.5 * Prefs.size.scale * 2).rounded() / 2 }
    func makeBody(configuration: Configuration) -> some View { Part(configuration: configuration, fill: fill) }
    private struct Part: View {
        let configuration: Configuration
        let fill: Color?
        @Environment(\.isEnabled) private var enabled
        @State private var hover = false
        var body: some View {
            configuration.label
                .lineLimit(1)
                .padding(.horizontal, 9)
                .frame(height: S(24))
                .background(fill ?? .clear)
                .background(Color.white.opacity(hover && enabled ? 0.08 : 0))
                .brightness(hover && enabled && fill != nil ? 0.08 : 0)
                .overlay(alignment: .leading) { Rectangle().fill(Brand.line2).frame(width: 1) }
                .opacity(configuration.isPressed ? 0.75 : 1)
                .contentShape(Rectangle())
                .pointerStyle(enabled ? .link : .default)
                .onHover { hover = $0 }
        }
    }
}

/// The pill in the window's top bar.
struct TopBarStatus: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject private var usage = PlanUsage.shared
    @ObservedObject private var mac = TestMac.shared
    var body: some View {
        if model.project != nil || usage.limits != nil || (mac.role == .desk && mac.peer != nil) {
            TopBarPill {
                PlanUsageChip()     // Claude weekly limit + pace (PlanUsage.swift)
                TestMacChip()       // the second Mac that runs the tests (TestMac.swift)
                BugSquashChip()
                NextUp()            // ⌘J (TopBar.swift)
            }
        }
    }
}
