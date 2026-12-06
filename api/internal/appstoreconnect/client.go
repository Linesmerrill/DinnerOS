// Package appstoreconnect calls the parts of the App Store Connect API the
// free month code refill needs (decision 772): find the invite offer on a
// subscription, list and make batches of one-time-use codes, and read a
// batch's codes. Codes are secrets: nothing here logs a response body or
// puts one in an error.
package appstoreconnect

import (
	"bytes"
	"context"
	"crypto/ecdsa"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"strings"
	"sync"
	"time"

	"github.com/golang-jwt/jwt/v5"
)

// DefaultBaseURL is Apple's API.
const DefaultBaseURL = "https://api.appstoreconnect.apple.com"

// Options configures a Client.
type Options struct {
	KeyID    string
	IssuerID string
	// PrivateKey is the API key's .p8 (ES256). Never log it.
	PrivateKey *ecdsa.PrivateKey
	// BaseURL overrides DefaultBaseURL, for tests.
	BaseURL    string
	HTTPClient *http.Client
	Now        func() time.Time
}

// Client is an App Store Connect API client.
type Client struct {
	opts Options

	mu       sync.Mutex
	token    string
	issuedAt time.Time
}

// New returns a Client.
func New(opts Options) *Client {
	if opts.BaseURL == "" {
		opts.BaseURL = DefaultBaseURL
	}
	opts.BaseURL = strings.TrimRight(opts.BaseURL, "/")
	if opts.HTTPClient == nil {
		opts.HTTPClient = &http.Client{Timeout: 60 * time.Second}
	}
	if opts.Now == nil {
		opts.Now = time.Now
	}
	return &Client{opts: opts}
}

// Error is a response Apple refused: its status and the first error's code
// and title. Never a response body beyond that.
type Error struct {
	Status int
	Code   string
	Title  string
	Detail string
}

func (e *Error) Error() string {
	msg := fmt.Sprintf("app store connect: %d", e.Status)
	for _, p := range []string{e.Code, e.Title, e.Detail} {
		if p != "" {
			msg += " " + p
		}
	}
	return msg
}

// Rejected reports whether Apple turned the request itself down (4xx other
// than auth, not found and rate limits), so a different request may work.
func (e *Error) Rejected() bool {
	return e.Status == http.StatusConflict || e.Status == http.StatusUnprocessableEntity || e.Status == http.StatusBadRequest
}

// jwt is the API token. Apple allows 20 minutes; it is reused for 15.
func (c *Client) jwt() (string, error) {
	c.mu.Lock()
	defer c.mu.Unlock()
	now := c.opts.Now()
	if c.token != "" && now.Sub(c.issuedAt) < 15*time.Minute {
		return c.token, nil
	}
	t := jwt.NewWithClaims(jwt.SigningMethodES256, jwt.MapClaims{
		"iss": c.opts.IssuerID, "iat": now.Unix(), "exp": now.Add(20 * time.Minute).Unix(), "aud": "appstoreconnect-v1",
	})
	t.Header["kid"] = c.opts.KeyID
	signed, err := t.SignedString(c.opts.PrivateKey)
	if err != nil {
		return "", fmt.Errorf("app store connect: sign token: %w", err)
	}
	c.token, c.issuedAt = signed, now
	return signed, nil
}

