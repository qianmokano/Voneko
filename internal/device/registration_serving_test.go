package device

import (
	"testing"

	"github.com/iniwex5/quectel-qmi-go/pkg/qmi"
)

func TestPlatformRegistrationFromServing(t *testing.T) {
	cases := []struct {
		name    string
		serving *qmi.ServingSystem
		want    platformRegistration
		ok      bool
	}{
		{"home", &qmi.ServingSystem{RegistrationState: qmi.RegStateRegistered, PSAttached: true, MCC: 454, MNC: 0}, platformRegistration{Status: 1, PLMN: "45400", PSAttached: true}, true},
		{"roaming three-digit", &qmi.ServingSystem{RegistrationState: qmi.RegStateRoaming, MCC: 310, MNC: 260}, platformRegistration{Status: 5, PLMN: "310260"}, true},
		{"searching without PLMN", &qmi.ServingSystem{RegistrationState: qmi.RegStateSearching}, platformRegistration{Status: 2}, true},
		{"invalid state", &qmi.ServingSystem{RegistrationState: 9}, platformRegistration{}, false},
		{"nil", nil, platformRegistration{}, false},
	}
	for _, tc := range cases {
		got, ok := platformRegistrationFromServing(tc.serving)
		if ok != tc.ok || got != tc.want {
			t.Errorf("%s: got %+v %v, want %+v %v", tc.name, got, ok, tc.want, tc.ok)
		}
	}
}
