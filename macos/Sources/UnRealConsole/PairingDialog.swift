import AppKit
import SwiftUI

@MainActor
final class ConsolePairingAlert {
    let window: NSPanel
    init(name: String, code: String) {
        window = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 320, height: 264),
                         styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.standardWindowButton(.closeButton)?.isHidden = true
        window.standardWindowButton(.miniaturizeButton)?.isHidden = true
        window.standardWindowButton(.zoomButton)?.isHidden = true
        window.contentView = NSHostingView(rootView: ConsoleThemeHost { [weak self] in
            PairingPrompt(name: name, code: code) { [weak self] approved in
                guard let window = self?.window, let parent = window.sheetParent else { return }
                parent.endSheet(window, returnCode: approved ? .alertFirstButtonReturn : .alertSecondButtonReturn)
            }
        })
    }
    func beginSheetModal(for parent: NSWindow, completionHandler: @escaping (NSApplication.ModalResponse) -> Void) {
        parent.beginSheet(window) { [weak self] result in
            self?.window.orderOut(nil)
            completionHandler(result)
        }
    }
}
private struct PairingPrompt: View {
    let name: String
    let code: String
    let decide: (Bool) -> Void
    @Environment(\.consolePalette) private var palette
    private var displayCode: String {
        let digits = Array(code)
        return digits.count == 6 ? String(digits.prefix(3)) + " " + String(digits.suffix(3)) : code
    }
    var body: some View {
        VStack(spacing: 16) {
            VStack(spacing: 6) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 44, height: 44)
                Text("配对请求").font(ConsoleFonts.semibold(16))
                Text(name).font(ConsoleFonts.regular(12)).foregroundStyle(palette.secondary).lineLimit(1)
            }
            Text(displayCode).font(ConsoleFonts.medium(30)).monospacedDigit().frame(height: 44)
            HStack(spacing: 8) {
                Button("取消") { decide(false) }.keyboardShortcut(.cancelAction)
                    .frame(maxWidth: .infinity).buttonStyle(ConsoleButtonStyle())
                Button("配对") { decide(true) }.keyboardShortcut(.defaultAction)
                    .frame(maxWidth: .infinity).buttonStyle(ConsoleButtonStyle(primary: true))
            }
        }.padding(.horizontal, 24).padding(.vertical, 22)
            .frame(width: 320, height: 264).background(palette.surface)
    }
}
