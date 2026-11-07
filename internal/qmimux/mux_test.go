package qmimux

import (
	"encoding/binary"
	"os"
	"sync"
	"testing"
	"time"
)

// fakeModem answers CTL GET/RELEASE_CLIENT_ID and SYNC, and echoes service
// requests back as responses on the same client.
type fakeModem struct {
	mu       sync.Mutex
	nextCID  uint8
	received [][]byte
	out      chan []byte
	closed   chan struct{}
	deadline time.Time
}

func newFakeModem() *fakeModem {
	return &fakeModem{nextCID: 1, out: make(chan []byte, 64), closed: make(chan struct{})}
}

func (modem *fakeModem) Write(frame []byte) (int, error) {
	modem.mu.Lock()
	modem.received = append(modem.received, append([]byte(nil), frame...))
	modem.mu.Unlock()
	service := frame[4]
	if service != serviceCTL {
		response := append([]byte(nil), frame...)
		response[3] = 0x80
		response[6] = 0x02
		modem.out <- response
		return len(frame), nil
	}
	txn := frame[7]
	message := binary.LittleEndian.Uint16(frame[8:10])
	success := []byte{0x02, 0x04, 0x00, 0x00, 0x00, 0x00, 0x00}
	switch message {
	case ctlGetClientID:
		requested := frame[12+3]
		modem.mu.Lock()
		cid := modem.nextCID
		modem.nextCID++
		modem.mu.Unlock()
		tlvs := append(append([]byte(nil), success...), 0x01, 0x02, 0x00, requested, cid)
		modem.out <- buildCTLFrame(ctlFlagResponse, txn, message, tlvs)
	default:
		modem.out <- buildCTLFrame(ctlFlagResponse, txn, message, success)
	}
	return len(frame), nil
}

func (modem *fakeModem) Read(p []byte) (int, error) {
	modem.mu.Lock()
	deadline := modem.deadline
	modem.mu.Unlock()
	timer := time.NewTimer(time.Until(deadline))
	defer timer.Stop()
	select {
	case frame := <-modem.out:
		return copy(p, frame), nil
	case <-timer.C:
		return 0, os.ErrDeadlineExceeded
	case <-modem.closed:
		return 0, ErrClosed
	}
}

func (modem *fakeModem) SetReadDeadline(deadline time.Time) error {
	modem.mu.Lock()
	modem.deadline = deadline
	modem.mu.Unlock()
	return nil
}

func (modem *fakeModem) Close() error {
	select {
	case <-modem.closed:
	default:
		close(modem.closed)
	}
	return nil
}

func (modem *fakeModem) messages(service uint8, message uint16) [][]byte {
	modem.mu.Lock()
	defer modem.mu.Unlock()
	var result [][]byte
	for _, frame := range modem.received {
		if frame[4] != service {
			continue
		}
		var got uint16
		if service == serviceCTL {
			got = binary.LittleEndian.Uint16(frame[8:10])
		} else {
			got = binary.LittleEndian.Uint16(frame[9:11])
		}
		if got == message {
			result = append(result, frame)
		}
	}
	return result
}

func read(t *testing.T, conn *Conn) []byte {
	t.Helper()
	_ = conn.SetReadDeadline(time.Now().Add(2 * time.Second))
	buffer := make([]byte, 4096)
	count, err := conn.Read(buffer)
	if err != nil {
		t.Fatalf("read: %v", err)
	}
	return buffer[:count]
}

func expectNothing(t *testing.T, conn *Conn) {
	t.Helper()
	_ = conn.SetReadDeadline(time.Now().Add(100 * time.Millisecond))
	buffer := make([]byte, 4096)
	if count, err := conn.Read(buffer); err == nil {
		t.Fatalf("unexpected frame % x", buffer[:count])
	}
}

