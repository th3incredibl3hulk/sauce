package server

import (
	"fmt"
	"net"
	"strings"
)

// EnsureLoopbackAddr returns an error if addr does not bind to a loopback
// interface. The Brain must never expose its HTTP listener on a non-loopback
// address — Bird (Rails) is the sole external surface.
//
// Accepted:
//   - 127.0.0.0/8 (any IPv4 in the loopback range, RFC 1122)
//   - ::1 (IPv6 loopback)
//   - "localhost" hostname literal
//   - unix: URI (UDS bind)
//
// Rejected: 0.0.0.0, ::, RFC1918 ranges, public IPs, empty string, port-only.
func EnsureLoopbackAddr(addr string) error {
	if addr == "" {
		return fmt.Errorf("loopback bind required: empty address")
	}

	// Unix domain sockets are inherently host-local. Require a non-empty
	// path after the scheme — `unix:` alone is a misconfiguration, not a
	// valid bind target.
	if strings.HasPrefix(addr, "unix:") {
		if strings.TrimPrefix(addr, "unix:") == "" {
			return fmt.Errorf("loopback bind required: %q has empty unix socket path", addr)
		}
		return nil
	}

	host, _, err := net.SplitHostPort(addr)
	if err != nil {
		return fmt.Errorf("loopback bind required: cannot parse %q: %w", addr, err)
	}

	if host == "" {
		return fmt.Errorf("loopback bind required: missing host in %q (port-only bind exposes all interfaces)", addr)
	}

	if host == "localhost" {
		return nil
	}

	ip := net.ParseIP(host)
	if ip == nil {
		return fmt.Errorf("loopback bind required: %q is not a loopback address", addr)
	}

	if ip.IsLoopback() {
		return nil
	}

	return fmt.Errorf("loopback bind required: %q is not a loopback address", addr)
}
