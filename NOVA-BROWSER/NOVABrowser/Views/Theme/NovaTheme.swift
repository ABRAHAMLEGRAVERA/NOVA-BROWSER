import SwiftUI

enum NovaMetrics {
    static let minTouchTarget: CGFloat = 44
    static let toolbarHeight: CGFloat = 56
    static let addressBarHeight: CGFloat = 40
    static let cardCornerRadius: CGFloat = 16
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
                chromeBackground: Color(hex: "#1B1B1E"),
                canvasBackground: Color(hex: "#111113"),
                elevatedSurface: Color(hex: "#2C2C2E"),
                addressBarBackground: Color(hex: "#2A2A2E"),
                subtleFill: Color(hex: "#242426"),
                border: Color(hex: "#303034"),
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
                chromeBackground: Color(hex: "#F7F7FA"),
                canvasBackground: Color(hex: "#FFFFFF"),
                elevatedSurface: Color(hex: "#FFFFFF"),
                addressBarBackground: Color(hex: "#ECECF1"),
                subtleFill: Color(hex: "#EFEFF4"),
                border: Color(hex: "#DCDCE2"),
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

/// Main sail of the Vela mark (curved triangle).
struct VelaSailShape: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width, h = rect.height
        var path = Path()
        path.move(to: CGPoint(x: rect.minX + w * 0.20, y: rect.minY + h * 0.04))
        path.addCurve(
            to: CGPoint(x: rect.minX + w * 0.98, y: rect.minY + h * 0.96),
            control1: CGPoint(x: rect.minX + w * 0.42, y: rect.minY + h * 0.26),
            control2: CGPoint(x: rect.minX + w * 0.92, y: rect.minY + h * 0.52)
        )
        path.addLine(to: CGPoint(x: rect.minX + w * 0.20, y: rect.minY + h * 0.96))
        path.closeSubpath()
        return path
    }
}

/// Small companion sail.
struct VelaJibShape: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width, h = rect.height
        var path = Path()
        path.move(to: CGPoint(x: rect.minX + w * 0.92, y: rect.minY + h * 0.24))
        path.addCurve(
            to: CGPoint(x: rect.minX + w * 0.02, y: rect.minY + h * 0.96),
            control1: CGPoint(x: rect.minX + w * 0.78, y: rect.minY + h * 0.46),
            control2: CGPoint(x: rect.minX + w * 0.16, y: rect.minY + h * 0.70)
        )
        path.addLine(to: CGPoint(x: rect.minX + w * 0.92, y: rect.minY + h * 0.96))
        path.closeSubpath()
        return path
    }
}

/// The Vela mark: two white sails on a blue-violet gradient. Static shapes only (cheap to render).
struct VelaEmblemView: View {
    var size: CGFloat = 44
    var accent: Color

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.225, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [Color(hex: "#4A8DFF"), Color(hex: "#5846EB")],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .frame(width: size, height: size)

            ZStack {
                VelaJibShape()
                    .fill(Color.white.opacity(0.68))
                    .frame(width: size * 0.19, height: size * 0.42)
                    .offset(x: -size * 0.2, y: -size * 0.03)
                VelaSailShape()
                    .fill(Color.white)
                    .frame(width: size * 0.40, height: size * 0.55)
                    .offset(x: size * 0.07, y: -size * 0.04)
                RoundedRectangle(cornerRadius: size * 0.017, style: .continuous)
                    .fill(Color.white.opacity(0.92))
                    .frame(width: size * 0.58, height: size * 0.033)
                    .offset(x: 0, y: size * 0.30)
            }
        }
        .shadow(color: Color.black.opacity(0.12), radius: size * 0.12, x: 0, y: size * 0.05)
    }
}

typealias NovaEmblemView = VelaEmblemView
