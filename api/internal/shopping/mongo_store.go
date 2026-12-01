package shopping

import (
	"context"
	"errors"
	"fmt"
	"regexp"
	"time"

	"go.mongodb.org/mongo-driver/v2/bson"
	"go.mongodb.org/mongo-driver/v2/mongo"
	"go.mongodb.org/mongo-driver/v2/mongo/options"

	"github.com/Linesmerrill/DinnerOS/api/internal/grocery"
	"github.com/Linesmerrill/DinnerOS/api/internal/ingredients"
	"github.com/Linesmerrill/DinnerOS/api/internal/platform/mongodb"
	"github.com/Linesmerrill/DinnerOS/api/internal/providers"
)

// Collections this package owns.
const (
	SettingsCollection    = "shopping_settings"
	PreferencesCollection = "shopping_product_preferences"
	HandoffsCollection    = "shopping_handoffs"
	// StoreRequestsCollection holds which stores each household asked for.
	StoreRequestsCollection = "shopping_store_requests"
	// OrderWeeksCollection holds the weeks a household marked ordered.
	OrderWeeksCollection = "shopping_order_weeks"
)

// Indexes returns the indexes MongoStore relies on.
func Indexes() []mongodb.IndexSet {
	return append([]mongodb.IndexSet{
		{
			Collection: SettingsCollection,
			Indexes: []mongo.IndexModel{{
				Keys:    bson.D{{Key: "householdId", Value: 1}},
				Options: options.Index().SetUnique(true).SetName("householdId_unique"),
			}},
		},
		{
			Collection: PreferencesCollection,
			Indexes: []mongo.IndexModel{{
				Keys:    bson.D{{Key: "householdId", Value: 1}, {Key: "provider", Value: 1}, {Key: "ingredientKey", Value: 1}},
				Options: options.Index().SetUnique(true).SetName("householdId_provider_ingredientKey_unique"),
			}},
		},
		{
			Collection: HandoffsCollection,
			Indexes: []mongo.IndexModel{
				{
					Keys:    bson.D{{Key: "householdId", Value: 1}, {Key: "createdAt", Value: -1}},
					Options: options.Index().SetName("householdId_createdAt"),
				},
				{
					Keys:    bson.D{{Key: "householdId", Value: 1}, {Key: "week", Value: 1}, {Key: "createdAt", Value: -1}},
					Options: options.Index().SetName("householdId_week_createdAt"),
				},
				{
					// One current handoff per household, week, and provider,
					// which is how two members sending at once can't both
					// start one. Closed handoffs, and those stored before
					// handoffs were kept per week, have no active field.
					Keys: bson.D{{Key: "householdId", Value: 1}, {Key: "week", Value: 1}, {Key: "provider", Value: 1}},
					Options: options.Index().SetUnique(true).
						SetPartialFilterExpression(bson.D{{Key: "active", Value: true}}).
						SetName("householdId_week_provider_active_unique"),
				},
			},
		},
		{
			Collection: StoreRequestsCollection,
			Indexes: []mongo.IndexModel{
				{
					Keys:    bson.D{{Key: "householdId", Value: 1}, {Key: "key", Value: 1}},
					Options: options.Index().SetUnique(true).SetName("householdId_key_unique"),
				},
				{
					Keys:    bson.D{{Key: "householdId", Value: 1}, {Key: "requestedAt", Value: -1}},
					Options: options.Index().SetName("householdId_requestedAt"),
				},
				{
					// The global count groups by key.
					Keys:    bson.D{{Key: "key", Value: 1}},
					Options: options.Index().SetName("key"),
				},
			},
		},
		{
			Collection: OrderWeeksCollection,
			Indexes: []mongo.IndexModel{{
				// One marker per household per week, which is also how
				// marking twice stays a no-op.
				Keys:    bson.D{{Key: "householdId", Value: 1}, {Key: "week", Value: 1}},
				Options: options.Index().SetUnique(true).SetName("householdId_week_unique"),
			}},
		},
		{
			Collection: PrepCardsCollection,
			Indexes: []mongo.IndexModel{{
				// One answer per card, which is also what makes answering
				// the same card twice replace rather than duplicate.
				Keys:    bson.D{{Key: "householdId", Value: 1}, {Key: "week", Value: 1}, {Key: "cardId", Value: 1}},
				Options: options.Index().SetUnique(true).SetName("householdId_week_cardId_unique"),
			}},
		},
		weekSpendIndexes(),
		{
			Collection: AccountsCollection,
			Indexes: []mongo.IndexModel{{
				Keys:    bson.D{{Key: "householdId", Value: 1}, {Key: "provider", Value: 1}},
				Options: options.Index().SetUnique(true),
			}},
		},
	}, usualsIndexes()...)
}

// MongoStore is the MongoDB implementation of Store.
type MongoStore struct {
	settings      *mongo.Collection
	preferences   *mongo.Collection
	handoffs      *mongo.Collection
	storeRequests *mongo.Collection
	orderWeeks    *mongo.Collection
	weekSpend     *mongo.Collection
	prepCards     *mongo.Collection
	accounts      *mongo.Collection
	addedItems    *mongo.Collection
	usualPrefs    *mongo.Collection
	usualsPrompts *mongo.Collection
}

var _ Store = (*MongoStore)(nil)

// NewMongoStore returns a store using db.
func NewMongoStore(db *mongo.Database) *MongoStore {
	return &MongoStore{
		settings:      db.Collection(SettingsCollection),
		preferences:   db.Collection(PreferencesCollection),
		handoffs:      db.Collection(HandoffsCollection),
		storeRequests: db.Collection(StoreRequestsCollection),
		orderWeeks:    db.Collection(OrderWeeksCollection),
		prepCards:     db.Collection(PrepCardsCollection),
		weekSpend:     db.Collection(WeekSpendCollection),
		accounts:      db.Collection(AccountsCollection),
		addedItems:    db.Collection(AddedItemsCollection),
		usualPrefs:    db.Collection(UsualPrefsCollection),
		usualsPrompts: db.Collection(UsualsPromptsCollection),
	}
}

