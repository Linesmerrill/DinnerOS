package plus

import (
	"context"
	"errors"
	"fmt"
	"time"

	"go.mongodb.org/mongo-driver/v2/bson"
	"go.mongodb.org/mongo-driver/v2/mongo"
	"go.mongodb.org/mongo-driver/v2/mongo/options"

	"github.com/Linesmerrill/DinnerOS/api/internal/platform/mongodb"
)

// Collections for offer code free months (decision 755).
const (
	// OfferCodesCollection is the pool: one document per code Apple made.
	OfferCodesCollection = "plus_offer_codes"
	// FreeMonthsCollection is one document per month a household earned.
	FreeMonthsCollection = "plus_free_months"
	// OfferAlertsCollection remembers whether the run-dry email went out,
	// and when each daily alert last did.
	OfferAlertsCollection = "plus_offer_code_alerts"
	// OfferBatchesCollection is one document per Apple batch the API made
	// or imported (decision 772). Never a code.
	OfferBatchesCollection = "plus_offer_code_batches"
)

// Code states in the pool.
const (
	codeAvailable = "available"
	codeGiven     = "given"
	codeRedeemed  = "redeemed"
	// codeExpired is a given code that ran out before it was redeemed.
	codeExpired = "expired"
	// codeDeleted was given to a household that was deleted after seeing it.
	codeDeleted = "deleted"
)

// OfferCodeIndexes returns the indexes the offer code store relies on.
func OfferCodeIndexes() []mongodb.IndexSet {
	exists := func(field string) bson.D {
		return bson.D{{Key: field, Value: bson.D{{Key: "$exists", Value: true}}}}
	}
	return []mongodb.IndexSet{
		{Collection: OfferCodesCollection, Indexes: []mongo.IndexModel{
			{Keys: bson.D{{Key: "key", Value: 1}}, Options: options.Index().SetUnique(true).SetName("key_unique")},
			// One code per month, ever.
			{Keys: bson.D{{Key: "monthId", Value: 1}}, Options: options.Index().SetUnique(true).SetName("monthId_unique").
				SetPartialFilterExpression(exists("monthId"))},
			// Taking the soonest-ending available code.
			{Keys: bson.D{{Key: "state", Value: 1}, {Key: "expiresAt", Value: 1}}, Options: options.Index().SetName("state_expiresAt")},
			{Keys: bson.D{{Key: "householdId", Value: 1}}, Options: options.Index().SetName("householdId").
				SetPartialFilterExpression(exists("householdId"))},
			// One code per household per offer, ever (decision 772): Apple
			// takes only one. Set when a code is given; cleared when it ran
			// out unused or went back to the pool.
			{Keys: bson.D{{Key: "holderOffer", Value: 1}}, Options: options.Index().SetUnique(true).SetName("holderOffer_unique").
				SetPartialFilterExpression(exists("holderOffer"))},
		}},
		{Collection: FreeMonthsCollection, Indexes: []mongo.IndexModel{
			{Keys: bson.D{{Key: "key", Value: 1}}, Options: options.Index().SetUnique(true).SetName("key_unique")},
			{Keys: bson.D{{Key: "householdId", Value: 1}, {Key: "earnedAt", Value: 1}}, Options: options.Index().SetName("householdId_earnedAt")},
			{Keys: bson.D{{Key: "state", Value: 1}, {Key: "earnedAt", Value: 1}}, Options: options.Index().SetName("state_earnedAt")},
		}},
	}
}

// MongoOfferCodes is the MongoDB OfferCodeStore.
type MongoOfferCodes struct {
	codes, months, alerts, batches, referrals *mongo.Collection
}

var _ OfferCodeStore = (*MongoOfferCodes)(nil)

// NewMongoOfferCodes returns a store using db.
func NewMongoOfferCodes(db *mongo.Database) *MongoOfferCodes {
	return &MongoOfferCodes{
		codes: db.Collection(OfferCodesCollection), months: db.Collection(FreeMonthsCollection),
		alerts: db.Collection(OfferAlertsCollection), batches: db.Collection(OfferBatchesCollection),
		referrals: db.Collection(ReferralsCollection),
	}
}

type offerCodeDoc struct {
	ID  bson.ObjectID `bson:"_id,omitempty"`
	Key string        `bson:"key"`
	// Code is unset once it's redeemed or ran out; Key stays.
	Code       string    `bson:"code,omitempty"`
	Offer      string    `bson:"offer"`
	Batch      string    `bson:"batch"`
	ExpiresAt  time.Time `bson:"expiresAt"`
	ImportedAt time.Time `bson:"importedAt"`
	// RedeemableAt is when Apple takes the code; absent means at once.
	RedeemableAt *time.Time `bson:"redeemableAt,omitempty"`
	State        string     `bson:"state"`
	// HolderOffer is "<household>:<offer>" while a household holds or used
	// the code: unique, so a household never gets two from one offer.
	HolderOffer *string        `bson:"holderOffer,omitempty"`
	HouseholdID *bson.ObjectID `bson:"householdId,omitempty"`
	MonthID     *bson.ObjectID `bson:"monthId,omitempty"`
	GivenAt     *time.Time     `bson:"givenAt,omitempty"`
	RevealedAt  *time.Time     `bson:"revealedAt,omitempty"`
	RedeemedAt  *time.Time     `bson:"redeemedAt,omitempty"`
}

