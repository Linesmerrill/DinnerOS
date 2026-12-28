package recipes

import (
	"slices"
	"strings"
	"testing"

	"github.com/Linesmerrill/DinnerOS/api/internal/grocery"
)

func cardRecipe(steps []string, names ...string) Recipe {
	r := Recipe{ID: "r", Name: "Test Dinner", Servings: []int{2}}
	for i, s := range steps {
		r.Steps = append(r.Steps, Step{Index: i + 1, Text: s})
	}
	for _, n := range names {
		r.Ingredients = append(r.Ingredients, RecipeIngredient{Name: n})
	}
	return r
}

func annotated(r Recipe) Instructions { return Annotate(r, 2, grocery.Specialties{}, true) }

func TestStepTitles(t *testing.T) {
	porkSteps := []string{
		"Bring a large pot of salted water to a boil. Peel and dice 12 oz potatoes into ½-inch pieces. Mince 2 cloves garlic.",
		"Add potatoes to the boiling water and cook until tender, 12 to 15 minutes. Drain and return to pot. Mash with 2 Tbsp butter and sour cream until smooth.",
		"Pat pork chops dry and season all over with salt and pepper. Add pork and cook until browned, 4 to 6 minutes per side. Move to a plate.",
		"Heat a drizzle of oil in a second pan. Add green beans and cook, stirring, until browned and tender, 5 to 7 minutes.",
		"Add shallot and cook, stirring, 1 to 2 minutes.\nStir in ¼ cup water and cream cheese. Cook, whisking constantly, until gravy is smooth and has slightly thickened, 2 to 3 minutes.",
		"Divide pork, mashed potatoes, and green beans between plates. Spoon gravy over pork and serve.",
	}
	got := annotated(cardRecipe(porkSteps, "Potatoes", "Garlic", "Butter", "Sour Cream", "Pork Chops", "Green Beans", "Shallot", "Cream Cheese"))
	var titles []string
	for _, s := range got.Steps {
		titles = append(titles, s.Title)
	}
	want := []string{"Prep", "Cook Potatoes", "Cook Pork", "Cook Green Beans", "Make Gravy", "Serve"}
	if !slices.Equal(titles, want) {
		t.Errorf("titles = %q, want %q", titles, want)
	}
}

func TestStepTitleCases(t *testing.T) {
	cases := []struct{ name, text, want string }{
		{"the recipe's own title", "Make the Filling: Whisk eggs and milk.", "Make the Filling"},
		{"its own title on its own line", "COOK PASTA\nBring a pot of water to a boil.", "Cook Pasta"},
		{"a tip isn't a title", "Tip: Use a big pan. Roast carrots until tender, 20 minutes.", "Roast Carrots"},
		{"pasta by its timer", "Add rigatoni to the boiling water and cook pasta until al dente, 9 to 11 minutes.", "Cook Pasta"},
		{"roasting", "Toss carrots with oil on a baking sheet. Roast until browned, 20 to 25 minutes.", "Roast Carrots"},
		{"meatballs", "Combine beef and breadcrumbs. Form mixture into meatballs.", "Form Meatballs"},
		{"a sauce that's only used", "Add carrots to the pan with half the sauce and cook 3 minutes.", "Cook Carrots"},
		{"the chicken, not the strips", "Add chicken breast strips and cook until browned, 5 minutes.", "Cook Chicken"},
		{"several things mixed", "Combine beef, carrots, and salt in a bowl.", "Mix"},
		{"a marinade", "Put beef in a bag, pour in the marinade, and chill for 1 hour.", "Marinate"},
		{"added, not cooked", "Pile 4 carrots around the edge.", "Add Carrots"},
		{"a rest", "Cover and let it sit off the heat, 3 minutes. Stir, then let it rest, 4 minutes more.", "Rest"},
		{"nothing to go on", "Repeat with the others.", ""},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			got := annotated(cardRecipe([]string{"Wash the produce.", c.text, "Serve."}, "Carrots", "Beef", "Rigatoni", "Salt", "Chicken Breast Strips")).Steps[1].Title
			if got != c.want {
				t.Errorf("title = %q, want %q", got, c.want)
			}
		})
	}
	last := annotated(cardRecipe([]string{"Wash the carrots.", "Toss carrots with butter, divide between bowls, and serve."}, "Carrots", "Butter")).Steps[1].Title
	if last != "Finish & Serve" {
		t.Errorf("last title = %q", last)
	}
}

