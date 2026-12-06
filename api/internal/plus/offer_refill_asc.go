package plus

import (
	"context"
	"sync"
	"time"

	"github.com/Linesmerrill/DinnerOS/api/internal/appstoreconnect"
)

// AppStoreOfferCodes is the OfferCodeMaker on App Store Connect: the offer
// named OfferName on the subscription ProductID of the app AppID. It finds
// the offer once and never makes one.
type AppStoreOfferCodes struct {
	Client    *appstoreconnect.Client
	AppID     string
	ProductID string
	OfferName string

	mu      sync.Mutex
	offerID string
}

var _ OfferCodeMaker = (*AppStoreOfferCodes)(nil)

func (a *AppStoreOfferCodes) offer(ctx context.Context) (string, error) {
	a.mu.Lock()
	defer a.mu.Unlock()
	if a.offerID != "" {
		return a.offerID, nil
	}
	sub, err := a.Client.FindSubscription(ctx, a.AppID, a.ProductID)
	if err != nil {
		return "", err
	}
	id, err := a.Client.FindOfferCode(ctx, sub, a.OfferName)
	if err != nil {
		return "", err
	}
	a.offerID = id
	return id, nil
}

func appleBatch(b appstoreconnect.OneTimeUseBatch) AppleBatch {
	expires, _ := time.Parse(time.DateOnly, b.ExpirationDate)
	return AppleBatch{
		ID: b.ID, Codes: b.NumberOfCodes, CreatedAt: b.CreatedDate, ExpiresAt: expires.UTC(),
		Active: b.Active, Production: b.Environment == "PRODUCTION",
	}
}

// Batches implements OfferCodeMaker.
func (a *AppStoreOfferCodes) Batches(ctx context.Context) ([]AppleBatch, error) {
	id, err := a.offer(ctx)
	if err != nil {
		return nil, err
	}
	got, err := a.Client.Batches(ctx, id)
	if err != nil {
		return nil, err
	}
	out := make([]AppleBatch, 0, len(got))
	for _, b := range got {
		out = append(out, appleBatch(b))
	}
	return out, nil
}

// CreateBatch implements OfferCodeMaker.
func (a *AppStoreOfferCodes) CreateBatch(ctx context.Context, n int, expires time.Time) (AppleBatch, error) {
	id, err := a.offer(ctx)
	if err != nil {
		return AppleBatch{}, err
	}
	b, err := a.Client.CreateBatch(ctx, id, n, expires.UTC().Format(time.DateOnly))
	if err != nil {
		return AppleBatch{}, err
	}
	out := appleBatch(b)
	if out.ExpiresAt.IsZero() {
		out.ExpiresAt = expires.UTC()
	}
	return out, nil
}

// Values implements OfferCodeMaker.
func (a *AppStoreOfferCodes) Values(ctx context.Context, batchID string) (string, error) {
	return a.Client.Values(ctx, batchID)
}
