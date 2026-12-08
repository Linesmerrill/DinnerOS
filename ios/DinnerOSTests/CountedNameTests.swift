import Foundation
import Testing

@testable import DinnerOS

/// A bare count above one makes the name under it plural (Hark's recipe proofread, 637 lines
/// like "2 Lime"; build 135).
struct CountedNameTests {
    /// Every name the proofread flagged, as the count reads it.
    static let proofread: [(amount: String, name: String, shown: String)] = [
        ("2", "Apple", "Apples"),
        ("2", "Apple Crisp", "Apple Crisp"),
        ("2", "Asian Chop Salad Kit", "Asian Chop Salad Kits"),
        ("2", "Baby Broccoli", "Baby Broccoli"),
        ("2", "Baby Iceberg Lettuce", "Baby Iceberg Lettuce"),
        ("2", "Baby Lettuce", "Baby Lettuce"),
        ("2", "Bell Pepper", "Bell Peppers"),
        ("2", "Blood Orange", "Blood Oranges"),
        ("2", "Broccoli", "Broccoli"),
        ("2", "Chicken Demi-Glace", "Chicken Demi-Glace"),
        ("2", "Chili Pepper", "Chili Peppers"),
        ("4", "Chocolate Chip Banana Muffin", "Chocolate Chip Banana Muffins"),
        ("2", "Ciabatta", "Ciabatta"),
        ("2", "Ciabatta Bread", "Ciabatta Bread"),
        ("4", "Cinnamon Crumb Cake Muffin", "Cinnamon Crumb Cake Muffins"),
        ("2", "Cinnamon Waffle", "Cinnamon Waffles"),
        ("2", "Conehead Cabbage", "Conehead Cabbages"),
        ("2", "Crumble Crunch Apple Blossom", "Crumble Crunch Apple Blossoms"),
        ("2", "Cucumber", "Cucumbers"),
        ("2", "Demi-Baguette", "Demi-Baguettes"),
        ("2", "Double Berry Cobbler", "Double Berry Cobblers"),
        ("2", "Green Bell Pepper", "Green Bell Peppers"),
        ("2", "Honey Butter Corn Bread", "Honey Butter Corn Bread"),
        ("2", "Jalapeño", "Jalapeños"),
        ("2", "Kimchi", "Kimchi"),
        ("2", "Kiwi", "Kiwis"),
        ("2", "Lemon", "Lemons"),
        ("4", "Lemon Muffin", "Lemon Muffins"),
        ("4", "Liege Waffle", "Liege Waffles"),
        ("2", "Lime", "Limes"),
        ("2", "Long Green Pepper", "Long Green Peppers"),
        ("2", "Mandarin Orange", "Mandarin Oranges"),
        ("4", "Mango Upside-Down Bundt Cake", "Mango Upside-Down Bundt Cakes"),
        ("2", "Mini Cucumber", "Mini Cucumbers"),
        ("2", "Naan Bread", "Naan Bread"),
        ("2", "Onion", "Onions"),
        ("2", "Orange", "Oranges"),
        ("2", "Oven-Ready Tray", "Oven-Ready Trays"),
        ("2", "Parmesan Cheese Block", "Parmesan Cheese Blocks"),
        ("4", "Peach", "Peaches"),
        ("2", "Persian Cucumber", "Persian Cucumbers"),
        ("2", "Pita Bread", "Pita Bread"),
        ("2", "Poblano Pepper", "Poblano Peppers"),
        ("2", "Red Bell Pepper", "Red Bell Peppers"),
        ("2", "Red Onion", "Red Onions"),
        ("2", "Roma Tomato", "Roma Tomatoes"),
        ("2", "Russet Potato", "Russet Potatoes"),
        ("2", "Sesame Ginger Chicken Gyoza", "Sesame Ginger Chicken Gyoza"),
        ("2", "Sesame Ginger Crunch", "Sesame Ginger Crunch"),
        ("2", "Shallot", "Shallots"),
        ("2", "Sliced Dill Pickle", "Sliced Dill Pickles"),
        ("2", "Sweet Potato", "Sweet Potatoes"),
        ("2", "Tofu", "Tofu"),
        ("2", "Tomato", "Tomatoes"),
        ("2", "Vanilla Delight Cheesecake", "Vanilla Delight Cheesecakes"),
        ("4", "White Chocolate Raspberry Swirl Cheesecake", "White Chocolate Raspberry Swirl Cheesecakes"),
        ("4", "Wonder Monday Key Lime Pie Cheesecake", "Wonder Monday Key Lime Pie Cheesecakes"),
        ("2", "Yellow Onion", "Yellow Onions"),
    ]

