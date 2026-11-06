package device

import (
	"fmt"
	"regexp"
	"strings"

	"github.com/iniwex5/quectel-qmi-go/pkg/qmi"
)

type platformRegistration struct {
	Status     int
	PLMN       string
	Name       string
	PSAttached bool
}

var qmiQuotedFieldPattern = regexp.MustCompile(`(?i)^\s*([^:]+):\s*'([^']*)'\s*$`)

func parseQMIRegistration(output string) (platformRegistration, bool) {
	result := platformRegistration{}
	registrationState := ""
	roaming := false
	mcc := ""
	mnc := ""
	pcsDigit := false
	for _, rawLine := range strings.Split(output, "\n") {
		match := qmiQuotedFieldPattern.FindStringSubmatch(strings.TrimSpace(rawLine))
		if len(match) != 3 {
			continue
		}
		key := strings.ToLower(strings.TrimSpace(match[1]))
		value := strings.TrimSpace(match[2])
		switch key {
		case "registration state":
			registrationState = strings.ToLower(value)
		case "roaming status":
			roaming = strings.EqualFold(value, "on")
		case "ps":
			result.PSAttached = strings.EqualFold(value, "attached")
		case "mcc":
			if mcc == "" {
				mcc = value
			}
		case "mnc":
			if mnc == "" {
				mnc = value
			}
		case "description":
			if result.Name == "" {
				result.Name = value
			}
		case "mnc with pcs digit":
			pcsDigit = strings.EqualFold(value, "yes")
		}
	}
	switch registrationState {
	case "registered":
		result.Status = 1
		if roaming {
			result.Status = 5
		}
	case "not-registered-searching", "searching":
		result.Status = 2
	case "registration-denied", "denied":
		result.Status = 3
	case "not-registered":
		result.Status = 0
	default:
		return platformRegistration{}, false
	}
	if decimalDigits(mcc, 3, 3) && decimalDigits(mnc, 1, 3) {
		width := 2
		if pcsDigit {
			width = 3
		}
		for len(mnc) < width {
			mnc = "0" + mnc
		}
		result.PLMN = mcc + mnc
	}
	return result, true
}

// platformRegistrationFromServing converts a QMI NAS serving system. The QMI
// registration states use the 3GPP +CREG numbering (0 not registered,
// 1 home, 2 searching, 3 denied, 4 unknown, 5 roaming).
func platformRegistrationFromServing(serving *qmi.ServingSystem) (platformRegistration, bool) {
	if serving == nil || serving.RegistrationState > qmi.RegStateRoaming {
		return platformRegistration{}, false
	}
	result := platformRegistration{
		Status:     int(serving.RegistrationState),
		PSAttached: serving.PSAttached,
	}
	if serving.MCC >= 100 && serving.MCC <= 999 && serving.MNC <= 999 {
		// The serving-system TLV carries the MNC as a number without its
		// width. Values below 100 are read as two digits, which is right for
		// most networks; a three-digit MNC with a leading zero (some North
		// American "0xx" codes) reads as its two-digit form.
		mnc := fmt.Sprintf("%02d", serving.MNC)
		result.PLMN = fmt.Sprintf("%03d", serving.MCC) + mnc
	}
	return result, true
}
