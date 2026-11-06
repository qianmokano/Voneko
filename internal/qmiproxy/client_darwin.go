//go:build darwin

package qmiproxy

import (
	"context"

	"github.com/iniwex5/quectel-qmi-go/pkg/qmi"

	"vocat/internal/usbdev"
)

func init() {
	qmi.RegisterTransportOpener(usbdev.PathPrefix, func(path string) (qmi.Transport, error) {
		return usbdev.OpenCDCControl(path)
	})
}

// OpenClient opens a QMI client on a libusb QMI interface path. macOS has no
// qmi-proxy daemon, so the client always owns the CDC channel directly; the
// qmiport lease serializes clients on the same interface.
func OpenClient(ctx context.Context, path string, opts qmi.ClientOptions) (*qmi.Client, error) {
	opts.UseProxy = false
	return qmi.NewClientWithOptions(ctx, path, opts)
}
