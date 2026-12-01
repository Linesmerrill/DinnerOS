package catalog

import (
	"context"
	"log/slog"
	"strings"
	"time"

	"go.mongodb.org/mongo-driver/v2/bson"
	"go.mongodb.org/mongo-driver/v2/mongo"
	"go.mongodb.org/mongo-driver/v2/mongo/options"

	"github.com/Linesmerrill/DinnerOS/api/internal/platform/mongodb"
)

// The explicit-image check (build 124, Merrill's decision): every photo in
// Shared Recipes, whether a member uploaded it or picked it from Google
// Images, is checked before anyone else sees it. Until a photo has passed,
// the shared copy shows placeholder art (fail-closed): no key, a check that
// failed, and a photo not reached yet all look the same. A flagged photo also
// goes on the operators' report list and is emailed like a report.
//
// The household's own recipe always shows its own photo; only the shared
// copy waits.

// Photo check statuses.
const (
	// PhotoPending waits for a check: a new or changed photo, or one queued
	// by the migration for recipes shared before the check existed.
	PhotoPending = "pending"
	// PhotoPassed may be shown.
	PhotoPassed = "passed"
	// PhotoFlagged is never shown; the recipe is on the report list.
	PhotoFlagged = "flagged"
)

// PhotoCheck is the check of one photo, kept on its catalog entry.
type PhotoCheck struct {
	// ImageURL is the photo this result is for. A result for any other photo
	// says nothing about the entry's current one.
	ImageURL string
	Status   string
	// Detail is why: the likelihoods a flag was raised on, or the last
	// error while it is still pending.
	Detail string
	// Attempts counts checks that failed to give an answer; RetryAt is the
	// earliest the next one runs.
	Attempts  int
	RetryAt   time.Time
	CheckedAt time.Time
}

// MaxPhotoCheckAttempts is how many failed checks a photo gets before it
// stays as placeholder art for an operator to look at.
const MaxPhotoCheckAttempts = 5

// PhotoFlaggedReason is the reason on the report a flagged photo files.
const PhotoFlaggedReason = "photo flagged by the explicit-image check"

// SystemHouseholdID files the reports nobody in a household made: a flagged
// photo's. No real household has the zero ID, and those reports never count
// toward hiding a recipe for everyone.
var SystemHouseholdID = bson.NilObjectID.Hex()

// ShownImage is the photo Shared Recipes may show for e: its own, once that
// photo has passed the explicit-image check, else none (placeholder art).
func ShownImage(e Recipe) string {
	url := strings.TrimSpace(e.Content.ImageURL)
	if url == "" || e.PhotoCheck.Status != PhotoPassed || e.PhotoCheck.ImageURL != e.Content.ImageURL {
		return ""
	}
	return url
}

// PhotoVerdict is a checker's answer for one photo.
type PhotoVerdict struct {
	Flagged bool
	// Detail names what was seen ("adult LIKELY, racy POSSIBLE").
	Detail string
}

// PhotoChecker checks one photo for explicit content. VisionChecker is the
// real one; FakePhotoChecker stands in for tests and the local APIs.
type PhotoChecker interface {
	Check(ctx context.Context, imageURL string) (PhotoVerdict, error)
}

// QAExplicitMarker in a photo's address makes FakePhotoChecker flag it.
const QAExplicitMarker = "qa-explicit"

// FakePhotoChecker flags any photo whose address contains QAExplicitMarker
// and passes the rest, without a network. The local QA APIs use it when no
// GOOGLE_VISION_API_KEY is set, so the UI tests can show a flagged photo.
type FakePhotoChecker struct{}

// Check implements PhotoChecker.
func (FakePhotoChecker) Check(_ context.Context, imageURL string) (PhotoVerdict, error) {
	if strings.Contains(strings.ToLower(imageURL), QAExplicitMarker) {
		return PhotoVerdict{Flagged: true, Detail: "test photo marked " + QAExplicitMarker}, nil
	}
	return PhotoVerdict{}, nil
}

