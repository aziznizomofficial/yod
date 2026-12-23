import SwiftUI
import UIKit

/// Colours with a meaning. Everything else uses the system's own colours.
///
/// The sets for card states and answers were checked for colour blindness and contrast in light and dark.
nonisolated enum Palette {
    static let accent = Color("AccentColor")
    /// Behind white text. At night the accent itself is too light for that.
    static let button = dynamic(0x7A45EC, 0x7C4DFF)

    static let new = dynamic(0x257DE0, 0x338CED)
    static let learning = dynamic(0xE8661B, 0xE0691F)
    /// The same orange for small numbers, which need more contrast by day.
    static let learningText = dynamic(0xC2500F, 0xE0691F)
    static let review = dynamic(0x14853F, 0x2FAE68)
    static let young = dynamic(0x52C795, 0x4AB387)
    static let mature = dynamic(0x0B7A43, 0x107A45)
    static let inactive = Color.gray

    static let again = dynamic(0xD93A3B, 0xF0595A)
    static let hard = dynamic(0xC98200, 0xD28E05)
    static let good = review
    static let easy = new
    /// The answers as text on their own pale colour.
    static let againText = dynamic(0xB4232A, 0xF0595A)
    static let hardText = dynamic(0x8A5600, 0xD28E05)
    static let goodText = dynamic(0x0B6B35, 0x2FAE68)
    static let easyText = dynamic(0x1259B8, 0x338CED)

    static let streak = Color.orange
    static let violet = Color(hex: 0x6C31E3)
    static let lilac = Color(hex: 0xA882FF)
    static let ring = AngularGradient(colors: [violet, lilac], center: .center, startAngle: .zero, endAngle: .degrees(360))

    private static func dynamic(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: dark) : UIColor(hex: light) })
    }
}

extension View {
    /// The one thing to do next on a screen.
    func prominent() -> some View { buttonStyle(.glassProminent).tint(Palette.button) }
}

nonisolated extension UIColor {
    convenience init(hex: UInt32) {
        self.init(red: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}

nonisolated extension Color {
    init(hex: UInt32) { self.init(uiColor: UIColor(hex: hex)) }
}