func translate(err error) error {
	err = mongodb.TranslateError(err)
	switch {
	case err == nil:
		return nil
	case errors.Is(err, mongodb.ErrNotFound):
		return ErrNotFound
	case errors.Is(err, mongodb.ErrDuplicate):
		return fmt.Errorf("%w: %w", ErrDuplicate, err)
	default:
		return err
	}
}

func householdOID(householdID string) (bson.ObjectID, error) {
	hid, err := mongodb.ParseID(householdID)
	if err != nil {
		return bson.ObjectID{}, errHouseholdRequired
	}
	return hid, nil
}

func userOID(id string) (bson.ObjectID, error) {
	oid, err := mongodb.ParseID(id)
	if err != nil {
		return bson.ObjectID{}, fmt.Errorf("shopping: user id %q: %w", id, err)
	}
	return oid, nil
}

func hexOrEmpty(id bson.ObjectID) string {
	if id.IsZero() {
		return ""
	}
	return id.Hex()
}

// optionalUser parses an optional user ID.
func optionalUser(id string) (bson.ObjectID, error) {
	if id == "" {
		return bson.ObjectID{}, nil
	}
	return userOID(id)
}

// Exact amounts store the fraction string and a double copy for ad-hoc
// queries; the string is authoritative.
type amountDoc struct {
	Quantity      string  `bson:"quantity"`
	QuantityValue float64 `bson:"quantityValue"`
	Unit          string  `bson:"unit"`
}

func newAmountDoc(quantity, unit string) amountDoc {
	d := amountDoc{Quantity: quantity, Unit: unit}
	if q, err := ingredients.ParseQuantity(quantity); err == nil {
		d.QuantityValue = q.Float64()
	}
	return d
}

func sizeDoc(s *PackageSize) *amountDoc {
	if s == nil {
		return nil
	}
	d := newAmountDoc(s.Quantity, s.Unit)
	return &d
}

func (d *amountDoc) packageSize() *PackageSize {
	if d == nil {
		return nil
	}
	return &PackageSize{Quantity: d.Quantity, Unit: d.Unit}
}

// --- Settings -----------------------------------------------------------------

type settingsDoc struct {
	HouseholdID bson.ObjectID `bson:"householdId"`
	Provider    string        `bson:"provider,omitempty"`
	StoreID     string        `bson:"storeId,omitempty"`
	StoreName   string        `bson:"storeName,omitempty"`
	Banner      string        `bson:"banner,omitempty"`
	// Stores is empty on documents written before a household could set up
	// several stores; the one store above is then the only one.
	Stores    []storeChoiceDoc `bson:"stores,omitempty"`
	Trips     []tripStoreDoc   `bson:"trips,omitempty"`
	UpdatedBy bson.ObjectID    `bson:"updatedBy"`
	UpdatedAt time.Time        `bson:"updatedAt"`
}

type storeChoiceDoc struct {
	Provider  string `bson:"provider"`
	StoreID   string `bson:"storeId,omitempty"`
	StoreName string `bson:"storeName,omitempty"`
	Banner    string `bson:"banner,omitempty"`
}

type tripStoreDoc struct {
	Week     string `bson:"week"`
	Provider string `bson:"provider"`
}

// GetSettings implements Store.
func (s *MongoStore) GetSettings(ctx context.Context, householdID string) (Settings, error) {
	hid, err := householdOID(householdID)
	if err != nil {
		return Settings{}, err
	}
	var d settingsDoc
	if err := s.settings.FindOne(ctx, bson.D{{Key: "householdId", Value: hid}}).Decode(&d); err != nil {
		return Settings{}, translate(err)
	}
	out := Settings{HouseholdID: d.HouseholdID.Hex(), Provider: providers.Key(d.Provider), StoreID: d.StoreID, StoreName: d.StoreName, Banner: d.Banner, UpdatedBy: hexOrEmpty(d.UpdatedBy), UpdatedAt: d.UpdatedAt.UTC()}
	for _, c := range d.Stores {
		out.Stores = append(out.Stores, StoreChoice{Provider: providers.Key(c.Provider), StoreID: c.StoreID, StoreName: c.StoreName, Banner: c.Banner})
	}
	if len(out.Stores) == 0 && out.Provider != "" {
		out.Stores = []StoreChoice{{Provider: out.Provider, StoreID: out.StoreID, StoreName: out.StoreName, Banner: out.Banner}}
	}
	for _, t := range d.Trips {
		out.Trips = append(out.Trips, TripStore{Week: t.Week, Provider: providers.Key(t.Provider)})
	}
	return out, nil
}

// PutSettings implements Store.
func (s *MongoStore) PutSettings(ctx context.Context, in Settings) (Settings, error) {
	hid, err := householdOID(in.HouseholdID)
	if err != nil {
		return Settings{}, err
	}
	uid, err := userOID(in.UpdatedBy)
	if err != nil {
		return Settings{}, err
	}
	d := settingsDoc{HouseholdID: hid, Provider: string(in.Provider), StoreID: in.StoreID, StoreName: in.StoreName, Banner: in.Banner, UpdatedBy: uid, UpdatedAt: in.UpdatedAt}
	for _, c := range in.Stores {
		d.Stores = append(d.Stores, storeChoiceDoc{Provider: string(c.Provider), StoreID: c.StoreID, StoreName: c.StoreName, Banner: c.Banner})
	}
	for _, t := range in.Trips {
		d.Trips = append(d.Trips, tripStoreDoc{Week: t.Week, Provider: string(t.Provider)})
	}
	_, err = s.settings.ReplaceOne(ctx, bson.D{{Key: "householdId", Value: hid}}, d, options.Replace().SetUpsert(true))
	if err != nil {
		return Settings{}, translate(err)
	}
	return s.GetSettings(ctx, in.HouseholdID)
}

