# macOS 2.0.72 验证记录

日期：2026-12-02（Asia/Shanghai）。

本版整合公网地址硬件绑定、30 天闲置回收、公网配对页导航修复，以及使用独立恢复密钥的跨 Mac 配置备份。云端设备激活要求与导入备份不可再次导出的规则保持不变。

## 修复

- 构建直接读取源码 `VERSION`，不再自动递增或写回版本。应用界面资源、Info.plist 与 DMG 名称使用同一版本。
- 安装器只关闭本次扫描到、实际将被替换的应用路径。修复临时目录安装测试可能关闭 `/Applications` 中运行实例的问题。
- Windows CI 继续验证共享设备桥接；安装器、Unix Socket 远控和其余 macOS 测试移到独立 macOS CI，使用 Xcode 26。没有删除测试。

## 本地验证

- Swift：108 项通过。
- Python：62 项全量通过，包含 3 项安装器集成测试。
- Worker：16 项通过，包括真实 Workers / SQLite 运行时及跨站导航边界。
- JavaScript 与 shell 语法检查通过。
- 远端首轮发现轨迹测试硬编码本机下载路径，已改为仓库中 SHA-256 完全一致的默认轨迹；两项断言继续执行，不跳过。修正后本地 Swift 108 项重新通过。
- 真实 30 天等待、稳定 60fps、长时间真机远控及 iOS 26 兼容验收仍未完成。

## 交付

DMG 与内嵌安装器、载荷的签名和镜像校验通过；隐私检查通过。已从实际 DMG 将本机 `/Applications/A Console.app` 从 2.0.68 更新为 2.0.72，安装后进程保持运行，Info.plist 与两处界面版本资源均为 2.0.72。更新前未检测到活动定位进程或待恢复标记。

GitHub 附件已上传并核对服务端摘要：[2.0.72 发布页](https://github.com/Seisen8783/A-Console/releases/tag/macos-v2.0.72)。远端 CI 以 [PR #11](https://github.com/Seisen8783/A-Console/pull/11) 的实际运行结果为准；源码未自动合并。

- 文件：`A-Console-2.0.72-macOS.dmg`
- 大小：146,422,576 字节。
- SHA-256：`3c08d3e345b9371647b6c7f1827c543fd2c7140b67f4e9eb9f682fc76e45243c`。

Gitee 发布工具因单文件 100 MB 上限拒绝托管完整 DMG，安装包镜像未完成。任务分支源码和版本标签同步 GitHub 与 Gitee，并分别核对远端提交。README 下载与验证记录位于任务分支，仓库默认首页更新须随用户审阅合并。没有同步 R2。
