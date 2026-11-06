package qmi

import (
	"strings"
	"sync"
	"time"
)

// Transport is a message-oriented QMUX channel. Read returns QMUX bytes and
// must fail with an error satisfying os.IsTimeout once the read deadline set
// by SetReadDeadline passes.
type Transport interface {
	Read([]byte) (int, error)
	Write([]byte) (int, error)
	Close() error
	SetReadDeadline(time.Time) error
}

var (
	transportOpenersMu sync.RWMutex
	transportOpeners   = map[string]func(path string) (Transport, error){}
)

// RegisterTransportOpener routes raw (non-proxy) client opens for device paths
// starting with prefix to open instead of the character-device opener. It lets
// platforms without a cdc-wdm node (for example macOS, which reaches the modem
// through libusb) supply their own QMUX transport.
//
// VoCat addition to the vendored library.
func RegisterTransportOpener(prefix string, open func(path string) (Transport, error)) {
	transportOpenersMu.Lock()
	defer transportOpenersMu.Unlock()
	transportOpeners[prefix] = open
}

func openRegisteredTransport(path string) (qmiTransport, bool, error) {
	transportOpenersMu.RLock()
	defer transportOpenersMu.RUnlock()
	for prefix, open := range transportOpeners {
		if strings.HasPrefix(path, prefix) {
			transport, err := open(path)
			return transport, true, err
		}
	}
	return nil, false, nil
}
