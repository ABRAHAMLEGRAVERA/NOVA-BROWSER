import SwiftUI

enum NovaMetrics {
    static let minTouchTarget: CGFloat = 44
    static let toolbarHeight: CGFloat = 52
    static let addressBarHeight: CGFloat = 36
    static let cardCornerRadius: CGFloat = 14
    static let smallCornerRadius: CGFloat = 10
    static let cardSpacing: CGFloat = 14
}

struct NovaPalette {
    let chromeBackground: Color
    let canvasBackground: Color
    let elevatedSurface: Color
    let addressBarBackground: Color
    let subtleFill: Color
    let border: Color
    let primaryText: Color
    let secondaryText: Color
    let accent: Color
    let shieldActive: Color
    let shieldPaused: Color
    let danger: Color
    let incognitoAccent: Color

    static func resolve(colorScheme: ColorScheme, isIncognito: Bool) -> NovaPalette {
        if isIncognito {
            return NovaPalette(
                chromeBackground: Color(hex: "#1C1B22"),
                canvasBackground: Color(hex: "#100F14"),
                elevatedSurface: Color(hex: "#2B2836"),
                addressBarBackground: Color(hex: "#322E40"),
                subtleFill: Color(hex: "#252130"),
                border: Color(hex: "#423D54"),
                primaryText: Color(hex: "#F5F5F7"),
                secondaryText: Color(hex: "#AEAEB8"),
                accent: Color(hex: "#BF5AF2"),
                shieldActive: Color(hex: "#30D158"),
                shieldPaused: Color(hex: "#FFD60A"),
                danger: Color(hex: "#FF453A"),
                incognitoAccent: Color(hex: "#BF5AF2")
            )
        }

        if colorScheme == .dark {
            return NovaPalette(
                chromeBackground: Color(hex: "#1C1C1E"),
                canvasBackground: Color(hex: "#111113"),
                elevatedSurface: Color(hex: "#2C2C2E"),
                addressBarBackground: Color(hex: "#2C2C2F"),
                subtleFill: Color(hex: "#242426"),
                border: Color(hex: "#38383A"),
                primaryText: Color(hex: "#FFFFFF"),
                secondaryText: Color(hex: "#98989F"),
                accent: Color(hex: "#0A84FF"),
                shieldActive: Color(hex: "#30D158"),
                shieldPaused: Color(hex: "#FFD60A"),
                danger: Color(hex: "#FF453A"),
                incognitoAccent: Color(hex: "#BF5AF2")
            )
        } else {
            return NovaPalette(
                chromeBackground: Color(hex: "#F2F2F7"),
                canvasBackground: Color(hex: "#FFFFFF"),
                elevatedSurface: Color(hex: "#FFFFFF"),
                addressBarBackground: Color(hex: "#E3E3E8"),
                subtleFill: Color(hex: "#EFEFF4"),
                border: Color(hex: "#D1D1D6"),
                primaryText: Color(hex: "#1C1C1E"),
                secondaryText: Color(hex: "#6E6E73"),
                accent: Color(hex: "#007AFF"),
                shieldActive: Color(hex: "#34C759"),
                shieldPaused: Color(hex: "#FF9F0A"),
                danger: Color(hex: "#FF3B30"),
                incognitoAccent: Color(hex: "#AF52DE")
            )
        }
    }
}

extension Color {
    init(hex: String) {
        let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        Scanner(string: cleaned).scanHexInt64(&int)
        let a, r, g, b: UInt64
        switch cleaned.count {
        case 6:
            (a, r, g, b) = (255, int >> 16, (int >> 8) & 0xFF, int & 0xFF)
        case 8:
            (a, r, g, b) = (int >> 24, (int >> 16) & 0xFF, (int >> 8) & 0xFF, int & 0xFF)
        default:
            (a, r, g, b) = (255, 0, 122, 255)
        }
        self.init(
            .sRGB,
            red: Double(r) / 255.0,
            green: Double(g) / 255.0,
            blue: Double(b) / 255.0,
            opacity: Double(a) / 255.0
        )
    }
}

struct BrisavioWingShape: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width
        let h = rect.height
        var path = Path()

        // Upper dynamic wing ribbon
        path.move(to: CGPoint(x: w * 0.10, y: h * 0.30))
        path.addCurve(
            to: CGPoint(x: w * 0.92, y: h * 0.14),
            control1: CGPoint(x: w * 0.36, y: h * 0.10),
            control2: CGPoint(x: w * 0.66, y: h * 0.10)
        )
        path.addCurve(
            to: CGPoint(x: w * 0.38, y: h * 0.44),
            control1: CGPoint(x: w * 0.72, y: h * 0.32),
            control2: CGPoint(x: w * 0.56, y: h * 0.40)
        )
        path.closeSubpath()

        // Middle thrust ribbon
        path.move(to: CGPoint(x: w * 0.14, y: h * 0.54))
        path.addCurve(
            to: CGPoint(x: w * 0.88, y: h * 0.40),
            control1: CGPoint(x: w * 0.40, y: h * 0.40),
            control2: CGPoint(x: w * 0.68, y: h * 0.38)
        )
        path.addCurve(
            to: CGPoint(x: w * 0.36, y: h * 0.66),
            control1: CGPoint(x: w * 0.68, y: h * 0.56),
            control2: CGPoint(x: w * 0.52, y: h * 0.64)
        )
        path.closeSubpath()

        // Lower swift tail ribbon
        path.move(to: CGPoint(x: w * 0.22, y: h * 0.78))
        path.addCurve(
            to: CGPoint(x: w * 0.78, y: h * 0.66),
            control1: CGPoint(x: w * 0.44, y: h * 0.68),
            control2: CGPoint(x: w * 0.62, y: h * 0.66)
        )
        path.addCurve(
            to: CGPoint(x: w * 0.34, y: h * 0.88),
            control1: CGPoint(x: w * 0.60, y: h * 0.80),
            control2: CGPoint(x: w * 0.46, y: h * 0.86)
        )
        path.closeSubpath()

        return path
    }
}

struct BrisavioEmblemView: View {
    var size: CGFloat = 44
    var accent: Color

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [Color(hex: "#0A2463"), Color(hex: "#1E60D5"), Color(hex: "#0D1B2A")],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .frame(width: size, height: size)
                .overlay(
                    RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                        .stroke(Color.white.opacity(0.18), lineWidth: 0.8)
                )

            BrisavioWingShape()
                .fill(
                    LinearGradient(
                        colors: [Color.white, accent.opacity(0.95), Color(hex: "#60A5FA")],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .frame(width: size * 0.70, height: size * 0.70)
        }
        .shadow(color: accent.opacity(0.24), radius: 8, x: 0, y: 4)
    }
}

typealias NovaEmblemView = BrisavioEmblemView
