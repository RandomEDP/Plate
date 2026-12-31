import XCTest
@testable import PlateCore

/// Ethan, 31 December 2026: export every saved recipe to one Markdown file, with the total, "not saved" for anything
/// missing (no guessing), and a flag on anything that isn't vegetarian.
final class RecipeExportTests: XCTestCase {
    let date = Date(timeIntervalSince1970: 1_798_675_200) // 31 December 2026, 00:00 UTC
    let utc = TimeZone(identifier: "UTC")!

    func ing(_ name: String, _ q: Quantity? = nil, food: String? = nil, note: String? = nil) -> RecipeIngredient {
        RecipeIngredient(name: name, foodId: food, quantity: q, note: note)
    }

    func recipe(_ name: String, meals: [MealType] = [.dinner], servings: Int = 2, ingredients: [RecipeIngredient] = [],
                steps: [String] = [], minutes: Int? = nil, tags: [String] = [], source: RecipeSource = RecipeSource(kind: .manual),
                stated: Macros? = nil) -> Recipe {
        Recipe(name: name, mealTypes: meals, servings: servings, ingredients: ingredients, steps: steps, minutes: minutes,
               tags: tags, source: source, statedPerServing: stated)
    }

    func testEveryRecipeIsListedWithTheTotal() {
        let recipes = (1...23).map { recipe("Recipe \($0)") }
        let md = RecipeExport.markdown(recipes, date: date, timeZone: utc)
        XCTAssertTrue(md.contains("**Total: 23 recipes**"), md)
        XCTAssertTrue(md.contains("31 December 2026"))
        for i in 1...23 { XCTAssertTrue(md.contains(". Recipe \(i)\n"), "Recipe \(i) missing") }
        XCTAssertEqual(md.components(separatedBy: "\n## ").count - 1, 23)
    }

    func testTotalSaysWhichAreBuiltIn() {
        let md = RecipeExport.markdown([recipe("Mine"), recipe("Theirs", source: RecipeSource(kind: .builtIn))], date: date, timeZone: utc)
        XCTAssertTrue(md.contains("**Total: 2 recipes** (1 saved by you and 1 of Plate's own)"), md)
    }

    func testOneRecipeIsSingular() {
        XCTAssertTrue(RecipeExport.markdown([recipe("Only")], date: date, timeZone: utc).contains("**Total: 1 recipe**"))
    }

    func testNoRecipes() {
        let md = RecipeExport.markdown([], date: date, timeZone: utc)
        XCTAssertTrue(md.contains("**Total: 0 recipes**"))
        XCTAssertTrue(md.contains("There are no saved recipes yet."))
    }

    func testRecipesAreAToZ() {
        let md = RecipeExport.markdown([recipe("banana bread"), recipe("Apple crumble"), recipe("Courgette soup")], date: date, timeZone: utc)
        XCTAssertTrue(md.contains("## 1. Apple crumble"))
        XCTAssertTrue(md.contains("## 2. banana bread"))
        XCTAssertTrue(md.contains("## 3. Courgette soup"))
    }

    func testMissingThingsSayNotSaved() {
        var r = recipe("Bare", meals: [])
        r.servingsGuessed = true
        let s = RecipeExport.section(r, number: 1, check: VegetarianCheck.check(r))
        XCTAssertTrue(s.contains("- **Meal type:** not saved"), s)
        XCTAssertTrue(s.contains("- **Servings:** not saved (Plate plans it as 2)"), s)
        XCTAssertTrue(s.contains("- **Prep and cook time:** not saved"), s)
        XCTAssertTrue(s.contains("- **Per serving:** not saved"), s)
        XCTAssertTrue(s.contains("- **Source:** not saved"), s)
        XCTAssertTrue(s.contains("**Ingredients**\n\nnot saved"), s)
        XCTAssertTrue(s.contains("**Method**\n\nnot saved"), s)
        XCTAssertFalse(s.contains("estimate"), "nothing to work out from, so no estimate")
    }

    func testSavedFieldsAreWritten() {
        let r = recipe("Tofu stir fry", meals: [.lunch, .dinner], servings: 4, ingredients: [ing("firm tofu", Quantity(400, .g))],
                       steps: ["Press the tofu", "Fry it", "Add the sauce"], minutes: 75,
                       source: RecipeSource(kind: .instagram, url: "https://www.instagram.com/reel/abc/"),
                       stated: Macros(kcal: 420, protein: 28, carbs: 35, fat: 14.5, fibre: 0))
        let s = RecipeExport.section(r, number: 3, check: VegetarianCheck.check(r))
        XCTAssertTrue(s.hasPrefix("## 3. Tofu stir fry"))
        XCTAssertTrue(s.contains("- **Meal type:** Lunch, Dinner"), s)
        XCTAssertTrue(s.contains("- **Servings:** 4"), s)
        XCTAssertTrue(s.contains("- **Prep and cook time:** 1 hr 15 min in total (prep and cook not saved separately)"), s)
        XCTAssertTrue(s.contains("- **Per serving:** 420 kcal, 28 g protein, 35 g carbs, 14.5 g fat, fibre not saved"), s)
        XCTAssertFalse(s.contains("Plate's estimate"), "the recipe gave macros, so no estimate")
        XCTAssertTrue(s.contains("- **Source:** <https://www.instagram.com/reel/abc/>"), s)
        XCTAssertTrue(s.contains("- 400 g firm tofu"), s)
        XCTAssertTrue(s.contains("1. Press the tofu\n2. Fry it\n3. Add the sauce"), s)
        XCTAssertFalse(s.contains("Not vegetarian"))
    }

