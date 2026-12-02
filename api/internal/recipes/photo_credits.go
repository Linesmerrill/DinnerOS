package recipes

import (
	"context"
	"errors"
	"fmt"
	"net/url"
	"strings"
)

// Photo credits (decisions 705, 759). Until build 124 a member could pick a
// photo from Unsplash's search; the photo was hotlinked from Unsplash, as its
// API guidelines ask, and its photographer was kept by the photo's address.
// The search is gone (a picked web photo is now uploaded like a library
// photo), but recipes that already show an Unsplash photo keep it and its
// credit, and the App Review account's seed recipes still use credited
// Unsplash photos.

// PhotoCreditsCollection holds who took each Unsplash photo, by its address.
const PhotoCreditsCollection = "recipe_photo_credits"

const (
	// unsplashImageHost is the only outside host a recipe photo may live on.
	unsplashImageHost = "images.unsplash.com"
	// creditSourceName and creditSourceURL end a credit: "Photo by <name> on Unsplash".
	creditSourceName = "Unsplash"
	creditSourceURL  = "https://unsplash.com/?utm_medium=referral&utm_source=dinneros"
)

// ImageCredit names who took a photo, for "Photo by <name> on Unsplash".
type ImageCredit struct {
	// Name is the photographer's name.
	Name string
	// ProfileURL is the photographer's page, tagged as a referral from DinnerOS.
	ProfileURL string
}

// PhotoCreditStore keeps the credit for a photo, by the photo's address.
type PhotoCreditStore interface {
	SavePhotoCredit(ctx context.Context, imageURL string, c ImageCredit) error
	// PhotoCredit answers ok=false when no credit is kept for imageURL.
	PhotoCredit(ctx context.Context, imageURL string) (ImageCredit, bool, error)
}

// WithPhotoCredits keeps and reads photo credits and returns s.
func (s *Service) WithPhotoCredits(c PhotoCreditStore) *Service {
	s.photoCredits = c
	return s
}

// KeepPhotoCredit keeps who took a photo hotlinked from Unsplash that the
// server chose itself (the App Review account's recipes).
func (s *Service) KeepPhotoCredit(ctx context.Context, imageURL string, c ImageCredit) error {
	if s.photoCredits == nil {
		return errors.New("recipes: photo credits are not wired")
	}
	if !IsUnsplashImageURL(imageURL) || strings.TrimSpace(c.Name) == "" {
		return fmt.Errorf("recipes: %q is not an Unsplash photo with a photographer", imageURL)
	}
	return s.photoCredits.SavePhotoCredit(ctx, imageURL, c)
}

// PhotoCredit is who to credit for a recipe's photo, or nil when it is the
// household's own or has no kept credit.
func (s *Service) PhotoCredit(ctx context.Context, imageURL string) *ImageCredit {
	if s.photoCredits == nil || !IsUnsplashImageURL(imageURL) {
		return nil
	}
	c, ok, err := s.photoCredits.PhotoCredit(ctx, imageURL)
	if err != nil || !ok {
		return nil
	}
	return &c
}

// IsUnsplashImageURL reports whether raw is an https address on Unsplash's
// image host: a photo picked before build 124, or a review account photo.
func IsUnsplashImageURL(raw string) bool {
	parsed, err := url.Parse(raw)
	return err == nil && parsed.Scheme == "https" && parsed.User == nil &&
		strings.EqualFold(parsed.Host, unsplashImageHost) && parsed.Path != "" && parsed.Path != "/"
}

// IsPickablePhotoURL reports whether a recipe may keep raw as its photo: the
// household's own upload, or a photo hotlinked from Unsplash before build 124
// (kept so an edit that leaves the photo alone still saves).
func IsPickablePhotoURL(raw string) bool {
	return IsOwnPhotoURL(raw) || IsUnsplashImageURL(raw)
}

// ImageCreditResponse says who took a recipe's photo: "Photo by <name> on
// <sourceName>", each linked.
type ImageCreditResponse struct {
	Name       string `json:"name"`
	ProfileURL string `json:"profileUrl"`
	SourceName string `json:"sourceName"`
	SourceURL  string `json:"sourceUrl"`
}

// NewImageCreditResponse is the wire form of c, or nil.
func NewImageCreditResponse(c *ImageCredit) *ImageCreditResponse {
	if c == nil {
		return nil
	}
	return &ImageCreditResponse{Name: c.Name, ProfileURL: c.ProfileURL, SourceName: creditSourceName, SourceURL: creditSourceURL}
}

// creditPhoto fills in who took the recipe's photo when it is a credited
// Unsplash photo.
func (h *Handler) creditPhoto(ctx context.Context, resp *RecipeResponse) {
	resp.ImageCredit = NewImageCreditResponse(h.opts.Service.PhotoCredit(ctx, resp.ImageURL))
}
