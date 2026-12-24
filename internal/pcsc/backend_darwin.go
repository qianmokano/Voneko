//go:build darwin

package pcsc

/*
#cgo LDFLAGS: -framework PCSC
#include <PCSC/winscard.h>
#include <PCSC/wintypes.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

static LONG vc_establish(SCARDCONTEXT *context) {
	return SCardEstablishContext(SCARD_SCOPE_SYSTEM, NULL, NULL, context);
}

static LONG vc_list(SCARDCONTEXT context, char *buffer, uint32_t *length) {
	uint32_t size = *length;
	LONG result = SCardListReaders(context, NULL, buffer, &size);
	*length = size;
	return result;
}

static LONG vc_status(SCARDCONTEXT context, const char *name, uint32_t *state, unsigned char *atr, uint32_t *atr_length) {
	SCARD_READERSTATE reader;
	memset(&reader, 0, sizeof(reader));
	reader.szReader = name;
	reader.dwCurrentState = SCARD_STATE_UNAWARE;
	LONG result = SCardGetStatusChange(context, 0, &reader, 1);
	if (result != SCARD_S_SUCCESS) {
		return result;
	}
	*state = reader.dwEventState;
	uint32_t length = reader.cbAtr;
	if (length > sizeof(reader.rgbAtr)) {
		length = sizeof(reader.rgbAtr);
	}
	if (length > *atr_length) {
		length = *atr_length;
	}
	memcpy(atr, reader.rgbAtr, length);
	*atr_length = length;
	return SCARD_S_SUCCESS;
}

static LONG vc_connect(SCARDCONTEXT context, const char *name, SCARDHANDLE *card, uint32_t *protocol) {
	uint32_t active = 0;
	LONG result = SCardConnect(context, name, SCARD_SHARE_SHARED, SCARD_PROTOCOL_T0 | SCARD_PROTOCOL_T1, card, &active);
	*protocol = active;
	return result;
}

static LONG vc_transmit(SCARDHANDLE card, uint32_t protocol, const unsigned char *command, uint32_t command_length, unsigned char *response, uint32_t *response_length) {
	const SCARD_IO_REQUEST *pci = protocol == SCARD_PROTOCOL_T1 ? SCARD_PCI_T1 : SCARD_PCI_T0;
	uint32_t length = *response_length;
	LONG result = SCardTransmit(card, pci, command, command_length, NULL, response, &length);
	*response_length = length;
	return result;
}
*/
import "C"

import (
	"bytes"
	"context"
	"encoding/hex"
	"errors"
	"fmt"
	"sort"
	"strings"
	"sync"
	"unsafe"

	"vocat/internal/usbdev"
)

const (
	scardNoService          = 0x8010001D
	scardNoReadersAvailable = 0x8010002E
	scardServiceStopped     = 0x8010001E
	maxResponseLength       = 65538
	usbClassSmartCard       = 0x0b
)

type scardError struct {
	operation string
	code      uint32
}

func (err *scardError) Error() string {
	return fmt.Sprintf("pcsc: %s failed: 0x%08X", err.operation, err.code)
}

func check(operation string, result C.LONG) error {
	if result == C.SCARD_S_SUCCESS {
		return nil
	}
	code := uint32(result)
	if code == scardNoService || code == scardServiceStopped {
		return fmt.Errorf("%w: %s (0x%08X)", ErrUnavailable, operation, code)
	}
	return &scardError{operation: operation, code: code}
}

// darwinBackend uses PCSC.framework (CryptoTokenKit's PC/SC layer), which
// macOS starts on demand; there is no pcscd socket to manage.
type darwinBackend struct {
	physical func() []Reader
}

func newNativeBackend() Backend {
	return &darwinBackend{physical: discoverDarwinUSBSmartCardReaders}
}

func establish() (C.SCARDCONTEXT, error) {
	var handle C.SCARDCONTEXT
	if err := check("establish context", C.vc_establish(&handle)); err != nil {
		return 0, err
	}
	return handle, nil
}

