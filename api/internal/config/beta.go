package config

import (
	"errors"
	"net/url"
	"regexp"
)

// testFlightJoinPath is a public TestFlight link's path: /join/ and its code.
var testFlightJoinPath = regexp.MustCompile(`^/join/[A-Za-z0-9]+$`)

// loadBeta reads TESTFLIGHT_PUBLIC_URL, the public beta's join link the app
// shows as "Join the Beta". Empty (the default) hides the row.
func loadBeta(cfg *Config, get func(key, fallback string) string) []error {
	raw := get("TESTFLIGHT_PUBLIC_URL", "")
	if raw == "" {
		return nil
	}
	if !ValidTestFlightURL(raw) {
		return []error{errors.New("TESTFLIGHT_PUBLIC_URL must be a public TestFlight link like https://testflight.apple.com/join/AbCd1234, or empty")}
	}
	cfg.TestFlightPublicURL = raw
	return nil
}

// ValidTestFlightURL reports whether raw is a public TestFlight join link:
// https://testflight.apple.com/join/<code>, with nothing after the code.
func ValidTestFlightURL(raw string) bool {
	u, err := url.Parse(raw)
	return err == nil && u.Scheme == "https" && u.Host == "testflight.apple.com" && u.User == nil &&
		testFlightJoinPath.MatchString(u.Path) && u.RawQuery == "" && u.Fragment == ""
}
