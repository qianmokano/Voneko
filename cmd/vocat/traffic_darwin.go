//go:build darwin

package main

import "vocat/internal/hoststat"

func readInterfaceTrafficCounters(iface string) (uint64, uint64, error) {
	return hoststat.Counters(iface)
}
