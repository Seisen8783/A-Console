# A Console

A Console 是面向自有 iPhone 的定位与轨迹回放工具，提供 **macOS 桌面版、Windows 桌面版和 iOS 手机单机版 A Console Mobile**。支持 GPX、KML、KMZ 轨迹预览，以及定位到起点、按配速回放、暂停与继续、时间轴跳转和恢复真实定位。

桌面版通过 USB 连接 iPhone；iOS 版在手机上运行，首次配对和安装需要电脑，完成准备后通过 LocalDevVPN 本机回环连接开发者服务。项目历史名称为 NoReal Console / UnReal Console。

## 选择版本

| 版本 | 运行环境 | 连接方式 | 获取方式与状态 |
| --- | --- | --- | --- |
| macOS | Apple 芯片 Mac，macOS 14+；连接 iOS 17+ iPhone | USB；部分开发分支支持浏览器远控 | [2.0.73 预览发布页](https://github.com/Seisen8783/A-Console/releases/tag/macos-v2.0.73)，含 DMG 与 SHA-256 |
| Windows | Windows 11 x64；连接 iOS 17.4+ iPhone | USB | [0.1.6 测试版发布页](https://github.com/Seisen8783/A-Console/releases/tag/windows-v0.1.6)，安装包内置 Apple 设备组件 |
| iOS · A Console Mobile | iPhone，iOS 17.4+，开启开发者模式 | LocalDevVPN 本机回环 | [ios-mobile 源码分支](https://github.com/Seisen8783/A-Console/tree/ios-mobile)，需自行构建并签名安装；暂未查到公开 IPA 发布包 |

以上发布状态核对于 **2026-12-02**。GitHub 与 Gitee 的分支和附件可能不同；macOS 2.0.73 DMG 超过 100 MB，不能将源码同步视为 Gitee 安装包同步完成。各版本仍有真机验收边界，见下文。

## iOS 手机单机版

A Console Mobile 使用 SwiftUI 与 MapKit，轨迹处理由 TrackCore 完成，设备连接通过 Rust ACBridge。源码位于独立的 `ios-mobile` 分支，根目录 `main` 的桌面构建命令不会生成 iOS App。

### 首次准备

1. 从 [ios-mobile 分支](https://github.com/Seisen8783/A-Console/tree/ios-mobile)获取源码，在 Mac 上构建 iOS App，使用自己的签名方案安装到 iPhone。当前工程默认关闭代码签名，真机安装前需要配置签名。
2. 用 USB 将 iPhone 连接到已信任的 Mac 或 Windows 电脑，解锁手机并确认「信任」。在「设置 → 隐私与安全性 → 开发者模式」开启开发者模式，按提示重启并确认。
3. 在该分支根目录运行配对导出工具（需要 uv；Windows 还需正常工作的 Apple 设备组件）：

   ```bash
   uvx --from pymobiledevice3==11.61.0 --python 3.14 python ios/tools/export_pairing.py
   ```

4. 将生成的 `.mobiledevicepairing` 文件传到自己的 iPhone，在 A Console Mobile「设置」中导入。文件等同于受信任电脑凭证，导入后妥善清理传输副本，不要上传仓库。
5. 安装并开启 LocalDevVPN，回到 App 执行预检。设备重启后的首次连接可能需要联网准备开发者磁盘镜像；网络和系统条件以预检结果为准。

### 导入与回放

1. 选择内置轨迹或「导入文件」，载入 GPX、KML、KMZ，核对地图预览及坐标基准。
2. 设置配速、圈数或目标公里数，点击「连接会话」。
3. 点击「定位到起点」，核对位置后点击「开始回放」。过程中可暂停、继续及跳转。
4. 保持 LocalDevVPN 开启，不要在多任务界面划掉 App。结束后点击「恢复真实定位」，并在手机上确认；若有待恢复记录，重新建立会话后完成恢复。

单机版已有轨迹解析、回放状态机、配对凭证存储和设备桥接实现。**后台、锁屏、纯蜂窝及长时间回放仍需结合真机验收，不能仅凭源码或构建通过认定持续可用。** 设计目标、系统限制和验收项目见 [iOS 单机回放技术方案](https://github.com/Seisen8783/A-Console/blob/ios-mobile/docs/iOS-单机回放技术方案.md)。

### 从源码构建 iOS App

在 Mac 上准备 Xcode、XcodeGen、Rust 工具链，并检出 `ios-mobile`：

```bash
git clone --branch ios-mobile https://github.com/Seisen8783/A-Console.git
cd A-Console
rustup target add aarch64-apple-ios
bash ios/bridge/build-xcframework.sh
cd ios
xcodegen generate
open AConsoleMobile.xcodeproj
```

在 Xcode 中配置开发团队和签名，选择自己的 iPhone 构建安装。工程链接 `ios/bridge/build/ACBridge.xcframework`，因此应先构建 Rust 桥接库。更多实现细节见 [iOS 源码目录](https://github.com/Seisen8783/A-Console/tree/ios-mobile/ios)。

## macOS 桌面版

1. 从上方发布页获取 DMG，打开后按镜像内说明安装。首次打开遇到系统验证提示时，参照 [Apple 官方说明](https://support.apple.com/zh-cn/102445)处理。
2. USB 连接 iPhone，解锁并信任电脑，开启手机开发者模式；刷新设备列表并选择手机。
3. 使用内置轨迹或导入 GPX、KML、KMZ。默认先用 WGS-84，核对预览位置，再按文件实际基准调整。
4. 点击「接管定位权限」定位到起点，设置配速和圈数或公里数，再点击「开始回放」。
5. 使用完毕点击「重置位置」，在手机上确认真实定位已恢复。更新应用前先停止回放、重置定位并关闭远控。

安装包内置 Python 和设备桥接依赖；开发者镜像准备或个性化授权可能需要联网。回放期间保持 USB 连接，断线后重新连接原手机再恢复定位。

部分 macOS 开发分支提供浏览器配对、网页画面及远控、外观设置和加密配置备份。功能随版本变化，具体以对应发布说明为准；[远控分支](https://github.com/Seisen8783/A-Console/tree/feature/macos-friend-remote)包含部署资料。手机浏览器远控依赖 Mac 运行，与 A Console Mobile 是两种使用方式。

## Windows 桌面版

1. 从上方 0.1.6 发布页获取 x64 EXE。安装时保留 **Install bundled Apple Devices (offline)** 选项；已安装且正常工作的 Apple 设备组件会跳过。
2. USB 连接 iPhone，解锁、信任电脑并开启开发者模式。点击「刷新 USB」选择手机。
3. 导入轨迹或使用默认轨迹，设置坐标基准、配速和圈数。点击「定位到起点」，核对后开始回放。
4. 使用完毕点击「恢复真实定位」。若 USB 已断开，重新连接同一台手机后重试并确认。

0.1.6 已完成构建、自动化测试和安装流程验证，**Windows 与 iPhone 的完整真机回放流程仍待验收**。详细步骤见 [Windows 说明](windows/README.md)，对应版本源码见 [windows-v0.1.6](https://github.com/Seisen8783/A-Console/tree/windows-v0.1.6)。

## 实现原理

轨迹文件先经过坐标基准转换与时间线生成，再按回放进度向 iPhone 开发者定位服务发送坐标。桌面版使用 USB 与 `pymobiledevice3`，iOS 版使用 LocalDevVPN 与 Rust ACBridge；两条链路均调用系统开发者定位模拟服务。

桌面使用方式无需在 iPhone 安装 A Console；手机单机方式需要安装 A Console Mobile。其他 App 如何显示模拟位置取决于其自身处理方式。本工具用于自有设备的定位与轨迹开发测试。

## 桌面源码与文档

桌面主分支提供以下 macOS 构建与检查入口：

```bash
./macos/build-app.sh
swift test --package-path macos
"macos/build/A Console.app/Contents/Resources/python/bin/python3" -I -B -m unittest discover -s macos/Tests/Python -v
./macos/build-dmg.sh
```

构建产物位于 `macos/build/`，构建脚本会递增 `VERSION`。开发功能分布在对应分支，下载某个版本时应查看该发布标签的源码与说明。

- [macOS 详细说明](macos/README.md)
- [20 秒测试轨迹](macos/Tests/Fixtures/sample.gpx)
- [桌面 iOS 定位模拟方案](docs/iOS-定位模拟方案.md)
- [macOS 控制台方案](docs/macOS-定位回放控制台方案.md)
- [桌面安装包发布流程](docs/desktop-release.md)
- [GitHub 仓库](https://github.com/Seisen8783/A-Console) · [Gitee 仓库](https://gitee.com/songxiuyu2077/A-Console)

## 许可证

[MIT](LICENSE)。