func listReaderNames(handle C.SCARDCONTEXT) ([]string, error) {
	var length C.uint32_t
	result := C.vc_list(handle, nil, &length)
	if uint32(result) == scardNoReadersAvailable {
		return nil, nil
	}
	if err := check("list readers", result); err != nil {
		return nil, err
	}
	if length == 0 {
		return nil, nil
	}
	buffer := make([]byte, int(length))
	result = C.vc_list(handle, (*C.char)(unsafe.Pointer(&buffer[0])), &length)
	if uint32(result) == scardNoReadersAvailable {
		return nil, nil
	}
	if err := check("list readers", result); err != nil {
		return nil, err
	}
	var names []string
	for _, part := range bytes.Split(buffer[:int(length)], []byte{0}) {
		if name := strings.TrimSpace(string(part)); name != "" {
			names = append(names, name)
		}
	}
	return names, nil
}

func readerStatus(handle C.SCARDCONTEXT, name string) (present bool, atr string, err error) {
	cName := C.CString(name)
	defer C.free(unsafe.Pointer(cName))
	var state C.uint32_t
	buffer := make([]byte, 64)
	length := C.uint32_t(len(buffer))
	if err := check("get reader status", C.vc_status(handle, cName, &state, (*C.uchar)(unsafe.Pointer(&buffer[0])), &length)); err != nil {
		return false, "", err
	}
	present = uint32(state)&uint32(C.SCARD_STATE_PRESENT) != 0
	return present, strings.ToUpper(hex.EncodeToString(buffer[:int(length)])), nil
}

func (backend *darwinBackend) Readers(context.Context) ([]Reader, error) {
	physical := backend.physical()
	handle, err := establish()
	if err != nil {
		if len(physical) > 0 {
			for index := range physical {
				physical[index].DiscoveryIssue = "pcsc_service_unavailable"
			}
			return physical, nil
		}
		return nil, err
	}
	defer C.SCardReleaseContext(handle)
	names, err := listReaderNames(handle)
	if err != nil {
		return nil, err
	}
	readers := make([]Reader, 0, len(names))
	for _, name := range names {
		present, atr, statusErr := readerStatus(handle, name)
		if statusErr != nil {
			continue
		}
		readers = append(readers, Reader{
			Name:        name,
			USBPath:     "pcsc:" + name,
			Product:     strings.TrimSpace(strings.TrimSuffix(name, " 00 00")),
			CardPresent: present,
			ATR:         atr,
		})
	}
	return filterVirtualPCDReaders(mergePCSCAndUSBReaders(readers, physical)), nil
}

// discoverDarwinUSBSmartCardReaders lists USB devices with a CCID interface
// so a reader macOS has not exposed through PC/SC is still reported.
func discoverDarwinUSBSmartCardReaders() []Reader {
	isReader := func(info usbdev.DeviceInfo) bool {
		for _, item := range info.Interfaces {
			if item.Class == usbClassSmartCard {
				return true
			}
		}
		return false
	}
	devices, err := usbdev.Enumerate(isReader)
	if err != nil {
		return nil
	}
	result := make([]Reader, 0, len(devices))
	for _, info := range devices {
		vendorID, productID := usbdev.HexID(info.VendorID), usbdev.HexID(info.ProductID)
		product := strings.TrimSpace(info.Product)
		if product == "" {
			product = fmt.Sprintf("USB smart card reader %s:%s", vendorID, productID)
		}
		result = append(result, Reader{
			Name: product, USBPath: usbdev.PathPrefix + info.Location,
			VendorID: vendorID, ProductID: productID,
			Manufacturer: strings.TrimSpace(info.Manufacturer), Product: product,
			DiscoveryIssue: "pcsc_driver_missing",
		})
	}
	sort.Slice(result, func(i, j int) bool { return result[i].USBPath < result[j].USBPath })
	return result
}

