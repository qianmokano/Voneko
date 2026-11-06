package main

import (
	"fmt"
	"io"

	"vocat/internal/buildinfo"
)

func runVersion() {
	fmt.Println("vocat " + buildinfo.Build())
}

func printUsage(w io.Writer) {
	fmt.Fprintf(w, `vocat %s

Usage:
  vocat              No arguments: print this help on a terminal, otherwise
                     run the daemon (the LaunchAgent starts it this way).
  vocat serve        Run the daemon in the foreground. It serves the JSON API,
                     SSE streams and MCP on an owner-only Unix socket
                     (default ~/Library/Application Support/VoCat/run/vocatd.sock);
                     there is no TCP port and no login.
  vocat mcp          Bridge an MCP client speaking stdio to the daemon:
                       claude mcp add vocat -- vocat mcp
                     Flags: --read-only (read-only tool set),
                            --socket PATH (default: $VOCAT_SOCKET or the path above).
  vocat version      Print the build version and exit.
  vocat doctor       Diagnose USB modem, AT, QMI, PC/SC and proxy UDP paths.
  vocat carrier import-ipcc [flags] FILE.ipcc
                     Convert an Apple carrier bundle into a reviewable VoCat
                     profile. Preview is the default; --install writes it to
                     carrier-profiles.d and takes effect after restart.
                     Flags: --bundle NAME --id ID --document-only --install
                            --profile-dir DIR.
  vocat help         Show this help message.

Configuration: VOCAT_SOCKET, VOCAT_DATA_DIR, VOCAT_DATABASE_PATH,
VOCAT_MCP_ENABLED, VOCAT_PROBE_UNKNOWN_USB, or a JSON file named by
$VOCAT_CONFIG.
`, buildinfo.Version)
}
