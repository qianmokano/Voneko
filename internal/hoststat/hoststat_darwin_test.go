//go:build darwin

package hoststat

import "testing"

func TestHostReadingsAreSane(t *testing.T) {
	idle, total, ok := CPUTicks()
	if !ok || idle > total {
		t.Fatalf("CPU ticks idle=%d total=%d ok=%v", idle, total, ok)
	}
	used, memTotal, ok := Memory()
	if !ok || used == 0 || used > memTotal {
		t.Fatalf("memory used=%d total=%d ok=%v", used, memTotal, ok)
	}
	diskUsed, available, diskTotal, ok := Disk()
	if !ok || diskUsed > diskTotal || available > diskTotal {
		t.Fatalf("disk used=%d available=%d total=%d ok=%v", diskUsed, available, diskTotal, ok)
	}
	counters, err := InterfaceCounters()
	if err != nil {
		t.Fatal(err)
	}
	foundLoopback := false
	for _, counter := range counters {
		if counter.Name == "lo0" {
			foundLoopback = true
		}
	}
	if !foundLoopback {
		t.Fatalf("lo0 missing from %+v", counters)
	}
	if _, _, err := Counters("lo0"); err != nil {
		t.Fatal(err)
	}
	if _, _, err := Counters("does-not-exist0"); err == nil {
		t.Fatal("unknown interface accepted")
	}
	if CPUModel() == "" || HardwareModel() == "" {
		t.Fatalf("models cpu=%q hw=%q", CPUModel(), HardwareModel())
	}
	t.Logf("cpu=%q hw=%q mem=%d/%d disk=%d/%d ifaces=%d", CPUModel(), HardwareModel(), used, memTotal, diskUsed, diskTotal, len(counters))
}