// --- Preferences --------------------------------------------------------------

type preferenceDoc struct {
	ID             bson.ObjectID `bson:"_id"`
	HouseholdID    bson.ObjectID `bson:"householdId"`
	Provider       string        `bson:"provider"`
	IngredientKey  string        `bson:"ingredientKey"`
	IngredientName string        `bson:"ingredientName"`
	// RecipeName is set on a product chosen for one recipe.
	RecipeName  string     `bson:"recipeName,omitempty"`
	ProductID   string     `bson:"productId"`
	DisplayName string     `bson:"displayName"`
	PackageSize *amountDoc `bson:"packageSize,omitempty"`
	// Coverage is empty on documents written before the rule existed, which
	// reads as "follow the ingredient's category".
	Coverage string `bson:"coverage,omitempty"`
	// PriceCents is one package's price, absent until someone enters one.
	PriceCents     *int64     `bson:"priceCents,omitempty"`
	PriceUpdatedAt *time.Time `bson:"priceUpdatedAt,omitempty"`
	// PriceSource is absent on prices written before it existed, all of
	// which a member entered.
	PriceSource string `bson:"priceSource,omitempty"`
	// Check is the latest check a phone reported, absent until the first.
	Check *checkDoc `bson:"check,omitempty"`
	// ChangeRequest is absent until a member flags the product.
	ChangeRequest *changeRequestDoc `bson:"changeRequest,omitempty"`
	CreatedBy     bson.ObjectID     `bson:"createdBy"`
	CreatedAt     time.Time         `bson:"createdAt"`
	UpdatedBy     bson.ObjectID     `bson:"updatedBy"`
	UpdatedAt     time.Time         `bson:"updatedAt"`
}

func (d preferenceDoc) toPreference() Preference {
	p := Preference{
		ID: d.ID.Hex(), HouseholdID: d.HouseholdID.Hex(), Provider: providers.Key(d.Provider),
		IngredientKey: d.IngredientKey, IngredientName: d.IngredientName, RecipeName: d.RecipeName, ProductID: d.ProductID, DisplayName: d.DisplayName,
		PackageSize: d.PackageSize.packageSize(), Coverage: providers.Coverage(d.Coverage),
		PriceCents: d.PriceCents, PriceUpdatedAt: timeOrZero(d.PriceUpdatedAt), PriceSource: PriceSource(d.PriceSource),
		Check:         d.Check.state(),
		ChangeRequest: d.ChangeRequest.request(),
		CreatedBy:     hexOrEmpty(d.CreatedBy), CreatedAt: d.CreatedAt.UTC(), UpdatedBy: hexOrEmpty(d.UpdatedBy), UpdatedAt: d.UpdatedAt.UTC(),
	}
	if p.PriceCents != nil && p.PriceSource == "" {
		p.PriceSource = PriceFromMember
	}
	return p
}

func preferenceFilter(hid bson.ObjectID, provider providers.Key, key string) bson.D {
	return bson.D{{Key: "householdId", Value: hid}, {Key: "provider", Value: string(provider)}, {Key: "ingredientKey", Value: key}}
}

// ListPreferences implements Store.
func (s *MongoStore) ListPreferences(ctx context.Context, householdID string, provider providers.Key) ([]Preference, error) {
	hid, err := householdOID(householdID)
	if err != nil {
		return nil, err
	}
	cur, err := s.preferences.Find(ctx, bson.D{{Key: "householdId", Value: hid}, {Key: "provider", Value: string(provider)}},
		options.Find().SetSort(bson.D{{Key: "ingredientName", Value: 1}, {Key: "ingredientKey", Value: 1}}))
	if err != nil {
		return nil, translate(err)
	}
	var docs []preferenceDoc
	if err := cur.All(ctx, &docs); err != nil {
		return nil, translate(err)
	}
	out := make([]Preference, 0, len(docs))
	for _, d := range docs {
		out = append(out, d.toPreference())
	}
	return out, nil
}

// GetPreference implements Store.
func (s *MongoStore) GetPreference(ctx context.Context, householdID string, provider providers.Key, ingredientKey string) (Preference, error) {
	hid, err := householdOID(householdID)
	if err != nil {
		return Preference{}, err
	}
	var d preferenceDoc
	if err := s.preferences.FindOne(ctx, preferenceFilter(hid, provider, ingredientKey)).Decode(&d); err != nil {
		return Preference{}, translate(err)
	}
	return d.toPreference(), nil
}

// CountPreferences implements Store.
func (s *MongoStore) CountPreferences(ctx context.Context, householdID string, provider providers.Key) (int, error) {
	hid, err := householdOID(householdID)
	if err != nil {
		return 0, err
	}
	n, err := s.preferences.CountDocuments(ctx, bson.D{{Key: "householdId", Value: hid}, {Key: "provider", Value: string(provider)}})
	return int(n), translate(err)
}

