package usbdev

import (
	"bytes"
	"errors"
	"os"
	"testing"
	"time"
)

func TestPathRoundTrip(t *testing.T) {
	location := Location(1, []int{1, 2})
	path := Path(location, 4)
	if path != "usb:1-1.2:if4" {
		t.Fatalf("path = %q", path)
	}
	gotLocation, number, err := ParsePath(path)
	if err != nil || gotLocation != location || number != 4 {
		t.Fatalf("ParsePath = %q %d %v", gotLocation, number, err)
	}
	if !IsPath(path) || IsPath("/dev/ttyUSB2") {
		t.Fatal("IsPath misclassified")
	}
	for _, bad := range []string{"usb:", "usb:1-1", "usb:1-1:4", "usb:x-1:if2", "usb:1-:if2", "usb:1-1:if999", "/dev/cdc-wdm0"} {
		if _, _, err := ParsePath(bad); err == nil {
			t.Fatalf("ParsePath(%q) accepted", bad)
		}
	}
}

func TestInterfaceShapes(t *testing.T) {
	qmi := InterfaceInfo{Number: 4, Class: 0xff, SubClass: 0xff, Protocol: 0xff, Endpoints: []Endpoint{
		{Address: 0x05, Kind: EndpointBulk}, {Address: 0x88, In: true, Kind: EndpointBulk}, {Address: 0x89, In: true, Kind: EndpointInterrupt},
	}}
	diag := InterfaceInfo{Number: 0, Class: 0xff, SubClass: 0xff, Protocol: 0xff, Endpoints: []Endpoint{
		{Address: 0x01, Kind: EndpointBulk}, {Address: 0x81, In: true, Kind: EndpointBulk},
	}}
	if !qmi.LooksLikeQMI() || diag.LooksLikeQMI() {
		t.Fatal("QMI shape misclassified")
	}
	if address, ok := qmi.Find(EndpointInterrupt, true); !ok || address != 0x89 {
		t.Fatalf("interrupt endpoint = %#x %v", address, ok)
	}
	if !diag.HasBulkPair() || !diag.IsVendorSpecific() {
		t.Fatal("diag shape misclassified")
	}
}

func TestInboxStreamAndMessageReads(t *testing.T) {
	box := newInbox(0)
	box.push([]byte("AB"))
	box.push([]byte("CD"))
	buffer := make([]byte, 8)
	if count, err := box.read(buffer, time.Time{}, true, nil); err != nil || string(buffer[:count]) != "ABCD" {
		t.Fatalf("stream read = %q %v", buffer[:count], err)
	}
	box.push([]byte("one"))
	box.push([]byte("two"))
	if count, _ := box.read(buffer, time.Time{}, false, nil); string(buffer[:count]) != "one" {
		t.Fatalf("message read = %q", buffer[:count])
	}
	small := make([]byte, 2)
	if count, _ := box.read(small, time.Time{}, false, nil); string(small[:count]) != "tw" {
		t.Fatalf("partial read = %q", small[:count])
	}
	if count, _ := box.read(small, time.Time{}, false, nil); string(small[:count]) != "o" {
		t.Fatalf("remainder read = %q", small[:count])
	}
}

func TestInboxTimeoutWakeAndFailure(t *testing.T) {
	box := newInbox(0)
	buffer := make([]byte, 8)
	if count, err := box.read(buffer, time.Now().Add(20*time.Millisecond), false, os.ErrDeadlineExceeded); count != 0 || !os.IsTimeout(err) {
		t.Fatalf("timeout read = %d %v", count, err)
	}
	if count, err := box.read(buffer, time.Now().Add(20*time.Millisecond), true, nil); count != 0 || err != nil {
		t.Fatalf("AT-style timeout read = %d %v", count, err)
	}
	go func() {
		time.Sleep(20 * time.Millisecond)
		box.push([]byte("late"))
	}()
	if count, err := box.read(buffer, time.Now().Add(2*time.Second), true, nil); err != nil || !bytes.Equal(buffer[:count], []byte("late")) {
		t.Fatalf("woken read = %q %v", buffer[:count], err)
	}
	failure := errors.New("gone")
	box.push([]byte("x"))
	box.fail(failure)
	if count, _ := box.read(buffer, time.Time{}, true, nil); string(buffer[:count]) != "x" {
		t.Fatal("buffered data lost behind failure")
	}
	if _, err := box.read(buffer, time.Time{}, true, nil); !errors.Is(err, failure) {
		t.Fatalf("failure read = %v", err)
	}
	box.close()
	if _, err := box.read(buffer, time.Time{}, true, nil); !errors.Is(err, ErrClosed) {
		t.Fatalf("closed read = %v", err)
	}
}

func TestInboxLimitDropsOldest(t *testing.T) {
	box := newInbox(4)
	box.push([]byte("aaa"))
	box.push([]byte("bbb"))
	buffer := make([]byte, 8)
	if count, _ := box.read(buffer, time.Time{}, true, nil); string(buffer[:count]) != "bbb" {
		t.Fatalf("read = %q", buffer[:count])
	}
}
