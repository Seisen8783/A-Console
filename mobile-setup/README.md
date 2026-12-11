# A Console 手机安装助手


## Xcode 账户与签名团队

初次使用时，在「签名与版本」点击「打开 Xcode 登录」，在 Xcode 的 Apple 账户设置里完成登录。连接 iPhone 后点击安装，助手会按设备与本机有效的开发证书、签名描述文件自动匹配团队。也可以点击「重新检查签名」查看匹配结果。

如果手机已经安装 A Console，助手会优先沿用其签名团队和 Bundle ID。需更新描述文件时由 Xcode 自动处理。如果本机缺少能匹配已有安装的签名，助手提示在 Xcode 登录对应的 Apple 账户。
1.0.4 更新安装助手图标：在原 A Console 图标右下角增加纯黑扳手，开口朝左上方。图标由 `make_icon.swift` 按原图标绘制代码生成；`build-app.sh` 会生成完整尺寸的 macOS 图标。

Mac 上的独立窗口，将 iPhone 开发者模式引导、手机端更新、开发签名和安装放在一起。装好后双击应用即可操作，无需 Codex 或终端。

## 使用

1. 用 USB 数据线连接 iPhone，解锁并信任 Mac。
2. 打开「A Console 手机安装助手」，选择手机，点击「准备并安装最新版」。
3. 如果开发者模式关闭，工具会显示其设置开关。请在 iPhone「设置 → 隐私与安全性 → 开发者模式」开启，按提示重启并确认。工具最多等待 10 分钟，且只等待所选设备。
4. 工具从 GitHub 获取 `codex/ios-startup-and-background` 分支最新源码；失败时尝试 Gitee 的同名分支。界面显示实际提交号。双端都失败则停止，不会把旧缓存称为最新版。
5. 自动编译、用本机 Apple 开发签名安装，并查询手机应用列表确认安装。若出现开发者信任提示，在「设置 → 通用 → VPN 与设备管理」完成。

开发者模式的重启与手机确认需要手动完成。在手机端设置中导入 VPN 配置。

## 导出配对文件

通过 USB 连接并解锁 iPhone，信任这台 Mac。选中要配对的 iPhone，点击「导出配对文件」，选择保存位置。iOS 26.4 及以上生成 Remote Pairing 文件，早期版本导出 USB 配对记录。如果手机显示配对提示，请在手机上确认。生成的 `.mobiledevicepairing` 文件可在对应 iPhone 的 A Console 设置中导入，请妥善保管。

## 导入配对文件

在助手中选中已安装 A Console 的 iPhone，点击「导入配对文件」，选择为这台手机生成的 `.mobiledevicepairing` 或 `.plist`。助手通过 USB 传输文件并回读校验。传输完成后，结束当前回放并重新打开手机上的 A Console，App 会自动将凭证存入钥匙串。

## 个人配置

仓库和公开安装包不携带任何用户的配对文件、VPN 个人配置或手机 App 数据。安装操作只传入已签名的 App 路径，不传入配置文件。配对文件可通过安装助手或手机端设置导入。覆盖安装可能保留手机内原有数据和钥匙串，安装后仍能看到旧配置不代表安装包内置了该配置。开发签名所需的本机证书和描述文件也不会随 Mac 安装助手打包。

## 本机条件

- macOS 14+；安装并打开过 `/Applications/Xcode.app`，接受 Xcode 协议，在 Settings → Accounts 登录 Apple ID。
- 本机具备 Apple Development 签名证书。如果没有现成的描述文件，助手会在能确认团队时交给 Xcode 生成。
- 手机端签名过期后，用此工具重新安装。有效期按实际签名描述文件显示，不保证永久有效。
- 自带 Python / pymobiledevice3、XcodeGen 和当前版本桥接库。未来桥接源码变化时，需要本机 Rust 工具链和 iOS 编译目标，工具会重新编译。
- 后台需要访问 GitHub 或 Gitee 取得源码。更新分支在随应用打包的 `config.json` 中明确指定；这是当前手机端开发版，不代表已发布稳定版。

缓存、构建产物、签名有效期和详细日志位于 `~/Library/Application Support/A Console Mobile Setup/`，仅本机用户可访问。源码与应用包不包含 Apple ID 密码、证书私钥、设备配对凭证或个人签名描述文件。签名由 Xcode/钥匙串处理。

## 构建

```sh
PYTHON_RUNTIME='/path/to/standalone-python-with-pymobiledevice3' \
BRIDGE_PATH='/path/to/matching/ACBridge.xcframework' \
./mobile-setup/build-app.sh
```

`BRIDGE_PATH` 对应的 iOS 桥接库默认来自当前检出版本的 `ios/bridge`。如果你使用另一检出版本构建的桥接库，请通过 `BRIDGE_METADATA_REPO` 指定其源码目录。构建 Mac 安装助手时，Cargo 会编译并打包 Remote Pairing 工具。输出 `mobile-setup/dist/A Console 手机安装助手.app`，本地临时签名。发行给其他 Mac 时应另做 Developer ID 签名与公证。

验证：`python3 -m unittest discover -s mobile-setup -p 'test_*.py'`。手机断开时可用打包后的 `python/bin/python3 backend.py prepare` 验证更新、编译和签名；USB 安装与手机重启需实际设备验收。

## 2026-12-03 验证记录

- 7 项自动化测试通过；Mac 应用启动、窗口显示、内置运行时、DMG 校验通过。
- 实际通过内置后端获取 `fea05534`、用本机 Xcode 编译并验证开发签名。
- iPhone 12 / iOS 27.3：USB 检测、读取已开启的开发者模式、安装和安装后应用列表核对通过，手机端为 0.1.1（构建 2）。
- 尚未在开发者模式关闭的设备上验证显示开关、手动重启及自动继续；这次安装验证也不代表手机端定位回放验收。
- DMG 为 173 MB，超过 Gitee 单文件 100 MB 限制；Gitee 同步源码分支，安装包未镜像到 Gitee。R2 未同步。
- 1.0.2：明确指定 macOS 14 编译目标，并用两份本机私密配对记录对公开助手包做内容比对；13,030 个文件检查通过，未发现私密配对密钥或个人签名文件。私密配置另存本机、不进入仓库或安装包。

扳手位于右下角、开口朝左上，外接矩形覆盖图标约四分之一区域。图标支持系统透明与石墨色外观，由 macOS 按当前主题渲染。

[下载公开版 1.0.4](https://github.com/Seisen8783/A-Console/releases/tag/mobile-setup-v1.0.4)。本版 DMG 为 176 MB，超过 Gitee 单文件 100 MB 限制，Gitee 仅同步源码与标签。
