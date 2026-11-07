//go:build darwin

package pcsc

import (
	"context"
	"errors"
	"testing"
)

func TestDarwinBackendListsReadersWithoutError(t *testing.T) {
	readers, err := newNativeBackend().Readers(context.Background())
	if errors.Is(err, ErrUnavailable) {
		t.Skipf("PC/SC service unavailable: %v", err)
	}
	if err != nil {
		t.Fatal(err)
	}
	for _, reader := range readers {
		if reader.USBPath == "" || reader.Name == "" {
			t.Fatalf("incomplete reader %+v", reader)
		}
	}
	t.Logf("readers: %+v", readers)
}

func TestDarwinBackendReportsUnexposedPhysicalReader(t *testing.T) {
	backend := &darwinBackend{physical: func() []Reader {
		return []Reader{{Name: "Test CCID", USBPath: "usb:9-9", DiscoveryIssue: "pcsc_driver_missing"}}
	}}
	readers, err := backend.Readers(context.Background())
	if errors.Is(err, ErrUnavailable) {
		t.Skip("PC/SC service unavailable")
	}
	if err != nil {
		t.Fatal(err)
	}
	found := false
	for _, reader := range readers {
		if reader.USBPath == "usb:9-9" {
			found = reader.DiscoveryIssue != ""
		}
	}
	if !found {
		t.Fatalf("physical reader without a PC/SC endpoint missing or unflagged: %+v", readers)
	}
	if _, err := backend.Open(context.Background(), Selector{USBPath: "usb:9-9"}); !errors.Is(err, ErrUnavailable) {
		t.Fatalf("open unexposed reader error = %v", err)
	}
}
