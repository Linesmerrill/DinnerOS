package config

import (
	"bytes"
	"crypto/elliptic"
	"encoding/base64"
	"log/slog"
	"strings"
	"testing"
)

func TestLoadOfferCodes(t *testing.T) {
	cfg, err := Load(env(nil))
	if err != nil || cfg.OfferCodes.RefillEnabled() || cfg.OfferCodes.AdminToken != "" {
		t.Fatalf("defaults = %+v, %v", cfg.OfferCodes, err)
	}
	if cfg.OfferCodes.ProductID != DefaultOfferCodesProductID || cfg.OfferCodes.OfferName != "Invite free month" {
		t.Errorf("defaults = %+v", cfg.OfferCodes)
	}

	p8 := generatedP8(t, elliptic.P256())
	const token = "0123456789abcdef0123456789abcdef0123"
	full := map[string]string{
		"OFFER_CODES_ADMIN_TOKEN": token, "OFFER_CODES_AUTO_REFILL": "true", "APP_STORE_APP_ID": "1234567890",
		"APP_STORE_CONNECT_KEY_ID": "ASCKEY1234", "APP_STORE_CONNECT_ISSUER_ID": "69a6de70-0000-47e3-e053-5b8c7c11a4d1",
		// CI stores the .p8 base64-encoded; both forms work.
		"APP_STORE_CONNECT_PRIVATE_KEY": base64.StdEncoding.EncodeToString([]byte(p8)),
	}
	cfg, err = Load(env(full))
	if err != nil || !cfg.OfferCodes.RefillEnabled() || cfg.OfferCodes.AdminToken != token || cfg.OfferCodes.Problem != "" {
		t.Fatalf("configured = %+v, %v", cfg.OfferCodes, err)
	}
	var buf bytes.Buffer
	slog.New(slog.NewJSONHandler(&buf, nil)).Info("config", "config", cfg)
	if !strings.Contains(buf.String(), `"offerCodeRefill":"on"`) || !strings.Contains(buf.String(), `"offerCodesAdminToken":true`) ||
		strings.Contains(buf.String(), token) || strings.Contains(buf.String(), "ASCKEY1234") {
		t.Errorf("log output = %s", buf.String())
	}

	// The switch off: the key alone does nothing.
	off := clone(full)
	off["OFFER_CODES_AUTO_REFILL"] = "false"
	if cfg, err := Load(env(off)); err != nil || cfg.OfferCodes.RefillEnabled() {
		t.Errorf("switch off = %+v, %v", cfg.OfferCodes, err)
	}

	// Bad values never stop the API; the refill stays off and says why.
	for name, change := range map[string]map[string]string{
		"short token":   {"OFFER_CODES_ADMIN_TOKEN": "short"},
		"bad key id":    {"APP_STORE_CONNECT_KEY_ID": "nope"},
		"bad issuer":    {"APP_STORE_CONNECT_ISSUER_ID": "nope"},
		"bad key":       {"APP_STORE_CONNECT_PRIVATE_KEY": "not a key"},
		"no app id":     {"APP_STORE_APP_ID": ""},
		"bad switch":    {"OFFER_CODES_AUTO_REFILL": "maybe"},
		"P-384 key":     {"APP_STORE_CONNECT_PRIVATE_KEY": generatedP8(t, elliptic.P384())},
		"missing key":   {"APP_STORE_CONNECT_PRIVATE_KEY": ""},
		"missing issue": {"APP_STORE_CONNECT_ISSUER_ID": ""},
	} {
		e := clone(full)
		for k, v := range change {
			e[k] = v
		}
		cfg, err := Load(env(e))
		if err != nil {
			t.Errorf("%s stopped the API: %v", name, err)
			continue
		}
		if cfg.OfferCodes.Problem == "" {
			t.Errorf("%s: no problem given", name)
		}
		if name == "short token" {
			if cfg.OfferCodes.AdminToken != "" || !cfg.OfferCodes.RefillEnabled() {
				t.Errorf("short token = %+v", cfg.OfferCodes)
			}
		} else if name != "bad switch" && cfg.OfferCodes.RefillEnabled() {
			t.Errorf("%s: refill on", name)
		}
	}
}

func clone(m map[string]string) map[string]string {
	out := make(map[string]string, len(m))
	for k, v := range m {
		out[k] = v
	}
	return out
}