// UpsertPreference implements Store.
func (s *MongoStore) UpsertPreference(ctx context.Context, p Preference) (Preference, bool, error) {
	hid, err := householdOID(p.HouseholdID)
	if err != nil {
		return Preference{}, false, err
	}
	uid, err := userOID(p.UpdatedBy)
	if err != nil {
		return Preference{}, false, err
	}
	set := bson.D{
		{Key: "ingredientName", Value: p.IngredientName}, {Key: "productId", Value: p.ProductID},
		{Key: "displayName", Value: p.DisplayName}, {Key: "coverage", Value: string(p.Coverage)},
		{Key: "updatedBy", Value: uid}, {Key: "updatedAt", Value: p.UpdatedAt},
	}
	update := bson.D{
		{Key: "$setOnInsert", Value: bson.D{{Key: "_id", Value: bson.NewObjectID()}, {Key: "createdBy", Value: uid}, {Key: "createdAt", Value: p.UpdatedAt}}},
	}
	unset := bson.D{}
	if p.RecipeName != "" {
		set = append(set, bson.E{Key: "recipeName", Value: p.RecipeName})
	}
	if size := sizeDoc(p.PackageSize); size != nil {
		set = append(set, bson.E{Key: "packageSize", Value: size})
	} else {
		unset = append(unset, bson.E{Key: "packageSize", Value: ""})
	}
	// The price changes only when the caller says so; otherwise the saved
	// one is kept.
	switch {
	case p.setPrice && p.PriceCents != nil:
		set = append(set, bson.E{Key: "priceCents", Value: *p.PriceCents}, bson.E{Key: "priceUpdatedAt", Value: p.UpdatedAt},
			bson.E{Key: "priceSource", Value: string(PriceFromMember)})
	case p.setPrice:
		unset = append(unset, bson.E{Key: "priceCents", Value: ""}, bson.E{Key: "priceUpdatedAt", Value: ""}, bson.E{Key: "priceSource", Value: ""})
	}
	if len(unset) > 0 {
		update = append(update, bson.E{Key: "$unset", Value: unset})
	}
	update = append(update, bson.E{Key: "$set", Value: set})
	res, err := s.preferences.UpdateOne(ctx, preferenceFilter(hid, p.Provider, p.IngredientKey), update, options.UpdateOne().SetUpsert(true))
	if err != nil {
		return Preference{}, false, translate(err)
	}
	saved, err := s.GetPreference(ctx, p.HouseholdID, p.Provider, p.IngredientKey)
	return saved, res.UpsertedCount > 0, err
}

type changeRequestDoc struct {
	ProductID string        `bson:"productId"`
	Note      string        `bson:"note,omitempty"`
	By        bson.ObjectID `bson:"by"`
	At        time.Time     `bson:"at"`
}

func (d *changeRequestDoc) request() *ChangeRequest {
	if d == nil {
		return nil
	}
	return &ChangeRequest{ProductID: d.ProductID, Note: d.Note, By: hexOrEmpty(d.By), At: d.At.UTC()}
}

// SetChangeRequest implements Store.
func (s *MongoStore) SetChangeRequest(
	ctx context.Context, householdID string, provider providers.Key, ingredientKey string, req *ChangeRequest,
) error {
	hid, err := householdOID(householdID)
	if err != nil {
		return err
	}
	update := bson.D{{Key: "$unset", Value: bson.D{{Key: "changeRequest", Value: ""}}}}
	if req != nil {
		by, err := userOID(req.By)
		if err != nil {
			return err
		}
		update = bson.D{{Key: "$set", Value: bson.D{{Key: "changeRequest", Value: changeRequestDoc{
			ProductID: req.ProductID, Note: req.Note, By: by, At: req.At,
		}}}}}
	}
	res, err := s.preferences.UpdateOne(ctx, preferenceFilter(hid, provider, ingredientKey), update)
	if err != nil {
		return translate(err)
	}
	if res.MatchedCount == 0 {
		return ErrNotFound
	}
	return nil
}

// DeletePreference implements Store.
func (s *MongoStore) DeletePreference(ctx context.Context, householdID string, provider providers.Key, ingredientKey string) error {
	hid, err := householdOID(householdID)
	if err != nil {
		return err
	}
	res, err := s.preferences.DeleteOne(ctx, preferenceFilter(hid, provider, ingredientKey))
	if err != nil {
		return translate(err)
	}
	if res.DeletedCount == 0 {
		return ErrNotFound
	}
	return nil
}

// DeleteRecipePreferences implements Store.
func (s *MongoStore) DeleteRecipePreferences(ctx context.Context, householdID string, provider providers.Key, ingredientKey string) error {
	hid, err := householdOID(householdID)
	if err != nil {
		return err
	}
	filter := bson.D{
		{Key: "householdId", Value: hid}, {Key: "provider", Value: string(provider)},
		{Key: "ingredientKey", Value: bson.Regex{Pattern: "^" + regexp.QuoteMeta(ingredientKey+recipeKeySep)}},
	}
	_, err = s.preferences.DeleteMany(ctx, filter)
	return translate(err)
}

// --- Handoffs -----------------------------------------------------------------

type sourceDoc struct {
	IngredientKey string      `bson:"ingredientKey"`
	Name          string      `bson:"name"`
	Category      string      `bson:"category"`
	Amounts       []amountDoc `bson:"amounts"`
	Unquantified  bool        `bson:"unquantified"`
	GroceryStatus string      `bson:"groceryStatus,omitempty"`
	// Recipes is absent on handoffs stored before it was recorded.
	Recipes []recipeRefDoc `bson:"recipes,omitempty"`
	OnHand  *amountDoc     `bson:"onHand,omitempty"`
	Unsure  bool           `bson:"unsure,omitempty"`
	// ExpiredNote is LineSource.ExpiredNote.
	ExpiredNote string     `bson:"expiredNote,omitempty"`
	Needed      *amountDoc `bson:"needed,omitempty"`
	Added       bool       `bson:"added,omitempty"`
}

type recipeRefDoc struct {
	ID   string `bson:"id"`
	Name string `bson:"name"`
}