func (backend *darwinBackend) Open(ctx context.Context, selector Selector) (Card, error) {
	readers, err := backend.Readers(ctx)
	if err != nil {
		return nil, err
	}
	reader, ok := MatchReader(readers, selector)
	if !ok {
		return nil, ErrReaderNotFound
	}
	if reader.DiscoveryIssue != "" {
		return nil, fmt.Errorf("%w: %s", ErrUnavailable, reader.DiscoveryIssue)
	}
	if !reader.CardPresent {
		return nil, ErrNoCard
	}
	handle, err := establish()
	if err != nil {
		return nil, err
	}
	cName := C.CString(reader.Name)
	defer C.free(unsafe.Pointer(cName))
	var card C.SCARDHANDLE
	var protocol C.uint32_t
	if err := check("connect", C.vc_connect(handle, cName, &card, &protocol)); err != nil {
		C.SCardReleaseContext(handle)
		return nil, err
	}
	if err := check("begin transaction", C.SCardBeginTransaction(card)); err != nil {
		C.SCardDisconnect(card, C.SCARD_LEAVE_CARD)
		C.SCardReleaseContext(handle)
		return nil, err
	}
	return &darwinCard{context: handle, card: card, protocol: protocol}, nil
}

type darwinCard struct {
	mu       sync.Mutex
	context  C.SCARDCONTEXT
	card     C.SCARDHANDLE
	protocol C.uint32_t
	closed   bool
}

func (card *darwinCard) Transmit(ctx context.Context, command []byte) ([]byte, uint16, error) {
	return card.transmit(ctx, append([]byte(nil), command...), 0)
}

// TransmitRaw sends one APDU without following 61xx/6Cxx continuations.
func (card *darwinCard) TransmitRaw(ctx context.Context, command []byte) ([]byte, uint16, error) {
	if len(command) == 0 {
		return nil, 0, errors.New("pcsc: empty APDU")
	}
	if err := ctx.Err(); err != nil {
		return nil, 0, err
	}
	card.mu.Lock()
	defer card.mu.Unlock()
	if card.closed {
		return nil, 0, errors.New("pcsc: card session is closed")
	}
	response := make([]byte, maxResponseLength)
	length := C.uint32_t(len(response))
	if err := check("transmit", C.vc_transmit(card.card, card.protocol,
		(*C.uchar)(unsafe.Pointer(&command[0])), C.uint32_t(len(command)),
		(*C.uchar)(unsafe.Pointer(&response[0])), &length)); err != nil {
		return nil, 0, err
	}
	return splitAPDUResponse(response[:int(length)])
}

func (card *darwinCard) transmit(ctx context.Context, command []byte, depth int) ([]byte, uint16, error) {
	if depth > 8 {
		return nil, 0, errors.New("pcsc: too many APDU continuations")
	}
	data, status, err := card.TransmitRaw(ctx, command)
	if err != nil {
		return nil, 0, err
	}
	sw1, sw2 := byte(status>>8), byte(status)
	if sw1 == 0x6c && len(command) >= 5 {
		retry := append([]byte(nil), command...)
		retry[len(retry)-1] = sw2
		return card.transmit(ctx, retry, depth+1)
	}
	if sw1 == 0x61 || sw1 == 0x9f {
		more, sw, err := card.transmit(ctx, []byte{0x00, 0xc0, 0x00, 0x00, sw2}, depth+1)
		if err != nil {
			return nil, 0, err
		}
		return append(data, more...), sw, nil
	}
	return data, status, ctx.Err()
}

func (card *darwinCard) Close() error { return card.close(C.SCARD_LEAVE_CARD) }

func (card *darwinCard) CloseWithReset() error { return card.close(C.SCARD_RESET_CARD) }

func (card *darwinCard) close(disposition C.DWORD) error {
	card.mu.Lock()
	defer card.mu.Unlock()
	if card.closed {
		return nil
	}
	card.closed = true
	return errors.Join(
		check("end transaction", C.SCardEndTransaction(card.card, disposition)),
		check("disconnect", C.SCardDisconnect(card.card, disposition)),
		check("release context", C.SCardReleaseContext(card.context)),
	)
}