type freeMonthDoc struct {
	ID            bson.ObjectID  `bson:"_id,omitempty"`
	Key           string         `bson:"key"`
	HouseholdID   bson.ObjectID  `bson:"householdId"`
	ReferralID    string         `bson:"referralId"`
	Role          string         `bson:"role"`
	EarnedAt      time.Time      `bson:"earnedAt"`
	State         string         `bson:"state"`
	CodeID        *bson.ObjectID `bson:"codeId,omitempty"`
	GivenAt       *time.Time     `bson:"givenAt,omitempty"`
	CodeExpiresAt *time.Time     `bson:"codeExpiresAt,omitempty"`
	RevealedAt    *time.Time     `bson:"revealedAt,omitempty"`
	RedeemedAt    *time.Time     `bson:"redeemedAt,omitempty"`
	NotifiedAt    *time.Time     `bson:"notifiedAt,omitempty"`
}

func (d freeMonthDoc) month() FreeMonth {
	return FreeMonth{
		ID: d.ID.Hex(), HouseholdID: d.HouseholdID.Hex(), ReferralID: d.ReferralID, Role: d.Role,
		EarnedAt: d.EarnedAt.UTC(), State: FreeMonthState(d.State),
		GivenAt: timeOrZero(d.GivenAt), CodeExpiresAt: timeOrZero(d.CodeExpiresAt),
		RevealedAt: timeOrZero(d.RevealedAt), RedeemedAt: timeOrZero(d.RedeemedAt), NotifiedAt: timeOrZero(d.NotifiedAt),
	}
}

func (s *MongoOfferCodes) findMonths(ctx context.Context, filter bson.D, opts ...options.Lister[options.FindOptions]) ([]FreeMonth, error) {
	cur, err := s.months.Find(ctx, filter, opts...)
	if err != nil {
		return nil, fmt.Errorf("list free months: %w", err)
	}
	var docs []freeMonthDoc
	if err := cur.All(ctx, &docs); err != nil {
		return nil, fmt.Errorf("decode free months: %w", err)
	}
	out := make([]FreeMonth, 0, len(docs))
	for _, d := range docs {
		out = append(out, d.month())
	}
	return out, nil
}

// AddMonth implements OfferCodeStore with one upsert on the month's key.
func (s *MongoOfferCodes) AddMonth(ctx context.Context, m FreeMonth) (FreeMonth, error) {
	oid, err := mongodb.ParseID(m.HouseholdID)
	if err != nil {
		return FreeMonth{}, fmt.Errorf("plus: bad household id")
	}
	key := MonthKey(m.ReferralID, m.Role)
	_, err = s.months.UpdateOne(ctx, bson.D{{Key: "key", Value: key}}, bson.D{{Key: "$setOnInsert", Value: bson.D{
		{Key: "householdId", Value: oid}, {Key: "referralId", Value: m.ReferralID}, {Key: "role", Value: m.Role},
		{Key: "earnedAt", Value: m.EarnedAt.UTC()}, {Key: "state", Value: string(MonthOwed)},
	}}}, options.UpdateOne().SetUpsert(true))
	if err != nil && !mongo.IsDuplicateKeyError(err) {
		return FreeMonth{}, fmt.Errorf("record free month: %w", err)
	}
	var d freeMonthDoc
	if err := s.months.FindOne(ctx, bson.D{{Key: "key", Value: key}}).Decode(&d); err != nil {
		return FreeMonth{}, fmt.Errorf("read free month: %w", err)
	}
	return d.month(), nil
}

// Months implements OfferCodeStore.
func (s *MongoOfferCodes) Months(ctx context.Context, householdID string) ([]FreeMonth, error) {
	oid, err := mongodb.ParseID(householdID)
	if err != nil {
		return nil, nil
	}
	return s.findMonths(ctx, bson.D{{Key: "householdId", Value: oid}},
		options.Find().SetSort(bson.D{{Key: "earnedAt", Value: 1}, {Key: "_id", Value: 1}}))
}

// Owed implements OfferCodeStore.
func (s *MongoOfferCodes) Owed(ctx context.Context, limit int) ([]FreeMonth, error) {
	return s.findMonths(ctx, bson.D{{Key: "state", Value: string(MonthOwed)}},
		options.Find().SetSort(bson.D{{Key: "earnedAt", Value: 1}, {Key: "_id", Value: 1}}).SetLimit(int64(limit)))
}

