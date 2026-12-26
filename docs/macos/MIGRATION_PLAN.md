# VoCat → 原生 macOS App 迁移计划

> [!NOTE]
> **历史文档，不再维护。** 这是 2026 年 11 月迁移开始前的计划，记录当时的决策和理由。
> 之后的实现与它有出入：项目已改名为 Voneko（标识 `com.thekanojyo.voneko.*`、命令 `voneko`），
> 用 SwiftPM 而不是 XcodeGen，Sparkle 在 0.2.0 之后才加入，upstream 文件的处理方式也改了。
> 现状以 [README](../../README.md) 和 [upstream-baseline.md](../upstream-baseline.md) 为准。

## Context

目标：把 VoCat（Go 后端 + React Web 前端，原本部署在 Linux/systemd）做成 **只支持 macOS** 的原生 App，放在一个新的私有 GitHub 仓库里。具体要求：

- 前端改用 SwiftUI；
- 去掉身份认证；
- 最低支持 macOS 15，并在 macOS 26 及以上（本机是 27）适配 Liquid Glass。

本机已经用 EC25 真机做过技术验证：AT、QMI、拨号、raw-IP 数据通道都可以通过 libusb 在用户态跑通；utun 桥接（含完整 TCP 会话）和 PF_KEY 传输模式 SA 也验证通过。

需要先澄清一点：VoCat **实际并不用 JWT**。它用的是服务端 Session、CSRF、SSO（OIDC）和 API Token；`go-jose` 只用来校验 SSO 返回的 ID Token。本计划会把这一整套全部去掉，改由操作系统层面的访问边界保护：后端只开放一个权限为 0600 的 Unix 套接字。

**已确认的决策**

| 项 | 决定 |
|---|---|
| 仓库 | 新建私有仓库 `qianmokano/VoCat-macOS`，保留原仓库的 git 历史（保留署名），只支持 macOS |
| 通信 | 只用 Unix 域套接字，不开放任何 TCP 端口；继续使用现有的 HTTP/JSON API 和 SSE |
| 保留的功能 | Telegram Bot、推送通知渠道、MCP、插件/扩展系统 |
| 最低系统 | macOS 15；macOS 26 及以上启用 Liquid Glass，15 上回退到系统材质（Material） |
| 许可证 | 保留 `LICENSE`、`NOTICE`、`LICENSES/`，并在 README 增加"修改说明"一节（许可证 §11 要求）。**不改动任何反滥用机制**：`internal/device/region.go` 中的 `BlockedMCCs`、开发者设置里的设备数量上限（`internal/server/developer_settings.go`）、短信频率限制（`internal/store/sms_rate.go`） |

## 目标架构

```
VoCat.app
├─ Contents/MacOS/VoCat              SwiftUI 前端（主窗口 + 菜单栏 MenuBarExtra）
├─ Contents/Helpers/vocat            Go 命令行：serve / mcp / doctor / carrier
├─ Contents/Library/LaunchAgents/com.vocat.agent.plist      → vocat serve（以当前用户身份运行）
├─ Contents/Library/LaunchDaemons/com.vocat.netd.plist      → vocat-netd（以 root 运行）
├─ Contents/Helpers/vocat-netd       特权网络 helper（Go，只提供最小 API）
└─ Contents/Frameworks/libusb-1.0.dylib   动态链接（libusb 是 LGPL-2.1，不能静态链接进来）
```

- **vocatd**（`vocat serve`，由 LaunchAgent 启动，以当前用户身份运行）
  - 独占所有模组的 USB 句柄（libusb 不需要 root，真机已验证）。
  - 数据库放在 `~/Library/Application Support/VoCat/`。
  - 只监听 `…/VoCat/run/vocatd.sock`：目录权限 0700，套接字 0600。
  - 关掉 App 窗口后继续在后台运行，短信转发和 Telegram 不受影响。
