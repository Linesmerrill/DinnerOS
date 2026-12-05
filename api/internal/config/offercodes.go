package config

import (
	"crypto/ecdsa"
	"encoding/base64"
	"errors"
	"regexp"
	"strings"
)

// OfferCodes is the free month code refill (decision 772): the API makes
// batches of one-time-use codes through the App Store Connect API and
// imports them, and a GitHub workflow calls it daily with an admin token.
type OfferCodes struct {
	// AdminToken is OFFER_CODES_ADMIN_TOKEN: the X-DinnerOS-Admin-Token
	// value the workflow sends. A secret: never log it. Empty: operators
	// only.
	AdminToken string
	// AutoRefill is OFFER_CODES_AUTO_REFILL: the switch that lets the API
	// make batches. Off by default, so nothing is made until it is set.
	AutoRefill bool
	// KeyID, IssuerID and PrivateKey are the App Store Connect API key
	// (APP_STORE_CONNECT_KEY_ID, _ISSUER_ID, _PRIVATE_KEY): PEM or base64
	// PEM, like CI's. The key needs the Admin or App Manager role.
	KeyID      string
	IssuerID   string
	PrivateKey *ecdsa.PrivateKey
	// ProductID is the subscription the offer is on
	// (OFFER_CODES_PRODUCT_ID); OfferName the offer's reference name
	// (OFFER_CODES_OFFER_NAME).
	ProductID string
	OfferName string
	// Problem says why the refill is off although asked for. Never a key.
	Problem string
}

// Defaults for the refill.
const (
	DefaultOfferCodesProductID = "com.linesmerrill.dinneros.plus.monthly"
	DefaultOfferCodesOfferName = "Invite free month"
	minAdminTokenLength        = 32
)

// RefillEnabled reports whether the API makes code batches itself.
func (o OfferCodes) RefillEnabled() bool { return o.AutoRefill && o.PrivateKey != nil }

func (o OfferCodes) logState() string {
	switch {
	case o.RefillEnabled():
		return "on"
	case o.Problem != "":
		return "off: " + o.Problem
	default:
		return "off"
	}
}

var ascIssuerPattern = regexp.MustCompile(`^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$`)

// loadOfferCodes reads OFFER_CODES_* and APP_STORE_CONNECT_* into cfg.
// cfg.Plus.AppStoreID must already be set. Like SIWA, a bad value never
// stops the API: the refill (or the token) stays off and the startup log
// says why.
func loadOfferCodes(cfg *Config, get func(key, fallback string) string) []error {
	o := OfferCodes{
		ProductID: get("OFFER_CODES_PRODUCT_ID", DefaultOfferCodesProductID),
		OfferName: get("OFFER_CODES_OFFER_NAME", DefaultOfferCodesOfferName),
	}
	var problems []string
	if t := get("OFFER_CODES_ADMIN_TOKEN", ""); t != "" {
		if len(t) < minAdminTokenLength {
			problems = append(problems, "OFFER_CODES_ADMIN_TOKEN must be at least 32 characters (openssl rand -hex 32); it is ignored")
		} else {
			o.AdminToken = t
		}
	}
	switch strings.ToLower(get("OFFER_CODES_AUTO_REFILL", "")) {
	case "", "false", "0":
	case "true", "1":
		o.AutoRefill = true
	default:
		problems = append(problems, "OFFER_CODES_AUTO_REFILL must be true or false")
	}
	if o.AutoRefill {
		keyID, issuer, raw := get("APP_STORE_CONNECT_KEY_ID", ""), get("APP_STORE_CONNECT_ISSUER_ID", ""), get("APP_STORE_CONNECT_PRIVATE_KEY", "")
		var errs []error
		if !appleTeamIDPattern.MatchString(keyID) {
			errs = append(errs, errors.New("APP_STORE_CONNECT_KEY_ID must be the 10-character key ID"))
		}
		if !ascIssuerPattern.MatchString(issuer) {
			errs = append(errs, errors.New("APP_STORE_CONNECT_ISSUER_ID must be the issuer ID (a UUID)"))
		}
		key, err := parseP8Key(decodeMaybeBase64(raw), "APP_STORE_CONNECT_PRIVATE_KEY")
		if err != nil {
			errs = append(errs, err)
		}
		if cfg.Plus.AppStoreID == "" {
			errs = append(errs, errors.New("APP_STORE_APP_ID is needed to find the offer"))
		}
		if len(errs) == 0 {
			o.KeyID, o.IssuerID, o.PrivateKey = keyID, issuer, key
		}
		for _, e := range errs {
			problems = append(problems, e.Error())
		}
	}
	o.Problem = strings.Join(problems, "; ")
	cfg.OfferCodes = o
	return nil
}

// decodeMaybeBase64 accepts the .p8 as PEM, or base64 of the PEM (as CI
// stores it).
func decodeMaybeBase64(raw string) string {
	if raw == "" || strings.Contains(raw, "BEGIN") {
		return raw
	}
	if b, err := base64.StdEncoding.DecodeString(strings.Join(strings.Fields(raw), "")); err == nil && strings.Contains(string(b), "BEGIN") {
		return string(b)
	}
	return raw
}
