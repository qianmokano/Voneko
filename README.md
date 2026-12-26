# Voneko

<img src="docs/macos/design/icon.png" width="128" alt="Voneko app icon">

A native macOS app for Quectel EC20/EC25-class and China Mobile ML307 cellular
modems. Plug a modem into your Mac over USB and manage its SIMs, SMS, eSIM
profiles, VoWiFi and incoming calls from a SwiftUI app, with a Go daemon that
drives the modem from user space.

[中文说明](README.zh-CN.md)

**Voneko is an unofficial project based on
[VoCat](https://github.com/MengMengCode/VoCat).** It is not affiliated with,
endorsed by or supported by the Vocat Project Authors. Please don't report
problems with Voneko to the VoCat project.

## Features

- **Devices**: discover USB modems, read signal and registration, switch eSIM
  profiles, and per-device tools: modem configuration, network and carrier
  selection, SIM settings, E911 address, an AT console and USSD.
- **SMS**: conversations per contact, sending, unread tracking and system
  notifications for new messages.
- **VoWiFi**: IMS registration over an ePDG tunnel for SMS over Wi-Fi Calling,
  with optional SOCKS5 proxies bound per profile or chosen by SIM country.
- **Incoming calls**: per-SIM policy to log, reject, or answer and record;
  recording works over VoWiFi and on Quectel firmware that records to module
  storage. Optional transcription through Cloudflare Workers AI (off by
  default). Voneko never places calls.
- **Automatic tasks**: scheduled SMS, calls, cellular attach and public IP
  checks to keep SIMs active.
- **Notifications**: forward SMS and events to Telegram, email, webhooks, Bark,
  PushPlus, WeCom, Feishu or a QQ bot.
- **MCP**: let MCP clients such as Claude Desktop or Claude Code list devices,
  read and send SMS, check and reconnect VoWiFi and switch eSIM profiles, with
  a read-only option.
- **Developer mode**: plugins that add pages and background programs, and an
  export proxy (SOCKS5/HTTP) that sends traffic out over cellular data.
- Menu bar status, a first-launch setup assistant, Chinese and English.

## Install

Download the DMG from the
[latest release](https://github.com/qianmokano/Voneko/releases/latest), open it
and drag Voneko to Applications. Releases are signed with Developer ID and
notarized by Apple.

Voneko checks for a new version once a day and asks before installing it. You
can check by hand from the app menu, and change this under Settings → General.
A check fetches one file from GitHub and sends no system profile. Installing an
update restarts the background services, which briefly interrupts VoWiFi and
cellular data. Version 0.2.0 has no updater: install the next version by hand.

**Requirements:** a Mac with Apple silicon running macOS 15 or later, and a
supported modem connected over USB.

On first launch the setup assistant turns on the background services: the
daemon runs as a per-user LaunchAgent, and a small privileged helper handles
the network interfaces, routes and DNS for cellular data and VoWiFi. macOS asks
you to allow the helper under System Settings → General → Login Items &
Extensions; without it, VoWiFi and cellular data don't work.

## Architecture

| Component | Role |
| --- | --- |
| `voneko serve` | Per-user daemon (LaunchAgent). Owns the modem USB interfaces, SQLite state, notifications, the Telegram bot and MCP. Serves the JSON API, SSE streams and MCP on `~/Library/Application Support/Voneko/run/vonekod.sock`. |
| `voneko mcp` | stdio bridge so MCP clients (Claude Desktop, Claude Code, ...) reach the daemon's tools. |
| Voneko.app | SwiftUI front end (`macos/Voneko`). Registers the daemon and helper with `SMAppService`. |
| `voneko-netd` | Privileged helper (LaunchDaemon) for utun, routes, DNS and PF_KEY. Accepts connections only from code signed like the app. |

### No login layer

The upstream web UI authenticated with a password, server-side sessions, CSRF
tokens, SSO (OIDC/OAuth2) and API bearer tokens. All of that is removed. The
daemon has **no TCP listener**: it accepts connections only on a Unix socket
created with mode `0600` inside a `0700` directory owned by the console user,
so only that user can reach it. Browser pages, LAN peers and other local
accounts cannot. A Voneko database migration deletes every stored credential
(admins, sessions, API tokens, SSO bindings and flows).

## Command line

The daemon can also run on its own, which is useful for development:

```bash
go build -o voneko ./cmd/vocat
./voneko serve
```

```bash
curl --unix-socket ~/Library/Application\ Support/Voneko/run/vonekod.sock http://vonekod/api/health
```

### MCP

The full tool set is at `/mcp` and the read-only set at `/mcp/readonly` on the
socket. Register the stdio bridge with an MCP client (Settings → MCP in the
app shows the same command):

```bash
claude mcp add voneko -- /Applications/Voneko.app/Contents/Helpers/voneko mcp
```

Add `--read-only` to expose only read tools. `VONEKO_MCP_ENABLED=false` turns
both endpoints off.

### Configuration

| Variable | Default |
| --- | --- |
| `VONEKO_DATA_DIR` | `~/Library/Application Support/Voneko` |
| `VONEKO_SOCKET` | `$VONEKO_DATA_DIR/run/vonekod.sock` |
| `VONEKO_DATABASE_PATH` | `$VONEKO_DATA_DIR/voneko.db` |
| `VONEKO_MCP_ENABLED` | `true` |
| `VONEKO_PROBE_UNKNOWN_USB` | `false` |
| `VONEKO_CONFIG` | optional strict JSON file with the same keys (`socket_path`, `database_path`, `shutdown_timeout`, `max_request_body_bytes`, `mcp_enabled`, `probe_unknown_usb`) |

### Names that stay

Some identifiers keep the VoCat name on purpose, for compatibility or to keep
merging from upstream practical: the Go module path and `cmd/vocat`, the plugin
format (`vocat-plugin.json`, `VOCAT_PLUGIN_*`), the `X-vocat-Signature` webhook
header, the `vocat_*` metrics, and the identifiers sent to carriers for VoWiFi
and E911.

## Supported hardware

Quectel EC20, EC25, EG25 and compatible EG600-class modules, and China Mobile
ML307 series modules. On macOS the modem is accessed through libusb in user
space (vendor-class AT and QMI interfaces, raw-IP data bridged to utun);
available features depend on firmware, USB composition, SIM/eSIM capabilities
and carrier configuration.

## Development

```bash
brew install libusb pkg-config
go test ./...
cd macos/Voneko && swift test
```

Build the app bundle, including the daemon, the helper and libusb:

```bash
macos/scripts/build-app.sh            # debug; pass "release" for an optimized build
open macos/Voneko/.build/Voneko.app
```

The background services need a real signing identity (Apple Development or
Developer ID); with ad-hoc signing the helper refuses to start. See the comments
at the top of `macos/scripts/build-app.sh` and `macos/scripts/release.sh`.

Hardware tests talk to an attached EC20/EC25 and are opt-in:

```bash
go test -p 1 -tags hardware ./internal/usbdev ./internal/qmiproxy -run Hardware -v
```

Upstream's React web UI stays unmodified under [web/](web) as the reference for
the SwiftUI port (screens, API usage, types and the en/zh dictionary). It is not
built or embedded; see [docs/upstream-baseline.md](docs/upstream-baseline.md)
for how the fork keeps upstream files intact and merges upstream changes.

### Releases

`macos/scripts/release.sh` builds, notarizes and packages a release, and signs
its `appcast.xml` for [Sparkle](https://sparkle-project.org). Then it prints the
command that publishes both files. **Every release marked latest must include
`appcast.xml`**: installed apps read
`releases/latest/download/appcast.xml`, and their update checks fail without it.
Don't edit the file, since that breaks its signature. Test builds belong in
releases marked as pre-release, which `latest` skips.

Only the holder of the private signing key can publish updates. It is in the
login keychain (account `voneko`); keep a backup offline.

## Contributing

Bug reports and pull requests are welcome. Please use the issue form, include
your macOS version, modem model and firmware, and leave out phone numbers,
IMSI/ICCID values and message contents. Report security problems privately as
described in [SECURITY.md](SECURITY.md).

## Modifications from upstream

As required by section 11 of the [LICENSE](LICENSE), this fork identifies its
material modifications to the Software:

- Removed Linux distribution: install script, systemd/OpenWrt service files,
  Docker images and Linux release workflows. Upstream's `*_linux.go` files stay
  in the tree but are not built, except a few whose helpers moved to shared
  files.
- The React web UI is no longer embedded or served (its sources remain under
  `web/`).
- Removed authentication: password login, sessions, CSRF, SSO, API tokens,
  login rate limiting, the IP access policy and self-signed HTTPS. Added
  a Voneko-numbered migration (kept apart from upstream's) that drops the
  credential tables.
- Replaced the TCP listener with an owner-only Unix socket; added `voneko mcp`,
  the `/mcp/readonly` endpoint and the `/api/events` change stream.
- Replaced the GitHub self-updater with Sparkle in the app; removed the
  interactive Linux service menu and Dependabot configuration.
- Renamed the project to Voneko, with its own icon, bundle identifiers
  (`com.thekanojyo.voneko.*`), command name, `VONEKO_*` variables and data
  directory (`~/Library/Application Support/Voneko`).
- Added libusb-based modem access for macOS (`internal/usbdev`): AT over bulk
  endpoints, QMI over CDC encapsulated commands, and USB-layout discovery.
- Vendored quectel-qmi-go with a transport registration hook.
- macOS platform layer: host statistics via Mach/sysctl (`internal/hoststat`),
  export-proxy interface binding via `IP_BOUND_IF`, QMI NAS registration
  instead of `qmicli`, and a PCSC.framework smart-card backend.

Not modified: the license's anti-abuse controls, including the blocked MCC list
(`internal/device/region.go`), the device-count limit and the SMS rate limit.

## Responsible use

Cellular modem and eSIM operations can affect subscriber service, stored
profiles, network registration and hardware state. Use the software only as
permitted by the [LICENSE](LICENSE) and applicable law, with hardware, SIM/eSIM
resources and networks you are authorized to operate.

## Credits

Voneko is based on VoCat, © 2026 Vocat Project Authors. This fork keeps the upstream history,
[LICENSE](LICENSE), [NOTICE](NOTICE) and third-party licenses in
[LICENSES/](LICENSES/).