- **vocat-netd**（由 LaunchDaemon 启动，以 root 运行，通过 SMAppService 注册，用户需在系统设置中批准一次）
  - 监听 `/var/run/vocat-netd.sock`。
  - 用 `LOCAL_PEERTOKEN` 加代码签名，校验调用方必须是同一 Team ID 签名的 vocatd。
  - 只提供以下操作：
    - `OpenUTUN`：通过 SCM_RIGHTS 把 utun 文件描述符传给 vocatd；
    - `SetAddr`；
    - `Add/DelRoute`；
    - `SetDNS`：使用 SCDynamicStore；
    - `PFKeyInstall/Delete`；
    - `PfAnchor`（如果需要）。
  - 调用方断开连接时自动清理它建立的全部路由和 SA，失败时保持封闭状态（不留下半配置）。

## 阶段 0：新仓库初始化

1. 在本地克隆一份；执行 `gh repo create qianmokano/VoCat-macOS --private`，把完整历史推送上去，去掉 `origin` 指向的上游，改为保留一个 `upstream` remote 以便同步。
2. 删除只用于 Linux 分发的文件：
   - `Dockerfile`、`docker-compose*.yml`、`.dockerignore`、`deploy/`、`scripts/install.sh` 等；
   - `.github/` 下的 Linux 发布流程；
   - `cmd/vocat/doctor_dji_linux.go`；
   - 所有 `*_linux.go` 文件，以及对应的测试。
3. 新增 `.github/workflows/macos.yml`，在 macOS runner 上运行 `go test ./...` 和 `xcodebuild test`。
4. 改写 README：说明这是 macOS 版，加上"修改说明"一节，保留原有署名。

## 阶段 1：去掉认证，改为只监听 Unix 套接字（Go）

**直接删除：**
- `internal/auth/`、`internal/sso/`（同时去掉 `go-jose` 和 `go-oidc` 依赖）、`internal/httpsmode/`；
- `internal/server/` 下的：
  - `sso_auth.go`、`sso_settings.go`、`cookie_policy.go`
  - `login_rate_limit.go`、`token_api.go`、`bearer_auth.go`
  - `access_control.go`、`https_settings.go`
  - 以及它们的测试；
- `internal/store/` 下的 `sso.go`、`sso_types.go`、`apitokens.go`；
- `cmd/vocat/` 下的 `bootstrap_admin.go`、`token.go`；
- `menu.go` 里与密码相关的部分；
- `web/` 整个目录，以及 `web/embed.go` 的引用和 `handleSPA`。

**需要修改：**
- `internal/server/server.go`
  - 路由表去掉 `/api/auth/*` 和 SPA；
  - `handleAPI`（:444）去掉 Bearer 和 Session 校验，以及 CSRF 校验；
  - 中间件链（:204）改为 `recoverPanics → securityHeaders → logUserOperation`。
- `internal/server/audit.go`：操作者固定记为 `local`。MCP 调用记为 `mcp`，Telegram 保留原来的 `telegram:<id>`。原先硬编码为 `"admin"` 的调用点统一改成 `local`。
- `internal/server/general_api.go`：去掉 `settings/password`。`extensions_api.go:143` 的认证判断也一并去掉。
- `internal/config/config.go`：
  - 删除 `VOCAT_ADDR`、`VOCAT_SESSION_TTL`、`VOCAT_SECURE_COOKIES`；
  - 新增 `VOCAT_SOCKET`，以及默认数据目录 `~/Library/Application Support/VoCat`。
- `cmd/vocat/main.go`
  - 去掉"没有管理员就拒绝启动"的检查（:494）、auth service，以及 TCP/TLS 多路复用（:704）；
  - 改为 `net.Listen("unix")`：启动时删除残留的套接字文件，然后 chmod 0600。
  - `instance_lock_other.go` 补上 `flock`。
- `internal/store/migrations.go`：**追加**一条新迁移，删除 `admins`、`sessions`、`api_tokens`、`sso_*` 表和相关触发器；已有的迁移一律不改。
- 保留 `call_media_api.go` 里的 WebSocket，并保留它的同源校验。

## 阶段 2：通过 Unix 套接字完整保留 MCP

- vocatd 继续在套接字上提供 `/mcp`（`internal/mcp/server.go:91` 的 streamable handler）。
- 原来按 Token 的 `ReadOnly` 属性选择工具集，现在改成两个端点：`/mcp` 提供全部工具，`/mcp/readonly` 只提供只读工具。
- 新增 `vocat mcp [--read-only]` 子命令：
  - 一端用 go-sdk 的 `mcp.StdioTransport`；
  - 另一端用 `mcp.StreamableClientTransport`，它的 `http.Client` 通过 `DialContext` 连接 Unix 套接字；
  - 两端之间原样双向转发 JSON-RPC 消息。