// Give implements OfferCodeStore. The code is taken by one findOneAndUpdate
// on an available code; the unique monthId index means a month racing
// itself keeps the first code, and the unique holderOffer index means two
// months of one household racing never both keep a code from one offer.
func (s *MongoOfferCodes) Give(ctx context.Context, monthID string, now, notBefore time.Time) (GiveResult, error) {
	mid, err := mongodb.ParseID(monthID)
	if err != nil {
		return GiveEmpty, ErrFreeMonthNotFound
	}
	for range 4 {
		// A code already given (by a racing call, or one cut off before it
		// marked the month) is the month's.
		var have offerCodeDoc
		err := s.codes.FindOne(ctx, bson.D{{Key: "monthId", Value: mid}}).Decode(&have)
		if err == nil {
			return GiveGiven, s.markGiven(ctx, mid, have)
		}
		if !errors.Is(err, mongo.ErrNoDocuments) {
			return GiveEmpty, fmt.Errorf("find given code: %w", err)
		}
		var m freeMonthDoc
		err = s.months.FindOne(ctx, bson.D{{Key: "_id", Value: mid}}).Decode(&m)
		if errors.Is(err, mongo.ErrNoDocuments) {
			return GiveEmpty, ErrFreeMonthNotFound
		}
		if err != nil {
			return GiveEmpty, fmt.Errorf("read free month: %w", err)
		}
		switch FreeMonthState(m.State) {
		case MonthOwed, MonthHeld:
		default:
			return GiveGiven, nil
		}
		hid := m.HouseholdID
		used, err := s.usedOffers(ctx, hid, mid)
		if err != nil {
			return GiveEmpty, err
		}
		filter := bson.D{
			{Key: "state", Value: codeAvailable},
			{Key: "expiresAt", Value: bson.D{{Key: "$gt", Value: notBefore.UTC()}}},
			// Apple may not take a code from a batch under an hour old.
			{Key: "redeemableAt", Value: bson.D{{Key: "$not", Value: bson.D{{Key: "$gt", Value: now.UTC()}}}}},
		}
		if len(used) > 0 {
			filter = append(filter, bson.E{Key: "offer", Value: bson.D{{Key: "$nin", Value: used}}})
		}
		var got offerCodeDoc
		err = s.codes.FindOneAndUpdate(ctx, filter,
			bson.D{{Key: "$set", Value: bson.D{
				{Key: "state", Value: codeGiven}, {Key: "householdId", Value: hid}, {Key: "monthId", Value: mid},
				{Key: "givenAt", Value: now.UTC()},
			}}},
			options.FindOneAndUpdate().SetSort(bson.D{{Key: "expiresAt", Value: 1}, {Key: "_id", Value: 1}}).
				SetReturnDocument(options.After)).Decode(&got)
		switch {
		case errors.Is(err, mongo.ErrNoDocuments):
			if len(used) == 0 {
				return GiveEmpty, nil
			}
			// Codes the household can't use don't count: it waits, held,
			// for a code from another offer.
			return GiveHeld, s.hold(ctx, mid)
		case mongo.IsDuplicateKeyError(err):
			// Another call gave this month a code first: use that one.
			continue
		case err != nil:
			return GiveEmpty, fmt.Errorf("take offer code: %w", err)
		}
		// Claim the household's one code from this offer. If another month
		// of the household claimed this offer first, the code goes back to
		// the pool and the loop looks again.
		holder := hid.Hex() + ":" + got.Offer
		_, err = s.codes.UpdateOne(ctx, bson.D{{Key: "_id", Value: got.ID}}, bson.D{{Key: "$set", Value: bson.D{{Key: "holderOffer", Value: holder}}}})
		if mongo.IsDuplicateKeyError(err) {
			if _, err := s.codes.UpdateOne(ctx, bson.D{{Key: "_id", Value: got.ID}, {Key: "monthId", Value: mid}}, bson.D{
				{Key: "$set", Value: bson.D{{Key: "state", Value: codeAvailable}}},
				{Key: "$unset", Value: bson.D{{Key: "householdId", Value: ""}, {Key: "monthId", Value: ""}, {Key: "givenAt", Value: ""}}},
			}); err != nil {
				return GiveEmpty, fmt.Errorf("return offer code: %w", err)
			}
			continue
		}
		if err != nil {
			return GiveEmpty, fmt.Errorf("claim offer code: %w", err)
		}
		return GiveGiven, s.markGiven(ctx, mid, got)
	}
	return GiveEmpty, errors.New("plus: could not give a free month code")
}

// usedOffers lists the offers the household holds or used a code from, for
// months other than mid.
func (s *MongoOfferCodes) usedOffers(ctx context.Context, hid, mid bson.ObjectID) ([]string, error) {
	res := s.codes.Distinct(ctx, "offer", bson.D{
		{Key: "householdId", Value: hid},
		{Key: "state", Value: bson.D{{Key: "$in", Value: bson.A{codeGiven, codeRedeemed}}}},
		{Key: "monthId", Value: bson.D{{Key: "$ne", Value: mid}}},
	})
	if err := res.Err(); err != nil {
		return nil, fmt.Errorf("list used offers: %w", err)
	}
	var used []string
	if err := res.Decode(&used); err != nil {
		return nil, fmt.Errorf("decode used offers: %w", err)
	}
	return used, nil
}

