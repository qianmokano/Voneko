//go:build darwin && hardware

package device

import (
	"context"
	"encoding/binary"
	"net"
	"os"
	"syscall"
	"testing"
	"time"

	"vocat/internal/modem"
	"vocat/internal/usbdev"
)

// TestHardwareQMIDataCall starts a real WDS call through voneko-netd, sends a
// DNS query over the utun with IP_BOUND_IF, and stops the call. It needs the
// helper installed (macos/scripts/dev-install-netd.sh) and a modem attached.
// VONEKO_TEST_APN selects the APN (default: the modem's).
func TestHardwareQMIDataCall(t *testing.T) {
	candidates, err := (modem.USBDiscoverer{Enumerate: usbdev.Enumerate}).Discover(context.Background())
	if err != nil || len(candidates) == 0 {
		t.Skipf("no USB modem: %v", err)
	}
	candidate := candidates[0]
	if candidate.QMIControl == "" || candidate.NetworkInterface == "" {
		t.Fatalf("candidate lacks QMI data: %+v", candidate)
	}
	t.Setenv("VONEKO_DATA_DIR", t.TempDir())
	manager := &Manager{qmiDataOpener: openQMIDataSession}
	state := &managedDevice{}
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Minute)
	defer cancel()

	started := time.Now()
	result, err := manager.setQMINetwork(ctx, state, candidate, true, os.Getenv("VONEKO_TEST_APN"), "IP", "", "", "NONE")
	if err != nil {
		t.Fatalf("enable: %v", err)
	}
	t.Logf("enabled in %v: %s", time.Since(started), result.Detail)
	defer func() {
		if _, err := manager.setQMINetwork(context.Background(), state, candidate, false, "", "IP", "", "", "NONE"); err != nil {
			t.Errorf("disable: %v", err)
		}
		if _, err := net.InterfaceByName(candidate.NetworkInterface); err == nil {
			t.Errorf("%s still exists after disable", candidate.NetworkInterface)
		}
	}()
	if err := qmiDataHostReady(state); err != nil {
		t.Fatalf("host not ready: %v", err)
	}

	servers := []string{"8.8.8.8"}
	if content, err := os.ReadFile(cellularDNSPath(candidate.NetworkInterface)); err == nil {
		for _, line := range splitLines(string(content)) {
			servers = append([]string{line}, servers...)
		}
	}
	iface, err := net.InterfaceByName(candidate.NetworkInterface)
	if err != nil {
		t.Fatal(err)
	}
	var lastErr error
	for _, server := range servers {
		answers, err := boundDNSQuery(iface.Index, server, "www.apple.com.")
		if err == nil {
			t.Logf("DNS via %s (%s): %d answers", server, candidate.NetworkInterface, answers)
			stats := state.dataHost.(*utunDataHost).bridge.Stats()
			t.Logf("bridge stats %+v", stats)
			return
		}
		lastErr = err
		t.Logf("DNS via %s failed: %v", server, err)
	}
	t.Fatalf("no DNS answer over the cellular link: %v", lastErr)
}

func splitLines(value string) []string {
	var lines []string
	start := 0
	for index := 0; index <= len(value); index++ {
		if index == len(value) || value[index] == '\n' {
			if index > start {
				lines = append(lines, value[start:index])
			}
			start = index + 1
		}
	}
	return lines
}

func boundDNSQuery(ifIndex int, server, name string) (int, error) {
	dialer := net.Dialer{Timeout: 5 * time.Second, Control: func(_, _ string, raw syscall.RawConn) error {
		var bindErr error
		err := raw.Control(func(fd uintptr) {
			bindErr = syscall.SetsockoptInt(int(fd), syscall.IPPROTO_IP, 25 /* IP_BOUND_IF */, ifIndex)
		})
		if err != nil {
			return err
		}
		return bindErr
	}}
	conn, err := dialer.Dial("tcp4", net.JoinHostPort(server, "53"))
	if err != nil {
		return 0, err
	}
	defer conn.Close()
	_ = conn.SetDeadline(time.Now().Add(8 * time.Second))
	payload := []byte{0x56, 0x43, 0x01, 0x00, 0, 1, 0, 0, 0, 0, 0, 0}
	for _, label := range splitLabels(name) {
		payload = append(payload, byte(len(label)))
		payload = append(payload, label...)
	}
	payload = append(payload, 0, 0, 1, 0, 1) // root, type A, class IN
	frame := binary.BigEndian.AppendUint16(nil, uint16(len(payload)))
	if _, err := conn.Write(append(frame, payload...)); err != nil {
		return 0, err
	}
	header := make([]byte, 2)
	if _, err := ioReadFull(conn, header); err != nil {
		return 0, err
	}
	response := make([]byte, binary.BigEndian.Uint16(header))
	if _, err := ioReadFull(conn, response); err != nil {
		return 0, err
	}
	if len(response) < 12 || response[0] != 0x56 || response[1] != 0x43 {
		return 0, net.InvalidAddrError("malformed DNS response")
	}
	return int(binary.BigEndian.Uint16(response[6:8])), nil
}

func splitLabels(name string) []string {
	var labels []string
	for _, label := range splitOn(name, '.') {
		if label != "" {
			labels = append(labels, label)
		}
	}
	return labels
}

func splitOn(value string, separator byte) []string {
	var parts []string
	start := 0
	for index := 0; index <= len(value); index++ {
		if index == len(value) || value[index] == separator {
			parts = append(parts, value[start:index])
			start = index + 1
		}
	}
	return parts
}

func ioReadFull(conn net.Conn, buffer []byte) (int, error) {
	total := 0
	for total < len(buffer) {
		count, err := conn.Read(buffer[total:])
		total += count
		if err != nil {
			return total, err
		}
	}
	return total, nil
}