// PhotoCheckOptions turns on the explicit-image check.
type PhotoCheckOptions struct {
	// Checker is required; without one no photo is checked and every shared
	// photo shows as placeholder art.
	Checker PhotoChecker
	// Every is the least time between two checks, so a backfill can't run
	// past the checker's quota. Zero checks as fast as it can.
	Every time.Duration
	// Tick is how often the worker looks for queued photos when nothing
	// nudged it. Defaults to a minute.
	Tick time.Duration
	// Alerts emails AlertTo about each flagged photo, the way reports are.
	Alerts  ReportAlerter
	AlertTo string
	Logger  *slog.Logger
}

type photoChecks struct {
	opts  PhotoCheckOptions
	nudge chan struct{}
	log   *slog.Logger
}

// WithPhotoChecks turns on the explicit-image check and returns s. Call
// RunPhotoChecks to start checking.
func (s *Service) WithPhotoChecks(o PhotoCheckOptions) *Service {
	if o.Checker == nil {
		return s
	}
	if o.Tick <= 0 {
		o.Tick = time.Minute
	}
	log := o.Logger
	if log == nil {
		log = slog.New(slog.DiscardHandler)
	}
	s.photos = &photoChecks{opts: o, nudge: make(chan struct{}, 1), log: log}
	return s
}

// nudgePhotoChecks wakes the worker without waiting for it.
func (s *Service) nudgePhotoChecks() {
	if s.photos == nil {
		return
	}
	select {
	case s.photos.nudge <- struct{}{}:
	default:
	}
}

// photoCheckBatch is how many queued photos one pass reads.
const photoCheckBatch = 25

// RunPhotoChecks checks queued photos until ctx ends: when a share nudges
// it, and every Tick for retries and the migration's queue. It returns at
// once when the check is off.
func (s *Service) RunPhotoChecks(ctx context.Context) {
	if s.photos == nil {
		return
	}
	ticker := time.NewTicker(s.photos.opts.Tick)
	defer ticker.Stop()
	for {
		for {
			n, err := s.CheckQueuedPhotos(ctx, photoCheckBatch)
			if err != nil && ctx.Err() == nil {
				s.photos.log.WarnContext(ctx, "shared recipe photo check pass failed", "error", err)
			}
			if err != nil || n < photoCheckBatch {
				break
			}
		}
		select {
		case <-ctx.Done():
			return
		case <-s.photos.nudge:
		case <-ticker.C:
		}
	}
}

// CheckQueuedPhotos checks up to limit queued photos, one at a time and no
// faster than Every, and returns how many it read.
func (s *Service) CheckQueuedPhotos(ctx context.Context, limit int) (int, error) {
	if s.photos == nil {
		return 0, nil
	}
	queued, err := s.store.QueuedPhotoChecks(ctx, s.now().UTC(), limit)
	if err != nil {
		return 0, err
	}
	for i, e := range queued {
		if i > 0 && s.photos.opts.Every > 0 {
			select {
			case <-ctx.Done():
				return i, ctx.Err()
			case <-time.After(s.photos.opts.Every):
			}
		}
		if err := s.checkPhoto(ctx, e); err != nil {
			return i + 1, err
		}
	}
	return len(queued), nil
}

// checkPhoto checks e's photo and stores the answer. A checker error keeps
// it queued, later each time; only a store error is returned.
func (s *Service) checkPhoto(ctx context.Context, e Recipe) error {
	now := s.now().UTC()
	url := e.Content.ImageURL
	verdict, err := s.photos.opts.Checker.Check(ctx, url)
	if err != nil {
		if ctx.Err() != nil {
			return ctx.Err()
		}
		attempts := e.PhotoCheck.Attempts + 1
		check := PhotoCheck{
			ImageURL: url, Status: PhotoPending, Detail: truncate(err.Error(), 300), Attempts: attempts,
			RetryAt: now.Add(time.Duration(attempts*attempts) * time.Minute),
		}
		s.photos.log.WarnContext(ctx, "shared recipe photo check failed", "catalogRecipeId", e.ID, "attempt", attempts, "error", err)
		_, serr := s.store.SavePhotoCheck(ctx, e.ID, check)
		return serr
	}
	check := PhotoCheck{ImageURL: url, Status: PhotoPassed, Detail: verdict.Detail, CheckedAt: now}
	if verdict.Flagged {
		check.Status = PhotoFlagged
	}
	saved, err := s.store.SavePhotoCheck(ctx, e.ID, check)
	if err != nil || !saved || !verdict.Flagged {
		// Not saved: the photo changed while it was checked, and the new
		// one is queued in its place.
		return err
	}
	s.photos.log.WarnContext(ctx, "shared recipe photo flagged", "catalogRecipeId", e.ID, "detail", verdict.Detail)
	s.reportFlaggedPhoto(ctx, e, verdict)
	return nil
}