func (s *MongoOfferCodes) hold(ctx context.Context, mid bson.ObjectID) error {
	_, err := s.months.UpdateOne(ctx, bson.D{{Key: "_id", Value: mid}, {Key: "state", Value: string(MonthOwed)}},
		bson.D{{Key: "$set", Value: bson.D{{Key: "state", Value: string(MonthHeld)}}}})
	if err != nil {
		return fmt.Errorf("hold free month: %w", err)
	}
	return nil
}

func (s *MongoOfferCodes) markGiven(ctx context.Context, mid bson.ObjectID, c offerCodeDoc) error {
	given := c.GivenAt
	if given == nil {
		t := time.Now().UTC()
		given = &t
	}
	waiting := bson.D{{Key: "$in", Value: bson.A{string(MonthOwed), string(MonthHeld)}}}
	_, err := s.months.UpdateOne(ctx, bson.D{{Key: "_id", Value: mid}, {Key: "state", Value: waiting}},
		bson.D{{Key: "$set", Value: bson.D{
			{Key: "state", Value: string(MonthReady)}, {Key: "codeId", Value: c.ID}, {Key: "givenAt", Value: given.UTC()},
			{Key: "codeExpiresAt", Value: c.ExpiresAt.UTC()},
		}}})
	if err != nil {
		return fmt.Errorf("mark free month ready: %w", err)
	}
	return nil
}

// Held implements OfferCodeStore.
func (s *MongoOfferCodes) Held(ctx context.Context, limit int) ([]FreeMonth, error) {
	return s.findMonths(ctx, bson.D{{Key: "state", Value: string(MonthHeld)}},
		options.Find().SetSort(bson.D{{Key: "earnedAt", Value: 1}, {Key: "_id", Value: 1}}).SetLimit(int64(limit)))
}

// MarkNotified implements OfferCodeStore.
func (s *MongoOfferCodes) MarkNotified(ctx context.Context, monthID string, at time.Time) error {
	mid, err := mongodb.ParseID(monthID)
	if err != nil {
		return nil
	}
	_, err = s.months.UpdateOne(ctx, bson.D{{Key: "_id", Value: mid}, {Key: "notifiedAt", Value: bson.D{{Key: "$exists", Value: false}}}},
		bson.D{{Key: "$set", Value: bson.D{{Key: "notifiedAt", Value: at.UTC()}}}})
	if err != nil {
		return fmt.Errorf("mark free month notified: %w", err)
	}
	return nil
}

// Unnotified implements OfferCodeStore.
func (s *MongoOfferCodes) Unnotified(ctx context.Context, before time.Time, limit int) ([]FreeMonth, error) {
	return s.findMonths(ctx, bson.D{
		{Key: "state", Value: string(MonthReady)}, {Key: "notifiedAt", Value: bson.D{{Key: "$exists", Value: false}}},
		{Key: "givenAt", Value: bson.D{{Key: "$lt", Value: before.UTC()}}},
	}, options.Find().SetSort(bson.D{{Key: "earnedAt", Value: 1}, {Key: "_id", Value: 1}}).SetLimit(int64(limit)))
}

// ExpiredGiven implements OfferCodeStore.
func (s *MongoOfferCodes) ExpiredGiven(ctx context.Context, now time.Time, limit int) ([]FreeMonth, error) {
	return s.findMonths(ctx, bson.D{
		{Key: "state", Value: string(MonthReady)}, {Key: "codeExpiresAt", Value: bson.D{{Key: "$lte", Value: now.UTC()}}},
	}, options.Find().SetSort(bson.D{{Key: "earnedAt", Value: 1}}).SetLimit(int64(limit)))
}

// Requeue implements OfferCodeStore. The old code's text is forgotten.
func (s *MongoOfferCodes) Requeue(ctx context.Context, monthID string, now time.Time) error {
	mid, err := mongodb.ParseID(monthID)
	if err != nil {
		return nil
	}
	if _, err := s.codes.UpdateOne(ctx, bson.D{{Key: "monthId", Value: mid}}, bson.D{
		{Key: "$set", Value: bson.D{{Key: "state", Value: codeExpired}, {Key: "expiredAt", Value: now.UTC()}}},
		{Key: "$unset", Value: bson.D{{Key: "monthId", Value: ""}, {Key: "code", Value: ""}, {Key: "holderOffer", Value: ""}}},
	}); err != nil {
		return fmt.Errorf("retire expired code: %w", err)
	}
	_, err = s.months.UpdateOne(ctx, bson.D{{Key: "_id", Value: mid}, {Key: "state", Value: string(MonthReady)}}, bson.D{
		{Key: "$set", Value: bson.D{{Key: "state", Value: string(MonthOwed)}}},
		{Key: "$unset", Value: bson.D{{Key: "codeId", Value: ""}, {Key: "givenAt", Value: ""}, {Key: "codeExpiresAt", Value: ""}, {Key: "revealedAt", Value: ""}}},
	})
	if err != nil {
		return fmt.Errorf("requeue free month: %w", err)
	}
	return nil
}

