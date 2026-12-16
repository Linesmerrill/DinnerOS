# migrations

MongoDB has no schema, but DinnerOS still has **intentional structure**:
indexes, unique constraints, and occasional data backfills.

- **Indexes** are declared next to the repository that relies on them (each
  domain package owns its collection) and applied idempotently at startup via
  `createIndexes`. Creating an index that already exists is a no-op.
- **Data migrations** (backfills, field renames) live in this directory as
  numbered, idempotent Go steps recorded in a `schema_migrations` collection so
  each runs once per database.

Rules:

1. Migrations must be safe to re-run.
2. Never delete user data in a migration without an explicit, reviewed plan.
3. Migrations must not contain personal data or credentials.

`runner.go` runs them in the background when the API starts (`cmd/server`). Each
is claimed in `schema_migrations` (`running`, then `done` or `failed`); a failed
or stalled one runs again on the next start, and a done one never does. Each
logs one line: `migration <id> done: ...`.

| id | what |
|---|---|
| `starter-descriptions-768` | Starter descriptions in DinnerOS's own words (decision 768), after copying `recipes` and `recipe_catalog` into dated backup collections. |
| `street-cart-turmeric` | Street Cart-Style Chicken Bowls' turmeric set to what its steps use (¼ tsp for 2, ½ tsp for 4). |
| `starter-region-cuisines` | Starters whose only cuisine is a region, which is never shown (decision 732), get a real one by name (`starterRegionCuisines`): Ginger Chicken & Rice Bowls Japanese, Orange and Cashew Chicken Stir-Fry Chinese, and so on. Names still showing none are noted on the row as `stillHidden`. Before any change it copies `recipes` and `recipe_catalog` to `<name>_backup_<yyyymmdd>_regioncuisines`, checked by count, once. |
| `shared-photo-checks-124` | Queues the explicit-image check for every Shared Recipes photo shared before it existed; the API's worker checks them at its rate limit. |
| `report-hides-124` | Gives each earlier report the hide it now makes, so reported recipes stay hidden from their reporters and can be shown again from Household > Hidden Recipes. |
| `recipe-proofread` | The Dec 8 2026 recipe proofread data fixes (`internal/recipeproofread/plan.json`): missing amounts at some sizes, a can or thumb for a bare count, servings notes left in steps, and steps naming a protein the list doesn't have. It changes only the starter household's recipes and Merrill's, and the Shared Recipes entries of those recipes (matched by catalog key). Other households' recipes are never touched. Each change is written only while the field still holds its old value, so a rerun changes nothing. Before any write it copies the documents it will change to `recipes_backup_<yyyymmdd>_proofread` and `recipe_catalog_backup_<yyyymmdd>_proofread`. The copies are checked, and their names and counts are noted on the row. `go run ./cmd/proofreadfix -report <file>` shows the changes without writing. |
| `recipe-canned-amounts` | Starter lines that count a can with no unit ("1 Black Beans") get the can's ounces the other starters use, times the count, at every serving size: 13.4 oz for black beans, cannellini beans, chickpeas and corn, 13.76 oz for crushed tomatoes (`recipes.CanOunces`). A step that states the count says the same ounces. Same scope, guards and backups as `recipe-proofread`, into `<collection>_backup_<yyyymmdd>_cannedamounts`. Items no starter writes in ounces (kidney beans, lentils) and corn used as ears are left alone and listed on the row as `needsPerson`. `go run ./cmd/proofreadfix -canned -report <file>` shows the changes without writing. |
| `chipotle-chili-powder` | Recipe ingredient lines named "Chipotle Powder" renamed to "Chipotle Chili Powder" (and the same words in the line's raw text). Same scope as `recipe-proofread`: the starter household's recipes, Merrill's, and the Shared Recipes entries of those recipes; other households are never written. Each rename is written only while the line still has the old name, so a rerun changes nothing. Before any write it copies the documents it will change to `<collection>_backup_<yyyymmdd>_chipotle`, checked by count. `go run ./cmd/proofreadfix -chipotle` prints the counts without writing. |
