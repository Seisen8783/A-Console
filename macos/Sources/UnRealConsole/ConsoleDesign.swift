import SwiftUI
import CoreText

struct ConsolePalette {
    let dark: Bool
    let black: Bool
    var window: Color { black ? .black : dark ? Color(rgb: 0x181A1E) : .white }
    var sidebar: Color { black ? Color(rgb: 0x080808) : dark ? Color(rgb: 0x1D1F23) : Color(rgb: 0xF7F8FA) }
    var surface: Color { black ? Color(rgb: 0x101010) : dark ? Color(rgb: 0x202328) : Color(rgb: 0xF3F5F8) }
    var field: Color { dark ? Color(rgb: 0x282B30) : .white }
    var text: Color { dark ? Color(rgb: 0xF3F4F5) : Color(rgb: 0x20252D) }
    var secondary: Color { dark ? Color(rgb: 0xA3A9B3) : Color(rgb: 0x626D7B) }
    var accent: Color { dark ? Color(rgb: 0xA9C7FF) : Color(rgb: 0x015EFF) }
}
private struct ConsolePaletteKey: EnvironmentKey { static let defaultValue = ConsolePalette(dark: false, black: false) }
extension EnvironmentValues {
    var consolePalette: ConsolePalette { get { self[ConsolePaletteKey.self] } set { self[ConsolePaletteKey.self] = newValue } }
}
extension Color {
    init(rgb: UInt32) { self.init(.sRGB, red: Double((rgb >> 16) & 255)/255, green: Double((rgb >> 8) & 255)/255, blue: Double(rgb & 255)/255, opacity: 1) }
}
enum ConsoleFonts {
    static func register() {
        for name in ["AlibabaPuHuiTi-3-55-Regular", "AlibabaPuHuiTi-3-65-Medium", "AlibabaPuHuiTi-3-75-SemiBold"] {
            if let url = Bundle.module.url(forResource: name, withExtension: "ttf", subdirectory: "Fonts") {
                CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
            }
        }
    }
    static func regular(_ size: CGFloat) -> Font { .custom("AlibabaPuHuiTi_3_55_Regular", size: size) }
    static func medium(_ size: CGFloat) -> Font { .custom("AlibabaPuHuiTi_3_65_Medium", size: size) }
    static func semibold(_ size: CGFloat) -> Font { .custom("AlibabaPuHuiTi_3_75_SemiBold", size: size) }
}
struct ConsoleThemeHost<Content: View>: View {
    @AppStorage("consoleAppearance") private var appearance = "system"
    @Environment(\.colorScheme) private var systemScheme
    @ViewBuilder let content: () -> Content
    var body: some View {
        let dark = appearance == "dark" || appearance == "black" || (appearance == "system" && systemScheme == .dark)
        let palette = ConsolePalette(dark: dark, black: appearance == "black")
        content().environment(\.consolePalette, palette)
            .preferredColorScheme(appearance == "system" ? nil : dark ? .dark : .light)
            .font(ConsoleFonts.regular(12)).foregroundStyle(palette.text).tint(palette.accent)
            .background(palette.window)
    }
}
struct ConsoleButtonStyle: ButtonStyle {
    var primary = false
    @Environment(\.consolePalette) private var palette
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 15, style: .continuous)
        let label = configuration.label.font(ConsoleFonts.medium(12))
            .padding(.horizontal, 14).frame(minHeight: 32)
            .foregroundStyle(primary ? (palette.dark ? Color(rgb: 0x121C2B) : .white) : palette.text)
        label.background(primary ? palette.accent : palette.field, in: shape)
        .opacity(enabled ? (configuration.isPressed ? 0.72 : 1) : 0.4)
        .contentShape(shape)
    }
}

