package catalog

import (
	"cmp"
	"context"
	"fmt"
	"slices"
	"sync"
	"time"

	"github.com/Linesmerrill/DinnerOS/api/internal/recipes"
)

// memoryStore is an in-memory Store for unit tests. Its ordering mirrors
// MongoStore: folded name, then ID.
type memoryStore struct {
	mu      sync.Mutex
	next    int
	entries []Recipe

	upsertCalls int
	// scanLimit records the limit the last Scan was given.
	scanLimit int
}

func newMemoryStore() *memoryStore { return &memoryStore{} }

func (m *memoryStore) id() string {
	m.next++
	return fmt.Sprintf("%024x", m.next)
}

func (m *memoryStore) Upsert(_ context.Context, entries []Recipe, now time.Time) (int, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	m.upsertCalls++
	written := 0
	for _, e := range entries {
		if e.CatalogKey == "" {
			continue
		}
		e.Content = Content(e.Content)
		e.Fingerprint, e.GroupKeys = Fingerprint(e.Content), nil
		// By entry key, as MongoStore does; an entry with an origin and no
		// entry yet adopts an origin-less one under its legacy key.
		i := slices.IndexFunc(m.entries, func(o Recipe) bool { return o.entryKey() == e.entryKey() })
		if legacy := recipes.LegacyCatalogKey(e.Content); i < 0 && e.Origin != "" && legacy != "" {
			i = slices.IndexFunc(m.entries, func(o Recipe) bool { return o.Origin == "" && o.CatalogKey == legacy })
		}
		// Like MongoStore, the photo check is the store's: kept while the
		// photo is the same, pending for a new one.
		e.PhotoCheck = photoCheckFor(e.Content.ImageURL, PhotoCheck{})
		if i >= 0 {
			e.PhotoCheck = photoCheckFor(e.Content.ImageURL, m.entries[i].PhotoCheck)
		}
		if i < 0 {
			e.ID = m.id()
			e.Content.ID = e.ID
			e.FirstPublishedAt, e.UpdatedAt = now, now
			m.entries = append(m.entries, e)
			written++
			continue
		}
		prev := m.entries[i]
		// Content clears the entry's own ID, as newEntryDoc does before it
		// hashes, so an unchanged re-publish hashes the same.
		if contentHash(Content(prev.Content)) == contentHash(e.Content) && prev.entryKey() == e.entryKey() && prev.CatalogKey == e.CatalogKey &&
			prev.Publisher == e.Publisher {
			continue
		}
		e.ID, e.Content.ID, e.FirstPublishedAt, e.UpdatedAt = prev.ID, prev.ID, prev.FirstPublishedAt, now
		m.entries[i] = e
		written++
	}
	return written, nil
}

func (m *memoryStore) Get(_ context.Context, id string) (Recipe, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	for _, e := range m.entries {
		if e.ID != id {
			continue
		}
		e.GroupKeys = []string{e.CatalogKey}
		for _, o := range m.entries {
			if o.ID != e.ID && e.Fingerprint != "" && o.Fingerprint == e.Fingerprint {
				e.GroupKeys = append(e.GroupKeys, o.CatalogKey)
			}
		}
		return e, nil
	}
	return Recipe{}, ErrNotFound
}

// Search mirrors MongoStore.Search: groups with a matching, unhidden entry,
// ordered by their lowest folded matching name, then group, each shown as its
// best copy from the whole group.
func (m *memoryStore) Search(_ context.Context, f Filter) ([]Recipe, int, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	hidden := map[string]bool{}
	for _, g := range f.HiddenGroups {
		hidden[g] = true
	}
	nameKey := map[string]string{}
	for _, e := range m.entries {
		if !matches(e, f) || isHidden(e, hidden) {
			continue
		}
		g := groupKey(e)
		if k, ok := nameKey[g]; !ok || fold(e.Content.Name) < k {
			nameKey[g] = fold(e.Content.Name)
		}
	}
	var hits []Recipe
	for _, rep := range Dedupe(m.entries) {
		if _, ok := nameKey[groupKey(rep)]; ok {
			hits = append(hits, rep)
		}
	}
	slices.SortStableFunc(hits, func(a, b Recipe) int {
		if c := cmp.Compare(nameKey[groupKey(a)], nameKey[groupKey(b)]); c != 0 {
			return c
		}
		return cmp.Compare(groupKey(a), groupKey(b))
	})
	total := len(hits)
	if f.Offset >= total {
		return nil, total, nil
	}
	return hits[f.Offset:min(f.Offset+f.Limit, total)], total, nil
}

func (m *memoryStore) Scan(_ context.Context, limit int) ([]Recipe, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	m.scanLimit = limit
	out := Dedupe(m.entries)
	slices.SortFunc(out, func(a, b Recipe) int { return cmp.Compare(a.ID, b.ID) })
	if len(out) > limit {
		out = out[:limit]
	}
	return out, nil
}

