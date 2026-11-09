package server

import (
	"context"
	"testing"

	"vocat/internal/device"
	"vocat/internal/modem"
	"vocat/internal/store"
)

// A device created before its modem was read has no IMEI. Once it is matched
// by USB position the IMEI is recorded, and after that the same modem is
// recognised on another port.
func TestBackfillDeviceIMEIKeepsDeviceAcrossUSBPorts(t *testing.T) {
	ctx := context.Background()
	database, err := store.Open(ctx, ":memory:")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = database.Close() })
	config := store.Device{
		ID: "usb-2c7c-0125-1-1", Name: "EC25", DeviceType: store.DeviceTypePCIeEC20EC25,
		USBPath: "usb:1-1", ATPort: "usb:1-1:if2", ControlDevice: "usb:1-1:if4", DeviceBackend: "qmi",
	}
	if err := database.UpsertDevice(ctx, config); err != nil {
		t.Fatal(err)
	}
	const imei = "860000000000001"
	onPort := func(location string) device.Device {
		return device.Device{
			ID: "usb-2c7c-0125-" + location, Discovered: true,
			Candidate: modem.Candidate{USBPath: "usb:" + location, QMIControl: "usb:" + location + ":if4"},
			Snapshot:  &device.Snapshot{IMEI: imei},
		}
	}

	// Before the backfill, the modem on another port isn't recognised.
	moved := &Server{devices: fakeDeviceController{entry: onPort("0-1")}, store: database, logger: regionTestLogger()}
	if _, _, present := moved.physicalForConfig(config); present {
		t.Fatal("matched on another port without an IMEI")
	}
	moved.backfillDeviceIMEIs(ctx)
	if stored, _ := database.Device(ctx, config.ID); stored.ModemIMEI != "" {
		t.Fatal("recorded an IMEI for a modem it couldn't match")
	}

	// On the original port it matches by position, and the IMEI is recorded.
	original := &Server{devices: fakeDeviceController{entry: onPort("1-1")}, store: database, logger: regionTestLogger()}
	original.backfillDeviceIMEIs(ctx)
	stored, err := database.Device(ctx, config.ID)
	if err != nil || stored.ModemIMEI != imei {
		t.Fatalf("IMEI = %q, err = %v", stored.ModemIMEI, err)
	}

	// Now the modem is recognised on the other port.
	if _, _, present := moved.physicalForConfig(stored); !present {
		t.Fatal("not recognised on another port after the IMEI was recorded")
	}

	// An IMEI already stored is never overwritten.
	if recorded, err := database.RecordDeviceIMEI(ctx, config.ID, "860000000000002"); err != nil || recorded {
		t.Fatalf("overwrote IMEI: recorded=%v err=%v", recorded, err)
	}
}
