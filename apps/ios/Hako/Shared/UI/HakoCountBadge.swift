import SwiftUI

struct HakoCountBadge: ViewModifier {
    let count: Int
    func body(content: Content) -> some View {
        content.overlay(alignment: .topTrailing) {
            if count > 0 {
                Text(count > 99 ? "99+" : String(count)).font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white).padding(.horizontal, 5).frame(minWidth: 18, minHeight: 18)
                    .background(.red, in: Capsule()).fixedSize().offset(x: 9, y: -7)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
        }
    }
}
