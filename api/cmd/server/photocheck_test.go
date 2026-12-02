package main

import (
	"bytes"
	"log/slog"
	"strings"
	"testing"

	"github.com/Linesmerrill/DinnerOS/api/internal/catalog"
	"github.com/Linesmerrill/DinnerOS/api/internal/config"
)

// The explicit-image check: Vision with a key, the QA fake on a local API
// with development login, and none (every shared photo as placeholder art,
// with a warning at startup) otherwise.
func TestPhotoCheckOptions(t *testing.T) {
	var logs bytes.Buffer
	logger := slog.New(slog.NewTextHandler(&logs, nil))

	opts := photoCheckOptions(config.Config{GoogleVisionAPIKey: "key", Env: config.Development, AuthDevLoginEnabled: true}, logger)
	if v, ok := opts.Checker.(*catalog.VisionChecker); !ok || v.APIKey != "key" || opts.Every <= 0 {
		t.Errorf("with a key: %+v", opts)
	}
	if logs.Len() != 0 {
		t.Errorf("with a key it warned: %s", logs.String())
	}

	opts = photoCheckOptions(config.Config{Env: config.Development, AuthDevLoginEnabled: true}, logger)
	if _, ok := opts.Checker.(catalog.FakePhotoChecker); !ok {
		t.Errorf("local QA API: %+v", opts)
	}
	logs.Reset()

	opts = photoCheckOptions(config.Config{Env: config.Production}, logger)
	if opts.Checker != nil {
		t.Errorf("production with no key: %+v", opts)
	}
	if !strings.Contains(logs.String(), "GOOGLE_VISION_API_KEY is not set") || !strings.Contains(logs.String(), "placeholder art") {
		t.Errorf("no startup warning: %s", logs.String())
	}
}