type lineDoc struct {
	ID          string     `bson:"id"`
	Source      sourceDoc  `bson:",inline"`
	ProductID   string     `bson:"productId"`
	ProductName string     `bson:"productName"`
	PackageSize *amountDoc `bson:"packageSize,omitempty"`
	// Coverage is the rule the count was computed under. Empty on documents
	// written before the rule existed, which recomputes as exact math.
	Coverage         string        `bson:"coverage,omitempty"`
	ComputedPackages int           `bson:"computedPackages"`
	Packages         int           `bson:"packages"`
	Reason           string        `bson:"reason,omitempty"`
	CoversWeek       bool          `bson:"coversWeek,omitempty"`
	Status           string        `bson:"status"`
	ClaimedAt        *time.Time    `bson:"claimedAt,omitempty"`
	Confirmed        int           `bson:"confirmedPackages,omitempty"`
	PurchaseID       string        `bson:"purchaseId,omitempty"`
	ConfirmedBy      bson.ObjectID `bson:"confirmedBy,omitempty"`
	ConfirmedAt      *time.Time    `bson:"confirmedAt,omitempty"`
	SkippedBy        bson.ObjectID `bson:"skippedBy,omitempty"`
	SkippedAt        *time.Time    `bson:"skippedAt,omitempty"`
	// PriceCents is what the line cost, absent until a member enters it.
	PriceCents *int64 `bson:"priceCents,omitempty"`
	// Pantry is set when the line is confirmed: tracked or not_tracked.
	Pantry string `bson:"pantry,omitempty"`
	// Check is the product check the line was sent with, absent when the app
	// reported none.
	Check *lineCheckDoc `bson:"check,omitempty"`
}

type excludedDoc struct {
	Source sourceDoc `bson:",inline"`
	Reason string    `bson:"reason"`
	// ProductID, ProductName, and Check are set on a line left out because
	// of its product's check.
	ProductID   string        `bson:"productId,omitempty"`
	ProductName string        `bson:"productName,omitempty"`
	Check       *lineCheckDoc `bson:"check,omitempty"`
}

type linkDoc struct {
	URL       string   `bson:"url"`
	LineIDs   []string `bson:"lineIds"`
	ItemCount int      `bson:"itemCount"`
}

type handoffDoc struct {
	ID               bson.ObjectID `bson:"_id"`
	HouseholdID      bson.ObjectID `bson:"householdId"`
	Week             string        `bson:"week"`
	Provider         string        `bson:"provider"`
	StoreID          string        `bson:"storeId,omitempty"`
	Lines            []lineDoc     `bson:"lines"`
	Excluded         []excludedDoc `bson:"excluded"`
	Links            []linkDoc     `bson:"links"`
	AffiliateTracked bool          `bson:"affiliateTracked"`
	// Active is stored only while true, for the partial unique index.
	Active       bool       `bson:"active,omitempty"`
	ClosedAt     *time.Time `bson:"closedAt,omitempty"`
	ClosedReason string     `bson:"closedReason,omitempty"`
	// Revision is missing (0) on handoffs stored before it existed.
	Revision  int64         `bson:"revision,omitempty"`
	CreatedBy bson.ObjectID `bson:"createdBy"`
	CreatedAt time.Time     `bson:"createdAt"`
	UpdatedAt time.Time     `bson:"updatedAt"`
}

func newSourceDoc(s LineSource) sourceDoc {
	d := sourceDoc{IngredientKey: s.IngredientKey, Name: s.Name, Category: s.Category, Unquantified: s.Unquantified,
		GroceryStatus: string(s.GroceryStatus), Amounts: make([]amountDoc, 0, len(s.Amounts))}
	for _, a := range s.Amounts {
		d.Amounts = append(d.Amounts, newAmountDoc(a.Quantity, a.Unit))
	}
	for _, r := range s.Recipes {
		d.Recipes = append(d.Recipes, recipeRefDoc(r))
	}
	d.Unsure = s.Unsure
	d.ExpiredNote = s.ExpiredNote
	d.Added = s.Added
	if s.OnHand != nil && s.Needed != nil {
		onHand, needed := newAmountDoc(s.OnHand.Quantity, s.OnHand.Unit), newAmountDoc(s.Needed.Quantity, s.Needed.Unit)
		d.OnHand, d.Needed = &onHand, &needed
	}
	return d
}

func (d sourceDoc) source() LineSource {
	s := LineSource{IngredientKey: d.IngredientKey, Name: d.Name, Category: d.Category, Unquantified: d.Unquantified, GroceryStatus: grocery.Status(d.GroceryStatus)}
	for _, a := range d.Amounts {
		s.Amounts = append(s.Amounts, Amount{Quantity: a.Quantity, Unit: a.Unit})
	}
	for _, r := range d.Recipes {
		s.Recipes = append(s.Recipes, RecipeRef(r))
	}
	s.Unsure = d.Unsure
	s.ExpiredNote = d.ExpiredNote
	s.Added = d.Added
	if d.OnHand != nil && d.Needed != nil {
		s.OnHand = &Amount{Quantity: d.OnHand.Quantity, Unit: d.OnHand.Unit}
		s.Needed = &Amount{Quantity: d.Needed.Quantity, Unit: d.Needed.Unit}
	}
	return s
}

func timeOrNil(t time.Time) *time.Time {
	if t.IsZero() {
		return nil
	}
	return &t
}

func timeOrZero(t *time.Time) time.Time {
	if t == nil {
		return time.Time{}
	}
	return t.UTC()
}

