package recipes

import (
	"context"
	"hash/maphash"
)

// CatalogEntry is one recipe of Catalog's read, as stored. A caller that
// keeps what it derives from a recipe (Autopilot's attributes, for one) can
// tell from Sum whether the stored recipe changed, whoever changed it — the
// API, a command-line tool, or a migration — and decode only what did.
type CatalogEntry struct {
	ID string
	// Sum fingerprints the stored document within this process: equal sums
	// mean the same stored recipe. 0 means there is no fingerprint (a store
	// that can't provide one), and the recipe must be treated as new.
	Sum    uint64
	decode func() (Recipe, error)
}

// Recipe decodes the entry. It is valid only during the ScanCatalog
// callback that received the entry.
func (e CatalogEntry) Recipe() (Recipe, error) { return e.decode() }

// catalogScanner is implemented by stores that can hand Catalog's documents
// over undecoded. *MongoStore implements it.
type catalogScanner interface {
	ScanCatalog(ctx context.Context, householdID string, limit int, fn func(CatalogEntry) error) error
}

// catalogSeed keys catalog fingerprints. Sums are only compared within this
// process, so a per-process seed is enough.
var catalogSeed = maphash.MakeSeed()

// ScanCatalog reads what Catalog reads, in the same order and with the same
// limit, and calls fn for each recipe with its fingerprint, decoding it only
// when fn asks. A store that can't fingerprint documents reads Catalog and
// gives every entry Sum 0.
func (s *Service) ScanCatalog(ctx context.Context, householdID string, fn func(CatalogEntry) error) error {
	if householdID == "" {
		return errHouseholdRequired
	}
	if scanner, ok := s.store.(catalogScanner); ok {
		return scanner.ScanCatalog(ctx, householdID, MaxCatalogRecipes, fn)
	}
	list, err := s.store.ListCatalog(ctx, householdID, MaxCatalogRecipes)
	if err != nil {
		return err
	}
	for _, r := range list {
		if err := fn(CatalogEntry{ID: r.ID, decode: func() (Recipe, error) { return r, nil }}); err != nil {
			return err
		}
	}
	return nil
}
