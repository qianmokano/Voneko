package main

import (
	"fmt"
	"io"

	"vocat/internal/buildinfo"
)

func runVersion() {
	fmt.Println("voneko " + buildinfo.Build())
}

func printUsage(w io.Writer) {
	fmt.Fprintf(w, `voneko %s

Usage:
  voneko              No arguments: print this help on a terminal, otherwise
                     run the daemon (the LaunchAgent starts it this way).
  voneko serve        Run the daemon in the foreground. It serves the JSON API,
                     SSE streams and MCP on an owner-only Unix socket
                     (default ~/Library/Application Support/Voneko/run/vonekod.sock);
                     there is no TCP port and no login.
  voneko mcp          Bridge an MCP client speaking stdio to the daemon:
                       claude mcp add voneko -- voneko mcp
                     Flags: --read-only (read-only tool set),
                            --socket PATH (default: $VONEKO_SOCKET or the path above).
  voneko version      Print the build version and exit.
  voneko doctor       Diagnose USB modem, AT, QMI, PC/SC and proxy UDP paths.
  voneko carrier import-ipcc [flags] FILE.ipcc
                     Convert an Apple carrier bundle into a reviewable Voneko
                     profile. Preview is the default; --install writes it to
                     carrier-profiles.d and takes effect after restart.
                     Flags: --bundle NAME --id ID --document-only --install
                            --profile-dir DIR.
  voneko help         Show this help message.

Configuration: VONEKO_SOCKET, VONEKO_DATA_DIR, VONEKO_DATABASE_PATH,
VONEKO_MCP_ENABLED, VONEKO_PROBE_UNKNOWN_USB, or a JSON file named by
$VONEKO_CONFIG.
`, buildinfo.Version)
}
