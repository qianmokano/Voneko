//go:build darwin && hardware

package qmiproxy

import (
	"context"
	"testing"
	"time"

	"github.com/iniwex5/quectel-qmi-go/pkg/qmi"

	"vocat/internal/usbdev"
)

// go test -tags hardware ./internal/qmiproxy -run Hardware -v
func TestHardwareQMIClientOverUSB(t *testing.T) {
	devices, err := usbdev.Enumerate(func(info usbdev.DeviceInfo) bool { return info.VendorID == 0x2c7c })
	if err != nil {
		t.Fatal(err)
	}
	if len(devices) == 0 {
		t.Skip("no Quectel modem attached")
	}
	ctx, cancel := context.WithTimeout(context.Background(), 20*time.Second)
	defer cancel()
	opts := qmi.DefaultClientOptions()
	opts.Logf = func(level qmi.ClientLogLevel, format string, args ...any) { t.Logf(format, args...) }
	start := time.Now()
	client, err := OpenClient(ctx, usbdev.Path(devices[0].Location, 4), opts)
	if err != nil {
		t.Fatal(err)
	}
	defer client.Close()
	t.Logf("client open %v", time.Since(start))
	dms, err := qmi.NewDMSServiceWithContext(ctx, client)
	if err != nil {
		t.Fatal(err)
	}
	mode, err := dms.GetOperatingMode(ctx)
	if err != nil {
		t.Fatal(err)
	}
	t.Logf("DMS operating mode %v after %v", mode, time.Since(start))
	uim, err := qmi.NewUIMServiceWithContext(ctx, client)
	if err != nil {
		t.Fatal(err)
	}
	if _, status, err := uim.GetCardStatusDetails(ctx); err != nil {
		t.Fatal(err)
	} else {
		t.Logf("UIM card status %v", status)
	}
}

// Two clients at once: the long-lived one keeps its DMS client while the other
// opens (with its own SYNC), queries and closes.
func TestHardwareConcurrentQMIClients(t *testing.T) {
	devices, err := usbdev.Enumerate(func(info usbdev.DeviceInfo) bool { return info.VendorID == 0x2c7c })
	if err != nil || len(devices) == 0 {
		t.Skip("no Quectel modem attached")
	}
	path := usbdev.Path(devices[0].Location, 4)
	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()
	opts := qmi.DefaultClientOptions()
	opts.Logf = func(qmi.ClientLogLevel, string, ...any) {}
	longLived, err := OpenClient(ctx, path, opts)
	if err != nil {
		t.Fatal(err)
	}
	defer longLived.Close()
	dms, err := qmi.NewDMSServiceWithContext(ctx, longLived)
	if err != nil {
		t.Fatal(err)
	}
	for round := range 3 {
		other, err := OpenClient(ctx, path, opts)
		if err != nil {
			t.Fatal(err)
		}
		uim, err := qmi.NewUIMServiceWithContext(ctx, other)
		if err != nil {
			t.Fatal(err)
		}
		if _, _, err := uim.GetCardStatusDetails(ctx); err != nil {
			t.Fatalf("round %d UIM: %v", round, err)
		}
		_ = uim.Close()
		_ = other.Close()
		if _, err := dms.GetOperatingMode(ctx); err != nil {
			t.Fatalf("round %d: long-lived DMS client broke: %v", round, err)
		}
	}
}
