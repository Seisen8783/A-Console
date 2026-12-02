# A Console

macOS 2.0.73 移除了远程连接配置页底部的「关闭公网入口」按钮。

macOS 2.0.72 整合可跨 Mac 恢复的加密备份、公网地址绑定与闲置回收，以及公网配对页导航修复。导出备份时生成 `.acfriend` 和独立恢复密钥文件；恢复配置仍需原有设备激活，导入备份不可再次导出。构建统一读取 `VERSION`，不再自动递增，避免界面与安装包版本不一致。当前安装包验证与交付进度见 [macOS 2.0.72 验证记录](docs/macOS-2.0.72-验证记录.md)。

macOS 2.0.69 已生成本地 DMG，包含最新客户端、网页远控重设计、横向/纵向切换与全屏入口，以及针对当前网络连接问题的 HTTP/2 隧道设置。网页自动全屏和方向锁取决于浏览器支持；拒绝原生全屏时可使用横向布局和手动全屏按钮。本版本安装包未公开发布，GitHub/Gitee 下载入口保持现有版本；本机配置备份单独保存，不随源码或安装包分发。

通过 USB 连接自己的测试 iPhone，在 macOS 或 Windows 上预览和回放 GPX、KMZ 或 KML 轨迹。控制台支持定位到轨迹起点、暂停与继续、调整回放配速和圈数，也可以查看预计完成时间。

手机无需安装额外 App、越狱或开发者账号。本工具用于定位与轨迹的开发测试，其他 App 是否显示模拟位置取决于各自的处理方式。

## macOS 远控开发预览

2.0.71 修复从其他网站或同站页面打开公网控制页时误报 `Cross-site request rejected`。只放行公网配对首页的顶层 GET 导航，API、iframe 和错误 Origin 仍受保护；Worker 兼容修复已部署，旧版 Mac 不用重启即可生效。实测正常导航 200、跨站 API / iframe / 错误 Origin 403；Worker 16 项和 Python 61 项测试通过。公开安装包继续排除个人配置与密钥。