// Reveal implements OfferCodeStore: only the household the month is for.
func (s *MongoOfferCodes) Reveal(ctx context.Context, householdID, monthID string, now time.Time) (string, FreeMonth, error) {
	hid, err1 := mongodb.ParseID(householdID)
	mid, err2 := mongodb.ParseID(monthID)
	if err1 != nil || err2 != nil {
		return "", FreeMonth{}, ErrFreeMonthNotFound
	}
	var m freeMonthDoc
	err := s.months.FindOne(ctx, bson.D{{Key: "_id", Value: mid}, {Key: "householdId", Value: hid}}).Decode(&m)
	if errors.Is(err, mongo.ErrNoDocuments) {
		return "", FreeMonth{}, ErrFreeMonthNotFound
	}
	if err != nil {
		return "", FreeMonth{}, fmt.Errorf("read free month: %w", err)
	}
	switch FreeMonthState(m.State) {
	case MonthOwed:
		return "", FreeMonth{}, ErrFreeMonthOwed
	case MonthRedeemed:
		return "", FreeMonth{}, ErrFreeMonthRedeemed
	}
	var c offerCodeDoc
	err = s.codes.FindOne(ctx, bson.D{{Key: "monthId", Value: mid}, {Key: "householdId", Value: hid}}).Decode(&c)
	if errors.Is(err, mongo.ErrNoDocuments) || (err == nil && c.Code == "") {
		return "", FreeMonth{}, ErrFreeMonthNotFound
	}
	if err != nil {
		return "", FreeMonth{}, fmt.Errorf("read offer code: %w", err)
	}
	notYet := bson.D{{Key: "revealedAt", Value: bson.D{{Key: "$exists", Value: false}}}}
	set := bson.D{{Key: "$set", Value: bson.D{{Key: "revealedAt", Value: now.UTC()}}}}
	if _, err := s.codes.UpdateOne(ctx, append(bson.D{{Key: "_id", Value: c.ID}}, notYet...), set); err != nil {
		return "", FreeMonth{}, fmt.Errorf("mark code revealed: %w", err)
	}
	if _, err := s.months.UpdateOne(ctx, append(bson.D{{Key: "_id", Value: mid}}, notYet...), set); err != nil {
		return "", FreeMonth{}, fmt.Errorf("mark free month revealed: %w", err)
	}
	out := m.month()
	if out.RevealedAt.IsZero() {
		out.RevealedAt = now.UTC()
	}
	return c.Code, out, nil
}

// MarkRedeemed implements OfferCodeStore.
func (s *MongoOfferCodes) MarkRedeemed(ctx context.Context, householdID string, at time.Time) (bool, error) {
	hid, err := mongodb.ParseID(householdID)
	if err != nil {
		return false, nil
	}
	var m freeMonthDoc
	err = s.months.FindOneAndUpdate(ctx,
		bson.D{{Key: "householdId", Value: hid}, {Key: "state", Value: string(MonthReady)}, {Key: "revealedAt", Value: bson.D{{Key: "$exists", Value: true}}}},
		bson.D{{Key: "$set", Value: bson.D{{Key: "state", Value: string(MonthRedeemed)}, {Key: "redeemedAt", Value: at.UTC()}}}},
		options.FindOneAndUpdate().SetSort(bson.D{{Key: "revealedAt", Value: 1}, {Key: "_id", Value: 1}})).Decode(&m)
	if errors.Is(err, mongo.ErrNoDocuments) {
		return false, nil
	}
	if err != nil {
		return false, fmt.Errorf("mark free month redeemed: %w", err)
	}
	_, err = s.codes.UpdateOne(ctx, bson.D{{Key: "monthId", Value: m.ID}}, bson.D{
		{Key: "$set", Value: bson.D{{Key: "state", Value: codeRedeemed}, {Key: "redeemedAt", Value: at.UTC()}}},
		{Key: "$unset", Value: bson.D{{Key: "code", Value: ""}}},
	})
	if err != nil {
		return true, fmt.Errorf("mark code redeemed: %w", err)
	}
	return true, nil
}

