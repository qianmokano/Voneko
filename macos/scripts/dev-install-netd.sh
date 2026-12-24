#!/bin/sh
# Development install of voneko-netd as a LaunchDaemon (M5 replaces this with
# SMAppService). Build first as yourself, then install:
#   go build -o /tmp/voneko-netd ./cmd/voneko-netd
#   sudo macos/scripts/dev-install-netd.sh /tmp/voneko-netd
#   sudo macos/scripts/dev-install-netd.sh uninstall
set -eu
[ "$(id -u)" -eq 0 ] || { echo "run with sudo" >&2; exit 1; }
label=com.thekanojyo.voneko.netd
plist=/Library/LaunchDaemons/$label.plist
binary=/usr/local/libexec/voneko-netd
launchctl bootout system/$label 2>/dev/null || true
rm -f "$plist"
if [ "${1:-}" = uninstall ]; then
	rm -f "$binary"
	echo "removed $label"
	exit 0
fi
built=${1:?pass the built voneko-netd binary}
here=$(cd "$(dirname "$0")/../.." && pwd)
uid=${SUDO_UID:?run through sudo so the calling user is known}
mkdir -p "$(dirname "$binary")"
install -m 0755 -o root -g wheel "$built" "$binary"
sed -e "s#__VONEKO_NETD__#$binary#" -e "s#__UID__#$uid#" "$here/macos/launchd/dev-$label.plist" >"$plist"
chown root:wheel "$plist"
chmod 0644 "$plist"
launchctl bootstrap system "$plist"
sleep 1
ls -l /var/run/voneko-netd.sock
echo "installed $label for uid $uid (log: /var/log/voneko-netd.log)"