- 设置页提供可直接复制的配置命令，例如：`claude mcp add vocat -- /Applications/VoCat.app/Contents/Helpers/vocat mcp`。
- MCP 的开关沿用现有的 `VOCAT_MCP_ENABLED`。

## 阶段 3：macOS 硬件层（Go，darwin 平台专用）

**新建包 `internal/usbdev`**
- 基于 `github.com/google/gousb`（cgo 调用 libusb）。
- 每个模组只打开一个句柄，统一负责接口的 claim 和 release、热插拔通知（libusb hotplug），以及睡眠唤醒后重新枚举。
- 在 QMI 接口上置 DTR（SET_CONTROL_LINE_STATE，wValue=1），与 Linux `qmi_wwan` 的兼容处理一致。

**AT**
- 新增 `internal/modem/usb_at_darwin.go`，实现 `modem.Transport`（`session.go:16`）：
  - 读：一个后台 goroutine 持续从 bulk IN 端点读数据，放进环形缓冲区；
  - 写：bulk OUT；
  - 同时支持 `SetReadTimeout`、`Drain`、`ResetInputBuffer`。
- 修改 `serial.go` 的 `Open`，使它能识别 `usb:<locationID>:if<N>` 这样的路径。

**设备发现**
- 新增 `default_discovery_darwin.go`，用 IOKit 加 libusb 填充 `Candidate`（`types.go:46`）：
  - `USBPath` = location ID；
  - `Ports` 里放 if2 和 if3（AT 口）；
  - `QMIControl` = `usb:…:if4`。
- 复用现有的 `ATProbingDiscoverer`。

**QMI**
- 把 `quectel-qmi-go` v0.6.0 vendor 到 `third_party/quectel-qmi-go`（保留它的 MIT 许可证），在 `go.mod` 里用 `replace` 指向这份副本。
- 新增导出函数 `NewClientWithTransport(opts, transport)`；`pkg/manager` 同样需要支持注入 transport。
- 新增 `internal/qmiport/cdc_darwin.go`：
  - `Write` 发送 SEND_ENCAPSULATED；
  - `Read` 等中断端点（0x89）发来 RESPONSE_AVAILABLE 通知后，循环执行 GET_ENCAPSULATED；
  - 支持 `SetReadDeadline`。
- 库的 `readLoop` 本身就会按 0x01 字节和长度字段重新切分 QMUX 帧，所以消息式的接口可以直接接上。
- 在 `qmiport` 的 lease 机制里持有这个 transport，并接到 `internal/qmiproxy/client_other.go` 上。

**数据通道**
- 新增 `internal/device/data_darwin.go`：
  1. WDS 拨号和断开；
  2. 向 netd 申请 utun；
  3. 在 bulk 0x88/0x05 和 utun 之间转发 raw-IP 包（utun 的每个包带 4 字节地址族头，转发时加上或去掉）；
  4. 通过 netd 配置地址、路由和 DNS。
- 新增 `registration_darwin.go`：改用库自带的 NAS 接口，替代 Linux 上调用 `qmicli` 的做法。

**其他平台适配**
- `exportproxy/bind_darwin.go`：用 `IP_BOUND_IF`/`IPV6_BOUND_IF` 绑定网卡。
- `pcsc/backend_darwin.go`：用 cgo 调用 PCSC.framework。
- `server/host_stats_darwin.go`：用 sysctl 和 `host_statistics` 获取主机状态。
- `server/netif_darwin.go` 和 `cmd/vocat/traffic_darwin.go`：用 `getifaddrs` 获取网卡流量。
- 删除 `internal/update` 的自更新和 `RestartService`，改由 App 用 Sparkle 更新。

## 阶段 4：VoWiFi 适配 macOS