func newHandoffDoc(h Handoff, id, hid bson.ObjectID) (handoffDoc, error) {
	createdBy, err := userOID(h.CreatedBy)
	if err != nil {
		return handoffDoc{}, err
	}
	d := handoffDoc{
		ID: id, HouseholdID: hid, Week: h.Week, Provider: string(h.Provider), StoreID: h.StoreID,
		Lines: make([]lineDoc, 0, len(h.Lines)), Excluded: make([]excludedDoc, 0, len(h.Excluded)), Links: make([]linkDoc, 0, len(h.Links)),
		AffiliateTracked: h.AffiliateTracked, CreatedBy: createdBy, CreatedAt: h.CreatedAt, UpdatedAt: h.UpdatedAt,
		Active: h.Active, ClosedAt: timeOrNil(h.ClosedAt), ClosedReason: string(h.ClosedReason), Revision: h.Revision,
	}
	if d.Lines, err = newLineDocs(h.Lines); err != nil {
		return handoffDoc{}, err
	}
	for _, e := range h.Excluded {
		d.Excluded = append(d.Excluded, excludedDoc{
			Source: newSourceDoc(e.LineSource), Reason: string(e.Reason), ProductID: e.ProductID, ProductName: e.ProductName, Check: newLineCheckDoc(e.Check),
		})
	}
	for _, l := range h.Links {
		d.Links = append(d.Links, linkDoc{URL: l.URL, LineIDs: l.LineIDs, ItemCount: l.ItemCount})
	}
	return d, nil
}

func newLineDocs(lines []HandoffLine) ([]lineDoc, error) {
	out := make([]lineDoc, 0, len(lines))
	for _, l := range lines {
		confirmedBy, err := optionalUser(l.ConfirmedBy)
		if err != nil {
			return nil, err
		}
		skippedBy, err := optionalUser(l.SkippedBy)
		if err != nil {
			return nil, err
		}
		out = append(out, lineDoc{
			ID: l.ID, Source: newSourceDoc(l.LineSource), ProductID: l.ProductID, ProductName: l.ProductName,
			PackageSize: sizeDoc(l.PackageSize), Coverage: string(l.Coverage), ComputedPackages: l.ComputedPackages,
			Packages: l.Packages, Reason: string(l.Reason), CoversWeek: l.CoversWeek,
			Status: string(l.Status), Confirmed: l.ConfirmedPackages, PurchaseID: l.PurchaseID,
			ConfirmedBy: confirmedBy, ConfirmedAt: timeOrNil(l.ConfirmedAt), SkippedBy: skippedBy, SkippedAt: timeOrNil(l.SkippedAt),
			PriceCents: l.PriceCents, Pantry: string(l.Pantry), Check: newLineCheckDoc(l.Check),
		})
	}
	return out, nil
}

func (d handoffDoc) toHandoff() Handoff {
	h := Handoff{
		ID: d.ID.Hex(),
		Proposal: Proposal{
			HouseholdID: d.HouseholdID.Hex(), Week: d.Week, Provider: providers.Key(d.Provider), StoreID: d.StoreID,
			AffiliateTracked: d.AffiliateTracked,
		},
		Active: d.Active, ClosedAt: timeOrZero(d.ClosedAt), ClosedReason: CloseReason(d.ClosedReason), Revision: d.Revision,
		CreatedBy: hexOrEmpty(d.CreatedBy), CreatedAt: d.CreatedAt.UTC(), UpdatedAt: d.UpdatedAt.UTC(),
	}
	for _, l := range d.Lines {
		h.Lines = append(h.Lines, HandoffLine{
			ID: l.ID, LineSource: l.Source.source(), ProductID: l.ProductID, ProductName: l.ProductName,
			PackageSize: l.PackageSize.packageSize(), Coverage: providers.Coverage(l.Coverage),
			ComputedPackages: l.ComputedPackages, Packages: l.Packages, CoversWeek: l.CoversWeek,
			Reason: providers.Reason(l.Reason), Status: LineStatus(l.Status), ConfirmedPackages: l.Confirmed, PurchaseID: l.PurchaseID,
			ConfirmedBy: hexOrEmpty(l.ConfirmedBy), ConfirmedAt: timeOrZero(l.ConfirmedAt),
			SkippedBy: hexOrEmpty(l.SkippedBy), SkippedAt: timeOrZero(l.SkippedAt),
			PriceCents: l.PriceCents, Pantry: PantryTracking(l.Pantry), Check: l.Check.check(),
		})
	}
	for _, e := range d.Excluded {
		h.Excluded = append(h.Excluded, Excluded{
			LineSource: e.Source.source(), Reason: ExclusionReason(e.Reason), ProductID: e.ProductID, ProductName: e.ProductName, Check: e.Check.check(),
		})
	}
	for _, l := range d.Links {
		h.Links = append(h.Links, CartLink{URL: l.URL, LineIDs: l.LineIDs, ItemCount: l.ItemCount})
	}
	return h
}

// InsertHandoff implements Store.
func (s *MongoStore) InsertHandoff(ctx context.Context, h Handoff) (Handoff, error) {
	hid, err := householdOID(h.HouseholdID)
	if err != nil {
		return Handoff{}, err
	}
	d, err := newHandoffDoc(h, bson.NewObjectID(), hid)
	if err != nil {
		return Handoff{}, err
	}
	d.Active, d.ClosedAt, d.ClosedReason, d.Revision = true, nil, "", 1
	if _, err := s.handoffs.InsertOne(ctx, d); err != nil {
		return Handoff{}, translate(err)
	}
	return d.toHandoff(), nil
}

func handoffFilter(householdID, id string) (bson.D, error) {
	hid, err := householdOID(householdID)
	if err != nil {
		return nil, err
	}
	oid, err := mongodb.ParseID(id)
	if err != nil {
		return nil, ErrNotFound
	}
	return bson.D{{Key: "_id", Value: oid}, {Key: "householdId", Value: hid}}, nil
}

// ActiveHandoff implements Store.
func (s *MongoStore) ActiveHandoff(ctx context.Context, householdID, week string, provider providers.Key) (Handoff, error) {
	hid, err := householdOID(householdID)
	if err != nil {
		return Handoff{}, err
	}
	var d handoffDoc
	filter := bson.D{{Key: "householdId", Value: hid}, {Key: "week", Value: week}, {Key: "provider", Value: string(provider)}, {Key: "active", Value: true}}
	if err := s.handoffs.FindOne(ctx, filter).Decode(&d); err != nil {
		return Handoff{}, translate(err)
	}
	return d.toHandoff(), nil
}

