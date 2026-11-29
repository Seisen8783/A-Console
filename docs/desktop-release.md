# 发布桌面安装包

Windows 和 macOS 的每个安装包版本都通过同一个命令发布到 GitHub Releases 和 Gitee 的 `installers/`。在发布机准备 Python 3、已登录的 GitHub CLI（`gh auth login`）、可以推送 Gitee 仓库的 SSH 配置及 Git 提交身份。

1. Windows 使用 **Windows console** 工作流构建的 EXE。macOS 使用 `./macos/build-dmg.sh` 生成的 DMG。完成对应平台的发布验证。
2. 在 GitHub 为实际构建的源码提交创建并推送版本标签。Windows 使用 `windows-v<版本>`，macOS 使用 `macos-v<版本>`。
3. 从仓库根目录运行对应的命令，替换版本号和安装包路径。

   ```bash
   python3 tools/publish_installer.py windows-v0.1.1 /path/to/A-Console-0.1.1-Windows-x64.exe
   python3 tools/publish_installer.py macos-v2.0.43 /path/to/A-Console-2.0.43-macOS.dmg
   ```

   版本已有 GitHub Release 时，可以省略本地安装包路径。脚本会下载对应的 Release 附件并复用现有发布说明。新建的 GitHub Release 默认为预发布。
4. 用脚本输出的 GitHub Release 附件直链更新两个仓库首页对应的 Windows EXE 或 macOS DMG 下载入口。Gitee 首页同时提供 Gitee 安装包直链，并标明需要登录。更新版本号和安装指南里的文件名。

遇到网络或并发推送失败，可以用同一个版本和安装包重跑。若同名附件的校验值不同，使用新的版本号发布改过的安装包。

源码推送也必须覆盖 `origin` 和 `gitee`，并核对远程分支与标签；Gitee main 具有独有安装包提交，不得直接覆盖。项目根目录的 `AGENTS.md` 约束每次交付的双端核验。

GitHub 的 `Publish verified Windows installer` 工作流只完成 GitHub 附件上传，不能代替 Gitee 同步。Windows 0.1.6 的完整 EXE 为 574,716,465 字节，超过 Gitee 单文件/附件大小限制，因此 Gitee 提供 GitHub 下载入口、SHA-256 和明确的未托管状态；不可把这个入口写成 Gitee 直下载。若双端脚本遇到大文件，会在提交和上传前明确失败。
