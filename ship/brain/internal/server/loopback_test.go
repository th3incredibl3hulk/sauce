package server

import (
	"strings"
	"testing"
)

// EnsureLoopbackAddr is the exported helper that gates server startup. It
// MUST refuse any non-loopback bind address before net.Listen is called.
//
// The function is expected to live in this package (server) so Run() can
// call it before reaching net.Listen. Spec'd here so RED can fail without
// spinning up the full server.
//
// Mutation note: an implementation that only checks for "0.0.0.0" prefix
// would pass the wildcard test but fail [::] and 192.168.1.10. Tests
// below cover all of those.
func TestEnsureLoopbackAddr_Allowed(t *testing.T) {
	t.Parallel()

	tests := []struct {
		name string
		addr string
	}{
		{"ipv4 loopback with port", "127.0.0.1:8080"},
		{"ipv4 loopback alt port", "127.0.0.1:9090"},
		{"ipv6 loopback with port", "[::1]:8080"},
		{"localhost name with port", "localhost:8080"},
		{"unix socket scheme", "unix:/tmp/brain.sock"},
		// 127/8 is entirely loopback per RFC1122. Spec'ing the relaxed
		// rule here documents the choice for GREEN.
		{"127/8 alternate loopback", "127.0.0.5:8080"},
	}

	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			if err := EnsureLoopbackAddr(tc.addr); err != nil {
				t.Fatalf("EnsureLoopbackAddr(%q): unexpected error %v", tc.addr, err)
			}
		})
	}
}

func TestEnsureLoopbackAddr_Refused(t *testing.T) {
	t.Parallel()

	tests := []struct {
		name string
		addr string
	}{
		{"ipv4 wildcard", "0.0.0.0:8080"},
		{"ipv6 wildcard", "[::]:8080"},
		{"private rfc1918 lan", "192.168.1.10:8080"},
		{"private rfc1918 corp", "10.0.0.5:8080"},
		{"public ip", "8.8.8.8:8080"},
		{"empty addr", ""},
		{"port only", ":8080"},
		{"hostname that is not localhost", "example.com:8080"},
		{"unix scheme with empty path", "unix:"},
	}

	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			err := EnsureLoopbackAddr(tc.addr)
			if err == nil {
				t.Fatalf("EnsureLoopbackAddr(%q): want error, got nil", tc.addr)
			}
			// Surface the offending address in the error for operators.
			if !strings.Contains(err.Error(), "loopback") {
				t.Fatalf("EnsureLoopbackAddr(%q): error %q must mention 'loopback'", tc.addr, err.Error())
			}
		})
	}
}
