//go:build darwin && hardware

package usbdev

import (
	"bytes"
	"testing"
	"time"
)

// Run with an EC20/EC25 attached:
//
//	go test -tags hardware ./internal/usbdev -run Hardware -v
func hardwareModem(t *testing.T) DeviceInfo {
	t.Helper()
	devices, err := Enumerate(func(info DeviceInfo) bool { return info.VendorID == 0x2c7c })
	if err != nil {
		t.Fatal(err)
	}
	if len(devices) == 0 {
		t.Skip("no Quectel modem attached")
	}
	t.Logf("modem %+v", devices[0])
	return devices[0]
}

func TestHardwareATOverBulk(t *testing.T) {
	modem := hardwareModem(t)
	stream, err := OpenBulkStream(Path(modem.Location, 2), LineDTR|LineRTS)
	if err != nil {
		t.Fatal(err)
	}
	defer stream.Close()
	if _, err := stream.Write([]byte("ATI\r")); err != nil {
		t.Fatal(err)
	}
	var received []byte
	deadline := time.Now().Add(3 * time.Second)
	buffer := make([]byte, 256)
	for time.Now().Before(deadline) && !bytes.Contains(received, []byte("OK\r\n")) {
		count, err := stream.Read(buffer)
		if err != nil {
			t.Fatal(err)
		}
		received = append(received, buffer[:count]...)
	}
	t.Logf("ATI => %q", received)
	if !bytes.Contains(received, []byte("OK")) {
		t.Fatal("no OK from ATI")
	}
}

func TestHardwareQMIOverCDC(t *testing.T) {
	modem := hardwareModem(t)
	start := time.Now()
	control, err := OpenCDCControl(Path(modem.Location, 4))
	t.Logf("open took %v", time.Since(start))
	if err != nil {
		t.Fatal(err)
	}
	defer func() {
		closeStart := time.Now()
		_ = control.Close()
		t.Logf("close took %v", time.Since(closeStart))
	}()
	start = time.Now()
	// QMI CTL GET_VERSION_INFO (0x0021), transaction 1.
	request := []byte{0x01, 0x0b, 0x00, 0x00, 0x00, 0x00, 0x00, 0x01, 0x21, 0x00, 0x00, 0x00}
	if _, err := control.Write(request); err != nil {
		t.Fatal(err)
	}
	_ = control.SetReadDeadline(time.Now().Add(3 * time.Second))
	buffer := make([]byte, 4096)
	for {
		count, err := control.Read(buffer)
		if err != nil {
			t.Fatal(err)
		}
		frame := buffer[:count]
		// CTL response: QMUX header (6) + flags 0x01, transaction 1, message 0x0021.
		if count > 10 && frame[4] == 0x00 && frame[6] == 0x01 && frame[7] == 0x01 && frame[8] == 0x21 {
			t.Logf("CTL version response after %v (%d bytes)", time.Since(start), count)
			return
		}
		t.Logf("other frame % x", frame)
	}
}
