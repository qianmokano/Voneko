# VoCat for macOS

A private, macOS-only fork of [VoCat](https://github.com/MengMengCode/VoCat),
the control panel and engineering toolkit for Quectel EC20/EC25-class and
China Mobile ML307 cellular modems. This fork turns VoCat into a native macOS
app: a Go daemon (`vocat serve`) that drives the modem from user space, and a
SwiftUI front end that replaces the original React web UI.

> **Status:** milestone M2 of the migration plan
> ([docs/macos/MIGRATION_PLAN.md](docs/macos/MIGRATION_PLAN.md)) is in
> progress. The daemon serves its API on a Unix socket, discovers USB modems
> and drives their AT and QMI channels through libusb. Cellular data, VoWiFi
> and the privileged network helper (M3) and the SwiftUI app (M4) are not
> implemented yet.

## Architecture

| Component | Role |
| --- | --- |
| `vocat serve` | Per-user daemon (LaunchAgent). Owns the modem USB interfaces, SQLite state, notifications, the Telegram bot and MCP. Serves the JSON API, SSE streams and MCP on `~/Library/Application Support/VoCat/run/vocatd.sock`. |
| `vocat mcp` | stdio bridge so MCP clients (Claude Desktop, Claude Code, ...) reach the daemon's tools. |
| VoCat.app | SwiftUI front end (planned, `macos/`). |
| `vocat-netd` | Privileged helper for utun, routes, DNS and PF_KEY (planned). |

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
go build -o vocat ./cmd/vocat
./vocat serve
```

```bash
curl --unix-socket ~/Library/Application\ Support/VoCat/run/vocatd.sock http://vocatd/api/health
```

### MCP

The full tool set is at `/mcp` and the read-only set at `/mcp/readonly` on the
socket. Register the stdio bridge with an MCP client:

```bash
claude mcp add vocat -- /path/to/vocat mcp
```

Add `--read-only` to expose only read tools. `VOCAT_MCP_ENABLED=false` turns
both endpoints off.

### Configuration

| Variable | Default |
| --- | --- |
| `VOCAT_DATA_DIR` | `~/Library/Application Support/VoCat` |
| `VOCAT_SOCKET` | `$VOCAT_DATA_DIR/run/vocatd.sock` |
| `VOCAT_DATABASE_PATH` | `$VOCAT_DATA_DIR/vocat.db` |
| `VOCAT_MCP_ENABLED` | `true` |
| `VOCAT_PROBE_UNKNOWN_USB` | `false` |
| `VOCAT_CONFIG` | optional strict JSON file with the same keys (`socket_path`, `database_path`, `shutdown_timeout`, `max_request_body_bytes`, `mcp_enabled`, `probe_unknown_usb`) |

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

The original React sources are kept read-only under
[macos/reference/web-src](macos/reference/web-src) as the reference for the
SwiftUI port (screens, API usage, types and the en/zh dictionary). They are not
built.

## Modifications from upstream

As required by section 11 of the [LICENSE](LICENSE), this fork identifies its
material modifications to the Software:

- Removed Linux distribution: install script, systemd/OpenWrt service files,
  Docker images, Linux release workflows and all `*_linux.go` platform code.
- Removed the embedded React web UI (sources retained under `macos/reference`).
- Removed authentication: password login, sessions, CSRF, SSO, API tokens,
  login rate limiting, the IP access policy and self-signed HTTPS. Added
  migration 31 that drops the credential tables.
- Replaced the TCP listener with an owner-only Unix socket; added `vocat mcp`
  and the `/mcp/readonly` endpoint.
- Removed the GitHub self-updater and the interactive Linux service menu.
- Moved default data to `~/Library/Application Support/VoCat`.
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

VoCat is © 2026 Vocat Project Authors. This fork keeps the upstream history,
[LICENSE](LICENSE), [NOTICE](NOTICE) and third-party licenses in
[LICENSES/](LICENSES/).
