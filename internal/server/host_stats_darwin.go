//go:build darwin

package server

import (
	"strings"

	"vocat/internal/hoststat"
)

// macOS interface prefixes that mirror or carry no host traffic, on top of
// hostNetIgnoredPrefixes: Wi-Fi Direct/AWDL, low-latency WLAN, the AP and
// NAN pseudo-interfaces, bridges, and the gif/stf tunnels.
var hostNetIgnoredDarwinPrefixes = []string{"awdl", "llw", "ap", "anpi", "nan", "bridge", "gif", "stf"}

func probeHostStatic() hostStaticInfo {
	info := hostStaticInfo{
		CPUModel:   hoststat.CPUModel(),
		BoardModel: hoststat.HardwareModel(),
	}
	if _, total, ok := hoststat.Memory(); ok {
		info.MemoryModel = formatLiveBytes(float64(total))
	}
	if _, _, total, ok := hoststat.Disk(); ok {
		info.DiskModel = "Data volume · " + formatLiveBytes(float64(total))
	}
	return info
}

func readHostCPUTimes() (hostCPUTimes, bool) {
	idle, total, ok := hoststat.CPUTicks()
	return hostCPUTimes{idle: idle, total: total}, ok
}

func readHostNetTotals() (rx, tx uint64, ok bool) {
	counters, err := hoststat.InterfaceCounters()
	if err != nil {
		return 0, 0, false
	}
	for _, counter := range counters {
		if !hostNetInterfaceCounted(counter.Name) || darwinInterfaceIgnored(counter.Name) {
			continue
		}
		rx += counter.RxBytes
		tx += counter.TxBytes
	}
	return rx, tx, true
}

func darwinInterfaceIgnored(name string) bool {
	for _, prefix := range hostNetIgnoredDarwinPrefixes {
		if strings.HasPrefix(name, prefix) {
			return true
		}
	}
	return false
}

func readHostMemory() (percent float64, used, total uint64) {
	used, total, ok := hoststat.Memory()
	if !ok || total == 0 {
		return 0, 0, 0
	}
	return clampPercent(float64(used) * 100 / float64(total)), used, total
}

func readHostDisk() (percent float64, used, total uint64) {
	used, available, total, ok := hoststat.Disk()
	if !ok {
		return 0, 0, 0
	}
	if denominator := used + available; denominator > 0 {
		percent = clampPercent(float64(used) * 100 / float64(denominator))
	}
	return percent, used, total
}
