import SwiftUI
import AppKit

struct Phone: Identifiable {
    let id: String
    let name: String
    let developer: Bool?
    var label: String { "\(name) · \(developer == true ? "开发者模式已开" : developer == false ? "待开启开发者模式" : "待信任")" }
}

@MainActor
final class SetupModel: ObservableObject {
    @Published var phones: [Phone] = []
    @Published var selected = ""
    @Published var team = UserDefaults.standard.string(forKey: "team") ?? ""
    @Published var signingTeams: [String] = []
    @Published var bundleOverride = ""
    @Published var lastTeam = ""
    @Published var signingTeam = ""
    @Published var signingBundle = ""
    @Published var signingExpiry = ""
    @Published var busy = false
    @Published var status = "用数据线连接 iPhone，解锁并点「信任此电脑」。"
    @Published var messages: [String] = []
    @Published var revision = ""
    @Published var failed = false
    private var process: Process?
    private var reader: Task<Void, Never>?
    private var generation = UUID()
    let cache = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/A Console Mobile Setup")

    func openXcode() {
        let path = ProcessInfo.processInfo.environment["DEVELOPER_DIR"]
            ?? "/Applications/Xcode.app/Contents/Developer"
        let app = URL(fileURLWithPath: path).deletingLastPathComponent().deletingLastPathComponent()
        if NSWorkspace.shared.open(app) {
            failed = false
            status = "请在 Xcode → 设置 → Apple 账户登录，再回到助手点击「重新检查签名」。"
        } else {
            failed = true
            status = "无法打开 Xcode，请确认已安装完整的 Xcode。"
        }
    }

    func run(_ action: String) {
        guard !busy, let resources = Bundle.main.resourceURL else { return }
        UserDefaults.standard.set(team, forKey: "team")
        busy = true
        failed = false
        status = action == "scan" ? "正在检测 USB 设备…" : "正在准备…"
        if action != "scan" { messages = [] }
        let task = Process()
        task.executableURL = resources.appendingPathComponent("python/bin/python3")
        task.arguments = ["-u", resources.appendingPathComponent("backend.py").path, action, "--device", selected, "--team", team, "--bundle-id", bundleOverride]
        var environment = ProcessInfo.processInfo.environment
        environment.removeValue(forKey: "PYTHONHOME")
        environment.removeValue(forKey: "PYTHONPATH")
        environment["PYTHONNOUSERSITE"] = "1"
        task.environment = environment
        let pipe = Pipe()
        task.standardOutput = pipe
        // Diagnostics belong in the same pipe, where non-JSON lines remain visible.
        task.standardError = pipe
        let token = UUID()
        generation = token
        do {
            try task.run()
            process = task
            reader = Task { [weak self] in
                do {
                    for try await line in pipe.fileHandleForReading.bytes.lines {
                        guard let self, self.generation == token else { break }
                        self.consume(line)
                    }
                } catch {
                    self?.messages.append(error.localizedDescription)
                }
                guard let self, self.generation == token else { return }
                task.waitUntilExit()
                if task.terminationStatus != 0 && !self.failed {
                    self.failed = true
                    self.status = "任务未完成，请查看下方日志后重试。"
                }
                self.busy = false
                self.process = nil
            }
        } catch {
            busy = false
            failed = true
            status = error.localizedDescription
        }
    }

    private func consume(_ line: String) {
        guard let data = line.data(using: .utf8),
              let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = event["type"] as? String else {
            messages.append(line)
            return
        }
        switch type {
        case "devices":
            let rows = event["devices"] as? [[String: Any]] ?? []
            phones = rows.compactMap { row in
                guard let id = row["id"] as? String, let name = row["name"] as? String else { return nil }
                return Phone(id: id, name: name, developer: row["developer"] as? Bool)
            }
            if !phones.contains(where: { $0.id == selected }) { selected = phones.count == 1 ? phones[0].id : "" }
            status = phones.isEmpty ? "未发现 USB 连接的 iPhone。请连接数据线、解锁并信任电脑，再点刷新。" : "已发现 \(phones.count) 台 iPhone。选择设备后即可准备并安装。"
        case "progress", "error":
            status = event["message"] as? String ?? ""
            messages.append(status)
            if type == "error" { failed = true }
        case "version":
            revision = String((event["commit"] as? String ?? "").prefix(8))
            messages.append("手机端源码版本：\(revision)")
        case "team-project":
            if let path = event["path"] as? String,
               NSWorkspace.shared.open(URL(fileURLWithPath: path)) {
                status = "在 Xcode 的 Signing & Capabilities 选择 Team，然后回到助手读取团队。"
            } else {
                failed = true
                status = "无法打开签名工程。"
            }
        case "project-team":
            if let selectedTeam = event["team"] as? String {
                team = selectedTeam
                status = "已读取 Team ID，继续构建或安装以验证签名。"
            }
        case "signing":
            lastTeam = event["lastTeam"] as? String ?? ""
            signingTeams = event["candidates"] as? [String] ?? []
            if let selectedTeam = event["selected"] as? String { team = selectedTeam }
            let previous = event["previous"] as? [String: Any] ?? [:]
            signingTeam = previous["team"] as? String ?? ""
            signingBundle = previous["bundleID"] as? String ?? ""
            signingExpiry = previous["expires"] as? String ?? ""
        case "installed":
            lastTeam = event["team"] as? String ?? lastTeam
        case "built":
            signingTeam = event["team"] as? String ?? ""
            signingBundle = event["bundleID"] as? String ?? ""
            signingExpiry = event["expires"] as? String ?? ""
            if !signingTeam.isEmpty {
                team = signingTeam
                UserDefaults.standard.set(team, forKey: "team")
                bundleOverride = ""
                if !signingTeams.contains(team) { signingTeams.append(team) }
                messages.append("Bundle ID：\(signingBundle)\n开发签名有效期至：\(signingExpiry)")
            }
        default: break
        }
    }

