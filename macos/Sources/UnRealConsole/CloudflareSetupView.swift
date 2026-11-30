import AppKit
import SwiftUI

struct CloudflareSetupView: View {
    @Environment(\.dismiss) private var dismiss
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
                Label("配置已写入 Worker Secrets", systemImage: "checkmark.circle.fill")
                    .font(.headline).foregroundStyle(.green)
                Text("本机未保存配置原文或 Token。现在可以打开好友管理页，以此 Mac 的管理员身份验证，为自己或好友导出邀请文件，再回到这里导入。")
                    .foregroundStyle(.secondary)
                Button("打开好友管理页") { FriendAdministration.shared.open(savedAdminURL) }
                Spacer()
            } else {
                Text("仅在提交时使用所填内容，直接保存到 Cloudflare Worker 的运行时 Secrets；不会生成配置明文文件，也不会读取已保存的密钥。")
                    .font(.callout).foregroundStyle(.secondary)
                Form {
                    Section("已部署的授权服务") {
                        TextField("服务地址", text: $form.serviceOrigin, prompt: Text("https://你的服务域名"))
                        TextField("Worker 名称", text: $form.worker)
                        TextField("Account ID", text: $form.accountID)
                        TextField("Zone ID", text: $form.zoneID)
                        TextField("设备域名后缀", text: $form.remoteDomain, prompt: Text("example.com"))
                    }
                    Section("管理员与邀请") {
                        TextField("管理员邮箱（备注）", text: $form.adminEmails, prompt: Text("多个邮箱用英文逗号分隔"))
                        Text("会登记此 Mac 的硬件公钥作为管理员身份；好友使用加密邀请激活，不再验证邮箱归属。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Section("密钥（不在本机保存）") {
                        SecureField("部署 Token", text: $form.deploymentToken)
                        Text("需要所选账号的 Workers Scripts 编辑权限，仅用于本次提交，不会发送给好友或存入 Worker。")
                            .font(.caption).foregroundStyle(.secondary)
                        SecureField("服务运行 Token", text: $form.runtimeToken, prompt: Text("已有 Token 时留空保留"))
                        Text("需要指定账号的 Tunnel 编辑权限，以及指定 Zone 的 DNS 编辑权限。此 Token 只保存到 Worker Secrets。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }.formStyle(.grouped).disabled(saving)
                Text("请先部署新版 Worker 并配置 HTTPS 域名。本表单写入运行时配置；缺失的邀请密钥会自动生成，已有邀请密钥会保留。")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    if saving { ProgressView().controlSize(.small); Text("正在读取本机身份并写入 Worker Secrets…") }
                    Spacer()
                    Button("保存到 Worker Secrets", action: submit).disabled(saving)
                        .keyboardShortcut(.defaultAction)
                }
            }
            if !message.isEmpty { Text(message).font(.callout).foregroundStyle(.red) }
        }
        .padding(24).frame(width: 650, height: 680)
        .interactiveDismissDisabled(saving)
        .onDisappear { form = CloudflareSetup() }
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
