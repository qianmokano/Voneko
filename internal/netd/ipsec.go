package netd

import (
	"encoding/hex"
	"fmt"
	"net/netip"
	"strconv"
	"strings"
)

// IPsecPlan is a set of transport-mode ESP SAs and the policies that bind
// traffic to them (3GPP TS 33.203 ipsec-3gpp). The helper renders it as a
// setkey(8) script; keys travel over stdin, never on a command line.
type IPsecPlan struct {
	SAs      []IPsecSA     `json:"sas"`
	Policies []IPsecPolicy `json:"policies"`
}

// IPsecSA is one unidirectional ESP SA.
type IPsecSA struct {
	Source        string `json:"src"`
	Destination   string `json:"dst"`
	SPI           uint32 `json:"spi"`
	ReqID         uint32 `json:"reqid"`
	Encryption    string `json:"enc"`
	EncryptionKey string `json:"enc_key,omitempty"` // hex
	Integrity     string `json:"auth"`
	IntegrityKey  string `json:"auth_key"` // hex
}

// IPsecPolicy requires ESP for one selector, bound to the SA with ReqID.
type IPsecPolicy struct {
	Source          string `json:"src"`
	Destination     string `json:"dst"`
	SourcePort      int    `json:"sport,omitempty"`
	DestinationPort int    `json:"dport,omitempty"`
	Protocol        string `json:"proto"`
	Direction       string `json:"dir"`
	ReqID           uint32 `json:"reqid"`
}

// MaxIPsecReqID is IPSEC_MANUAL_REQID_MAX in the KAME stack.
const MaxIPsecReqID = 0x3fff

const maxIPsecEntries = 16

var encryptionKeyLengths = map[string][]int{
	"null":     {0},
	"aes-cbc":  {16, 24, 32},
	"3des-cbc": {24},
}

var integrityKeyLengths = map[string]int{
	"hmac-md5":  16,
	"hmac-sha1": 20,
}

func parseHost(value string) (netip.Addr, error) {
	address, err := netip.ParseAddr(value)
	if err != nil || address.Zone() != "" || address.IsUnspecified() || address.IsMulticast() {
		return netip.Addr{}, fmt.Errorf("invalid IPsec address %q", value)
	}
	return address.Unmap(), nil
}

func validHexKey(value string, lengths []int) bool {
	decoded, err := hex.DecodeString(value)
	if err != nil {
		return false
	}
	for _, length := range lengths {
		if len(decoded) == length {
			return true
		}
	}
	return false
}

// LocalAddresses returns the addresses the plan treats as local: the source of
// every outbound policy and the destination of every inbound one.
func (plan IPsecPlan) LocalAddresses() []netip.Addr {
	seen := map[netip.Addr]bool{}
	var result []netip.Addr
	for _, policy := range plan.Policies {
		value := policy.Source
		if policy.Direction == "in" {
			value = policy.Destination
		}
		if address, err := parseHost(value); err == nil && !seen[address] {
			seen[address] = true
			result = append(result, address)
		}
	}
	return result
}

