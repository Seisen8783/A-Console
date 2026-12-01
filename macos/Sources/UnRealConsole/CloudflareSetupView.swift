import AppKit
import SwiftUI

struct CloudflareSetupView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.consolePalette) private var palette
    @State private var form = CloudflareSetup()
    @State private var saving = false
    @State private var message = ""
    @State private var savedAdminURL: URL?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("填写管理员 CF 配置").font(.title2.bold())
                Spacer()
                Button(savedAdminURL == nil ? "取消" : "完成") { dismiss() }.disabled(saving)
            }
            if let savedAdminURL {
                Label("配置已写入 Worker Secrets，访问统计路由已就绪", systemImage: "checkmark.circle.fill")
                    .font(.headline).foregroundStyle(.green)
                Text("本机未保存配置原文或 Token。现在可以打开好友管理页，以此 Mac 的管理员身份验证，为自己或好友导出邀请文件，再回到这里导入。")
                    .foregroundStyle(.secondary)
                Button("打开好友管理页") { FriendAdministration.shared.open(savedAdminURL) }
                Spacer()
            } else {
                HStack(alignment: .top, spacing: 16) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("已部署的授权服务").font(ConsoleFonts.medium(13))
                        field("服务地址", \.serviceOrigin)
                        field("Worker 名称", \.worker)
                        field("Account ID", \.accountID)
                        field("Zone ID", \.zoneID)
                        field("设备域名后缀", \.remoteDomain)
                    }.frame(maxWidth: .infinity).padding(16).background(palette.surface, in: RoundedRectangle(cornerRadius: 12))
                    VStack(alignment: .leading, spacing: 10) {
                        Text("管理员与邀请").font(ConsoleFonts.medium(13))
                        field("管理员邮箱（备注）", \.adminEmails)
                        Divider()
                        Text("密钥").font(ConsoleFonts.medium(13))
                        field("部署 Token", \.deploymentToken, secure: true)
                        field("服务运行 Token", \.runtimeToken, secure: true)
                    }.frame(maxWidth: .infinity).padding(16).background(palette.surface, in: RoundedRectangle(cornerRadius: 12))
                }.disabled(saving)
                Spacer(minLength: 0)
                HStack {
                    if saving { ProgressView().controlSize(.small); Text("正在读取本机身份并写入 Worker Secrets…") }
                    Spacer()
                    Button("保存到 Worker Secrets", action: submit).disabled(saving)
                        .keyboardShortcut(.defaultAction)
                }
            }
            if !message.isEmpty { Text(message).font(.callout).foregroundStyle(.red) }
        }
        .padding(24).frame(width: 760, height: 440)
        .font(ConsoleFonts.regular(12)).buttonStyle(ConsoleButtonStyle()).background(palette.window)
        .interactiveDismissDisabled(saving)
        .onDisappear { form = CloudflareSetup() }
    }

    private func field(_ title: String, _ keyPath: WritableKeyPath<CloudflareSetup, String>, secure: Bool = false) -> some View {
        HStack(spacing: 8) {
            Text(title).foregroundStyle(.secondary).frame(width: 104, alignment: .leading)
            Group {
                if secure { SecureField("", text: Binding(get: { form[keyPath: keyPath] }, set: { form[keyPath: keyPath] = $0 })) }
                else { TextField("", text: Binding(get: { form[keyPath: keyPath] }, set: { form[keyPath: keyPath] = $0 })) }
            }.textFieldStyle(.roundedBorder).accessibilityLabel(title)
        }.frame(height: 32)
    }

    private func submit() {
        do { form = try form.validated() }
        catch { message = error.localizedDescription; return }
        saving = true; message = ""
        let input = form
        Task { @MainActor in
            do {
                var submission = input
                let identity = try await DeviceIdentityVault.shared.identity()
                submission.adminPublicJWK = String(decoding: try JSONSerialization.data(withJSONObject: identity.publicJWK), as: UTF8.self)
                try await CloudflareSetupClient().save(submission)
                UserDefaults.standard.set(input.serviceOrigin, forKey: "remote-admin-origin")
                savedAdminURL = input.adminURL
                form = CloudflareSetup()
            } catch {
                form.deploymentToken = ""; form.runtimeToken = ""
                message = error.localizedDescription + " 若写入中断，部分字段可能已更新；重新填写 Token 后可重试。"
            }
            saving = false
        }
    }
}
