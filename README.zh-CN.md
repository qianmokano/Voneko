# Voneko

<img src="docs/macos/design/icon.png" width="128" alt="Voneko 图标">

Voneko 是一个原生 macOS 应用，用于管理移远 EC20/EC25 系列和中国移动 ML307 系列蜂窝模组。把模组通过 USB 接到 Mac 上，就能在 SwiftUI 界面里管理 SIM 卡、短信、eSIM 配置、VoWiFi 和来电；后台由一个 Go 守护进程在用户空间驱动模组。

[English](README.md)

**Voneko 是基于 [VoCat](https://github.com/MengMengCode/VoCat) 的非官方项目**，与 VoCat 项目作者没有关联，也不受其认可或支持。Voneko 的问题请不要反馈给 VoCat 项目。

## 功能

- **设备**：发现 USB 模组，查看信号和注册状态，切换 eSIM 配置；每台设备提供设备配置、网络与运营商、SIM 卡设置、E911 紧急地址、AT 控制台和 USSD。
- **短信**：按联系人分组的会话、发送短信、未读标记，新短信弹出系统通知。
- **VoWiFi**：通过 ePDG 隧道完成 IMS 注册，支持 Wi-Fi 通话下的短信；可按配置绑定或按 SIM 归属国选择 SOCKS5 代理。
- **来电**：每张 SIM 可选仅记录、拒接，或接听并录音。录音支持 VoWiFi，以及能把下行音频录到模组存储的移远固件。可选通过 Cloudflare Workers AI 转写，默认关闭。Voneko 不会主动拨打电话。
- **自动任务**：定时发短信、拨打电话、蜂窝注册和获取公网 IP，用于给 SIM 卡保号。
- **通知**：把短信和事件转发到 Telegram、邮件、Webhook、Bark、PushPlus、企业微信、飞书或 QQ 机器人。
- **MCP**：让 Claude Desktop、Claude Code 等 MCP 客户端列出设备、读取和发送短信、查看和重连 VoWiFi、切换 eSIM 配置，也可以只开放只读工具。
- **开发者模式**：插件（可添加页面和后台程序），以及经蜂窝数据出网的导出代理（SOCKS5/HTTP）。
- 菜单栏状态、首次启动设置助手、中英文界面。

## 安装

从 [最新版本](https://github.com/qianmokano/Voneko/releases/latest) 下载 DMG，打开后把 Voneko 拖到“应用程序”。发布版本使用 Developer ID 签名并经过 Apple 公证。

**系统要求**：Apple 芯片的 Mac，macOS 15 或更高版本，以及一个通过 USB 连接的受支持模组。

首次启动时，设置助手会开启后台服务：守护进程作为当前用户的 LaunchAgent 运行，另有一个特权网络助手负责蜂窝数据和 VoWiFi 所需的网络接口、路由和 DNS。macOS 会请你在“系统设置 → 通用 → 登录项与扩展”中允许网络助手；没有它，VoWiFi 和蜂窝数据无法使用。

### 从 VoCat for macOS 迁移

先在旧应用里关闭后台服务（VoCat → 设置 → 后台服务）并退出，再开启 Voneko 的后台服务，两者不能同时使用一个模组。守护进程首次启动时会从 `~/Library/Application Support/VoCat` 复制数据库、插件和运营商配置，旧文件保留不动。MCP 客户端需要用新命令重新注册。

## 支持的硬件

移远 EC20、EC25、EG25 及兼容的 EG600 系列模组，以及中国移动 ML307 系列模组。macOS 上通过 libusb 在用户空间访问模组（厂商类 AT 和 QMI 接口，raw-IP 数据桥接到 utun）。可用功能取决于固件、USB 组合、SIM/eSIM 能力和运营商配置。

## 安全设计

守护进程**不监听任何 TCP 端口**，只接受 Unix socket 连接。socket 的权限是 `0600`，所在目录是 `0700`，属于当前登录用户，所以只有这个用户能访问，网页、局域网设备和本机其他账户都连不上。上游 Web 界面的密码登录、会话、SSO 和 API 令牌因此全部移除，已存储的凭据会在数据库迁移时删除。特权网络助手只接受与 Voneko 应用相同签名的程序连接。

反滥用机制保持不变，包括禁用的 MCC 列表、设备数量上限和短信频率限制。

## 开发与贡献

构建、命令行用法、MCP 配置和环境变量见 [英文 README](README.md)。

欢迎提交问题和 Pull Request。请使用 Issue 模板，写明 macOS 版本、模组型号和固件版本，并去掉电话号码、IMSI/ICCID 和短信内容。安全问题请按 [SECURITY.md](SECURITY.md) 私下报告。

## 负责任地使用

蜂窝模组和 eSIM 操作可能影响用户服务、已存储的配置、网络注册和硬件状态。请只在 [LICENSE](LICENSE) 和适用法律允许的范围内使用本软件，并且只操作你有权使用的硬件、SIM/eSIM 资源和网络。本软件仅限许可协议允许的非商业用途。

## 致谢

Voneko 基于 VoCat，© 2026 Vocat Project Authors。本 fork 保留了上游历史、[LICENSE](LICENSE)、[NOTICE](NOTICE)，第三方许可证见 [LICENSES/](LICENSES/)。对上游的主要修改列在英文 README 的 “Modifications from upstream” 一节。
