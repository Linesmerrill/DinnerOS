package ingredients

import "testing"

func TestInSentence(t *testing.T) {
	for _, tc := range []struct{ name, want string }{
		{"Sour Cream", "sour cream"},
		{"sour cream", "sour cream"},
		{"Greek Yogurt", "Greek yogurt"},
		{"Dijon Mustard", "Dijon mustard"},
		{"BBQ Sauce", "BBQ sauce"},
		{"McCormick Taco Seasoning", "McCormick taco seasoning"},
		{"  Heavy   Cream ", "heavy cream"},
		{"Jalapeño", "jalapeño"},
		{"", ""},
	} {
		if got := InSentence(tc.name); got != tc.want {
			t.Errorf("InSentence(%q) = %q, want %q", tc.name, got, tc.want)
		}
	}
}