- `vowifi/ike/userspace_darwin.go`：从 `userspace_linux.go` 移植，复用平台无关的 `esp.go`。TUN 改为 netd 提供的 utun；`ip` 和 `nft` 命令改为调用 netd 的路由接口。OpenWrt 防火墙相关逻辑直接删除。
- `vowifi/ike/installer_darwin.go`：始终使用用户态实现。
- `vowifi/ims/security_darwin.go`：把 `buildXFRMInstallPlan`（`ims/security.go:488`）改写成等价的 PF_KEY SA 和 SPD 计划，由 netd 下发（真机已验证 AES-CBC + HMAC-SHA1 传输模式可用）。如果 PF_KEY 不支持某种算法，退回到用户态传输模式 ESP（在 utun 转发路径上处理）。
- `vowifi/ims/tcp_darwin.go`：设置 `TCP_MAXSEG`。

## 阶段 5：特权 helper `cmd/vocat-netd`

- 提供阶段架构里列出的最小 API，请求和响应都用 JSON；utun 文件描述符通过 SCM_RIGHTS 传递。
- 调用方校验：`LOCAL_PEERTOKEN` 得到 audit token，再用 `SecCodeCopyGuestWithAttributes` 校验代码签名要求（同一 Team ID，且 identifier 为 `com.vocat.agent`）。
- 记录每个连接建立的资源，连接断开时全部回收。
- 对"计划生成"逻辑写单元测试（路由、SA 参数），实际执行部分单独做集成测试。

## 阶段 6：SwiftUI App（目录 `macos/`）

**工程**
- 用 XcodeGen 的 `project.yml` 生成 Xcode 工程，便于审阅改动。
- 两个 target：App target `VoCat`，以及 Swift Package `VoCatKit`（客户端、数据模型、SSE）。
- 构建阶段调用 `go build`（开启 cgo，分别编译 arm64 和 x86_64，再用 lipo 合并），把 `vocat`、`vocat-netd` 和 `libusb` 嵌入 App 包。

**客户端**
- 用 Network.framework 的 `NWEndpoint.unix(path:)` 实现一个精简的 HTTP/1.1 客户端，支持 JSON、chunked 编码和 SSE。
- 统一 `{"data":…}` 和 `{"error":{code,message}}` 两种响应格式的解码。
- 模型按 `web/src/types.ts` 写成 Codable，键名使用 `.convertFromSnakeCase`。
- 轮询节奏与现在的 Web 版一致：仪表盘 5s、主机状态 2s、短信 5s；设备概览和日志改用 SSE。

**生命周期**
- 首次启动的引导流程：用 `SMAppService.agent` 注册 vocatd，用 `SMAppService.daemon` 注册 netd，并引导用户去系统设置中批准。
- 显示后台服务的状态，提供重启按钮。

**界面**
- 主窗口用 `NavigationSplitView`，侧边栏包括：概览、设备、短信、自动任务、代理、导出代理、日志、扩展、设置。
- 设备详情按标签页组织：概览、配置、AT、USSD、eSIM、VoWiFi/E911。
- 图表用 Swift Charts 替代 ECharts。
- 菜单栏 `MenuBarExtra` 显示设备状态和未读短信数；新短信通过 `UserNotifications` 发系统通知。
- 设置页去掉密码、SSO、Token、HTTPS、网络访问这几块，新增 MCP 配置、后台服务和 helper 状态。

**Liquid Glass**
- 写一组统一的修饰器 `VoCatGlass`：
  - macOS 26 及以上（`if #available(macOS 26, *)`）：使用 `.glassEffect(.regular, in:)`、`GlassEffectContainer`、`.buttonStyle(.glass)` / `.glassProminent`；
  - macOS 15：回退到 `.background(.regularMaterial, in:)` 和 `.borderedProminent`。
- 侧边栏和工具栏不加自定义背景，直接使用系统的玻璃效果；内容区域的卡片使用 `.containerBackground`。
- 在 macOS 15 和 27 上分别截图做验收。

**本地化**
- 写脚本 `macos/scripts/i18n-to-xcstrings` 读取 `web/src/lib/i18n-en.ts`（约 1,500 条），生成 `Localizable.xcstrings`：中文为源语言，英文为翻译。这一步在删除 `web/` 之前完成。
- 后端返回的文案仍然由 `settings/preferences` 控制语言。