func (plan IPsecPlan) validate() error {
	if len(plan.SAs) == 0 || len(plan.Policies) == 0 {
		return fmt.Errorf("IPsec plan needs SAs and policies")
	}
	if len(plan.SAs) > maxIPsecEntries || len(plan.Policies) > maxIPsecEntries {
		return fmt.Errorf("IPsec plan is too large")
	}
	reqids := map[uint32]bool{}
	for _, sa := range plan.SAs {
		source, err := parseHost(sa.Source)
		if err != nil {
			return err
		}
		destination, err := parseHost(sa.Destination)
		if err != nil {
			return err
		}
		if source.Is4() != destination.Is4() {
			return fmt.Errorf("IPsec SA mixes address families")
		}
		if sa.SPI < 256 {
			return fmt.Errorf("invalid SPI %d", sa.SPI)
		}
		if sa.ReqID == 0 || sa.ReqID > MaxIPsecReqID {
			return fmt.Errorf("reqid %d outside 1-%d", sa.ReqID, MaxIPsecReqID)
		}
		lengths, ok := encryptionKeyLengths[sa.Encryption]
		if !ok {
			return fmt.Errorf("unsupported encryption %q", sa.Encryption)
		}
		if !validHexKey(sa.EncryptionKey, lengths) {
			return fmt.Errorf("invalid %s key", sa.Encryption)
		}
		length, ok := integrityKeyLengths[sa.Integrity]
		if !ok {
			return fmt.Errorf("unsupported integrity %q", sa.Integrity)
		}
		if !validHexKey(sa.IntegrityKey, []int{length}) {
			return fmt.Errorf("invalid %s key", sa.Integrity)
		}
		reqids[sa.ReqID] = true
	}
	for _, policy := range plan.Policies {
		source, err := parseHost(policy.Source)
		if err != nil {
			return err
		}
		destination, err := parseHost(policy.Destination)
		if err != nil {
			return err
		}
		if source.Is4() != destination.Is4() {
			return fmt.Errorf("IPsec policy mixes address families")
		}
		if policy.SourcePort < 0 || policy.SourcePort > 65535 || policy.DestinationPort < 0 || policy.DestinationPort > 65535 {
			return fmt.Errorf("invalid IPsec policy port")
		}
		if policy.Protocol != "tcp" && policy.Protocol != "udp" {
			return fmt.Errorf("unsupported policy protocol %q", policy.Protocol)
		}
		if policy.Direction != "in" && policy.Direction != "out" {
			return fmt.Errorf("invalid policy direction %q", policy.Direction)
		}
		if !reqids[policy.ReqID] {
			return fmt.Errorf("policy reqid %d has no SA", policy.ReqID)
		}
	}
	return nil
}

func selector(address string, port int) string {
	if port == 0 {
		return address + "[any]"
	}
	return address + "[" + strconv.Itoa(port) + "]"
}

// ipsecEntry is one setkey addition and the command that undoes it.
type ipsecEntry struct{ add, remove string }

func (plan IPsecPlan) saEntries() []ipsecEntry {
	var entries []ipsecEntry
	for _, sa := range plan.SAs {
		add := fmt.Sprintf("add %s %s esp 0x%08x -m transport -u %d -r 32 -E %s", sa.Source, sa.Destination, sa.SPI, sa.ReqID, sa.Encryption)
		if sa.EncryptionKey != "" {
			add += " 0x" + strings.ToLower(sa.EncryptionKey)
		}
		add += fmt.Sprintf(" -A %s 0x%s;\n", sa.Integrity, strings.ToLower(sa.IntegrityKey))
		entries = append(entries, ipsecEntry{
			add:    add,
			remove: fmt.Sprintf("delete %s %s esp 0x%08x;\n", sa.Source, sa.Destination, sa.SPI),
		})
	}
	return entries
}

func (plan IPsecPlan) policyEntries() []ipsecEntry {
	var entries []ipsecEntry
	for _, policy := range plan.Policies {
		selectors := fmt.Sprintf("%s %s %s -P %s",
			selector(policy.Source, policy.SourcePort), selector(policy.Destination, policy.DestinationPort),
			policy.Protocol, policy.Direction)
		entries = append(entries, ipsecEntry{
			add:    fmt.Sprintf("spdadd %s ipsec esp/transport//unique:%d;\n", selectors, policy.ReqID),
			remove: "spddelete " + selectors + ";\n",
		})
	}
	return entries
}

// installEntries lists additions in order: SAs, then the policies that
// require them.
func (plan IPsecPlan) installEntries() []ipsecEntry {
	return append(plan.saEntries(), plan.policyEntries()...)
}

func (plan IPsecPlan) installScript() string {
	var script strings.Builder
	for _, entry := range plan.installEntries() {
		script.WriteString(entry.add)
	}
	return script.String()
}

// removeScript deletes the SAs before their policies: while the "require"
// policies remain, protected traffic is dropped rather than sent without the
// SA's protection.
func (plan IPsecPlan) removeScript() string {
	var script strings.Builder
	for _, entry := range plan.saEntries() {
		script.WriteString(entry.remove)
	}
	for _, entry := range plan.policyEntries() {
		script.WriteString(entry.remove)
	}
	return script.String()
}
