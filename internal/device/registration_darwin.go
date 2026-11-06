//go:build darwin

package device

import (
	"context"
	"strings"
	"time"

	"vocat/internal/modem"
	"vocat/internal/usbdev"
)

// readPlatformRegistration asks QMI NAS for the serving system over the
// libusb QMI channel, replacing Linux's qmicli --nas-get-serving-system call.
func readPlatformRegistration(ctx context.Context, candidate modem.Candidate) (platformRegistration, bool) {
	control := strings.TrimSpace(candidate.QMIControl)
	if !usbdev.IsPath(control) {
		return platformRegistration{}, false
	}
	if ctx == nil {
		ctx = context.Background()
	}
	queryContext, cancel := context.WithTimeout(ctx, 5*time.Second)
	defer cancel()
	session, err := openQMIRadioSession(queryContext, control)
	if err != nil {
		return platformRegistration{}, false
	}
	defer session.Close()
	native, ok := session.(nativeQMIRegistrationSession)
	if !ok {
		return platformRegistration{}, false
	}
	serving, err := native.GetServingSystem(queryContext)
	if err != nil {
		return platformRegistration{}, false
	}
	return platformRegistrationFromServing(serving)
}