// Import implements OfferCodeStore with one unordered insert: a code seen
// before, by its key, is a duplicate. It also clears the run-dry alert.
func (s *MongoOfferCodes) Import(ctx context.Context, codes []string, b OfferBatch, now time.Time) (ImportResult, error) {
	var res ImportResult
	if len(codes) == 0 {
		return res, nil
	}
	var redeemable *time.Time
	if !b.RedeemableAt.IsZero() {
		t := b.RedeemableAt.UTC()
		redeemable = &t
	}
	docs := make([]any, 0, len(codes))
	for _, c := range codes {
		docs = append(docs, offerCodeDoc{
			ID: bson.NewObjectID(), Key: OfferCodeKey(c), Code: c, Offer: b.Offer, Batch: b.Batch,
			ExpiresAt: b.ExpiresAt.UTC(), ImportedAt: now.UTC(), State: codeAvailable, RedeemableAt: redeemable,
		})
	}
	_, err := s.codes.InsertMany(ctx, docs, options.InsertMany().SetOrdered(false))
	res.Added = len(codes)
	if err != nil {
		var bulk mongo.BulkWriteException
		if !errors.As(err, &bulk) || bulk.WriteConcernError != nil {
			// The error never carries the codes' text out of here.
			return ImportResult{}, errors.New("plus: import offer codes failed")
		}
		for _, we := range bulk.WriteErrors {
			if we.Code != 11000 {
				return ImportResult{}, errors.New("plus: import offer codes failed")
			}
			res.Duplicates++
		}
		res.Added -= res.Duplicates
	}
	if res.Added > 0 {
		if _, err := s.alerts.UpdateOne(ctx, bson.D{{Key: "_id", Value: "shortage"}},
			bson.D{{Key: "$set", Value: bson.D{{Key: "alerted", Value: false}, {Key: "importedAt", Value: now.UTC()}}}},
			options.UpdateOne().SetUpsert(true)); err != nil {
			return res, fmt.Errorf("reset code alert: %w", err)
		}
	}
	return res, nil
}

// Stock implements OfferCodeStore. Nothing it reads or returns is a code.
func (s *MongoOfferCodes) Stock(ctx context.Context, now time.Time) (OfferStock, error) {
	out := OfferStock{Batches: []BatchStock{}}
	cur, err := s.codes.Aggregate(ctx, mongo.Pipeline{
		{{Key: "$group", Value: bson.D{
			{Key: "_id", Value: bson.D{{Key: "offer", Value: "$offer"}, {Key: "batch", Value: "$batch"}, {Key: "expiresAt", Value: "$expiresAt"}, {Key: "state", Value: "$state"}}},
			{Key: "n", Value: bson.D{{Key: "$sum", Value: 1}}},
			{Key: "revealed", Value: bson.D{{Key: "$sum", Value: bson.D{{Key: "$cond", Value: bson.A{
				bson.D{{Key: "$gt", Value: bson.A{"$revealedAt", nil}}}, 1, 0,
			}}}}}},
			// Codes Apple may not take yet. A missing redeemableAt is null,
			// which sorts before any date.
			{Key: "notReady", Value: bson.D{{Key: "$sum", Value: bson.D{{Key: "$cond", Value: bson.A{
				bson.D{{Key: "$gt", Value: bson.A{"$redeemableAt", now.UTC()}}}, 1, 0,
			}}}}}},
		}}},
		{{Key: "$sort", Value: bson.D{{Key: "_id.expiresAt", Value: 1}, {Key: "_id.batch", Value: 1}}}},
	})
	if err != nil {
		return out, fmt.Errorf("count offer codes: %w", err)
	}
	var groups []struct {
		ID struct {
			Offer     string    `bson:"offer"`
			Batch     string    `bson:"batch"`
			ExpiresAt time.Time `bson:"expiresAt"`
			State     string    `bson:"state"`
		} `bson:"_id"`
		N        int `bson:"n"`
		Revealed int `bson:"revealed"`
		NotReady int `bson:"notReady"`
	}
	if err := cur.All(ctx, &groups); err != nil {
		return out, fmt.Errorf("decode offer code counts: %w", err)
	}
	index := map[string]int{}
	usable := now.Add(CodeMinLife)
	for _, g := range groups {
		k := g.ID.Offer + "\x00" + g.ID.Batch + "\x00" + g.ID.ExpiresAt.String()
		i, ok := index[k]
		if !ok {
			i = len(out.Batches)
			index[k] = i
			out.Batches = append(out.Batches, BatchStock{Offer: g.ID.Offer, Batch: g.ID.Batch, ExpiresAt: g.ID.ExpiresAt.UTC()})
		}
		b := &out.Batches[i]
		switch g.ID.State {
		case codeAvailable:
			if g.ID.ExpiresAt.After(usable) {
				b.Available += g.N
				b.NotYetReady += g.NotReady
				out.Available += g.N
				out.NotYetReady += g.NotReady
				out.Ready += g.N - g.NotReady
				if g.ID.ExpiresAt.After(now.Add(RefillMinLife)) {
					out.Lasting += g.N
				}
			} else {
				out.Expired += g.N
			}
		case codeGiven:
			b.Given += g.N
			out.Given += g.N
			out.Revealed += g.Revealed
		case codeRedeemed:
			b.Redeemed += g.N
			out.Redeemed += g.N
		case codeExpired:
			out.Expired += g.N
		}
	}
	owed, err := s.months.CountDocuments(ctx, bson.D{{Key: "state", Value: string(MonthOwed)}})
	if err != nil {
		return out, fmt.Errorf("count owed months: %w", err)
	}
	out.Owed = int(owed)
	late, err := s.months.CountDocuments(ctx, bson.D{
		{Key: "state", Value: string(MonthOwed)}, {Key: "earnedAt", Value: bson.D{{Key: "$lte", Value: now.Add(-LateAfter).UTC()}}},
	})
	if err != nil {
		return out, fmt.Errorf("count late months: %w", err)
	}
	out.Late = int(late)
	held, err := s.months.CountDocuments(ctx, bson.D{{Key: "state", Value: string(MonthHeld)}})
	if err != nil {
		return out, fmt.Errorf("count held months: %w", err)
	}
	out.Held = int(held)
	return out, nil
}