**扩展**
- 用 `WKWebView` 加载插件，并注册自定义 scheme（如 `vocat-plugin://`）的 `WKURLSchemeHandler`，把请求转发到套接字上的 `/plugin-assets/`。代理层继续去掉 Cookie 和 Authorization 请求头（`extensions/manager.go:408`）。

**依赖顺序**：SwiftUI 的开发可以在阶段 1 完成后马上开始。即使阶段 3 还没完成、暂时识别不到设备，后端在 macOS 上已经能运行并提供 API，前端可以直接对接。

## 阶段 7：打包与分发

- Developer ID 签名、开启 Hardened Runtime、公证（notarytool）。
- 不启用 App Sandbox：需要 libusb 访问 USB，需要 SMAppService 注册守护进程。
- 用 Sparkle 2 做更新。私有仓库的 Release 无法匿名访问，所以 appcast 需要单独托管；在托管方案确定前，先手动安装 DMG。
- GitHub Actions 中的签名步骤使用仓库 secrets。

## 关键复用点

- `internal/modem/session.go`：`NewSession` 负责全部 AT 解析，只需要换底层 transport。
- `internal/vowifi/ike/esp.go`：纯 Go 的用户态 ESP。
- `internal/vowifi/ims/security.go`：`xfrmFlows` 等数据结构，直接改写成 PF_KEY 计划。
- `internal/server/device_features_api.go:21`：`beginSSE` 和 `writeSSEEvent` 原样保留。
- `internal/mcp/server.go`：工具集合不变。
- 验证代码 `/tmp/vocat-spike/`：其中的 QMI 帧格式、utun 桥接和 PF_KEY 参数，可以作为 Go 实现的参考和测试用例。

## 验证方法

1. **单元测试**：在 darwin 上运行 `go test ./...`；删除认证后，相关测试一并删除，其余测试必须全部通过。新增的测试覆盖：
   - CDC 封装 transport（用模拟的 USB）；
   - AT transport；
   - PF_KEY 计划生成；
   - netd 的请求校验和断开后的清理；
   - 新迁移在旧数据库上的升级。
2. **硬件测试**：带 `hardware` 构建标签，在接着 EC25 的本机上运行：
   - 设备发现；
   - 收发 AT 命令；
   - QMI 拨号；
   - 通过 utun 做 TCP DNS 查询（这张 SIM 只放行 DNS，公网 TCP 会被运营商拦截）；
   - eSIM 列表；
   - 短信收发；
   - VoWiFi 注册。
3. **安全检查**：
   - `lsof -iTCP -sTCP:LISTEN` 中不应出现 vocat；
   - 套接字权限应为 0600；
   - 以其他用户身份连接应被拒绝；
   - 用未签名的进程调用 netd 应被拒绝。
4. **MCP**：`claude mcp add vocat -- …/vocat mcp`，确认能列出全部工具并成功调用；`--read-only` 时只能看到只读工具。
5. **界面**：XCUITest 跑通启动、引导、设备列表和发短信流程；分别在 macOS 15 和 macOS 27 上截图，检查 Liquid Glass 和回退样式。
6. **反滥用机制回归**：MCC 460/461 的 SIM 仍然被拒绝；设备数量上限和短信频率限制的行为与原版一致。

## 里程碑与工作量（沿用之前的评估：约 35–43 人周）

| 里程碑 | 内容 | 人周 |
|---|---|---|
| M1 | 阶段 0–2：新仓库、去掉认证、Unix 套接字、MCP 桥接 | 2–3 |
| M2 | 阶段 3：AT、QMI、数据通道、平台适配 | 5–6 |
| M3 | 阶段 4–5：VoWiFi 和 netd | 5–6 |
| M4 | 阶段 6：SwiftUI 全部页面和 Liquid Glass | 16–20（可在 M1 完成后与 M2、M3 并行） |
| M5 | 阶段 7：打包和分发 | 2–3 |
| M6 | 硬件回归测试和修复 | 3–4 |

**本次批准后先执行 M1**：创建私有仓库并推送、删除 Linux 专用文件、去掉认证、改为 Unix 套接字、实现 `vocat mcp` 桥接，并确认 darwin 上 `go test` 全部通过。
