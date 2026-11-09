package server

import "context"

// backfillDeviceIMEIs records the IMEI of every configured device that is
// matched to a present modem by USB position but has no IMEI stored, so it
// is still recognised after the modem moves to another USB port.
func (s *Server) backfillDeviceIMEIs(ctx context.Context) {
	if s.devices == nil || s.store == nil {
		return
	}
	configs, err := s.store.ListDevices(ctx)
	if err != nil {
		return
	}
	for _, config := range configs {
		if config.ModemIMEI != "" {
			continue
		}
		entry, _, present := s.physicalForConfig(config)
		if !present || entry.Snapshot == nil || entry.Snapshot.IMEI == "" {
			continue
		}
		recorded, err := s.store.RecordDeviceIMEI(ctx, config.ID, entry.Snapshot.IMEI)
		if err != nil {
			s.logger.Warn("record device IMEI failed", "category", "hardware", "device_id", config.ID, "error", err)
			continue
		}
		if recorded {
			s.logger.Info("recorded modem IMEI for device", "category", "hardware", "device_id", config.ID)
		}
	}
}