    func testEstimateIsMarkedAndOnlyWhenNothingWasSaved() {
        let food = FoodDatabase.all.first { $0.unit == .g && !$0.isStaple && $0.per100.kcal > 0 }!
        let r = recipe("Rice", servings: 2, ingredients: [ing(food.name, Quantity(200, .g), food: food.id)])
        let s = RecipeExport.section(r, number: 1, check: VegetarianCheck.check(r))
        XCTAssertTrue(s.contains("- **Per serving:** not saved"), s)
        XCTAssertTrue(s.contains("- **Plate's estimate per serving:** "), s)
        XCTAssertTrue(s.contains("(not from the recipe: worked out from 100% of the ingredients)"), s)
    }

    func testShakesAndSauces() {
        XCTAssertEqual(RecipeExport.mealType(recipe("Peanut butter protein shake", meals: [.breakfast, .snack])), "Breakfast, Snack, Shake")
        XCTAssertEqual(RecipeExport.mealType(recipe("Green one", meals: [.breakfast], tags: ["smoothie"])), "Breakfast, Shake")
        XCTAssertEqual(RecipeExport.mealType(recipe("Gravy", tags: ["sauce"])), "Sauce, dip or dressing (not a meal on its own)")
    }

    func testAmountsInGramsOrMl() {
        func a(_ q: Quantity, _ food: String? = nil) -> String { RecipeExport.amount(q, food: FoodDatabase.food(food)).0 }
        XCTAssertEqual(a(Quantity(1.5, .kg)), "1.5 kg")
        XCTAssertEqual(a(Quantity(250, .g)), "250 g")
        XCTAssertEqual(a(Quantity(0.5, .l)), "500 ml")
        XCTAssertEqual(a(Quantity(8, .oz)), "227 g (8 oz)")
        XCTAssertEqual(a(Quantity(2, .tbsp)), "2 tbsp (30 ml)")
        XCTAssertEqual(a(Quantity(1, .cup)), "240 ml (1 cup)")
        XCTAssertEqual(a(Quantity(1, .pinch)), "1 pinch")
        XCTAssertEqual(a(Quantity(3, .clove)), "3 cloves", "no food, so no weight guessed")
        XCTAssertEqual(a(Quantity(2, .piece)), "2")
    }

    func testCountsGetTheirUsualWeightWhenPlateKnowsIt() {
        guard let onion = FoodDatabase.all.first(where: { $0.unit == .piece && $0.gramsPerPiece != nil && $0.category == .produce }) else { return }
        let (text, counted) = RecipeExport.amount(Quantity(2, .piece), food: onion)
        XCTAssertTrue(counted)
        XCTAssertEqual(text, "2 (about \(Format.amount(2 * onion.gramsPerPiece!, .g)))")
        XCTAssertEqual(RecipeExport.ingredient(ing("onion", Quantity(2, .piece), food: onion.id)),
                       "2 × onion (about \(Format.amount(2 * onion.gramsPerPiece!, .g)))")
    }

    func testIngredientLineKeepsNotesGuessesAndWhatTheRecipeSaid() {
        var i = ing("red chillies", Quantity(2, .piece), note: "finely chopped")
        i.optional = true
        i.amountGuessed = true
        i.convertedFrom = Quantity(30, .g)
        XCTAssertEqual(RecipeExport.ingredient(i),
                       "2 × red chillies, finely chopped (optional) (amount guessed by AI: it isn't in the recipe) (the recipe said 30g)")
        XCTAssertEqual(RecipeExport.ingredient(ing("salt")), "salt (amount not saved)")
    }

    func testMethodHasAtMostFiveStepsAndKeepsEveryWord() {
        let steps = (1...8).map { "Step \($0) words" }
        let m = RecipeExport.method(steps)
        XCTAssertEqual(m.count, 5)
        XCTAssertEqual(m[0], "Step 1 words. Step 2 words.")
        let joined = m.joined(separator: " ")
        for i in 1...8 { XCTAssertTrue(joined.contains("\(i) words"), "\(i)") }
        XCTAssertEqual(RecipeExport.method(["1. Boil the kettle", "  ", "2) Pour"]), ["Boil the kettle", "Pour"])
    }

    // MARK: Vegetarian

    func flags(_ names: [String], recipeName: String = "Dish", steps: [String] = []) -> VegetarianCheck.Result {
        VegetarianCheck.check(recipe(recipeName, ingredients: names.map { ing($0) }, steps: steps))
    }