    var teamMayChange: Bool {
        let selectedTeam = team.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        return !lastTeam.isEmpty && !selectedTeam.isEmpty && selectedTeam != lastTeam
    }

    func cancel() {
        process?.terminate()
        status = "正在停止，请稍候…"
    }
}

struct SetupView: View {
    @StateObject private var model = SetupModel()
    @State private var confirmInstall = false

    private var signingControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button("打开 Xcode 登录") { model.openXcode() }
            Button("重新检查签名") { model.run("signing") }
            if !model.signingTeams.isEmpty {
                Menu("选择本机团队") {
                    ForEach(model.signingTeams, id: \.self) { team in
                        Button(team) { model.team = team }
                    }
                }
            }
            TextField("Team ID", text: $model.team)
            DisclosureGroup("高级签名设置") {
                Button("打开签名工程选团队") { model.run("team-project") }
                Button("读取工程的 Team ID") { model.run("read-project-team") }
                TextField("自定义 Bundle ID", text: $model.bundleOverride)
                Text("仅在默认标识冲突或需要恢复已有自定义标识时填写。").font(.caption)
            }
            if model.signingTeam == model.team && !model.signingBundle.isEmpty {
                Text(model.signingBundle + "\n有效期至 " + model.signingExpiry)
                    .font(.caption).textSelection(.enabled)
            }
        }
        .onChange(of: model.team) { _, _ in model.bundleOverride = "" }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 14) {
                Image(systemName: "iphone.and.arrow.forward").font(.system(size: 34)).foregroundStyle(.blue)
                VStack(alignment: .leading, spacing: 5) {
                    Text("A Console 手机安装助手").font(.title2.bold())
                    Text("开启开发者模式 · 获取最新版 · 签名并安装").foregroundStyle(.secondary)
                }
                Spacer()
            }
            GroupBox {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Picker("iPhone", selection: $model.selected) {
                            Text(model.phones.isEmpty ? "请先连接 iPhone" : "请选择设备").tag("")
                            ForEach(model.phones) { phone in Text(phone.label).tag(phone.id) }
                        }
                        Button("刷新", systemImage: "arrow.clockwise") { model.run("scan") }
                    }
                    Text("1. 连接数据线，解锁手机并信任电脑。\n2. 点击下方安装；若开发者模式未开启，按提示在手机上开启、重启并确认。\n3. 工具会等待手机重连，然后编译、签名并安装最新版。")
                        .font(.callout).foregroundStyle(.secondary).lineSpacing(5)
                    HStack {
                        Button("显示开发者模式开关") { model.run("reveal") }.disabled(model.selected.isEmpty)
                        Spacer()
                        Button("准备并安装最新版", systemImage: "arrow.down.app") {
                            if model.teamMayChange { confirmInstall = true }
                            else { model.run("install") }
                        }
                            .buttonStyle(.borderedProminent).disabled(model.selected.isEmpty)
                    }
                }.padding(10)
            }.disabled(model.busy)
            HStack(alignment: .top, spacing: 10) {
                if model.busy { ProgressView().controlSize(.small) }
                else { Image(systemName: model.failed ? "exclamationmark.circle.fill" : "info.circle").foregroundStyle(model.failed ? .orange : .blue) }
                Text(model.status).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                if model.busy { Button("停止") { model.cancel() } }
            }.frame(minHeight: 42, alignment: .top)
            DisclosureGroup("签名与版本") {
                VStack(alignment: .leading, spacing: 10) {
                    signingControls
                    Text("更新来源：A-Console / codex/ios-startup-and-background（手机端开发版）" + (model.revision.isEmpty ? "" : " · \(model.revision)"))
                        .font(.caption).textSelection(.enabled)
                    Button("检查并构建最新版（暂不安装）") { model.run("prepare") }
                }.padding(.top, 8)
            }.disabled(model.busy)
            ScrollView {
                Text(model.messages.isEmpty ? "操作进度会显示在这里。" : model.messages.joined(separator: "\n\n"))
                    .font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(12)
            }.background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 8))
            HStack {
                Text("安装包不包含个人配置；配对文件与 VPN 请在手机内手动导入。").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("查看详细日志") { NSWorkspace.shared.open(model.cache.appendingPathComponent("latest.log")) }
            }
        }.padding(24).frame(minWidth: 680, minHeight: 650)
            .alert("确认使用当前团队安装", isPresented: $confirmInstall) {
            Button("取消", role: .cancel) {}
            Button("安装") { model.run("install") }
        } message: {
            Text("如果更换了签名团队，iPhone 上可能出现一个新的 App。原 App 和配置会保留。")
        }
        .task { model.run("scan") }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in model.cancel() }
    }
}

@main
struct MobileSetupApp: App {
    var body: some Scene {
        WindowGroup("A Console 手机安装助手") { SetupView() }
            .defaultSize(width: 720, height: 740)
    }
}
