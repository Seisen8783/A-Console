# A Console

## macOS 远控开发预览（2.0.59）

远控预览源码见 [开发 PR #3](https://github.com/Seisen8783/A-Console/pull/3)，同步 GitHub 和 Gitee 的 `feature/macos-friend-remote` 分支。包含管理员 CF 表单（直接写入 Worker Secrets）、加密好友配置、控制 URL 复制及默认折叠二维码。配对由 Mac 核对允许，无需邮件验证码；硬件封装记录改用本机私有存储，避免登录钥匙串密码弹窗；配置页显示待配对请求，修复确认框被配置窗口遮挡。网页已接入原生 HEVC 连续视频，iPhone 12 / iOS 27.2 实测约 20–30fps，稳定 60fps、iOS 26 和长时间运行仍待验收。

[2.0.59 预览发布页](https://github.com/Seisen8783/A-Console/releases/tag/macos-v2.0.59)。DMG 约 117 MiB，超过 Gitee 单文件 100 MB 限制，**Gitee 的 2.0.59 二进制镜像未完成**；原有稳定安装包和下载说明保持可用。本机代理造成的 1033 已通过限定服务与隧道直连恢复，远控关闭时公网入口不可用。

通过 USB 连接自己的测试 iPhone，在 macOS 或 Windows 上预览和回放 GPX、KMZ 或 KML 轨迹。控制台支持定位到轨迹起点、暂停与继续、调整回放配速和圈数，也可以查看预计完成时间。

手机无需安装额外 App、越狱或开发者账号。本工具用于定位与轨迹的开发测试，其他 App 是否显示模拟位置取决于各自的处理方式。

## 一、下载 macOS & Windows 版本

- **macOS 2.0.45** · [下载 macOS 安装包（DMG）](https://github.com/Seisen8783/A-Console/releases/download/macos-v2.0.45/A-Console-2.0.45-macOS.dmg)
- **Windows 0.1.6 测试版（内置 Apple 设备）** · [下载 Windows x64 安装包（EXE）](https://github.com/Seisen8783/A-Console/releases/download/windows-v0.1.6/A-Console-0.1.6-Windows-x64.exe) · [Gitee 源码及镜像状态](https://gitee.com/songxiuyu2077/A-Console)

macOS 版适用于 Apple 芯片 Mac、macOS 14 或以上，并需要一台运行 iOS 17 或以上的 iPhone。项目现名为 A Console，历史安装包使用 NoReal Console 或 UnReal Console 名称。

Windows 版面向 Windows 11 x64 和 iOS 17.4 或以上。[查看 Windows 安装指南](#四windows-从安装到回放)。0.1.6 对应源码见 [windows-v0.1.6](https://github.com/Seisen8783/A-Console/tree/windows-v0.1.6)。

## 二、实现原理

1. **解析轨迹。** 控制台读取 GPX、KML 或 KMZ 中的坐标，并根据轨迹时间戳或设定配速安排回放进度。
2. **建立 USB 会话。** macOS 和 Windows 版共用基于 `pymobiledevice3` 的设备桥接程序，通过 USB 连接已信任此电脑、且已开启开发者模式的 iPhone，访问 iOS 的 DVT 定位模拟服务。
3. **回放与恢复。** 播放时，桥接程序依次向定位模拟服务发送坐标。点击「重置位置」或「恢复真实定位」时，控制台请求清除模拟位置。

更多细节见 [iOS 定位模拟方案](docs/iOS-定位模拟方案.md)。

## 三、macOS 从安装到回放

### 1. 安装控制台

1. 点击上方的新版 DMG 链接，等待下载完成。
2. 在 Mac 的「下载」文件夹中双击 `A-Console-2.0.45-macOS.dmg`。
3. 把窗口里的 **A Console.app** 拖到 **Applications（应用程序）** 文件夹图标上。
4. 打开访达，在左侧点击「应用程序」，找到并打开已安装的应用。
5. 如果 Mac 提示无法验证开发者，这是因为安装包使用临时签名，尚未经过 Apple 公证。确认文件来自本仓库后，可按 [Apple 的说明](https://support.apple.com/zh-cn/102445)在系统设置中选择是否打开。

### 2. 离线启动

安装包内置 Python、USB 设备桥接依赖和便携版 uv，USB 连接使用 macOS 自带的服务。首次打开应用和刷新 USB 设备列表可离线完成。定位模拟优先使用设备上已启用的开发者服务，再检查兼容的本机开发者镜像。缺少镜像或需要 Apple 个性化授权时可能需要联网。

### 3. 准备并连接 iPhone

1. 使用支持数据传输的 USB 数据线将 iPhone 连接到 Mac。
2. 解锁 iPhone。如果手机询问是否信任此电脑，点击「信任」并输入锁屏密码。
3. 在 iPhone 打开「设置 → 隐私与安全性 → 开发者模式」，开启后按提示重启并确认。若看不到此选项，请先在 Mac 的 Xcode 设备窗口确认手机已配对，详见 [Apple 开发者模式说明](https://developer.apple.com/documentation/xcode/enabling-developer-mode-on-a-device)。
4. 回到控制台，在「USB 设备」旁点击刷新按钮，然后选择你的 iPhone。

### 4. 选择并回放轨迹

1. 「轨迹来源」默认使用内置轨迹。要使用自己的轨迹，选择「本地导入」，然后选择 GPX、KML 或 KMZ 文件；也可以直接把文件拖入预览区域。
2. 默认坐标基准为 **WGS-84**，上报口径为 **原样**。如果你确定导入文件使用其他坐标基准，再在侧栏修改；不确定时先用默认值检查位置。
3. 点击「**接管定位权限**」，等待状态提示已定位到起点，再在手机上检查起点。
4. 根据需要设置配速和「总圈数」或「公里数」，点击「**开始回放**」。右侧显示轨迹进度和预计完成时间。
5. 回放中可点击「暂停」，需要时调整可编辑的配速或圈数，有效设置会自动同步并更新总时长，再点击「继续回放」；也可以拖动时间轴跳转。回放结束后，控制台会尝试把位置移回起点。
6. 使用完毕后，点击「**重置位置**」，向 iPhone 发送恢复真实定位的请求。如果连接中断或状态显示待确认，请重新连接同一台 iPhone 后再重试，并在手机上检查位置。

回放期间请保持 USB 连接。开发者服务连接短暂中断时，控制台会尝试重连同一台 iPhone，从中断处继续。如果重连失败，请检查数据线、解锁手机后重新连接。配速、轨迹数据和手机定位精度也可能影响实际显示。

## 四、Windows 从安装到回放

Windows 版为测试版，目标环境为 **Windows 11 x64** 和 **iOS 17.4 或以上**，通过 USB 连接。Windows 构建、28 项自动化测试、EXE 安装启动和内置 Apple 设备的安装验证已通过。Apple 设备的首次安装与重复安装在出站阻断规则下通过；Windows 与 iPhone 的完整真机流程仍待验收。

### 1. 安装控制台和 USB 组件

1. [下载 A Console 0.1.6 Windows x64 安装包](https://github.com/Seisen8783/A-Console/releases/download/windows-v0.1.6/A-Console-0.1.6-Windows-x64.exe)。此版内置「Apple 设备（Apple Devices）」正式安装包及依赖。安装向导默认勾选 **Install bundled Apple Devices (offline)**，无需联网或 WinGet；已安装且正常的 Apple 设备会跳过。
2. 如曾跳过 Apple 设备，请重新运行 EXE 并勾选该选项。安装失败可在向导中重试。静默部署完成后，请以目标用户身份运行安装目录内的 `install-apple-devices.ps1`。
3. 安装包内置 Python、设备桥接依赖和便携版 uv。安装器仅在 PATH 中找不到 uv 时将其放入 A Console 自己的工具目录。
4. 旧版 [0.1.5 EXE](https://github.com/Seisen8783/A-Console/releases/download/windows-v0.1.5/A-Console-0.1.5-Windows-x64.exe) 未内置 Apple 设备；使用旧版时请另行从 Microsoft Store 安装 Apple 设备。

### 2. 连接 iPhone

1. 使用支持数据传输的 USB 线连接 Windows 电脑和 iPhone。解锁手机，轻点「信任」，按提示输入锁屏密码。
2. 在 iPhone 上进入「设置 → 隐私与安全性 → 开发者模式」，开启后按提示重启并确认。若看不到该开关，见 [Windows 控制台说明](windows/README.md)。
3. 在 A Console 点击「刷新 USB」，从列表选择你的 iPhone。首次连接开发者服务可能要联网准备开发者镜像。

### 3. 导入并回放轨迹

1. 启动后会自动预览内置默认轨迹。也可以点击「导入 GPX / KML / KMZ」或拖入轨迹文件，点击「默认轨迹」即可切回。可以用 [20 秒测试轨迹](macos/Tests/Fixtures/sample.gpx) 试跑。GPX 回放需要完整时间戳，缺少时间戳的 KML/KMZ 按设定配速生成时间。
2. 按需设置坐标基准、配速、圈数或目标距离。请在开始回放前完成这些设置。
3. 点击「定位到起点」，在 iPhone 上核对位置，再点「开始回放」。回放期间保持 USB 连接，可暂停、继续或拖动时间轴跳转。
4. 回放结束后会返回轨迹起点。使用完毕后点击「恢复真实定位」，并在 iPhone 上确认。若 USB 已断开，重新连接原 iPhone 再执行恢复。

## 更多信息

- [控制台详细说明](macos/README.md)
- [20 秒测试轨迹](macos/Tests/Fixtures/sample.gpx)
- [控制台方案与实现](docs/macOS-定位回放控制台方案.md)
- [iOS 定位模拟方案](docs/iOS-定位模拟方案.md)
- [历史 macOS 2.0.36 安装包](https://github.com/Seisen8783/A-Console/releases/download/macos-v2.0.36/UnReal-Console-2.0.36-macOS.dmg)
- [历史 macOS 0.2.0 发布页](https://github.com/Seisen8783/A-Console/releases/tag/macos-v0.2.0)
- [历史 Android 版本](https://github.com/Seisen8783/A-Console/releases/tag/v1.0)

## 从源码构建

```bash
./macos/build-app.sh
swift test --package-path macos
"macos/build/A Console.app/Contents/Resources/python/bin/python3" -I -B -m unittest discover -s macos/Tests/Python -v
```

运行 `./macos/build-dmg.sh` 可生成带 Finder 布局的 DMG。构建产物位于 `macos/build/A Console.app`。每次构建会递增仓库根目录中的 `VERSION`。

维护者发布桌面安装包时，使用[双平台发布流程](docs/desktop-release.md)将同一份安装包和 SHA-256 上传到 GitHub 与 Gitee。

## 许可证

MIT，见 [LICENSE](LICENSE)。
