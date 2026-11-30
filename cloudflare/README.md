# A Console 好友远控服务

配套 macOS 客户端的自托管授权服务。源码和安装包没有内置任何实际服务配置。

## 已实现

- 管理员 `/admin` 导出 `.acfriend` 加密邀请，72 小时有效。
- Cloudflare Access JWT 校验；不信任单独的邮箱请求头。
- 指定邮箱 + PKCE + P-256 Mac 签名领取邀请，SQLite Durable Object 原子绑定。
- Mac 签名挑战与不可重放的短期租约；每台 Mac 创建独立 Access 应用、Tunnel 和 DNS。
- 先设置 Access 保护再配置 DNS；拒绝覆盖其他应用或冲突 DNS。
- 撤销后将 Tunnel ingress 改为 404 并断开已有连接，拒绝授权续期。
- 管理密钥只留在 Worker Secrets；客户端仅领取本机 Tunnel 运行令牌。

## 自部署

需要 Cloudflare 账号、托管域名、已配置的 Access 身份提供方，以及专用 API Token。
Token 仅授权指定账号的 **Cloudflare Tunnel: Edit、Access Apps and Policies: Edit**，以及指定 Zone 的 **DNS: Edit**；不要使用 Global API Key。

1. `npm ci`，随后 `npm test`。
2. 在 Cloudflare Access 配置服务域名的登录保护，记录 Team domain 和应用 AUD。管理员和好友需要可验证邮箱的登录方法，推荐启用 One-time PIN。
3. 仅对 `/v1/exchange`、`/v1/challenge`、`/v1/refresh` 三个精确机器接口设置 Access Bypass；它们自行校验一次性授权或 Mac 密钥证明。不能对整个服务设置 Bypass。
4. 先部署未开放路由的 Worker，然后运行 `node initialize-worker-secrets.mjs`。工具在内存中生成缺失的 `INVITE_AES_KEY` 和 `SIGNING_PRIVATE_JWK`，通过标准输入直接写入 Worker Secrets，不生成本地密钥文件；已有密钥会保留。
5. 在 Cloudflare 控制台该 Worker 的 Settings → Variables and Secrets 中，把以下字段设为 **Secret**：

   | 字段 | 内容 |
   | --- | --- |
   | `SERVICE_ORIGIN` | 服务 HTTPS origin，无末尾斜线 |
   | `ACCESS_TEAM_DOMAIN` | Access 的 `*.cloudflareaccess.com` 域名 |
   | `ACCESS_AUD` | 服务 Access 应用 AUD |
   | `ADMIN_EMAILS` | 管理员邮箱，逗号分隔 |
   | `CF_API_TOKEN` | 上述最小权限专用令牌 |
   | `CF_ACCOUNT_ID`、`CF_ZONE_ID` | 自己的账号、Zone 编号 |
   | `REMOTE_ZONE_DOMAIN` | 好友设备使用的域名后缀，需属于该 Zone |

   也可以通过 Cloudflare API 直接写入 Worker Secrets。不要生成 `secrets.json`、`.env` 或 `.dev.vars` 来保存实际密钥，不要把密钥放进命令行参数、仓库或安装包。轮换邀请密钥会使旧的未领取邀请失效。

6. 使用不包含密钥的本地私有 Wrangler 配置将 Worker 绑定到服务 Custom Domain；当前仓库默认 `workers_dev: false`。先完成 Access 保护，再开放公开路由，不要把自己的 account、域名和路由配置提交到公共仓库。
7. 部署后先验证未登录请求被拒绝，再邀请好友。
8. 管理员打开 `/admin`，填写好友邮箱并导出文件。好友导入 Mac 客户端，点击“激活好友授权”，在浏览器完成登录，返回应用完成 Mac 绑定。
9. 启动本机远控，再启用公网远控。客户端每 60 秒刷新最多 5 分钟的租约；授权不可用时公网入口到期关闭，本地回放继续。

域名和授权必须属于部署者自己的 Cloudflare 账号。开放源码不授予任何人使用原作者账号资源的权限。

## 验证范围

`npm test` 包含密码学、并发领取、跨 Mac 冒领、错误邮箱、重放、撤销、管理权限、资源创建次序，以及 Workers 本地运行时测试。外部 Cloudflare API 的端到端测试使用模拟响应；真实 DNS、Access、Tunnel 和蜂窝网络仍须部署后验收。

Client 和服务端都不提供查看配置原文的入口。邀请文件只保留必要引导地址，其余邀请内容加密签名；这不意味着能隐藏实际网络目的地，或阻止已授权好友主动做代理。

## 域名层级与邮箱登录排查

`REMOTE_ZONE_DOMAIN` 是远控链接的后缀，不必是 Zone 根域；例如填 `web.service.example.com`，生成 `mac-<授权编号>.web.service.example.com`。Zone ID 仍填写拥有它的实际 DNS Zone。上线前确认边缘证书覆盖 `*.web.service.example.com`；普通根域 Universal SSL 不覆盖此层级。修改后缀时，已有授权对应的 Access 应用域名也需迁移，不能仅修改 Secrets 而保留旧应用域名。

管理/激活入口的 Allow 策略应明确选择已配置的 One-time PIN 登录提供方（Login Methods），而不是把 Everyone 当成邮箱验证码匹配规则。单台 Mac 的控制入口仍限制为受邀邮箱。Cloudflare 在邮箱不匹配策略时也可能显示验证码已发送；页面提示不能证明邮件投递。排查时同时检查 Allow 策略、OTP 登录方式及邮件垃圾箱；频繁重发会使旧验证码失效。
