# A Console 好友远控服务

2.0.55 起使用 **Mac 确认浏览器配对**，管理员入口和邀请激活均不依赖 Access 邮件验证码。Cloudflare 负责 Worker、HTTPS、DNS 与 Tunnel。源码和安装包不内置实际账号、域名或服务端密钥。

## 使用流程

1. 管理员从 Mac 应用“管理好友”打开网页。Mac 以硬件设备密钥签名，Worker 验证登记的管理员公钥，签发一次性、60 秒有效的管理票据。
2. 浏览器用票据换取八小时管理员会话；票据只能使用一次，并从地址栏移除。会话通过 Secure、HttpOnly、SameSite=Strict Cookie 传递，服务端只保存摘要。
3. 管理员导出 72 小时有效的 `.acfriend` 邀请。邮箱仅作好友备注，不再证明邮箱归属；邀请本身是授权凭证，应只交给对应好友。
4. 好友导入邀请，直接点击激活。服务器验证邀请和 Mac 签名，原子绑定首台 Mac；同一 Mac 可重试恢复，另一台 Mac 不能冒领。已有加密配置和硬件绑定保留。
5. 启动远控并生成公网链接，随身设备扫码、请求配对。核对两端配对码后，在 Mac 明确允许。未经允许的浏览器只能看配对页，不能看手机画面或发送控制命令。
6. 浏览器设备密钥保存在本站 IndexedDB，私钥不可导出。Mac 保存公钥、浏览器名称和授权期限，记住 30 天；会话最多八小时。服务重启后可用已记住的浏览器密钥重新连接，无需再次批准。
7. Mac“已配对浏览器”可以撤销授权，既有会话随后也会被拒绝。关闭浏览器不会停止定位回放。

## 自部署

- 先部署仓库默认配置：`npm ci`、`npm test`、`npx wrangler deploy`。默认 `workers_dev: false`，没有公开路由。
- 运行 `node initialize-worker-secrets.mjs`，在内存生成缺失的邀请 AES/ES256 密钥并直接上传 Worker Secrets；重复运行不会覆盖旧密钥。
- 在 Mac 应用“填写配置”中填写 Worker、服务 HTTPS 地址、Account ID、Zone ID、设备域名后缀和管理员邮箱备注。部署 Token 仅用于本次提交，需要该账号的 Workers Scripts 编辑权限，不在本机或 Worker 中保存。
- 服务运行 Token 仅授权指定账号 **Cloudflare Tunnel: Edit** 和指定 Zone **DNS: Edit**，写入 Worker Secrets；不再需要 Access 管理权限。
- Mac 提交时登记 `ADMIN_PUBLIC_JWK`（仅硬件身份公钥）为管理员凭据。原站需要此公钥验证管理员签名。迁移现有部署也可由 CF 账号管理员在 Secrets 设置 `ADMIN_GRANT_ID`，引用已确认绑定的本人 Mac 授权；未登记管理员身份时，管理接口拒绝访问。
- 实际配置和密钥直接存入 Worker Secrets，不生成 `secrets.json`、`.env` 或 `.dev.vars`，不放进命令行参数、仓库或安装包。
- 使用不含密钥的私有 Wrangler 配置绑定 Custom Domain。确认证书覆盖设备域名后缀的通配符；例如后缀 `web.service.example.com` 生成 `mac-<编号>.web.service.example.com`，Zone ID 仍对应实际 DNS Zone。

服务端运行时字段：`SERVICE_ORIGIN`、`CF_ACCOUNT_ID`、`CF_ZONE_ID`、`REMOTE_ZONE_DOMAIN`、`CF_API_TOKEN`、`ADMIN_EMAILS`、`INVITE_AES_KEY`、`SIGNING_PRIVATE_JWK`，以及 `ADMIN_PUBLIC_JWK` 或迁移用的 `ADMIN_GRANT_ID`。`ADMIN_EMAILS` 作为管理界面的身份备注使用，不是无需密钥即可获得管理员权限的白名单。

## 从 Access 版本迁移

先升级 Mac、部署新版 Worker，并通过未配对拒绝访问、Mac 批准和撤销测试，再取消本服务及设备子域名原有 Access 验证。不能在旧版原站仍运行时直接取消 Access。

