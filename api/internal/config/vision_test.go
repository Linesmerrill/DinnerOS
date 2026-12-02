package config

import (
	"fmt"
	"strings"
	"testing"
)

func TestLoadGoogleVisionAPIKey(t *testing.T) {
	load := func(value string) Config {
		cfg, err := Load(func(key string) string {
			if key == "GOOGLE_VISION_API_KEY" {
				return value
			}
			return ""
		})
		if err != nil {
			t.Fatal(err)
		}
		return cfg
	}
	if cfg := load(""); cfg.GoogleVisionAPIKey != "" {
		t.Errorf("unset: %q", cfg.GoogleVisionAPIKey)
	}
	cfg := load("  AIza-test-key ")
	if cfg.GoogleVisionAPIKey != "AIza-test-key" {
		t.Errorf("set: %q", cfg.GoogleVisionAPIKey)
	}
	// The logged settings say whether it's on, never the key.
	if s := fmt.Sprint(cfg.LogValue()); strings.Contains(s, "AIza-test-key") || !strings.Contains(s, "photoCheck=true") {
		t.Errorf("logged config = %s", s)
	}
}