// ClaimAlert implements OfferCodeStore: the claim moves the kind's time
// forward only if it is at least every old; a held claim makes the upsert
// collide on _id.
func (s *MongoOfferCodes) ClaimAlert(ctx context.Context, kind string, now time.Time, every time.Duration) (bool, error) {
	res, err := s.alerts.UpdateOne(ctx,
		bson.D{{Key: "_id", Value: "daily:" + kind}, {Key: "at", Value: bson.D{{Key: "$lte", Value: now.Add(-every).UTC()}}}},
		bson.D{{Key: "$set", Value: bson.D{{Key: "at", Value: now.UTC()}}}},
		options.UpdateOne().SetUpsert(true))
	if mongo.IsDuplicateKeyError(err) {
		return false, nil
	}
	if err != nil {
		return false, fmt.Errorf("claim %s alert: %w", kind, err)
	}
	return res.ModifiedCount+res.UpsertedCount > 0, nil
}

type offerBatchDoc struct {
	ID           string     `bson:"_id"`
	Offer        string     `bson:"offer"`
	Codes        int        `bson:"codes"`
	CreatedAt    time.Time  `bson:"createdAt"`
	ExpiresAt    time.Time  `bson:"expiresAt"`
	RedeemableAt time.Time  `bson:"redeemableAt"`
	MadeByAPI    bool       `bson:"madeByApi"`
	ImportedAt   *time.Time `bson:"importedAt,omitempty"`
	Added        int        `bson:"added"`
}

// RecordBatch implements OfferCodeStore. A batch once marked imported
// stays imported.
func (s *MongoOfferCodes) RecordBatch(ctx context.Context, b BatchRecord) error {
	set := bson.D{
		{Key: "offer", Value: b.Offer}, {Key: "codes", Value: b.Codes}, {Key: "createdAt", Value: b.CreatedAt.UTC()},
		{Key: "expiresAt", Value: b.ExpiresAt.UTC()}, {Key: "redeemableAt", Value: b.RedeemableAt.UTC()},
	}
	if !b.ImportedAt.IsZero() {
		set = append(set, bson.E{Key: "importedAt", Value: b.ImportedAt.UTC()}, bson.E{Key: "added", Value: b.Added})
	}
	update := bson.D{{Key: "$set", Value: set}}
	if b.MadeByAPI {
		update = append(update, bson.E{Key: "$setOnInsert", Value: bson.D{{Key: "madeByApi", Value: true}}})
	}
	if _, err := s.batches.UpdateOne(ctx, bson.D{{Key: "_id", Value: b.ID}}, update, options.UpdateOne().SetUpsert(true)); err != nil {
		return fmt.Errorf("record offer code batch: %w", err)
	}
	return nil
}

// Batches implements OfferCodeStore.
func (s *MongoOfferCodes) Batches(ctx context.Context) ([]BatchRecord, error) {
	cur, err := s.batches.Find(ctx, bson.D{}, options.Find().SetSort(bson.D{{Key: "createdAt", Value: -1}}).SetLimit(500))
	if err != nil {
		return nil, fmt.Errorf("list offer code batches: %w", err)
	}
	var docs []offerBatchDoc
	if err := cur.All(ctx, &docs); err != nil {
		return nil, fmt.Errorf("decode offer code batches: %w", err)
	}
	out := make([]BatchRecord, 0, len(docs))
	for _, d := range docs {
		out = append(out, BatchRecord{
			ID: d.ID, Offer: d.Offer, Codes: d.Codes, CreatedAt: d.CreatedAt.UTC(), ExpiresAt: d.ExpiresAt.UTC(),
			RedeemableAt: d.RedeemableAt.UTC(), MadeByAPI: d.MadeByAPI, ImportedAt: timeOrZero(d.ImportedAt), Added: d.Added,
		})
	}
	return out, nil
}