// do sends one request. A 2xx body is returned (up to max bytes); anything
// else is an *Error built from Apple's error JSON only.
func (c *Client) do(ctx context.Context, method, path string, query url.Values, body any, max int64) ([]byte, error) {
	token, err := c.jwt()
	if err != nil {
		return nil, err
	}
	u := path
	if !strings.HasPrefix(u, "https://") && !strings.HasPrefix(u, "http://") {
		u = c.opts.BaseURL + path
	}
	if len(query) > 0 {
		u += "?" + query.Encode()
	}
	var rd io.Reader
	if body != nil {
		raw, err := json.Marshal(body)
		if err != nil {
			return nil, err
		}
		rd = bytes.NewReader(raw)
	}
	req, err := http.NewRequestWithContext(ctx, method, u, rd)
	if err != nil {
		return nil, err
	}
	req.Header.Set("Authorization", "Bearer "+token)
	if body != nil {
		req.Header.Set("Content-Type", "application/json")
	}
	resp, err := c.opts.HTTPClient.Do(req)
	if err != nil {
		return nil, fmt.Errorf("app store connect: %s %s: %w", method, path, err)
	}
	defer resp.Body.Close()
	if resp.StatusCode/100 != 2 {
		raw, _ := io.ReadAll(io.LimitReader(resp.Body, 16<<10))
		e := &Error{Status: resp.StatusCode}
		var parsed struct {
			Errors []struct {
				Code   string `json:"code"`
				Title  string `json:"title"`
				Detail string `json:"detail"`
			} `json:"errors"`
		}
		if json.Unmarshal(raw, &parsed) == nil && len(parsed.Errors) > 0 {
			first := parsed.Errors[0]
			e.Code, e.Title, e.Detail = short(first.Code), short(first.Title), short(first.Detail)
		}
		return nil, e
	}
	out, err := io.ReadAll(io.LimitReader(resp.Body, max))
	if err != nil {
		return nil, fmt.Errorf("app store connect: read %s: %w", path, err)
	}
	return out, nil
}

func short(s string) string {
	s = strings.Join(strings.Fields(s), " ")
	if len(s) > 200 {
		s = s[:200]
	}
	return s
}

type resource struct {
	ID         string          `json:"id"`
	Type       string          `json:"type"`
	Attributes json.RawMessage `json:"attributes"`
}

type listResponse struct {
	Data  []resource `json:"data"`
	Links struct {
		Next string `json:"next"`
	} `json:"links"`
}

// list follows next links, up to 20 pages.
func (c *Client) list(ctx context.Context, path string, query url.Values) ([]resource, error) {
	var out []resource
	next, q := path, query
	for range 20 {
		raw, err := c.do(ctx, http.MethodGet, next, q, nil, 4<<20)
		if err != nil {
			return nil, err
		}
		var page listResponse
		if err := json.Unmarshal(raw, &page); err != nil {
			return nil, fmt.Errorf("app store connect: decode %s: %w", path, err)
		}
		out = append(out, page.Data...)
		if page.Links.Next == "" {
			return out, nil
		}
		if !strings.HasPrefix(page.Links.Next, c.opts.BaseURL+"/") {
			return nil, fmt.Errorf("app store connect: unexpected next link for %s", path)
		}
		next, q = page.Links.Next, nil
	}
	return out, nil
}

// FindSubscription returns the ID of the subscription with productID in
// any of the app's subscription groups.
func (c *Client) FindSubscription(ctx context.Context, appID, productID string) (string, error) {
	groups, err := c.list(ctx, "/v1/apps/"+url.PathEscape(appID)+"/subscriptionGroups", url.Values{"limit": {"200"}})
	if err != nil {
		return "", err
	}
	for _, g := range groups {
		subs, err := c.list(ctx, "/v1/subscriptionGroups/"+url.PathEscape(g.ID)+"/subscriptions",
			url.Values{"filter[productId]": {productID}, "limit": {"200"}})
		if err != nil {
			return "", err
		}
		for _, s := range subs {
			var a struct {
				ProductID string `json:"productId"`
			}
			_ = json.Unmarshal(s.Attributes, &a)
			if a.ProductID == productID {
				return s.ID, nil
			}
		}
	}
	return "", fmt.Errorf("app store connect: no subscription %q in app %s", productID, appID)
}

// FindOfferCode returns the ID of the subscription's offer code named name
// (its reference name).
func (c *Client) FindOfferCode(ctx context.Context, subscriptionID, name string) (string, error) {
	offers, err := c.list(ctx, "/v1/subscriptions/"+url.PathEscape(subscriptionID)+"/offerCodes", url.Values{"limit": {"200"}})
	if err != nil {
		return "", err
	}
	for _, o := range offers {
		var a struct {
			Name string `json:"name"`
		}
		_ = json.Unmarshal(o.Attributes, &a)
		if strings.EqualFold(strings.TrimSpace(a.Name), strings.TrimSpace(name)) {
			return o.ID, nil
		}
	}
	return "", fmt.Errorf("app store connect: no offer code named %q on subscription %s", name, subscriptionID)
}

