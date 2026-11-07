//go:build darwin

package device

import (
	"context"
	"fmt"
)

// stopOwnedQMIDataSessionLocked releases this process's WDS owner (and its
// utun host link) before the AT backend takes over. It never opens a QMI
// client when no owned session exists. The caller holds dataMu.
func stopOwnedQMIDataSessionLocked(state *managedDevice, _ string) error {
	closeQMIDataHost(state)
	if state.dataSession == nil {
		disableQMIDataEvents(state)
		return nil
	}
	cleanupContext, cancelCleanup := context.WithTimeout(context.Background(), qmiDataStopTimeout)
	defer cancelCleanup()
	if err := state.dataSession.Stop(cleanupContext, state.dataSessionHandle); !stoppedQMIDataError(err) {
		return fmt.Errorf("stop owned QMI session before AT takeover: %w", err)
	}
	closeErr := state.dataSession.Close()
	disableQMIDataEvents(state)
	state.dataSession = nil
	state.dataSessionHandle = 0
	state.dataSessionControl = ""
	if closeErr != nil {
		return fmt.Errorf("close owned QMI session before AT takeover: %w", closeErr)
	}
	return nil
}