// Report implements OfferCodeStore. It only reads.
func (s *MongoOfferCodes) Report(ctx context.Context, since time.Time) (FreeMonthReport, error) {
	out := FreeMonthReport{Since: since.UTC()}
	cur, err := s.referrals.Find(ctx, bson.D{
		{Key: "state", Value: string(StateQualified)}, {Key: "qualifiedAt", Value: bson.D{{Key: "$gte", Value: since.UTC()}}},
	}, options.Find().SetProjection(bson.D{{Key: "_id", Value: 1}, {Key: "referrerRewarded", Value: 1}, {Key: "qualifiedAt", Value: 1}}))
	if err != nil {
		return out, fmt.Errorf("list qualified referrals: %w", err)
	}
	var refs []referralDoc
	if err := cur.All(ctx, &refs); err != nil {
		return out, fmt.Errorf("decode qualified referrals: %w", err)
	}
	ids := make([]string, 0, len(refs))
	for _, r := range refs {
		ids = append(ids, r.ID.Hex())
	}
	months := map[string]freeMonthDoc{}
	if len(ids) > 0 {
		mcur, err := s.months.Find(ctx, bson.D{{Key: "referralId", Value: bson.D{{Key: "$in", Value: ids}}}})
		if err != nil {
			return out, fmt.Errorf("list free months: %w", err)
		}
		var docs []freeMonthDoc
		if err := mcur.All(ctx, &docs); err != nil {
			return out, fmt.Errorf("decode free months: %w", err)
		}
		for _, d := range docs {
			months[d.Key] = d
		}
	}
	waiting := func(at time.Time) {
		if out.OldestWaiting == nil || at.Before(*out.OldestWaiting) {
			t := at.UTC()
			out.OldestWaiting = &t
		}
	}
	for _, r := range refs {
		out.Referrals++
		roles := []string{RoleReferred}
		if r.ReferrerRewarded {
			roles = append(roles, RoleReferrer)
		}
		for _, role := range roles {
			out.Months++
			m, ok := months[MonthKey(r.ID.Hex(), role)]
			if !ok {
				out.Missing++
				waiting(timeOrZero(r.QualifiedAt))
				continue
			}
			switch FreeMonthState(m.State) {
			case MonthReady:
				out.Ready++
			case MonthRedeemed:
				out.Redeemed++
			case MonthHeld:
				out.Held++
				waiting(m.EarnedAt)
			default:
				out.Owed++
				waiting(m.EarnedAt)
			}
		}
	}
	out.GotNothing = out.Owed + out.Held + out.Missing
	return out, nil
}

// ClaimShortageAlert implements OfferCodeStore: a held claim makes the
// upsert collide on _id.
func (s *MongoOfferCodes) ClaimShortageAlert(ctx context.Context, now time.Time) (bool, error) {
	res, err := s.alerts.UpdateOne(ctx,
		bson.D{{Key: "_id", Value: "shortage"}, {Key: "alerted", Value: bson.D{{Key: "$ne", Value: true}}}},
		bson.D{{Key: "$set", Value: bson.D{{Key: "alerted", Value: true}, {Key: "alertedAt", Value: now.UTC()}}}},
		options.UpdateOne().SetUpsert(true))
	if mongo.IsDuplicateKeyError(err) {
		return false, nil
	}
	if err != nil {
		return false, fmt.Errorf("claim code alert: %w", err)
	}
	return res.ModifiedCount+res.UpsertedCount > 0, nil
}

// PurgeHousehold implements account.HouseholdPurger. A code the household
// never asked for goes back to the pool for someone else. One it saw is
// deleted: its text and household go, and only its hash stays, so the
// same download can never import it again. Its months are deleted.
func (s *MongoOfferCodes) PurgeHousehold(ctx context.Context, householdID string) error {
	hid, err := mongodb.ParseID(householdID)
	if err != nil {
		return nil
	}
	if _, err := s.codes.UpdateMany(ctx, bson.D{
		{Key: "householdId", Value: hid}, {Key: "state", Value: codeGiven}, {Key: "revealedAt", Value: bson.D{{Key: "$exists", Value: false}}},
	}, bson.D{
		{Key: "$set", Value: bson.D{{Key: "state", Value: codeAvailable}}},
		{Key: "$unset", Value: bson.D{{Key: "householdId", Value: ""}, {Key: "monthId", Value: ""}, {Key: "givenAt", Value: ""}, {Key: "holderOffer", Value: ""}}},
	}); err != nil {
		return fmt.Errorf("return offer codes: %w", err)
	}
	if _, err := s.codes.UpdateMany(ctx, bson.D{{Key: "householdId", Value: hid}}, bson.D{
		{Key: "$set", Value: bson.D{{Key: "state", Value: codeDeleted}}},
		{Key: "$unset", Value: bson.D{{Key: "householdId", Value: ""}, {Key: "monthId", Value: ""}, {Key: "code", Value: ""}, {Key: "holderOffer", Value: ""}}},
	}); err != nil {
		return fmt.Errorf("delete offer codes: %w", err)
	}
	_, err = s.months.DeleteMany(ctx, bson.D{{Key: "householdId", Value: hid}})
	return err
}