func getClientID(t *testing.T, conn *Conn, service uint8) uint8 {
	t.Helper()
	if _, err := conn.Write(buildCTLFrame(0, 1, ctlGetClientID, []byte{0x01, 0x01, 0x00, service})); err != nil {
		t.Fatal(err)
	}
	response := read(t, conn)
	if response[7] != 1 {
		t.Fatalf("response txn = %d, want the caller's 1", response[7])
	}
	_, cid, ok := clientTLV(response[12:])
	if !ok {
		t.Fatalf("no client TLV in % x", response)
	}
	return cid
}

func serviceFrame(service, client uint8, txn uint16, message uint16) []byte {
	frame := make([]byte, 13)
	frame[0] = 0x01
	binary.LittleEndian.PutUint16(frame[1:3], 12)
	frame[4], frame[5] = service, client
	binary.LittleEndian.PutUint16(frame[7:9], txn)
	binary.LittleEndian.PutUint16(frame[9:11], message)
	return frame
}

func TestMuxRewritesCTLAndRoutesByClient(t *testing.T) {
	modem := newFakeModem()
	mux := New(modem)
	defer mux.Close()
	first, _ := mux.Open()
	second, _ := mux.Open()

	cidA := getClientID(t, first, 0x01)
	cidB := getClientID(t, second, 0x01)
	if cidA == cidB {
		t.Fatalf("both connections got client %d", cidA)
	}
	requests := modem.messages(serviceCTL, ctlGetClientID)
	if len(requests) != 2 || requests[0][7] == requests[1][7] {
		t.Fatal("CTL transaction IDs were not made unique on the wire")
	}

	if _, err := first.Write(serviceFrame(0x01, cidA, 7, 0x0020)); err != nil {
		t.Fatal(err)
	}
	if response := read(t, first); response[5] != cidA {
		t.Fatalf("response client = %d", response[5])
	}
	expectNothing(t, second)

	indication := serviceFrame(0x01, broadcastClient, 0, 0x0022)
	indication[6] = 0x04
	modem.out <- indication
	read(t, first)
	read(t, second)
}

func TestMuxAnswersSyncLocally(t *testing.T) {
	modem := newFakeModem()
	mux := New(modem)
	defer mux.Close()
	conn, _ := mux.Open()
	if _, err := conn.Write(buildCTLFrame(0, 9, ctlSync, nil)); err != nil {
		t.Fatal(err)
	}
	response := read(t, conn)
	if response[7] != 9 || binary.LittleEndian.Uint16(response[8:10]) != ctlSync || !resultSuccess(response[12:]) {
		t.Fatalf("sync response % x", response)
	}
	time.Sleep(50 * time.Millisecond)
	if syncs := modem.messages(serviceCTL, ctlSync); len(syncs) != 1 {
		t.Fatalf("modem saw %d SYNCs, want only the mux's startup SYNC", len(syncs))
	}
}

func TestMuxReleasesClientsOnClose(t *testing.T) {
	modem := newFakeModem()
	mux := New(modem)
	defer mux.Close()
	conn, _ := mux.Open()
	other, _ := mux.Open()
	cid := getClientID(t, conn, 0x02)
	_ = conn.Close()
	deadline := time.Now().Add(2 * time.Second)
	for time.Now().Before(deadline) {
		for _, frame := range modem.messages(serviceCTL, ctlReleaseClient) {
			if service, client, ok := clientTLV(frame[12:]); ok && service == 0x02 && client == cid {
				// A late frame for the released client must not reach others.
				modem.out <- serviceFrame(0x02, cid, 1, 0x0001)
				expectNothing(t, other)
				return
			}
		}
		time.Sleep(10 * time.Millisecond)
	}
	t.Fatal("client ID was not released when its connection closed")
}

func TestMuxCloseFailsConnections(t *testing.T) {
	mux := New(newFakeModem())
	conn, _ := mux.Open()
	_ = mux.Close()
	if _, err := conn.Read(make([]byte, 16)); err == nil {
		t.Fatal("read on closed mux succeeded")
	}
	if _, err := mux.Open(); err == nil {
		t.Fatal("open on closed mux succeeded")
	}
}