// OneTimeUseBatch is a batch of one-time-use codes.
type OneTimeUseBatch struct {
	ID             string
	NumberOfCodes  int
	CreatedDate    time.Time
	ExpirationDate string // YYYY-MM-DD
	Active         bool
	Environment    string // PRODUCTION or SANDBOX
}

type batchAttributes struct {
	NumberOfCodes  int    `json:"numberOfCodes"`
	CreatedDate    string `json:"createdDate"`
	ExpirationDate string `json:"expirationDate"`
	Active         bool   `json:"active"`
	Environment    string `json:"environment"`
}

func batchFrom(r resource) OneTimeUseBatch {
	var a batchAttributes
	_ = json.Unmarshal(r.Attributes, &a)
	env := a.Environment
	if env == "" {
		env = "PRODUCTION"
	}
	return OneTimeUseBatch{
		ID: r.ID, NumberOfCodes: a.NumberOfCodes, CreatedDate: parseDateTime(a.CreatedDate),
		ExpirationDate: a.ExpirationDate, Active: a.Active, Environment: env,
	}
}

// parseDateTime reads Apple's date-times, which come with or without
// fractions and with "+0000" or "+00:00" zones. Zero if unreadable.
func parseDateTime(s string) time.Time {
	for _, layout := range []string{time.RFC3339Nano, "2006-01-02T15:04:05.000-0700", "2006-01-02T15:04:05-0700"} {
		if t, err := time.Parse(layout, s); err == nil {
			return t.UTC()
		}
	}
	return time.Time{}
}

// Batches lists the offer code's one-time-use batches.
func (c *Client) Batches(ctx context.Context, offerCodeID string) ([]OneTimeUseBatch, error) {
	rs, err := c.list(ctx, "/v1/subscriptionOfferCodes/"+url.PathEscape(offerCodeID)+"/oneTimeUseCodes", url.Values{"limit": {"200"}})
	if err != nil {
		return nil, err
	}
	out := make([]OneTimeUseBatch, 0, len(rs))
	for _, r := range rs {
		out = append(out, batchFrom(r))
	}
	return out, nil
}

// CreateBatch makes n production one-time-use codes on the offer code,
// expiring on expires (YYYY-MM-DD).
func (c *Client) CreateBatch(ctx context.Context, offerCodeID string, n int, expires string) (OneTimeUseBatch, error) {
	body := map[string]any{"data": map[string]any{
		"type": "subscriptionOfferCodeOneTimeUseCodes",
		"attributes": map[string]any{
			"numberOfCodes": n, "expirationDate": expires, "environment": "PRODUCTION",
		},
		"relationships": map[string]any{"offerCode": map[string]any{
			"data": map[string]any{"type": "subscriptionOfferCodes", "id": offerCodeID},
		}},
	}}
	raw, err := c.do(ctx, http.MethodPost, "/v1/subscriptionOfferCodeOneTimeUseCodes", nil, body, 1<<20)
	if err != nil {
		return OneTimeUseBatch{}, err
	}
	var resp struct {
		Data resource `json:"data"`
	}
	if err := json.Unmarshal(raw, &resp); err != nil || resp.Data.ID == "" {
		return OneTimeUseBatch{}, errors.New("app store connect: unreadable answer to making a batch")
	}
	return batchFrom(resp.Data), nil
}

// Values returns the batch's codes as Apple's CSV. A secret: never log it.
func (c *Client) Values(ctx context.Context, batchID string) (string, error) {
	raw, err := c.do(ctx, http.MethodGet, "/v1/subscriptionOfferCodeOneTimeUseCodes/"+url.PathEscape(batchID)+"/values", nil, nil, 64<<20)
	if err != nil {
		return "", err
	}
	return string(raw), nil
}
