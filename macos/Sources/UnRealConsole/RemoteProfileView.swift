import SwiftUI

struct RemoteProfileView: View {
    var embedded = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.consolePalette) private var palette
    @ObservedObject private var profile = RemoteProfileModel.shared
    @ObservedObject private var control = RemoteControlModel.shared
    @ObservedObject private var activation = FriendActivation.shared
    @ObservedObject private var administration = FriendAdministration.shared
    @State private var showingSetup = false
    @State private var showingQRCode = false
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("远程连接配置").font(ConsoleFonts.semibold(18))
                Spacer()
                Button("导入配置") { profile.chooseImport() }.disabled(control.running)
                Button("填写配置") { showingSetup = true }.disabled(control.running)
                    .buttonStyle(ConsoleButtonStyle(primary: true))
                if !embedded { Button("完成") { dismiss() } }
            }
            HStack(alignment: .top, spacing: 16) {
                card {
                    Text("已保存配置").font(ConsoleFonts.medium(13))
                    if !profile.profiles.isEmpty {
                        Picker("已保存配置", selection: Binding(get: { profile.selectedID }, set: { profile.select($0) })) {
                            ForEach(profile.profiles) { Text($0.name).tag($0.id) }
                        }.labelsHidden().disabled(control.running)
                    } else { Text(profile.loading ? "正在读取" : "未导入配置").foregroundStyle(.secondary) }
                    Text(profile.invitation.map { activation.hasGrant($0) } == true ? "已绑定本机" : "未激活")
                        .font(ConsoleFonts.regular(11)).foregroundStyle(.secondary)
                    Divider()
                    Text("公网地址与此 Mac 硬件身份绑定；连续 30 天未访问将自动清理子域名和隧道。")
                        .font(ConsoleFonts.regular(11)).foregroundStyle(.secondary)
                    HStack {
                        Button("导出加密备份") { profile.exportBackup() }
                            .disabled(profile.name == nil || !profile.canExportBackup || profile.loading)
                            .help(profile.name != nil && !profile.canExportBackup ? "导入的备份不可再次导出" : "导出可跨 Mac 恢复的加密备份")
                        Button("删除本机配置", role: .destructive) { profile.remove() }.disabled(profile.name == nil || control.running)
                    }
                    HStack {
                        Button("激活好友授权") { if let invitation = profile.invitation { activation.begin(invitation) } }
                            .disabled(profile.name == nil || activation.activating || profile.loading || profile.invitation.map { activation.hasGrant($0) } == true)
                        Button("管理好友") { administration.open(profile.invitation?.enrollmentURL) }.disabled(administration.busy)
                    }
                }
                card {
                    HStack {
                        Text("控制链接").font(ConsoleFonts.medium(13))
                        Spacer()
                        Text(control.statusLabel).foregroundStyle(.secondary)
                    }
                    HStack {
                        Text(activation.publicAddress(for: profile.invitation)?.absoluteString ?? (control.link == nil ? "—" : control.displayLink)).lineLimit(1).textSelection(.enabled)
                        Spacer()
                        Button { control.copyLink() } label: { Image(systemName: "doc.on.doc") }
                            .buttonStyle(.plain).disabled((control.link == nil && activation.publicAddress(for: profile.invitation) == nil) || control.publicConnecting).help("复制控制链接")
                    }.padding(8).background(palette.field, in: RoundedRectangle(cornerRadius: 8))
                    HStack {
                        Button(activation.publicAddress(for: profile.invitation) != nil ? "公网地址已绑定" : (control.starting || control.publicConnecting ? "正在申请…" : "申请公网地址")) {
                            control.generateLink()
                        }
                        .disabled(profile.loading || control.starting || control.publicConnecting || activation.publicAddress(for: profile.invitation) != nil || profile.invitation.map { !activation.hasGrant($0) } != false)
                        .buttonStyle(ConsoleButtonStyle(primary: true))
                        Button("打开控制网页") { control.openPage() }.disabled((control.link == nil && activation.publicAddress(for: profile.invitation) == nil) || control.publicConnecting)
                    }
                    HStack {
                        Button("连接固定公网地址") { control.connectPublic() }
                            .disabled(control.starting || control.publicRunning || control.publicConnecting || activation.publicAddress(for: profile.invitation) == nil)
                        Button("停止远控") { control.stop() }.disabled(!control.running && !control.starting)
                    }
                }
            }
            VStack(alignment: .leading, spacing: 10) {
                HStack { Text("已配对浏览器").font(ConsoleFonts.medium(13)); Spacer(); Text("\(control.pairedBrowsers.count)").foregroundStyle(.secondary) }
                Divider()
                ScrollView {
                    VStack(spacing: 8) {
                        ForEach(control.pairedBrowsers) { browser in
                            HStack {
                                Image(systemName: "iphone").foregroundStyle(.secondary)
                                Text(browser.name).lineLimit(1)
                                Text(browser.fingerprint).font(ConsoleFonts.regular(11)).foregroundStyle(.secondary).lineLimit(1)
                                Spacer()
                                Button("撤销", role: .destructive) { control.revokeBrowser(browser.id) }
                            }
                        }
                    }
                }.frame(minHeight: 32, maxHeight: 76)
            }.padding(16).background(palette.surface, in: RoundedRectangle(cornerRadius: 12))
            if control.message != "本机远控未启动" {
                Text(control.message).font(ConsoleFonts.regular(11)).foregroundStyle(.secondary).textSelection(.enabled)
            }
            if let message = profile.message { Text(message).font(ConsoleFonts.regular(11)).foregroundStyle(.secondary).textSelection(.enabled) }
            if !administration.status.isEmpty { Text(administration.status).font(ConsoleFonts.regular(11)).foregroundStyle(.secondary) }
            if activation.activating { Text(activation.status).font(ConsoleFonts.regular(11)).foregroundStyle(.secondary) }
            Spacer(minLength: 0)
            HStack {
                Button("重新读取配置") { profile.reload() }.disabled(control.running || profile.loading)
                if control.qrImage != nil {
                    Button("二维码") { showingQRCode = true }.popover(isPresented: $showingQRCode) {
                        if let qr = control.qrImage { Image(nsImage: qr).interpolation(.none).padding(16).background(.white) }
                    }
                }
                Spacer()
                Button("关闭公网入口") { control.stopPublic() }.disabled(!control.publicRunning)
            }
        }
        .padding(24).font(ConsoleFonts.regular(12)).buttonStyle(ConsoleButtonStyle())
        .frame(minWidth: embedded ? 0 : 620, maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.window)
        .sheet(isPresented: $showingSetup) { CloudflareSetupView() }
        .task(id: profile.selectedID) { await activation.refresh(profile.invitation) }
        .onChange(of: control.link) { _, _ in showingQRCode = false }
    }
    private func card<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12, content: content)
            .frame(maxWidth: .infinity, minHeight: 202, alignment: .topLeading)
            .padding(16).background(palette.surface, in: RoundedRectangle(cornerRadius: 12))
    }
}
