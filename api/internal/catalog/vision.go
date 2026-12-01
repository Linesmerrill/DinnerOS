package catalog

import (
	"bytes"
	"context"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"strings"
	"time"
)

// VisionChecker is the explicit-image check through Google Cloud Vision's
// SafeSearch detection (images:annotate with SAFE_SEARCH_DETECTION), keyed by
// GOOGLE_VISION_API_KEY. It downloads the photo itself and sends the bytes,
// so Google never has to reach the photo's address.
//
// A photo is flagged when adult or violence is LIKELY or VERY_LIKELY, or racy
// is VERY_LIKELY (Merrill, build 124).
type VisionChecker struct {
	APIKey string
	// Endpoint defaults to DefaultVisionEndpoint; tests point it elsewhere.
	Endpoint string
	// HTTP fetches the photo and calls Vision. Defaults to a client with a
	// 30 second timeout.
	HTTP *http.Client
}

// DefaultVisionEndpoint is Cloud Vision's annotate method.
const DefaultVisionEndpoint = "https://vision.googleapis.com/v1/images:annotate"

// MaxVisionPhotoBytes is the largest photo sent to Vision: its JSON requests
// are limited to 10 MB, and base64 adds a third.
const MaxVisionPhotoBytes = 7 << 20

var _ PhotoChecker = (*VisionChecker)(nil)

// SafeSearch is Vision's safeSearchAnnotation: one likelihood per category,
// UNKNOWN, VERY_UNLIKELY, UNLIKELY, POSSIBLE, LIKELY or VERY_LIKELY.
type SafeSearch struct {
	Adult    string `json:"adult"`
	Spoof    string `json:"spoof"`
	Medical  string `json:"medical"`
	Violence string `json:"violence"`
	Racy     string `json:"racy"`
}

// Verdict applies the flagging rule to Vision's answer.
func (a SafeSearch) Verdict() PhotoVerdict {
	likely := func(v string) bool { return v == "LIKELY" || v == "VERY_LIKELY" }
	flagged := likely(a.Adult) || likely(a.Violence) || a.Racy == "VERY_LIKELY"
	detail := fmt.Sprintf("adult %s, violence %s, racy %s", orUnknown(a.Adult), orUnknown(a.Violence), orUnknown(a.Racy))
	return PhotoVerdict{Flagged: flagged, Detail: detail}
}

func orUnknown(v string) string {
	if v == "" {
		return "UNKNOWN"
	}
	return v
}

// Check implements PhotoChecker.
func (c *VisionChecker) Check(ctx context.Context, imageURL string) (PhotoVerdict, error) {
	if strings.TrimSpace(c.APIKey) == "" {
		return PhotoVerdict{}, errors.New("vision: no API key")
	}
	photo, err := c.download(ctx, imageURL)
	if err != nil {
		return PhotoVerdict{}, err
	}
	body, err := json.Marshal(map[string]any{"requests": []any{map[string]any{
		"image":    map[string]string{"content": base64.StdEncoding.EncodeToString(photo)},
		"features": []any{map[string]string{"type": "SAFE_SEARCH_DETECTION"}},
	}}})
	if err != nil {
		return PhotoVerdict{}, err
	}
	endpoint := c.Endpoint
	if endpoint == "" {
		endpoint = DefaultVisionEndpoint
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, endpoint+"?key="+url.QueryEscape(c.APIKey), bytes.NewReader(body))
	if err != nil {
		return PhotoVerdict{}, err
	}
	req.Header.Set("Content-Type", "application/json")
	res, err := c.client().Do(req)
	if err != nil {
		// The error names the request URL, and with it the key.
		return PhotoVerdict{}, errors.New("vision: request failed")
	}
	defer func() { _ = res.Body.Close() }()
	raw, err := io.ReadAll(io.LimitReader(res.Body, 1<<20))
	if err != nil {
		return PhotoVerdict{}, fmt.Errorf("vision: read answer: %w", err)
	}
	if res.StatusCode != http.StatusOK {
		return PhotoVerdict{}, fmt.Errorf("vision: status %d: %s", res.StatusCode, truncate(strings.TrimSpace(string(raw)), 200))
	}
	var out struct {
		Responses []struct {
			SafeSearch *SafeSearch `json:"safeSearchAnnotation"`
			Error      *struct {
				Message string `json:"message"`
			} `json:"error"`
		} `json:"responses"`
	}
	if err := json.Unmarshal(raw, &out); err != nil {
		return PhotoVerdict{}, fmt.Errorf("vision: decode answer: %w", err)
	}
	if len(out.Responses) == 0 {
		return PhotoVerdict{}, errors.New("vision: empty answer")
	}
	r := out.Responses[0]
	if r.Error != nil {
		return PhotoVerdict{}, fmt.Errorf("vision: %s", r.Error.Message)
	}
	if r.SafeSearch == nil {
		return PhotoVerdict{}, errors.New("vision: no SafeSearch answer")
	}
	return r.SafeSearch.Verdict(), nil
}

func (c *VisionChecker) download(ctx context.Context, imageURL string) ([]byte, error) {
	u, err := url.Parse(imageURL)
	// Only https: shared photos are served over it, and the worker should
	// never be pointed at a plain-http address inside a network.
	if err != nil || u.Scheme != "https" || u.Host == "" {
		return nil, fmt.Errorf("vision: %q is not an https address", truncate(imageURL, 100))
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, imageURL, nil)
	if err != nil {
		return nil, err
	}
	req.Header.Set("Accept", "image/*")
	res, err := c.client().Do(req)
	if err != nil {
		return nil, fmt.Errorf("vision: get photo: %w", err)
	}
	defer func() { _ = res.Body.Close() }()
	if res.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("vision: get photo: status %d", res.StatusCode)
	}
	photo, err := io.ReadAll(io.LimitReader(res.Body, MaxVisionPhotoBytes+1))
	if err != nil {
		return nil, fmt.Errorf("vision: get photo: %w", err)
	}
	if len(photo) > MaxVisionPhotoBytes {
		return nil, errors.New("vision: photo is too large to check")
	}
	if len(photo) == 0 {
		return nil, errors.New("vision: photo is empty")
	}
	return photo, nil
}

func (c *VisionChecker) client() *http.Client {
	if c.HTTP != nil {
		return c.HTTP
	}
	return &http.Client{Timeout: 30 * time.Second}
}