func TestTitlesAreShort(t *testing.T) {
	got := annotated(cardRecipe([]string{"Wash up.", "Sear boneless skinless chicken breasts, 5 minutes.", "Serve."}, "Boneless Skinless Chicken Breasts"))
	if words := strings.Fields(got.Steps[1].Title); len(words) == 0 || len(words) > maxTitleWords {
		t.Errorf("title = %q", got.Steps[1].Title)
	}
}

func TestCardTools(t *testing.T) {
	r := cardRecipe([]string{
		"Bring a large pot of water to a boil.", "Drain in a strainer and return to pot. Heat oil in a large pan.",
		"Whisk in a small bowl. Add to pan. Line a sheet pan with foil.",
	})
	// "Whisk in a bowl" is something to do, not something to get out.
	want := []string{"Large Pot", "Strainer", "Large Pan", "Small Bowl", "Baking Sheet", "Foil"}
	if got := cardTools(r); !slices.Equal(got, want) {
		t.Errorf("tools = %q", got)
	}
	r.Utensils = []string{"Small Pot", "small pot", "Large Pan"}
	if got := cardTools(r); !slices.Equal(got, []string{"Small Pot", "Large Pan"}) {
		t.Errorf("the recipe's own tools = %q", got)
	}
}

func TestCardStaples(t *testing.T) {
	r := cardRecipe([]string{"Cook."}, "Potatoes", "Salt", "Butter", "Black Pepper", "Bell Pepper", "Salt", "Soy Sauce")
	r.Ingredients[2].Amounts = []Amount{{Servings: 2, Quantity: "2", Unit: "tbsp"}}
	r.Ingredients[6].PantryStaple = true
	got := annotated(r).Card.Staples
	want := []CardStaple{{Name: "Salt"}, {Name: "Butter", Amount: "2 Tbsp"}, {Name: "Black Pepper"}, {Name: "Soy Sauce"}}
	if !slices.Equal(got, want) {
		t.Errorf("staples = %+v, want %+v", got, want)
	}
}

func TestCardTip(t *testing.T) {
	r := cardRecipe([]string{"Cook chicken 5 minutes. TIP: Lower the heat if it browns too fast. Rest it."}, "Chicken Breasts")
	if got := annotated(r).Card.Tip; got != "Lower the heat if it browns too fast." {
		t.Errorf("tip = %q", got)
	}
	r.Steps[0].Text = "Cook chicken 5 minutes."
	if got := annotated(r).Card.Tip; got != "Cook to these temperatures. Chicken Breasts: 165°F." {
		t.Errorf("tip = %q", got)
	}
	if got := annotated(cardRecipe([]string{"Boil carrots."}, "Carrots")).Card.Tip; got != "" {
		t.Errorf("tip = %q", got)
	}
}

// Every made-up recipe in the corpus gets titles that fit and read as titles.
func TestCorpusTitles(t *testing.T) {
	missing, steps := 0, 0
	for _, c := range loadCorpus(t) {
		for _, st := range annotated(c.recipe()).Steps {
			steps++
			if st.Title == "" {
				missing++
			}
			if n := len(strings.Fields(st.Title)); n > maxTitleWords || strings.ContainsAny(st.Title, ":.,") {
				t.Errorf("%s step %d: title %q", c.Name, st.Index, st.Title)
			}
		}
	}
	if missing*20 > steps {
		t.Errorf("%d of %d steps have no title", missing, steps)
	}
}