// reportFlaggedPhoto puts a flagged photo's recipe on the operators' report
// list and emails them. Either failing is logged: the photo is already kept
// off Shared Recipes.
func (s *Service) reportFlaggedPhoto(ctx context.Context, e Recipe, v PhotoVerdict) {
	if s.reports != nil {
		r := Report{CatalogID: e.ID, HouseholdID: SystemHouseholdID, Reason: PhotoFlaggedReason, Note: v.Detail, At: s.now().UTC()}
		if _, err := s.reports.Add(ctx, r); err != nil {
			s.photos.log.ErrorContext(ctx, "filing a flagged photo's report failed", "catalogRecipeId", e.ID, "error", err)
		}
	}
	o := s.photos.opts
	if o.Alerts == nil || o.AlertTo == "" {
		return
	}
	name, households := s.reportSummary(ctx, e.ID)
	text := ReportAlertText(e.ID, name, PhotoFlaggedReason, v.Detail, households)
	actx, cancel := context.WithTimeout(context.WithoutCancel(ctx), alertTimeout)
	defer cancel()
	if err := o.Alerts.SendPlain(actx, o.AlertTo, PhotoFlaggedAlertSubject, text); err != nil {
		s.photos.log.ErrorContext(ctx, "flagged photo alert email failed", "catalogRecipeId", e.ID, "error", err)
	}
}

// PhotoFlaggedAlertSubject is the subject of a flagged photo's email.
const PhotoFlaggedAlertSubject = "A shared recipe photo was flagged"

// keepPhoto lets an operator's Keep show a photo the check flagged: they
// have looked at it.
func (s *Service) keepPhoto(ctx context.Context, e Recipe) error {
	if e.PhotoCheck.Status != PhotoFlagged || e.PhotoCheck.ImageURL != e.Content.ImageURL {
		return nil
	}
	check := e.PhotoCheck
	check.Status, check.Detail, check.CheckedAt = PhotoPassed, "kept by an operator after the check flagged it", s.now().UTC()
	_, err := s.store.SavePhotoCheck(ctx, e.ID, check)
	return err
}

func truncate(s string, n int) string {
	if r := []rune(s); len(r) > n {
		return string(r[:n])
	}
	return s
}

// --- MongoDB --------------------------------------------------------------------

type photoCheckDoc struct {
	ImageURL  string    `bson:"imageUrl"`
	Status    string    `bson:"status"`
	Detail    string    `bson:"detail,omitempty"`
	Attempts  int       `bson:"attempts,omitempty"`
	RetryAt   time.Time `bson:"retryAt,omitempty"`
	CheckedAt time.Time `bson:"checkedAt,omitempty"`
}

func (d *photoCheckDoc) toCheck() PhotoCheck {
	if d == nil {
		return PhotoCheck{}
	}
	out := PhotoCheck{ImageURL: d.ImageURL, Status: d.Status, Detail: d.Detail, Attempts: d.Attempts}
	if !d.RetryAt.IsZero() {
		out.RetryAt = d.RetryAt.UTC()
	}
	if !d.CheckedAt.IsZero() {
		out.CheckedAt = d.CheckedAt.UTC()
	}
	return out
}

// photoCheckOnWrite is the photoCheck an Upsert stage sets: the stored one
// while the photo is the same, a pending one for a new photo, and none for
// no photo.
func photoCheckOnWrite(imageURL string) any {
	if strings.TrimSpace(imageURL) == "" {
		return "$$REMOVE"
	}
	return bson.D{{Key: "$cond", Value: bson.A{
		bson.D{{Key: "$eq", Value: bson.A{"$photoCheck.imageUrl", imageURL}}},
		"$photoCheck",
		bson.D{{Key: "imageUrl", Value: imageURL}, {Key: "status", Value: PhotoPending}},
	}}}
}