    func testMeatAndFishAreFlagged() {
        for name in ["chicken breast", "smoked bacon lardons", "fish sauce", "2 anchovies", "king prawns", "beef stock",
                     "gelatine", "chorizo", "tuna in spring water", "hot dog sausages", "Parma ham", "sea bass fillets"] {
            XCTAssertEqual(flags([name]).notVegetarian, [name], name)
        }
    }

    func testVegetarianThingsAreNotFlagged() {
        for name in ["chickpeas", "vegan chicken pieces", "meat-free mince", "Quorn sausages", "plant-based bacon",
                     "lamb's lettuce", "duck eggs", "red kidney beans", "oyster mushrooms", "chicken-free stock cube",
                     "vegetarian parmesan", "hamburger buns ", "smoked tofu", "vegetable stock", "shiitake"] {
            let r = flags([name])
            if name.hasPrefix("hamburger") { XCTAssertFalse(r.notVegetarian.isEmpty, "a hamburger is meat"); continue }
            XCTAssertTrue(r.isVegetarian, "\(name): \(r)")
        }
    }

    func testDoubtfulThingsAreToCheck() {
        let r = flags(["parmesan, grated", "Worcestershire sauce", "chicken-style seasoning"])
        XCTAssertTrue(r.notVegetarian.isEmpty, "\(r)")
        XCTAssertEqual(r.toCheck, ["parmesan, grated (usually made with animal rennet)",
                                   "Worcestershire sauce (usually contains anchovies)",
                                   "chicken-style seasoning (check it's the vegetarian kind)"])
    }

    func testMeatWordsMatchedToAnOrdinaryFoodAreStillMeat() {
        // Built-in recipes: "beef stock cube" is matched to stock cubes, "fish sauce" to Worcestershire sauce.
        let stock = FoodDatabase.all.first { $0.name.lowercased().contains("stock cube") }
        let r = VegetarianCheck.check(recipe("Dish", ingredients: [ing("beef stock cube", Quantity(1, .piece), food: stock?.id)]))
        XCTAssertEqual(r.notVegetarian, ["beef stock cube"])
        let veg = VegetarianCheck.check(recipe("Dish", ingredients: [ing("vegan chicken", food: "meat-free-chicken"),
                                                                     ing("oyster sauce", food: "veggie-oyster-sauce")]))
        XCTAssertEqual(veg.notVegetarian, [])
        XCTAssertEqual(veg.toCheck, ["oyster sauce (Plate read it as vegetarian oyster sauce)"])
        XCTAssertTrue(flags(["burger buns"]).isVegetarian)
    }

    func testMatchedMeatFoodIsFlaggedEvenWithoutAMeatWord() {
        let r = VegetarianCheck.check(recipe("Dish", ingredients: [ing("breast fillets", Quantity(300, .g), food: "chicken-breast")]))
        XCTAssertEqual(r.notVegetarian, ["breast fillets"])
    }

    func testNameOrMethodWithMeatIsToCheck() {
        let r = flags(["rice"], recipeName: "Chicken fried rice", steps: ["Fry the bacon until crisp"])
        XCTAssertEqual(r.toCheck, ["the name mentions chicken", "the method mentions bacon"])
        XCTAssertTrue(flags(["vegan chicken"], recipeName: "Vegan chicken wrap").isVegetarian)
    }

    func testFlagsShowInTheFile() {
        let r = recipe("Caesar salad", ingredients: [ing("chicken breast"), ing("parmesan")])
        let md = RecipeExport.markdown([r], date: date, timeZone: utc)
        XCTAssertTrue(md.contains("> ⚠️ **Not vegetarian:** chicken breast"), md)
        XCTAssertTrue(md.contains("> ⚠️ **Check it's vegetarian:** parmesan (usually made with animal rennet)"), md)
        XCTAssertTrue(md.contains("Vegetarian check: 1 recipe flagged as not vegetarian, none to check."), md)
    }

    func testExportDoesNotChangeTheRecipes() {
        let rs = [recipe("A", ingredients: [ing("chicken")]), recipe("B", steps: Array(repeating: "x", count: 9))]
        let copy = rs
        _ = RecipeExport.markdown(rs, date: date, timeZone: utc)
        XCTAssertEqual(rs, copy)
    }

    func testBuiltInRecipesAllExport() {
        let md = RecipeExport.markdown(BuiltInRecipes.all, date: date, timeZone: utc)
        XCTAssertTrue(md.contains("**Total: \(BuiltInRecipes.all.count) recipes**"))
        XCTAssertEqual(md.components(separatedBy: "\n## ").count - 1, BuiltInRecipes.all.count)
        if ProcessInfo.processInfo.environment["PRINT_EXPORT"] != nil { print(md) }
    }

    func testFileName() {
        XCTAssertEqual(RecipeExport.fileName(date: date, timeZone: utc), "Plate recipes 31 Dec 2026.md")
    }
}