// UpdateHandoffSend implements Store.
func (s *MongoStore) UpdateHandoffSend(ctx context.Context, h Handoff, revision int64) (Handoff, error) {
	filter, err := handoffFilter(h.HouseholdID, h.ID)
	if err != nil {
		return Handoff{}, err
	}
	// Handoffs stored before revisions existed have none, which reads as 0.
	if revision == 0 {
		filter = append(filter, bson.E{Key: "revision", Value: bson.D{{Key: "$in", Value: bson.A{nil, 0}}}})
	} else {
		filter = append(filter, bson.E{Key: "revision", Value: revision})
	}
	hid, _ := householdOID(h.HouseholdID)
	d, err := newHandoffDoc(h, bson.ObjectID{}, hid)
	if err != nil {
		return Handoff{}, err
	}
	res, err := s.handoffs.UpdateOne(ctx, filter, bson.D{
		{Key: "$set", Value: bson.D{
			{Key: "lines", Value: d.Lines}, {Key: "excluded", Value: d.Excluded}, {Key: "links", Value: d.Links},
			{Key: "storeId", Value: d.StoreID}, {Key: "affiliateTracked", Value: d.AffiliateTracked},
			{Key: "active", Value: true}, {Key: "updatedAt", Value: h.UpdatedAt},
		}},
		{Key: "$unset", Value: bson.D{{Key: "closedAt", Value: ""}, {Key: "closedReason", Value: ""}}},
		{Key: "$inc", Value: bson.D{{Key: "revision", Value: 1}}},
	})
	if err != nil {
		return Handoff{}, translate(err)
	}
	if res.MatchedCount == 0 {
		return Handoff{}, ErrConflict
	}
	return s.GetHandoff(ctx, h.HouseholdID, h.ID)
}

// RemovePendingLines implements Store.
func (s *MongoStore) RemovePendingLines(ctx context.Context, householdID, handoffID, ingredientKey string, at time.Time) (bool, error) {
	filter, err := lineFilter(householdID, handoffID, bson.D{{Key: "ingredientKey", Value: ingredientKey}, {Key: "status", Value: string(LinePending)}})
	if err != nil {
		return false, err
	}
	filter = append(filter, bson.E{Key: "active", Value: true})
	res, err := s.handoffs.UpdateOne(ctx, filter, bson.D{
		{Key: "$pull", Value: bson.D{{Key: "lines", Value: bson.D{{Key: "ingredientKey", Value: ingredientKey}, {Key: "status", Value: string(LinePending)}}}}},
		{Key: "$set", Value: bson.D{{Key: "updatedAt", Value: at}}},
		{Key: "$inc", Value: bson.D{{Key: "revision", Value: 1}}},
	})
	if err != nil {
		return false, translate(err)
	}
	return res.ModifiedCount > 0, nil
}

func closeUpdate(reason CloseReason, at time.Time) bson.D {
	return bson.D{
		{Key: "$set", Value: bson.D{{Key: "closedAt", Value: at}, {Key: "closedReason", Value: string(reason)}}},
		{Key: "$unset", Value: bson.D{{Key: "active", Value: ""}}},
	}
}

var notClosed = bson.E{Key: "closedAt", Value: bson.D{{Key: "$exists", Value: false}}}

// CloseHandoff implements Store.
func (s *MongoStore) CloseHandoff(ctx context.Context, householdID, handoffID string, reason CloseReason, at time.Time) error {
	filter, err := handoffFilter(householdID, handoffID)
	if err != nil {
		return err
	}
	_, err = s.handoffs.UpdateOne(ctx, append(filter, notClosed), closeUpdate(reason, at))
	return translate(err)
}

// CloseWeekHandoffs implements Store.
func (s *MongoStore) CloseWeekHandoffs(ctx context.Context, householdID, week string, reason CloseReason, at time.Time) (int, error) {
	hid, err := householdOID(householdID)
	if err != nil {
		return 0, err
	}
	res, err := s.handoffs.UpdateMany(ctx, bson.D{{Key: "householdId", Value: hid}, {Key: "week", Value: week}, notClosed}, closeUpdate(reason, at))
	if err != nil {
		return 0, translate(err)
	}
	return int(res.ModifiedCount), nil
}

// ReopenHandoff implements Store.
func (s *MongoStore) ReopenHandoff(ctx context.Context, householdID, handoffID string, at time.Time) error {
	filter, err := handoffFilter(householdID, handoffID)
	if err != nil {
		return err
	}
	res, err := s.handoffs.UpdateOne(ctx, filter, bson.D{
		{Key: "$set", Value: bson.D{{Key: "active", Value: true}, {Key: "updatedAt", Value: at}}},
		{Key: "$unset", Value: bson.D{{Key: "closedAt", Value: ""}, {Key: "closedReason", Value: ""}}},
		{Key: "$inc", Value: bson.D{{Key: "revision", Value: 1}}},
	})
	if err != nil {
		return translate(err)
	}
	if res.MatchedCount == 0 {
		return ErrNotFound
	}
	return nil
}

// GetHandoff implements Store.
func (s *MongoStore) GetHandoff(ctx context.Context, householdID, id string) (Handoff, error) {
	hid, err := householdOID(householdID)
	if err != nil {
		return Handoff{}, err
	}
	oid, err := mongodb.ParseID(id)
	if err != nil {
		return Handoff{}, ErrNotFound
	}
	var d handoffDoc
	if err := s.handoffs.FindOne(ctx, bson.D{{Key: "_id", Value: oid}, {Key: "householdId", Value: hid}}).Decode(&d); err != nil {
		return Handoff{}, translate(err)
	}
	return d.toHandoff(), nil
}

