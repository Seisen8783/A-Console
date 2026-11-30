import SwiftUI

struct RemoteProfileView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var profile = RemoteProfileModel.shared
    @ObservedObject private var control = RemoteControlModel.shared
    @ObservedObject private var activation = FriendActivation.shared
    @State private var showingSetup = false
    @State private var showingQRCode = false
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("远程连接配置").font(.title2.bold())
                Spacer()
                Button("完成") { dismiss() }
            }
            if !profile.profiles.isEmpty {
                Picker("已保存配置", selection: Binding(get: { profile.selectedID }, set: { profile.select($0) })) {
                    ForEach(profile.profiles) { Text($0.name).tag($0.id) }
                }.disabled(control.running)
            }
            Text(profile.name ?? "未导入配置").font(.headline)
            Text(profile.name == nil ? "管理员可先填写 CF 配置；使用远控前请导入好友邀请。" : (profile.invitation.map { activation.hasGrant($0) } == true ? "已绑定本机" : "待服务端验证 · 未激活"))
                .foregroundStyle(.secondary)
            HStack {
                Button("填写配置") { showingSetup = true }.disabled(control.running)
                Button("导入配置") { profile.chooseImport() }.disabled(control.running)
                Button("导出加密备份") { profile.exportBackup() }.disabled(profile.name == nil)
                Button("删除本机配置", role: .destructive) { profile.remove() }.disabled(profile.name == nil || control.running)
            }
            Text("备份使用本机钥匙串密钥加密，只能在保留该密钥的原 Mac 上恢复。")
                .font(.caption).foregroundStyle(.secondary)
            Text("管理员可填写 CF 配置，再到好友管理页导出邀请；好友直接导入邀请文件。本机远控测试无需公网授权。")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("激活好友授权") { if let invitation = profile.invitation { activation.begin(invitation) } }
                    .disabled(profile.name == nil)
                Text(activation.status).font(.caption).foregroundStyle(.secondary)
            }
            Divider()
            Text("本机远控测试").font(.headline)
            Text(control.message).font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("生成控制链接") { control.generateLink() }
                Button("打开控制网页") { control.openPage() }.disabled(control.link == nil)
                Button("停止远控") { control.stop() }.disabled(!control.running)
            }
            if control.link != nil {
                Text(control.publicRunning ? "公网 HTTPS 链接" : "本机链接 · 不能在另一台手机上打开")
                    .font(.caption).foregroundStyle(.secondary)
                HStack(alignment: .top, spacing: 8) {
                    Text(control.displayLink).font(.system(.caption, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button(action: { control.copyLink() }) {
                        Image(systemName: "doc.on.doc")
                            .frame(width: 32, height: 32)
                            .contentShape(Rectangle())
                            .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
                            .overlay(RoundedRectangle(cornerRadius: 6).stroke(.secondary.opacity(0.3)))
                    }
                    .buttonStyle(.plain)
                    .help("复制完整控制链接")
                    .accessibilityLabel("复制控制链接")
                }
            }
            if let qr = control.qrImage {
                DisclosureGroup("显示二维码", isExpanded: $showingQRCode) {
                    Image(nsImage: qr).interpolation(.none).padding(12).background(.white).clipShape(RoundedRectangle(cornerRadius: 12))
                    Text("用随身设备扫码，然后以受邀邮箱登录").font(.caption).foregroundStyle(.secondary)
                }
            }
            HStack {
                Button("启用公网远控") { control.startPublic() }
                    .disabled(!control.running || control.publicRunning || profile.invitation.map { !activation.hasGrant($0) } != false)
                Button("关闭公网入口") { control.stopPublic() }.disabled(!control.publicRunning)
            }
            if let message = profile.message { Text(message).font(.callout).textSelection(.enabled) }
        }
        .padding(24).frame(width: 580)
        .sheet(isPresented: $showingSetup) { CloudflareSetupView() }
        .onChange(of: control.link) { _, _ in showingQRCode = false }
    }
}
