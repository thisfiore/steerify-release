import SwiftUI

/// Every modal opens on a pixel-art header (choice modal-cta-pixel, like Bug squash and Since you left): the night sea
/// of the empty tabs with that tab's thing on it, fading into the modal's own fill at the bottom.
struct ModalBanner: View {
    let kind: BoardTab
    var fade: Color = Brand.bg
    var height: CGFloat = 88
    var radius: CGFloat = Brand.modalRadius

    var body: some View {
        TabScene(kind: kind, height: S(height))
            .frame(maxWidth: .infinity)
            .background(Color(hex: 0x05060a))
            .overlay(alignment: .bottom) { LinearGradient(colors: [.clear, fade], startPoint: .top, endPoint: .bottom).frame(height: S(26)) }
            .clipShape(UnevenRoundedRectangle(topLeadingRadius: radius, topTrailingRadius: radius, style: .continuous))
    }
}

extension Brand {
    /// Corner radius of every modal.
    static let modalRadius: CGFloat = 22
}

extension View {
    /// Puts the modal's pixel header above its (already padded) content. Apply before the modal's background.
    func modalBanner(_ kind: BoardTab, fade: Color = Brand.bg, radius: CGFloat = Brand.modalRadius) -> some View {
        VStack(alignment: .leading, spacing: 0) { ModalBanner(kind: kind, fade: fade, radius: radius); self }
    }
}