struct GitHubMark: Shape {
 func path(in rect: CGRect) -> Path {
 var p = Path()
p.move(to: CGPoint(x: 6.766, y: 11.328))
p.addCurve(to: CGPoint(x: 3.25, y: 7.671999999999999), control1: CGPoint(x: 4.702999999999999, y: 11.078), control2: CGPoint(x: 3.25, y: 9.594))
p.addCurve(to: CGPoint(x: 4.0, y: 5.483999999999998), control1: CGPoint(x: 3.25, y: 6.890999999999999), control2: CGPoint(x: 3.531, y: 6.046999999999999))
p.addCurve(to: CGPoint(x: 4.063, y: 3.4219999999999984), control1: CGPoint(x: 3.797, y: 4.9689999999999985), control2: CGPoint(x: 3.828, y: 3.8749999999999982))
p.addCurve(to: CGPoint(x: 6.031, y: 4.124999999999998), control1: CGPoint(x: 4.688, y: 3.3439999999999985), control2: CGPoint(x: 5.531, y: 3.6719999999999984))
p.addCurve(to: CGPoint(x: 8.016, y: 3.843999999999998), control1: CGPoint(x: 6.625, y: 3.9379999999999984), control2: CGPoint(x: 7.25, y: 3.843999999999998))
p.addCurve(to: CGPoint(x: 9.969, y: 4.108999999999998), control1: CGPoint(x: 8.781, y: 3.843999999999998), control2: CGPoint(x: 9.406, y: 3.937999999999998))
p.addCurve(to: CGPoint(x: 11.937999999999999, y: 3.421999999999998), control1: CGPoint(x: 10.453, y: 3.6719999999999984), control2: CGPoint(x: 11.312999999999999, y: 3.343999999999998))
p.addCurve(to: CGPoint(x: 11.983999999999998, y: 5.468999999999998), control1: CGPoint(x: 12.155999999999999, y: 3.843999999999998), control2: CGPoint(x: 12.187999999999999, y: 4.936999999999998))
p.addCurve(to: CGPoint(x: 12.749999999999998, y: 7.671999999999997), control1: CGPoint(x: 12.483999999999998, y: 6.061999999999998), control2: CGPoint(x: 12.749999999999998, y: 6.858999999999997))
p.addCurve(to: CGPoint(x: 9.202999999999998, y: 11.311999999999998), control1: CGPoint(x: 12.749999999999998, y: 9.593999999999998), control2: CGPoint(x: 11.296999999999999, y: 11.046999999999997))
p.addCurve(to: CGPoint(x: 10.092999999999998, y: 13.265999999999998), control1: CGPoint(x: 9.733999999999998, y: 11.655999999999997), control2: CGPoint(x: 10.092999999999998, y: 12.405999999999997))
p.addLine(to: CGPoint(x: 10.092999999999998, y: 14.890999999999998))
p.addCurve(to: CGPoint(x: 10.952999999999998, y: 15.437999999999999), control1: CGPoint(x: 10.092999999999998, y: 15.358999999999998), control2: CGPoint(x: 10.483999999999998, y: 15.624999999999998))
p.addCurve(to: CGPoint(x: 16.0, y: 8.03), control1: CGPoint(x: 13.781, y: 14.359), control2: CGPoint(x: 16.0, y: 11.53))
p.addCurve(to: CGPoint(x: 7.984, y: 0.0), control1: CGPoint(x: 16.0, y: 3.61), control2: CGPoint(x: 12.406, y: 0.0))
p.addCurve(to: CGPoint(x: 0.0, y: 8.031), control1: CGPoint(x: 3.563, y: 0.0), control2: CGPoint(x: 0.0, y: 3.61))
p.addCurve(to: CGPoint(x: 5.171999999999999, y: 15.452999999999998), control1: CGPoint(x: -0.009220199158588783, y: 11.346743587366875), control2: CGPoint(x: 2.0581816139718287, y: 14.313537140548227))
p.addCurve(to: CGPoint(x: 6.0, y: 14.905999999999999), control1: CGPoint(x: 5.593999999999999, y: 15.609), control2: CGPoint(x: 6.0, y: 15.328))
p.addLine(to: CGPoint(x: 6.0, y: 13.655999999999999))
p.addCurve(to: CGPoint(x: 5.25, y: 13.812), control1: CGPoint(x: 5.781, y: 13.749999999999998), control2: CGPoint(x: 5.5, y: 13.812))
p.addCurve(to: CGPoint(x: 3.172, y: 12.203), control1: CGPoint(x: 4.219, y: 13.812), control2: CGPoint(x: 3.6100000000000003, y: 13.25))
p.addCurve(to: CGPoint(x: 2.4530000000000003, y: 11.484), control1: CGPoint(x: 3.0, y: 11.780999999999999), control2: CGPoint(x: 2.8120000000000003, y: 11.530999999999999))
p.addCurve(to: CGPoint(x: 2.2030000000000003, y: 11.297), control1: CGPoint(x: 2.2660000000000005, y: 11.469), control2: CGPoint(x: 2.2030000000000003, y: 11.391))
p.addCurve(to: CGPoint(x: 2.8280000000000003, y: 10.969000000000001), control1: CGPoint(x: 2.2030000000000003, y: 11.109), control2: CGPoint(x: 2.5160000000000005, y: 10.969000000000001))
p.addCurve(to: CGPoint(x: 4.078, y: 11.829), control1: CGPoint(x: 3.281, y: 10.969000000000001), control2: CGPoint(x: 3.672, y: 11.250000000000002))
p.addCurve(to: CGPoint(x: 5.109, y: 12.484), control1: CGPoint(x: 4.391, y: 12.281), control2: CGPoint(x: 4.718, y: 12.484))
p.addCurve(to: CGPoint(x: 6.109, y: 11.984), control1: CGPoint(x: 5.5, y: 12.484), control2: CGPoint(x: 5.75, y: 12.344))
p.addCurve(to: CGPoint(x: 6.766, y: 11.328), control1: CGPoint(x: 6.375, y: 11.719), control2: CGPoint(x: 6.579, y: 11.484))
return p.applying(CGAffineTransform(scaleX: rect.width / 16, y: rect.height / 16))
}
}
