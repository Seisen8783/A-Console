import SwiftUI

struct RemoteProfileView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var profile = RemoteProfileModel.shared
    @ObservedObject private var control = RemoteControlModel.shared
    @ObservedObject private var activation = FriendActivation.shared
    @ObservedObject private var administration = FriendAdministration.shared
    @State private var showingSetup = false
    @State private var showingQRCode = false
    var body: some View {
        ScrollView {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("远程连接配置").font(.title2.bold())
                Spacer()
                Button("完成") { dismiss() }
            }
            if !control.pairingQueue.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text("待配对请求").font(.headline)
                    Text("无需填写配对码。核对与手机网页上的号码一致，再允许。名称由请求方填写。")
                        .font(.caption).foregroundStyle(.secondary)
                    ForEach(control.pairingQueue.compactMap { $0["id"] as? String }, id: \.self) { id in
                        if let request = control.pairingQueue.first(where: { $0["id"] as? String == id }) {
                            Text(request["name"] as? String ?? "浏览器")
                            Text(request["code"] as? String ?? "").font(.system(.title, design: .monospaced).bold())
                            HStack {
                                Button("拒绝") { control.decidePairing(id, approve: false) }
                                Button("核对一致，允许此浏览器") { control.decidePairing(id, approve: true) }
                            }
                        }
                    }
                }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
                    .background(.blue.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
            }
            if !profile.profiles.isEmpty {
                Picker("已保存配置", selection: Binding(get: { profile.selectedID }, set: { profile.select($0) })) {
                    ForEach(profile.profiles) { Text($0.name).tag($0.id) }
                }.disabled(control.running)
            }
            Text(profile.loading ? "正在读取本机安全配置" : (profile.name ?? "未导入配置")).font(.headline)
            Text(profile.name == nil ? "管理员可先填写 CF 配置；使用远控前请导入好友邀请。" : (profile.invitation.map { activation.hasGrant($0) } == true ? "已绑定本机" : "待服务端验证 · 未激活"))
                .foregroundStyle(.secondary)
            HStack {
                Button("填写配置") { showingSetup = true }.disabled(control.running)
                Button("管理好友") { administration.open(profile.invitation?.enrollmentURL) }.disabled(administration.busy)
                Button("导入配置") { profile.chooseImport() }.disabled(control.running)
                Button("导出加密备份") { profile.exportBackup() }.disabled(profile.name == nil)
                Button("删除本机配置", role: .destructive) { profile.remove() }.disabled(profile.name == nil || control.running)
            }
            Text("备份使用本机硬件密钥加密，只能在保留本机私有存储的原 Mac 上恢复。")
                .font(.caption).foregroundStyle(.secondary)
            Text("管理员通过这台 Mac 管理邀请。好友导入后直接激活，随身设备打开网页并在 Mac 确认配对，无需邮箱验证码。")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("激活好友授权") { if let invitation = profile.invitation { activation.begin(invitation) } }
                    .disabled(profile.name == nil || activation.activating || profile.loading)
                Text(activation.status).font(.caption).foregroundStyle(.secondary)
            }
            if !administration.status.isEmpty { Text(administration.status).font(.caption).foregroundStyle(.secondary) }
            Divider()
            Text("本机远控测试").font(.headline)
            Text(control.message).font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("生成控制链接") { control.generateLink() }.disabled(profile.loading)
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
                    Text("用随身设备扫码，再核对配对码并在 Mac 上确认").font(.caption).foregroundStyle(.secondary)
                }
            }
            HStack {
                Button("启用公网远控") { control.startPublic() }
                    .disabled(!control.running || control.publicRunning || control.publicConnecting || profile.invitation.map { !activation.hasGrant($0) } != false)
                Button("关闭公网入口") { control.stopPublic() }.disabled(!control.publicRunning)
            }
            if !control.pairedBrowsers.isEmpty {
                DisclosureGroup("已配对浏览器（\(control.pairedBrowsers.count)）") {
                    ForEach(control.pairedBrowsers) { browser in
                        HStack {
                            Text(browser.name).lineLimit(1)
                            Text(browser.fingerprint).font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
                            Spacer()
                            Button("撤销", role: .destructive) { control.revokeBrowser(browser.id) }
                        }
                    }
                }
            }
            if !control.running && !profile.loading {
                HStack {
                    Button("重新读取配置") { profile.reload() }
                }
                Text("安全配置保存在本机私有存储中，不自动请求钥匙串密码。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let message = profile.message { Text(message).font(.callout).textSelection(.enabled) }
        }
        .padding(24)
        }.frame(width: 620).frame(maxHeight: 760)
        .sheet(isPresented: $showingSetup) { CloudflareSetupView() }
        .task(id: profile.selectedID) { await activation.refresh(profile.invitation) }
        .onChange(of: control.link) { _, _ in showingQRCode = false }
    }
}
