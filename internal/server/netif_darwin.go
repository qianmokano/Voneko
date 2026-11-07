//go:build darwin

package server

import "vocat/internal/hoststat"

// netIfCounters reads the interface's cumulative rx/tx byte counters. The
// interface disappears while the data session reconnects; the caller then
// re-baselines.
func netIfCounters(iface string) (uint64, uint64, error) {
	return hoststat.Counters(iface)
}