    @Test func everyProofreadNameReadsRightAfterItsCount() {
        for (amount, name, shown) in Self.proofread {
            #expect(RecipeFormat.countedName(name, amount: amount) == shown, "\(amount) \(name)")
        }
    }

    @Test func oneOrLessKeepsTheName() {
        #expect(RecipeFormat.countedName("Red Onion", amount: "1") == "Red Onion")
        #expect(RecipeFormat.countedName("Lime", amount: "½") == "Lime")
        #expect(RecipeFormat.countedName("Lime", amount: nil) == "Lime")
        #expect(RecipeFormat.countedName("Lime", amount: "") == "Lime")
    }

    @Test func aMixedNumberAboveOneIsPlural() {
        #expect(RecipeFormat.countedName("Lemon", amount: "1½") == "Lemons")
        #expect(RecipeFormat.countedName("Lemon", amount: "1 1/2") == "Lemons")
        #expect(RecipeFormat.countedName("Lemon", amount: "1.5") == "Lemons")
        #expect(RecipeFormat.countedName("Shallot", amount: "4") == "Shallots")
    }

    @Test func anAmountWithAUnitKeepsTheName() {
        #expect(RecipeFormat.countedName("Red Pepper Jam", amount: "1 jar") == "Red Pepper Jam")
        #expect(RecipeFormat.countedName("Black Beans", amount: "2 cans") == "Black Beans")
        #expect(RecipeFormat.countedName("Garlic", amount: "2 cloves") == "Garlic")
        #expect(RecipeFormat.countedName("Tomato Paste", amount: "2 Tbsp") == "Tomato Paste")
        #expect(
            RecipeFormat.countedName("Chicken Stock Concentrate", amount: "2 tsp (or 2 bouillon cubes)")
                == "Chicken Stock Concentrate")
    }

    @Test func onlyTheLastWordChangesAndANoteStays() {
        #expect(RecipeFormat.countedName("Red Bell Pepper", amount: "2") == "Red Bell Peppers")
        #expect(RecipeFormat.countedName("Red Onion, sliced", amount: "2") == "Red Onions, sliced")
        #expect(RecipeFormat.countedName("red onion", amount: "2") == "red onions")
    }

    @Test func commonEnglishPlurals() {
        #expect(RecipeFormat.plural("Radish") == "Radishes")
        #expect(RecipeFormat.plural("Peach") == "Peaches")
        #expect(RecipeFormat.plural("Box") == "Boxes")
        #expect(RecipeFormat.plural("Berry") == "Berries")
        #expect(RecipeFormat.plural("Tray") == "Trays")
        #expect(RecipeFormat.plural("Leaf") == "Leaves")
        #expect(RecipeFormat.plural("Bay Leaf".split(separator: " ").last.map(String.init)!) == "Leaves")
        #expect(RecipeFormat.plural("Potato") == "Potatoes")
        #expect(RecipeFormat.plural("Tomato") == "Tomatoes")
        #expect(RecipeFormat.plural("Avocado") == "Avocados")
        #expect(RecipeFormat.plural("Jalapeño") == "Jalapeños")
    }

    @Test func pluralAndUncountedWordsStay() {
        for word in ["Scallions", "Chickpeas", "Rice", "Garlic", "Cilantro", "Broccoli", "Corn", "Tofu", "BBQ"] {
            #expect(RecipeFormat.plural(word) == nil, "\(word)")
        }
    }

    @Test func theRecipePageAndCookingShowThePlural() {
        let line = IngredientLine(
            id: "0-onion", name: "Red Onion", amount: "2", isPantryStaple: false, category: "produce", note: "sliced")
        #expect(line.shownName == "Red Onions")
        #expect(line.shownNameWithNote == "Red Onions, sliced")
        #expect(line.name == "Red Onion")
        let one = IngredientLine(id: "1-lime", name: "Lime", amount: "1", isPantryStaple: false, category: "produce")
        #expect(one.shownName == "Lime")
    }
}
