import SwiftUI

/// Restrained palette echoing Shion's image: white, pale blue ribbon,
/// black-and-white maid accents. No rainbow, no heavy decoration.
enum Theme {
    static let accent = Color(red: 0.36, green: 0.62, blue: 0.92)
    static let accentDeep = Color(red: 0.16, green: 0.38, blue: 0.68)
    static let ribbon = Color(red: 0.62, green: 0.80, blue: 0.98)

    static var background: Color {
        Color(UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(red: 0.07, green: 0.09, blue: 0.13, alpha: 1)
                : UIColor(red: 0.97, green: 0.98, blue: 1.0, alpha: 1)
        })
    }

    static var card: Color {
        Color(UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(red: 0.12, green: 0.15, blue: 0.20, alpha: 1)
                : UIColor.white
        })
    }

    static var userBubble: Color {
        Color(UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(red: 0.16, green: 0.38, blue: 0.68, alpha: 1)
                : UIColor(red: 0.36, green: 0.62, blue: 0.92, alpha: 1)
        })
    }
}

/// Small bow mark drawn with shapes (the light-blue ribbon), used in the
/// empty state and onboarding instead of a stock icon.
struct RibbonMark: View {
    var size: CGFloat = 54

    var body: some View {
        ZStack {
            Ellipse()
                .fill(Theme.ribbon)
                .frame(width: size * 0.62, height: size * 0.42)
                .rotationEffect(.degrees(-24))
                .offset(x: -size * 0.30)
            Ellipse()
                .fill(Theme.ribbon)
                .frame(width: size * 0.62, height: size * 0.42)
                .rotationEffect(.degrees(24))
                .offset(x: size * 0.30)
            Circle()
                .fill(Theme.accentDeep)
                .frame(width: size * 0.30, height: size * 0.30)
        }
        .frame(width: size * 1.5, height: size)
        .accessibilityHidden(true)
    }
}