旧的 Access AUD/Team 字段不再是新配置的必填项。新程序保留旧 Access 响应的拒绝或兼容验证能力，生产环境不启用 `ALLOW_LEGACY_ACCESS`。浏览器授权由原站配对会话决定，不能以单独邮箱请求头或旧 Access Cookie 获得权限。

Cloudflare 的服务端授权仍有最长五分钟租约，Mac 每 60 秒续期。云端授权撤销后停止续期；原站租约到期拒绝访问，Mac 本地回放继续。邮箱、会话或配对 Cookie 均不包含 CF 管理 Token；客户端只领取本机 Tunnel 的运行令牌。

## 验证与限制

测试覆盖真实 Workers/SQLite Durable Object 运行时、管理员签名/票据重放、邀请篡改、跨 Mac 冒领、同 Mac 激活恢复、浏览器批准/拒绝/撤销、跨手机隔离、会话与云端租约过期，以及错误来源和限流。模拟 API 与本地运行时测试不代替真实公网和蜂窝网络验收。

2.0.59 起硬件封装的密钥记录与授权编号保存到用户私有目录，不再日常读取登录钥匙串。旧项目只尝试禁止交互的静默读取，被系统拒绝时保留原文件并提示；重新绑定后禁用旧钥匙串回退。硬件密钥仍受 Secure Enclave 约束，CF API 凭据仍只在 Worker Secrets。管理员、CF 所有者仍可通过其管理权限变更授权；本方案不声称防止已授权用户主动转发控制。

## 一次申请、机器绑定与闲置回收

- macOS 的“申请公网地址”在首次成功取得公网地址后变为灰色“公网地址已绑定”。绑定按服务域名保存于本机硬件加密私有记录，删除、重新导入配置和重启应用不会解除绑定；“连接固定公网地址”只连接已有地址。
- Worker 按 Mac 的 Secure Enclave 设备公钥指纹串行登记首个授权。同一硬件身份并发激活、导入不同邀请均复用首个授权；其他 Mac 不能领取已绑定邀请。现有旧版授权在首次签名续租时登记。
- 子域名首次创建时开始 30 天计时。公网控制页访问会更新最后访问时间；控制页可见期间每小时上报一次使用情况。续租、管理查询和每日巡检不延长时间。视频、画面轮询和控制请求直接经过 Tunnel，不逐帧经过 Worker。
- 每个授权的 Durable Object Alarm 到期后删除该授权的 DNS 记录、断开 Tunnel 连接并删除 Tunnel。清理失败保留“清理中”状态，每小时重试；404 视为资源已删除。清理后保留设备绑定，旧邀请和后台续租不会重建资源。
- 每日 Cron 为升级前的旧 Tunnel 补建 Alarm。由于历史版本没有记录公网访问时间，旧记录从首次巡检起享有完整 30 天过渡期；重复巡检不重置计时。

部署须同步 Worker 代码、Cron 和访问路由：在现有私有 Wrangler 配置保留服务 Custom Domain，并添加以下 **Zone Routes**（替换为实际后缀与 Zone ID），同时合入仓库 `triggers` 配置。不能将设备地址设为 Worker Custom Domain，否则会覆盖 Tunnel 原站。

```json
{
  "routes": [
    { "pattern": "service.example.com", "custom_domain": true },
    { "pattern": "https://*.devices.example.com/", "zone_id": "<ZONE_ID>" },
    { "pattern": "https://*.devices.example.com/api/public-visit*", "zone_id": "<ZONE_ID>" }
  ],
  "triggers": { "crons": ["17 3 * * *"] }
}
```

新版 macOS“填写配置”会用本次部署 Token 创建这两个访问路由；部署 Token 需要 Workers Scripts 编辑权限和对应 Zone 的 Workers Routes 编辑权限，运行 Token 仍只需 Tunnel / DNS 编辑权限。已有相同路由会复用，指向其他 Worker 的同名路由会报错，不覆盖。已有 WAF 规则须允许控制页及 `/api/public-visit`。只部署源码而没有配置访问路由，会使访问时间无法更新；上线前必须验证实际公网访问能成功上报。

自动化测试使用推进时钟和模拟 Cloudflare API 验证 30 天边界、并发绑定、续租不延期、资源删除、失败重试与旧记录迁移；不代表生产环境已经历 30 天验收。