// ListHandoffs implements Store.
func (s *MongoStore) ListHandoffs(ctx context.Context, householdID string, f HandoffFilter) ([]Handoff, error) {
	hid, err := householdOID(householdID)
	if err != nil {
		return nil, err
	}
	filter := bson.D{{Key: "householdId", Value: hid}}
	if f.Week != "" {
		filter = append(filter, bson.E{Key: "week", Value: f.Week})
	}
	switch f.Status {
	case HandoffOpen:
		filter = append(filter, bson.E{Key: "lines.status", Value: string(LinePending)})
	case HandoffDone:
		filter = append(filter, bson.E{Key: "lines.status", Value: bson.D{{Key: "$ne", Value: string(LinePending)}}})
	}
	limit := f.Limit
	if limit <= 0 {
		limit = defaultHandoffList
	}
	cur, err := s.handoffs.Find(ctx, filter, options.Find().SetSort(bson.D{{Key: "createdAt", Value: -1}, {Key: "_id", Value: -1}}).SetLimit(int64(limit)))
	if err != nil {
		return nil, translate(err)
	}
	var docs []handoffDoc
	if err := cur.All(ctx, &docs); err != nil {
		return nil, translate(err)
	}
	out := make([]Handoff, 0, len(docs))
	for _, d := range docs {
		out = append(out, d.toHandoff())
	}
	return out, nil
}

func lineFilter(householdID, handoffID string, match bson.D) (bson.D, error) {
	hid, err := householdOID(householdID)
	if err != nil {
		return nil, err
	}
	oid, err := mongodb.ParseID(handoffID)
	if err != nil {
		return nil, ErrNotFound
	}
	return bson.D{{Key: "_id", Value: oid}, {Key: "householdId", Value: hid}, {Key: "lines", Value: bson.D{{Key: "$elemMatch", Value: match}}}}, nil
}

// incRevision is part of every update to a handoff's lines, so a send that
// read the lines before the change conflicts instead of overwriting it.
var incRevision = bson.E{Key: "$inc", Value: bson.D{{Key: "revision", Value: 1}}}

// ClaimLine implements Store.
func (s *MongoStore) ClaimLine(ctx context.Context, householdID, handoffID, lineID string, now, staleBefore time.Time) (bool, error) {
	filter, err := lineFilter(householdID, handoffID, bson.D{
		{Key: "id", Value: lineID},
		{Key: "status", Value: bson.D{{Key: "$ne", Value: string(LineConfirmed)}}},
		{Key: "$or", Value: bson.A{
			bson.D{{Key: "claimedAt", Value: bson.D{{Key: "$exists", Value: false}}}},
			bson.D{{Key: "claimedAt", Value: bson.D{{Key: "$lt", Value: staleBefore}}}},
		}},
	})
	if err != nil {
		return false, err
	}
	res, err := s.handoffs.UpdateOne(ctx, filter, bson.D{{Key: "$set", Value: bson.D{{Key: "lines.$.claimedAt", Value: now}}}, incRevision})
	if err != nil {
		return false, translate(err)
	}
	return res.MatchedCount > 0, nil
}

// ReleaseLine implements Store.
func (s *MongoStore) ReleaseLine(ctx context.Context, householdID, handoffID, lineID string) error {
	filter, err := lineFilter(householdID, handoffID, bson.D{{Key: "id", Value: lineID}})
	if err != nil {
		return err
	}
	_, err = s.handoffs.UpdateOne(ctx, filter, bson.D{{Key: "$unset", Value: bson.D{{Key: "lines.$.claimedAt", Value: ""}}}, incRevision})
	return translate(err)
}

// ConfirmLine implements Store.
func (s *MongoStore) ConfirmLine(ctx context.Context, householdID, handoffID string, line HandoffLine, at time.Time) error {
	filter, err := lineFilter(householdID, handoffID, bson.D{{Key: "id", Value: line.ID}})
	if err != nil {
		return err
	}
	by, err := userOID(line.ConfirmedBy)
	if err != nil {
		return err
	}
	res, err := s.handoffs.UpdateOne(ctx, filter, bson.D{
		{Key: "$set", Value: bson.D{
			{Key: "lines.$.status", Value: string(LineConfirmed)}, {Key: "lines.$.confirmedPackages", Value: line.ConfirmedPackages},
			{Key: "lines.$.purchaseId", Value: line.PurchaseID}, {Key: "lines.$.confirmedBy", Value: by},
			{Key: "lines.$.confirmedAt", Value: line.ConfirmedAt}, {Key: "lines.$.pantry", Value: string(line.Pantry)},
			{Key: "updatedAt", Value: at},
		}},
		{Key: "$unset", Value: bson.D{{Key: "lines.$.claimedAt", Value: ""}, {Key: "lines.$.skippedBy", Value: ""}, {Key: "lines.$.skippedAt", Value: ""}}},
		incRevision,
	})
	if err != nil {
		return translate(err)
	}
	if res.MatchedCount == 0 {
		return ErrNotFound
	}
	return nil
}

// SkipLine implements Store.
func (s *MongoStore) SkipLine(ctx context.Context, householdID, handoffID, lineID, userID string, at time.Time) (bool, error) {
	filter, err := lineFilter(householdID, handoffID, bson.D{{Key: "id", Value: lineID}, {Key: "status", Value: string(LinePending)}})
	if err != nil {
		return false, err
	}
	by, err := userOID(userID)
	if err != nil {
		return false, err
	}
	res, err := s.handoffs.UpdateOne(ctx, filter, bson.D{{Key: "$set", Value: bson.D{
		{Key: "lines.$.status", Value: string(LineSkipped)}, {Key: "lines.$.skippedBy", Value: by},
		{Key: "lines.$.skippedAt", Value: at}, {Key: "updatedAt", Value: at},
	}}, incRevision})
	if err != nil {
		return false, translate(err)
	}
	return res.MatchedCount > 0, nil
}
