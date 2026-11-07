//go:build darwin

package qmiproxy

import (
	"context"
	"sync"

	"github.com/iniwex5/quectel-qmi-go/pkg/qmi"

	"vocat/internal/qmimux"
	"vocat/internal/usbdev"
)

// Every QMI client on a libusb QMI interface shares one CDC channel through
// a qmimux.Mux, the in-process equivalent of Linux's qmi-proxy: the WDS data
// session stays allocated while DMS/UIM/NAS clients come and go.
var (
	muxMu sync.Mutex
	muxes = map[string]*sharedMux{}
)

type sharedMux struct {
	mux  *qmimux.Mux
	refs int
}

type muxTransport struct {
	*qmimux.Conn
	path string
	once sync.Once
}

func (transport *muxTransport) Close() error {
	err := transport.Conn.Close()
	transport.once.Do(func() { releaseMux(transport.path) })
	return err
}

func openMuxTransport(path string) (qmi.Transport, error) {
	muxMu.Lock()
	defer muxMu.Unlock()
	shared := muxes[path]
	if shared == nil {
		channel, err := usbdev.OpenCDCControl(path)
		if err != nil {
			return nil, err
		}
		shared = &sharedMux{mux: qmimux.New(channel)}
		muxes[path] = shared
	}
	conn, err := shared.mux.Open()
	if err != nil {
		// The channel failed (modem reset or unplugged): start over next time.
		delete(muxes, path)
		_ = shared.mux.Close()
		return nil, err
	}
	shared.refs++
	return &muxTransport{Conn: conn, path: path}, nil
}

func releaseMux(path string) {
	muxMu.Lock()
	defer muxMu.Unlock()
	shared := muxes[path]
	if shared == nil {
		return
	}
	shared.refs--
	if shared.refs <= 0 {
		delete(muxes, path)
		_ = shared.mux.Close()
	}
}

func init() {
	qmi.RegisterTransportOpener(usbdev.PathPrefix, openMuxTransport)
}

// OpenClient opens a QMI client on a libusb QMI interface path. It never uses
// qmi-proxy (absent on macOS); the shared mux provides the same isolation.
func OpenClient(ctx context.Context, path string, opts qmi.ClientOptions) (*qmi.Client, error) {
	opts.UseProxy = false
	return qmi.NewClientWithOptions(ctx, path, opts)
}
