# Voneko

<img src="docs/macos/design/icon.png" width="128" alt="Voneko app icon">

A native macOS app for Quectel EC20/EC25-class and China Mobile ML307 cellular
modems: a Go daemon (`voneko serve`) that drives the modem from user space, and
a SwiftUI front end.

**Voneko is an unofficial project based on
[VoCat](https://github.com/MengMengCode/VoCat).** It is not affiliated with,
endorsed by or supported by the Vocat Project Authors. Please don't report
problems with Voneko to the VoCat project.

> **Status:** milestone M2 of the migration plan
> ([docs/macos/MIGRATION_PLAN.md](docs/macos/MIGRATION_PLAN.md)) is in
> progress. The daemon serves its API on a Unix socket, discovers USB modems
> and drives their AT and QMI channels through libusb. Cellular data, VoWiFi
> and the privileged network helper (M3) and the SwiftUI app (M4) are not
> implemented yet.

## Architecture

| Component | Role |
| --- | --- |
| `voneko serve` | Per-user daemon (LaunchAgent). Owns the modem USB interfaces, SQLite state, notifications, the Telegram bot and MCP. Serves the JSON API, SSE streams and MCP on `~/Library/Application Support/Voneko/run/vonekod.sock`. |
| `voneko mcp` | stdio bridge so MCP clients (Claude Desktop, Claude Code, ...) reach the daemon's tools. |
| Voneko.app | SwiftUI front end (planned, `macos/`). |
| `voneko-netd` | Privileged helper for utun, routes, DNS and PF_KEY (planned). |

### No login layer

The upstream web UI authenticated with a password, server-side sessions, CSRF
tokens, SSO (OIDC/OAuth2) and API bearer tokens. All of that is removed. The
daemon has **no TCP listener**: it accepts connections only on a Unix socket
created with mode `0600` inside a `0700` directory owned by the console user,
so only that user can reach it. Browser pages, LAN peers and other local
accounts cannot. Database migration 31 deletes every stored credential
(admins, sessions, API tokens, SSO bindings and flows).

## Usage

```bash
go build -o voneko ./cmd/vocat
./voneko serve
```

```bash
curl --unix-socket ~/Library/Application\ Support/Voneko/run/vonekod.sock http://vonekod/api/health
```

### MCP

The full tool set is at `/mcp` and the read-only set at `/mcp/readonly` on the
socket. Register the stdio bridge with an MCP client:

```bash
claude mcp add voneko -- /path/to/voneko mcp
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

### Coming from VoCat for macOS

Turn off the old app's background services (VoCat → Settings → Background
Services) and quit it before enabling Voneko's: the two can't share a modem. On
its first start the daemon copies the database, plugins and carrier profiles
from `~/Library/Application Support/VoCat`; the old files are left in place.
MCP clients need to be registered again with the new command.

### Names that stay

Some identifiers keep the VoCat name on purpose, for compatibility or to keep
merging from upstream practical: the Go module path and `cmd/vocat`, the plugin
format (`vocat-plugin.json`, `VOCAT_PLUGIN_*`), the `X-vocat-Signature` webhook
header, the `vocat_*` metrics, and the identifiers sent to carriers for VoWiFi
and E911.

## Calls

Voneko never places voice calls. For incoming calls each SIM has a policy: log
only (the default), reject, or answer and record the caller for up to five
minutes. Recording works over VoWiFi, and on Quectel firmware that can record
the downlink to module storage; the upstream option of a Linux audio input
(`arecord`) is not available on macOS. Transcription through Cloudflare Workers
AI is off by default. Calls, recordings and these settings are on the app's
Calls page; the policy is also in each device's SIM settings.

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
```

Hardware tests talk to an attached EC20/EC25 and are opt-in:

```bash
go test -p 1 -tags hardware ./internal/usbdev ./internal/qmiproxy -run Hardware -v
```

Upstream's React web UI stays unmodified under [web/](web) as the reference for
the SwiftUI port (screens, API usage, types and the en/zh dictionary). It is not
built or embedded; see [docs/upstream-baseline.md](docs/upstream-baseline.md)
for how the fork keeps upstream files intact.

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
- Removed the GitHub self-updater and the interactive Linux service menu.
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