func (m *memoryStore) Cuisines(context.Context) ([]string, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	var out []string
	for _, e := range m.entries {
		if !servable(e) {
			continue
		}
		for _, c := range e.Content.Cuisines {
			if !slices.Contains(out, c) {
				out = append(out, c)
			}
		}
	}
	return out, nil
}

func (m *memoryStore) Groups(_ context.Context, ids []string) (map[string]string, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	out := map[string]string{}
	for _, id := range ids {
		out[id] = idGroup(id)
		for _, e := range m.entries {
			if e.ID == id {
				out[id] = groupKey(e)
			}
		}
	}
	return out, nil
}

func (m *memoryStore) IDsByPublisher(_ context.Context, publishers []string) ([]string, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	var out []string
	for _, e := range m.entries {
		if e.Publisher != "" && slices.Contains(publishers, e.Publisher) {
			out = append(out, e.ID)
		}
	}
	return out, nil
}

// fakeLibrary is a household's recipes as the catalog sees them.
type fakeLibrary struct {
	// have maps householdID -> catalogKey -> recipeID.
	have map[string]map[string]string
	// added records every AddFromCatalog call as "householdID/name".
	added []string
	// photos records the photo each AddFromCatalog call copied.
	photos []string
	err    error
}

func newFakeLibrary() *fakeLibrary { return &fakeLibrary{have: map[string]map[string]string{}} }

func (f *fakeLibrary) InLibrary(_ context.Context, householdID string, keys []string) (map[string]string, error) {
	if f.err != nil {
		return nil, f.err
	}
	out := map[string]string{}
	for _, k := range keys {
		if id, ok := f.have[householdID][k]; ok {
			out[k] = id
		}
	}
	return out, nil
}

func (f *fakeLibrary) AddFromCatalog(_ context.Context, householdID string, content recipes.Recipe) (recipes.Recipe, bool, error) {
	if f.err != nil {
		return recipes.Recipe{}, false, f.err
	}
	key := recipes.CatalogKey(content)
	if f.have[householdID] == nil {
		f.have[householdID] = map[string]string{}
	}
	f.added = append(f.added, householdID+"/"+content.Name)
	f.photos = append(f.photos, content.ImageURL)
	if id, ok := f.have[householdID][key]; ok {
		content.ID = id
		return content, false, nil
	}
	id := fmt.Sprintf("%024x", len(f.added)+900)
	f.have[householdID][key] = id
	content.ID, content.HouseholdID = id, householdID
	return content, true, nil
}

// photoCheckFor is the check MongoStore's Upsert keeps for imageURL.
func photoCheckFor(imageURL string, prev PhotoCheck) PhotoCheck {
	switch {
	case imageURL == "":
		return PhotoCheck{}
	case prev.ImageURL == imageURL:
		return prev
	default:
		return PhotoCheck{ImageURL: imageURL, Status: PhotoPending}
	}
}

func (m *memoryStore) QueuedPhotoChecks(_ context.Context, now time.Time, limit int) ([]Recipe, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	var out []Recipe
	for _, e := range m.entries {
		c := e.PhotoCheck
		if c.Status != PhotoPending || e.Content.ImageURL == "" || c.Attempts >= MaxPhotoCheckAttempts || c.RetryAt.After(now) {
			continue
		}
		out = append(out, e)
	}
	slices.SortStableFunc(out, func(a, b Recipe) int { return cmp.Compare(a.PhotoCheck.Attempts, b.PhotoCheck.Attempts) })
	if len(out) > limit {
		out = out[:limit]
	}
	return out, nil
}

func (m *memoryStore) SavePhotoCheck(_ context.Context, id string, check PhotoCheck) (bool, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	for i, e := range m.entries {
		if e.ID == id {
			if e.Content.ImageURL != check.ImageURL {
				return false, nil
			}
			m.entries[i].PhotoCheck = check
			return true, nil
		}
	}
	return false, ErrNotFound
}

// memoryHides is an in-memory HideStore for tests and tools.
type memoryHides struct{ list []Hide }

func (m *memoryHides) Add(_ context.Context, h Hide) error {
	if !slices.ContainsFunc(m.list, func(o Hide) bool { return o.HouseholdID == h.HouseholdID && o.CatalogID == h.CatalogID }) {
		m.list = append(m.list, h)
	}
	return nil
}

func (m *memoryHides) Remove(_ context.Context, householdID, catalogID string) (bool, error) {
	n := len(m.list)
	m.list = slices.DeleteFunc(m.list, func(o Hide) bool { return o.HouseholdID == householdID && o.CatalogID == catalogID })
	return len(m.list) < n, nil
}

func (m *memoryHides) List(_ context.Context, householdID string) ([]Hide, error) {
	var out []Hide
	for i := len(m.list) - 1; i >= 0; i-- {
		if m.list[i].HouseholdID == householdID {
			out = append(out, m.list[i])
		}
	}
	return out, nil
}
