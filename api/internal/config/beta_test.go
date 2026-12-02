package config

import (
	"strings"
	"testing"
)

func TestLoadTestFlightPublicURL(t *testing.T) {
	load := func(value string) (Config, error) {
		return Load(func(key string) string {
			if key == "TESTFLIGHT_PUBLIC_URL" {
				return value
			}
			return ""
		})
	}

	cfg, err := load("")
	if err != nil || cfg.TestFlightPublicURL != "" {
		t.Fatalf("unset: got %q, %v; want empty, nil", cfg.TestFlightPublicURL, err)
	}

	cfg, err = load("  https://testflight.apple.com/join/6YfBsjF8 ")
	if err != nil || cfg.TestFlightPublicURL != "https://testflight.apple.com/join/6YfBsjF8" {
		t.Fatalf("valid: got %q, %v", cfg.TestFlightPublicURL, err)
	}

	for _, bad := range []string{
		"http://testflight.apple.com/join/6YfBsjF8",
		"https://testflight.apple.com/6YfBsjF8",
		"https://testflight.apple.com/join/",
		"https://testflight.example.com/join/6YfBsjF8",
		"https://evil.test/?u=https://testflight.apple.com/join/6YfBsjF8",
		"https://testflight.apple.com/join/6YfBsjF8?ref=x",
		"https://testflight.apple.com/join/6YfBsjF8/extra",
		"https://user@testflight.apple.com/join/6YfBsjF8",
		"itms-beta://testflight.apple.com/join/6YfBsjF8",
	} {
		_, err := load(bad)
		if err == nil || !strings.Contains(err.Error(), "TESTFLIGHT_PUBLIC_URL") {
			t.Errorf("%q: got %v, want a TESTFLIGHT_PUBLIC_URL error", bad, err)
		}
	}
}
