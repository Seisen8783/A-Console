# A Console Windows

目标平台为原生 Windows 11 x64 和支持 USB 开发者服务的 iOS 17.4 或以上版本。无需 Xcode。

新版 EXE（0.1.6）内置「Apple 设备（Apple Devices）」微软商店正式包和依赖。安装向导默认勾选 **Install bundled Apple Devices (offline)**，直接从本地文件安装，不需要联网、WinGet 或额外下载。已有正常安装的 Apple 设备时跳过。失败可在向导中重试。跳过后可重跑安装包，或为当前用户执行安装目录中的 `powershell -NoProfile -ExecutionPolicy Bypass -File install-apple-devices.ps1`。静默安装 A Console 不自动安装 Apple 设备，请在静默安装后为目标用户运行此脚本。卸载 A Console 会删除内置安装文件，已安装的 Apple 设备由 Windows 独立管理。安装包带有便携版 uv，系统 PATH 中没有 uv 时会把它放入 A Console 的 `tools\uv` 目录。

通过数据线连接 iPhone，解锁、信任电脑，并在「设置 → 隐私与安全性」启用开发者模式。若没有开关，可以先用上游的 [reveal-developer-mode](https://doronz88.github.io/pymobiledevice3/latest/cli/amfi/) 显示开关。首次准备设备开发者镜像可能需要联网。

定位模拟会优先使用设备上已启用的开发者服务。已有相容的 iOS 开发者镜像时，可以将 `A_CONSOLE_DDI_RESTORE_DIR` 指向包含 `BuildManifest.plist` 和对应载荷的 `Restore` 目录。应用包不含 Apple 镜像文件，设备如需重新个性化授权仍可能需要联网。

## 从源码运行

从仓库根目录在 PowerShell 执行以下命令。

```powershell
py -3.14 -m venv .venv-windows
.\.venv-windows\Scripts\python.exe -m pip install -r windows/requirements.txt
.\.venv-windows\Scripts\python.exe windows/console.py
```

启动后会自动预览内置默认轨迹，也可导入 GPX、KML 或 KMZ。导入后点击「默认轨迹」可切回内置路线。GPX 需要完整时间戳才能回放。KML/KMZ 没有时间戳时按输入配速生成时间。回放结束返回轨迹起点。使用完毕后点「恢复真实定位」，再在手机上确认。

圈数支持 1 至 99，与「使用单圈中线」独立。关闭中线时，每圈表示完整原始轨迹回放一次（原文件可能包含多圈）；开启时，每圈表示拟合后的单圈。目标距离大于 0 时按公里数回放，圈数输入停用。

## 构建和验收

GitHub Actions 的 **Windows console** 工作流运行轨迹和桥接测试、构建安装包并生成 SHA-256。也可在 Windows 开发机进入 `windows` 目录，使用仓库同一虚拟环境依次执行 `python -m PyInstaller --noconfirm bridge.spec`、`python -m PyInstaller --noconfirm --windowed --paths .. --icon a-console.ico --add-data "a-console.ico:." --name "A Console" console.py` 、`powershell -NoProfile -File stage-uv.ps1` 、`powershell -NoProfile -File stage-apple-devices.ps1` 和 `ISCC.exe Installer.iss`。

发布前先在普通权限下，用干净 Windows 和真实 iPhone 验证打包后的桥接可枚举设备、定位到与真实位置明显不同的测试点、回放样例并恢复真实位置。随后使用最终安装包验证首次配对、开发者镜像准备、三种格式、暂停与跳转、自然结束、两台设备时的目标绑定、拔线后继续或清除、正常退出和强退后的恢复。安装机须没有 Python 和 uv。记录手机型号、iOS 与 Windows 版本，按[双平台发布流程](../docs/desktop-release.md)上传安装包和 SHA-256。当前尚未完成 Windows 真机验收。

### 内置 Apple 设备的构建流程

`stage-apple-devices.ps1` 使用微软官方的 `winget download --source msstore --skip-license`，下载产品 `9NP83LWLPZ9K` 的 x64 正式包和依赖，读取包标识并记录 SHA-256。仅构建机需要联网。Inno Setup 编译时必须存在完整的 `dist/apple-devices`，缺少载荷会使构建失败。安装脚本校验文件后用 `Add-AppxPackage -DependencyPath` 为当前用户安装，Windows 检查原始微软商店签名，不更改证书信任或旁加载策略。

参考：[WinGet download](https://learn.microsoft.com/en-us/windows/package-manager/winget/download)、[Add-AppxPackage](https://learn.microsoft.com/en-us/powershell/module/appx/add-appxpackage)。首次准备 iPhone 开发者镜像仍可能需要联网。
