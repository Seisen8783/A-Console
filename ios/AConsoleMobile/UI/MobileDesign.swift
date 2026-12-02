import CoreText
import SwiftUI

public enum MobileFonts {
    public static func register() {
        for file in ["AlibabaPuHuiTi-3-55-Regular", "AlibabaPuHuiTi-3-65-Medium", "AlibabaPuHuiTi-3-75-SemiBold"] {
            if let url = Bundle.main.url(forResource: file, withExtension: "ttf", subdirectory: "Fonts") {
                CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
            }
        }
    }
    public static func regular(_ size: CGFloat = 15) -> Font { .custom("AlibabaPuHuiTi_3_55_Regular", size: size, relativeTo: .body) }
    public static func medium(_ size: CGFloat = 15) -> Font { .custom("AlibabaPuHuiTi_3_65_Medium", size: size, relativeTo: .body) }
}

struct MobilePalette {
    var dark: Bool
    var black: Bool
    var background: Color { black ? .black : dark ? Color(rgb: 0x181A1E) : .white }
    var surface: Color { black ? Color(rgb: 0x101010) : dark ? Color(rgb: 0x202328) : Color(rgb: 0xF3F5F8) }
    var text: Color { dark ? .white : Color(rgb: 0x20252D) }
    var accent: Color { dark ? Color(rgb: 0xA9C7FF) : Color(rgb: 0x015EFF) }
}
private struct PaletteKey: EnvironmentKey { static let defaultValue = MobilePalette(dark: false, black: false) }
extension EnvironmentValues {
    var mobilePalette: MobilePalette { get { self[PaletteKey.self] } set { self[PaletteKey.self] = newValue } }
}
extension Color {
    init(rgb: UInt32) { self.init(.sRGB, red: Double((rgb >> 16) & 255)/255, green: Double((rgb >> 8) & 255)/255, blue: Double(rgb & 255)/255, opacity: 1) }
}
struct MobileTheme<Content: View>: View {
    @AppStorage("ac.mobile.appearance") private var appearance = "system"
    @Environment(\.colorScheme) private var systemScheme
    @ViewBuilder var content: () -> Content
    var body: some View {
        let dark = appearance == "dark" || appearance == "black" || (appearance == "system" && systemScheme == .dark)
        let palette = MobilePalette(dark: dark, black: appearance == "black")
        content().environment(\.mobilePalette, palette).font(MobileFonts.regular())
            .foregroundStyle(palette.text).tint(palette.accent)
            .preferredColorScheme(appearance == "system" ? nil : dark ? .dark : .light)
            .background(palette.background)
    }
}
struct MobileButtonStyle: ButtonStyle {
    var primary = false
    @Environment(\.mobilePalette) private var palette
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(MobileFonts.medium(14)).frame(maxWidth: .infinity, minHeight: 46)
            .foregroundStyle(primary ? (palette.dark ? Color(rgb: 0x121C2B) : .white) : palette.text)
            .background(primary ? palette.accent : palette.surface, in: RoundedRectangle(cornerRadius: 15))
            .opacity(enabled ? (configuration.isPressed ? 0.7 : 1) : 0.4)
    }
}

/// Used for first launch, daily startup and interrupted-session recovery.
public enum StartupStep: String, Sendable {
    case restore, pairing, vpn, connect, ready
    public static func next(hasPairing: Bool, vpnReachable: Bool, sessionReady: Bool, pendingRestore: Bool) -> Self {
        if pendingRestore { return .restore }
        if !hasPairing { return .pairing }
        if !vpnReachable { return .vpn }
        return sessionReady ? .ready : .connect
    }
    public var title: String {
        switch self {
        case .restore: return "重置上次定位"
        case .pairing: return "导入配对文件"
        case .vpn: return "开启本机连接"
        case .connect: return "连接 iPhone"
        case .ready: return "准备就绪"
        }
    }
}

extension View {
    @ViewBuilder func mobileTabBackground(_ color: Color) -> some View {
        #if os(iOS)
        self.toolbarBackground(color, for: .tabBar).toolbarBackground(.visible, for: .tabBar)
        #else
        self
        #endif
    }
    @ViewBuilder func mobileInlineTitle() -> some View {
        #if os(iOS)
        self.navigationBarTitleDisplayMode(.inline)
        #else
        self
        #endif
    }
}