// PhotoCheckIndexes returns the index the photo check worker reads queued
// photos with.
func PhotoCheckIndexes() []mongodb.IndexSet {
	return []mongodb.IndexSet{{Collection: RecipesCollection, Indexes: []mongo.IndexModel{{
		Keys: bson.D{{Key: "photoCheck.status", Value: 1}, {Key: "photoCheck.retryAt", Value: 1}},
		Options: options.Index().SetName("photoCheck_queue").
			SetPartialFilterExpression(bson.D{{Key: "photoCheck.status", Value: PhotoPending}}),
	}}}}
}

// QueuePhotoChecksFilter matches the entries with a photo and no check yet:
// what the backfill migration queues.
func QueuePhotoChecksFilter() bson.D {
	return bson.D{
		{Key: "imageUrl", Value: bson.D{{Key: "$type", Value: "string"}, {Key: "$ne", Value: ""}}},
		{Key: "photoCheck", Value: bson.D{{Key: "$exists", Value: false}}},
	}
}

// QueuePhotoChecksUpdate queues a matched entry's photo for a check.
func QueuePhotoChecksUpdate() mongo.Pipeline {
	return mongo.Pipeline{bson.D{{Key: "$set", Value: bson.D{{Key: "photoCheck", Value: bson.D{
		{Key: "imageUrl", Value: "$imageUrl"}, {Key: "status", Value: PhotoPending},
	}}}}}}
}

// QueuedPhotoChecks implements Store: pending checks due by now, fewest
// attempts first.
func (s *MongoStore) QueuedPhotoChecks(ctx context.Context, now time.Time, limit int) ([]Recipe, error) {
	if limit <= 0 {
		return nil, nil
	}
	cur, err := s.entries.Find(ctx, bson.D{
		{Key: "photoCheck.status", Value: PhotoPending},
		{Key: "imageUrl", Value: bson.D{{Key: "$type", Value: "string"}, {Key: "$ne", Value: ""}}},
		{Key: "photoCheck.attempts", Value: bson.D{{Key: "$not", Value: bson.D{{Key: "$gte", Value: MaxPhotoCheckAttempts}}}}},
		{Key: "$or", Value: bson.A{
			bson.D{{Key: "photoCheck.retryAt", Value: bson.D{{Key: "$exists", Value: false}}}},
			bson.D{{Key: "photoCheck.retryAt", Value: bson.D{{Key: "$lte", Value: now}}}},
		}},
	}, options.Find().
		SetSort(bson.D{{Key: "photoCheck.attempts", Value: 1}, {Key: "_id", Value: 1}}).
		SetLimit(int64(limit)).
		SetProjection(bson.D{{Key: "imageUrl", Value: 1}, {Key: "name", Value: 1}, {Key: "photoCheck", Value: 1},
			{Key: "catalogKey", Value: 1}, {Key: "source", Value: 1}}))
	if err != nil {
		return nil, translate(err)
	}
	var docs []entryDoc
	if err := cur.All(ctx, &docs); err != nil {
		return nil, translate(err)
	}
	out := make([]Recipe, 0, len(docs))
	for _, d := range docs {
		out = append(out, d.toRecipe())
	}
	return out, nil
}

// SavePhotoCheck implements Store: it stores check on the entry while the
// entry's photo is still check.ImageURL, and reports whether it did.
func (s *MongoStore) SavePhotoCheck(ctx context.Context, id string, check PhotoCheck) (bool, error) {
	oid, err := mongodb.ParseID(id)
	if err != nil {
		return false, ErrNotFound
	}
	doc := photoCheckDoc(check)
	res, err := s.entries.UpdateOne(ctx,
		bson.D{{Key: "_id", Value: oid}, {Key: "imageUrl", Value: check.ImageURL}},
		bson.D{{Key: "$set", Value: bson.D{{Key: "photoCheck", Value: doc}}}})
	if err != nil {
		return false, translate(err)
	}
	return res.MatchedCount > 0, nil
}
