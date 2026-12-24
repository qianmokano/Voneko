//go:build darwin

package netd

/*
#cgo LDFLAGS: -framework Security -framework CoreFoundation
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <Security/Security.h>

// Checks the code signature of the process connected to fd against the
// requirement. The audit token identifies that exact process instance, so a
// PID reused after the caller exits cannot pass for it.
static OSStatus voneko_check_peer(int fd, const char *requirement) {
	audit_token_t token;
	socklen_t length = sizeof(token);
	if (getsockopt(fd, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &length) != 0 || length != sizeof(token)) {
		return errSecCSInvalidObjectRef;
	}
	CFDataRef data = CFDataCreate(NULL, (const UInt8 *)&token, sizeof(token));
	const void *keys[] = { kSecGuestAttributeAudit };
	const void *values[] = { data };
	CFDictionaryRef attributes = CFDictionaryCreate(NULL, keys, values, 1,
		&kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
	CFRelease(data);
	SecCodeRef code = NULL;
	SecRequirementRef parsed = NULL;
	OSStatus status = SecCodeCopyGuestWithAttributes(NULL, attributes, kSecCSDefaultFlags, &code);
	CFRelease(attributes);
	if (status == errSecSuccess) {
		CFStringRef text = CFStringCreateWithCString(NULL, requirement, kCFStringEncodingUTF8);
		status = SecRequirementCreateWithString(text, kSecCSDefaultFlags, &parsed);
		CFRelease(text);
	}
	if (status == errSecSuccess) {
		status = SecCodeCheckValidity(code, kSecCSDefaultFlags, parsed);
	}
	if (parsed) CFRelease(parsed);
	if (code) CFRelease(code);
	return status;
}

// Returns this process's signing team ID, or NULL when it is unsigned or
// ad-hoc signed. The caller frees the result.
static char *voneko_self_team(void) {
	SecCodeRef self = NULL;
	SecStaticCodeRef staticCode = NULL;
	CFDictionaryRef info = NULL;
	char *result = NULL;
	if (SecCodeCopySelf(kSecCSDefaultFlags, &self) == errSecSuccess &&
	    SecCodeCopyStaticCode(self, kSecCSDefaultFlags, &staticCode) == errSecSuccess &&
	    SecCodeCopySigningInformation(staticCode, kSecCSSigningInformation, &info) == errSecSuccess) {
		CFStringRef team = CFDictionaryGetValue(info, kSecCodeInfoTeamIdentifier);
		char buffer[64];
		if (team && CFStringGetCString(team, buffer, sizeof(buffer), kCFStringEncodingUTF8)) {
			result = strdup(buffer);
		}
	}
	if (info) CFRelease(info);
	if (staticCode) CFRelease(staticCode);
	if (self) CFRelease(self);
	return result;
}
*/
import "C"

import (
	"fmt"
	"net"
	"regexp"
	"unsafe"
)

// CallerIdentifier is the code-signing identifier of vonekod (the bundled
// `voneko` binary), the only process the packaged helper serves.
const CallerIdentifier = "com.thekanojyo.voneko.agent"

var teamIDPattern = regexp.MustCompile(`^[A-Z0-9]{10}$`)

// SelfTeamID returns the team ID this helper is signed with, or "" when it
// is unsigned or ad-hoc signed.
func SelfTeamID() string {
	value := C.voneko_self_team()
	if value == nil {
		return ""
	}
	defer C.free(unsafe.Pointer(value))
	return C.GoString(value)
}

// CallerRequirement is the code requirement a caller must satisfy: signed by
// an Apple-issued certificate of team with the given identifier.
func CallerRequirement(team, identifier string) (string, error) {
	if !teamIDPattern.MatchString(team) {
		return "", fmt.Errorf("invalid team ID %q", team)
	}
	if !regexp.MustCompile(`^[A-Za-z0-9.-]+$`).MatchString(identifier) {
		return "", fmt.Errorf("invalid identifier %q", identifier)
	}
	return fmt.Sprintf(`identifier "%s" and anchor apple generic and certificate leaf[subject.OU] = "%s"`, identifier, team), nil
}

// RequireCodeSignature authorizes callers whose code signature satisfies
// requirement.
func RequireCodeSignature(requirement string) Authorizer {
	return func(conn *net.UnixConn) error {
		raw, err := conn.SyscallConn()
		if err != nil {
			return err
		}
		text := C.CString(requirement)
		defer C.free(unsafe.Pointer(text))
		var status C.OSStatus
		if err := raw.Control(func(fd uintptr) {
			status = C.voneko_check_peer(C.int(fd), text)
		}); err != nil {
			return err
		}
		if status != 0 {
			return fmt.Errorf("caller code signature rejected (OSStatus %d)", int(status))
		}
		return nil
	}
}