2.0.70 增加公网地址一次申请与本机硬件身份绑定：申请成功后按钮置灰，重启或重新导入配置仍复用固定地址。Worker 增加连续 30 天未访问后删除子域名和 Tunnel 的回收逻辑，后台续租不延长访问期限。当前为待合并预览源码；生产 Worker、访问统计路由和每日巡检已部署，已有地址访问上报实测返回 204。macOS 2.0.70 DMG 已生成并通过签名、镜像及个人配置排除检查，公开包不含个人配置、邀请或密钥。检测到正在运行的 iPhone 验证进程，尚未替换本机 App；连续 30 天回收使用推进时钟验证，未等待真实 30 天。部署步骤见[闲置回收说明](cloudflare/README.md#一次申请机器绑定与闲置回收)。 [下载 2.0.70 预览 DMG](https://github.com/Seisen8783/A-Console/releases/download/macos-v2.0.70/A-Console-2.0.70-macOS.dmg) · [SHA-256](https://github.com/Seisen8783/A-Console/releases/download/macos-v2.0.70/A-Console-2.0.70-macOS.dmg.sha256)。DMG 为 146,410,793 字节，超过 Gitee 100 MB 单文件限制，**Gitee 安装包镜像未完成**。本地测试通过；Windows CI 在已有 macOS 安装器 / Unix Socket 测试处失败，详见 PR #8。

2.0.61 在 macOS 26 及以上为顶部两个导航 Tab 使用系统 Liquid Glass 效果，其他界面维持原有样式。应用已安装并启动，DMG 已生成，GitHub 附件上传进行中。DMG 超过 Gitee 的 100 MB 单文件限制，无法同步二进制。

2.0.60 重新设计 macOS 主窗口，加入浅色、深色与纯黑外观、阿里巴巴普惠体 3.0、进阶数据折叠区及原生配对小窗口；移除校园跑模式入口和液态玻璃效果。应用已在本机安装，DMG 校验通过。[GitHub 2.0.60 DMG 下载](https://github.com/Seisen8783/A-Console/releases/download/macos-v2.0.60/A-Console-2.0.60-macOS.dmg) · [SHA-256](https://github.com/Seisen8783/A-Console/releases/download/macos-v2.0.60/A-Console-2.0.60-macOS.dmg.sha256)。Gitee 二进制镜像受 100 MB 单文件限制未完成。

macOS 新增管理员“填写配置”表单（直接写入 Worker Secrets）、加密好友配置导入/备份、生成与复制控制链接、本机手机画面和回放控制。2.0.59 使用 Mac 确认浏览器配对和无邮件邀请激活，修复配对弹窗遮挡，改用本机私有硬件密钥记录避免登录钥匙串弹窗，并接入原生 HEVC 连续视频。iPhone 12 / iOS 27.2 浏览器实测约 20–30fps，稳定 60fps、iOS 26 和长时间验收尚未完成。旧 Access 邮件策略已切换为应用认证，本机代理导致的 1033 已通过限定隧道与服务域名直连恢复。详见[实施状态](docs/macOS-远控实施进度.md)和[自部署说明](cloudflare/README.md)。

2.0.59 预览 DMG 约 117 MiB，超过 Gitee 的 100 MB 单文件限制，**Gitee 二进制镜像未完成**。[下载 2.0.59 预览版](https://github.com/Seisen8783/A-Console/releases/tag/macos-v2.0.59)。当前稳定下载入口保持不变，不能将预览源码同步当作双端安装包发布完成。

## 一、下载 macOS & Windows 版本

- **macOS 2.0.73 预览版** · [下载 macOS 安装包（DMG）](https://github.com/Seisen8783/A-Console/releases/download/macos-v2.0.73/A-Console-2.0.73-macOS.dmg) · [SHA-256](https://github.com/Seisen8783/A-Console/releases/download/macos-v2.0.73/A-Console-2.0.73-macOS.dmg.sha256)

  GitHub 托管完整安装包；Gitee 因 100 MB 单文件上限未完成安装包镜像。
- **Windows 0.1.6 测试版（内置 Apple 设备）** · [下载 Windows x64 安装包（EXE）](https://github.com/Seisen8783/A-Console/releases/download/windows-v0.1.6/A-Console-0.1.6-Windows-x64.exe)

macOS 版适用于 Apple 芯片 Mac、macOS 14 或以上，并需要一台运行 iOS 17 或以上的 iPhone。项目现名为 A Console，历史安装包使用 NoReal Console 或 UnReal Console 名称。

Windows 版面向 Windows 11 x64 和 iOS 17.4 或以上。[查看 Windows 安装指南](#四windows-从安装到回放)。

## 二、实现原理

1. **解析轨迹。** 控制台读取 GPX、KML 或 KMZ 中的坐标，并根据轨迹时间戳或设定配速安排回放进度。
2. **建立 USB 会话。** macOS 和 Windows 版共用基于 `pymobiledevice3` 的设备桥接程序，通过 USB 连接已信任此电脑、且已开启开发者模式的 iPhone，访问 iOS 的 DVT 定位模拟服务。
3. **回放与恢复。** 播放时，桥接程序依次向定位模拟服务发送坐标。点击「重置位置」或「恢复真实定位」时，控制台请求清除模拟位置。

更多细节见 [iOS 定位模拟方案](docs/iOS-定位模拟方案.md)。

## 三、macOS 从安装到回放

### 1. 安装控制台

1. 点击上方的新版 DMG 链接，等待下载完成。
2. 在 Mac 的「下载」文件夹中双击 `A-Console-2.0.73-macOS.dmg`。
3. 打开镜像内的 **安装 A Console.app**，点击安装按钮。安装器将更新「应用程序」中的旧版本；更新前请先重置定位并停止远控。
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
4. 根据需要设置配速和「总圈数」或「公里数」，点击「**开始回放**」。右侧显示轨迹进度和预计完成时间。取消「使用单圈中线」后，总圈数仍然生效，每圈表示完整原始轨迹回放一次。
5. 回放中可点击「暂停」，需要时调整可编辑的配速或圈数，有效设置会自动同步并更新总时长，再点击「继续回放」；也可以拖动时间轴跳转。回放结束后，控制台会尝试把位置移回起点。
6. 使用完毕后，点击「**重置位置**」，向 iPhone 发送恢复真实定位的请求。如果连接中断或状态显示待确认，请重新连接同一台 iPhone 后再重试，并在手机上检查位置。

回放期间请保持 USB 连接。开发者服务连接短暂中断时，控制台会尝试重连同一台 iPhone，从中断处继续。如果重连失败，请检查数据线、解锁手机后重新连接。配速、轨迹数据和手机定位精度也可能影响实际显示。

**校园跑小程序的两条链**：打卡桩只验有没有撞库（刷脸），里程与配速看手机上报的轨迹。所以顺序是——小程序点「开始跑步」→ 起点桩刷脸 → 立刻开始回放 → 沿路每个桩都刷一次。回放期间手机要留在操场上，离开围栏会被标「非校园区域」，中途也不要暂停或拔线。配速按「实际耗时 ÷ 公里数」填，既落在正常跑步区间，又和桩链的时间跨度对得上。完整说明见 [macos/README.md 的「校园跑：桩只验撞库，数据看手机」](macos/README.md)。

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

## 五、技术原理与架构图

### 1. 双端定位模拟总链路（桌面 USB vs 手机单机自回环）

无论是桌面版（`main` / `macos/` / `windows/`）还是独立分支 `ios-mobile` 中的手机单机版，底层都通过 iOS 开发者服务 `com.apple.instruments.server.services.LocationSimulation` 替换整机 `CoreLocation` 输出（免越狱、无需修改目标应用）：

```mermaid
flowchart LR
    subgraph Desktop["桌面版（macOS / Windows）"]
        DUI["A Console 桌面端 (SwiftUI / PySide6)"]
        DBridge["device_bridge.py (pymobiledevice3)"]
        DUSB["USB 数据线 / usbmuxd"]
        DUI --> DBridge --> DUSB
    end

    subgraph Mobile["手机单机版（ios-mobile 分支）"]
        MApp["A Console Mobile (SwiftUI + ReplayEngine)"]
        MRust["ACBridge (Rust idevice 静态库)"]
        MVPN["LocalDevVPN (本机回环 10.7.0.1:62078)"]
        MApp --> MRust -->|"TCP + 配对凭证"| MVPN
    end

    subgraph iPhone["iPhone 系统内部（iOS 17.4+）"]
        Lock["lockdownd :62078"]
        CDP["CoreDeviceProxy (CDTunnel + 用户态 TCP)"]
        RSD["RSD 服务发现"]
        DDI["DDI 挂载 (cryptexd / image_mounter)"]
        DVT["dtservicehub (LocationSimulation)"]
        CL["CoreLocation (整机定位输出)"]
        Apps["微信 / 小程序 / 地图"]

        Lock --> CDP --> RSD
        RSD --> DDI
        RSD --> DVT --> CL --> Apps
    end

    DUSB -->|"RemoteXPC 隧道"| RSD
    MVPN -->|"回环路由改写"| Lock
    CL -.->|"后台定位回读校验"| MApp
```

### 2. 手机单机版模块架构（`ios-mobile` 分支）

手机端源码全部自包含在 `ios/` 目录，与原 macOS / Windows 控制台互相独立：

```mermaid
flowchart TB
    subgraph UI["UI 层（SwiftUI + MapKit）"]
        Root["MobileRootView (回放 / 预检 / 引导 / 设置)"]
        Map["TrackPreviewMap (中国大陆自动转 GCJ-02 渲染)"]
    end

    subgraph Core["TrackCore 本地包（ios/Packages/TrackCore）"]
        Parser["Route / KMLRoute (GPX & KML 解析)"]
        Zip["ZipReader (纯 Swift Compression 解压 KMZ)"]
        Pipe["TrackPipeline (归一化 / 标定 / 中线 / 公里扩展)"]
    end

    subgraph Engine["调度与保活层"]
        Replay["ReplayEngine (ContinuousClock 1Hz 推点 / 状态机)"]
        Pending["PendingRestoreStore (异常中断待恢复持久化)"]
        Keep["LocationKeepAlive (后台定位 + 音频兜底 + 回读校验)"]
    end

    subgraph Device["设备连接层"]
        Preflight["PreflightChecker (系统版本 / Wi-Fi / 回环探测 / 权限)"]
        Pairing["PairingStore (Keychain 加密存配对文件)"]
        Session["DeviceSession actor (串行化 + 指数退避重连)"]
        Bridge["ACBridge (Rust C-ABI / LocalSet + Heartbeat)"]
    end

    Root --> Replay
    Root --> Preflight
    Root --> Map
    Pipe --> Map
    Core --> Replay
    Replay --> Pending
    Replay --> Keep
    Replay --> Session
    Pairing --> Session
    Session --> Bridge
```

### 3. 坐标转换与轨迹时间线管线

导入的轨迹文件在写入设备前，统一按以下管线完成基准归一化、标定偏移与时间轴展开：

```mermaid
flowchart LR
    File["轨迹文件 (GPX / KML / KMZ)"] --> Norm["坐标基准归一化 (WGS-84 / GCJ-02 / BD-09 -> WGS-84)"]
    Norm --> Pull["可选：回退一个基准 (抵消接收端 WGS-84 -> GCJ-02 偏移)"]
    Pull --> Shift["标定偏移 (东/北米制平移)"]
    Shift --> Fit["可选：LoopRoute.fit (多圈拟合单圈中线)"]
    Fit --> Pace["按配速 / 圈数 / 公里数生成 ReplayTimeline"]
    Pace --> Inject["1Hz 写入 LocationSimulation (WGS-84)"]
```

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
