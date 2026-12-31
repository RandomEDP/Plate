import Foundation

// Every saved recipe as one Markdown file (Ethan, 31 December 2026: "export every recipe I've saved … so I can use them
// for meal planning in another project"). His rules: include all of them and say how many; for each, the name, meal
// type, servings, prep and cook time, ingredients in grams or ml where possible, a short method of 3 to 5 steps, the
// macros per serving if saved and the source link; write "not saved" for anything missing and don't guess; and flag
// anything that isn't vegetarian. The export only reads recipes: nothing here changes them.

public enum RecipeExport {
    /// What's written wherever Plate doesn't have the thing asked for.
    public static let notSaved = "not saved"

    /// The whole file. Recipes are listed A to Z; `builtIn` says which came with Plate rather than being saved by you.
    public static func markdown(_ recipes: [Recipe], date: Date, timeZone: TimeZone = .current) -> String {
        let sorted = recipes.sorted {
            let a = $0.name.lowercased(), b = $1.name.lowercased()
            return a == b ? $0.id.uuidString < $1.id.uuidString : a < b
        }
        let checks = sorted.map(VegetarianCheck.check)
        let own = recipes.filter { $0.source.kind != .builtIn }.count
        let builtIn = recipes.count - own
        let notVeg = checks.filter { !$0.notVegetarian.isEmpty }.count
        let unsure = checks.filter { $0.notVegetarian.isEmpty && !$0.toCheck.isEmpty }.count

        var out: [String] = []
        out.append("# Plate recipes")
        out.append("")
        var count = "Exported from Plate on \(day(date, timeZone)). **Total: \(plural(recipes.count, "recipe"))**"
        if builtIn > 0 { count += " (\(own) saved by you and \(builtIn) of Plate's own)" }
        out.append(count + ".")
        out.append("")
        if !recipes.isEmpty {
            out.append("Vegetarian check: \(notVeg == 0 ? "none" : plural(notVeg, "recipe")) flagged as not vegetarian, "
                       + "\(unsure == 0 ? "none" : plural(unsure, "more")) to check.")
            out.append("")
        }
        out.append("How to read this:")
        out.append("")
        out.append("- \"\(notSaved)\" means Plate doesn't have it. Nothing has been guessed.")
        out.append("- Amounts are in grams or ml where the recipe's unit converts exactly. Spoons keep their name with the ml beside "
                   + "them, and counted things (2 onions, 3 cloves) stay as counts, with Plate's usual weight beside them marked \"about\".")
        out.append("- Plate keeps one total time for a recipe, not prep and cook apart.")
        out.append("- Calories and macros are the ones the recipe gave. Where it gave none, Plate's own working-out from the "
                   + "ingredients is on a separate line, marked as an estimate.")
        out.append("- Recipes with more than 5 steps have their steps joined into 5, word for word.")
        if recipes.isEmpty {
            out.append("")
            out.append("There are no saved recipes yet.")
        }

        for (i, (recipe, check)) in zip(sorted, checks).enumerated() {
            out.append("")
            out.append("---")
            out.append("")
            out.append(section(recipe, number: i + 1, check: check))
        }
        return out.joined(separator: "\n") + "\n"
    }

    /// A file name for the export, e.g. "Plate recipes 31 Dec 2026.md".
    public static func fileName(date: Date, timeZone: TimeZone = .current) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_GB")
        f.timeZone = timeZone
        f.dateFormat = "d MMM yyyy"
        return "Plate recipes \(f.string(from: date)).md"
    }

    // MARK: One recipe

    static func section(_ r: Recipe, number: Int, check: VegetarianCheck.Result) -> String {
        var out: [String] = []
        out.append("## \(number). \(oneLine(r.name).isEmpty ? "Untitled recipe" : oneLine(r.name))")
        out.append("")
        if !check.notVegetarian.isEmpty {
            out.append("> ⚠️ **Not vegetarian:** \(check.notVegetarian.joined(separator: "; "))")
            out.append("")
        }
        if !check.toCheck.isEmpty {
            out.append("> ⚠️ **Check it's vegetarian:** \(check.toCheck.joined(separator: "; "))")
            out.append("")
        }
        out.append("- **Meal type:** \(mealType(r))")
        out.append("- **Servings:** \(servings(r))")
        out.append("- **Prep and cook time:** \(time(r))")
        out.append("- **Per serving:** \(macros(r))")
        if let estimate = estimate(r) { out.append("- **Plate's estimate per serving:** \(estimate)") }
        out.append("- **Source:** \(source(r))")
        out.append("")
        out.append("**Ingredients**")
        out.append("")
        if r.ingredients.isEmpty {
            out.append(notSaved)
        } else {
            out.append(contentsOf: r.ingredients.map { "- " + ingredient($0) })
        }
        out.append("")
        out.append("**Method**")
        out.append("")
        let steps = method(r.steps)
        if steps.isEmpty {
            out.append(notSaved)
        } else {
            out.append(contentsOf: steps.enumerated().map { "\($0.offset + 1). \($0.element)" })
        }
        return out.joined(separator: "\n")
    }

    static func mealType(_ r: Recipe) -> String {
        var names = MealType.allCases.filter(r.mealTypes.contains).map(\.title)
        let words = Set(VegetarianCheck.words(r.name + " " + r.tags.joined(separator: " ")))
        if !words.isDisjoint(with: ["shake", "shakes", "smoothie", "smoothies"]) { names.append("Shake") }
        if r.isSauce { names = ["Sauce, dip or dressing (not a meal on its own)"] }
        return names.isEmpty ? notSaved : names.joined(separator: ", ")
    }

    static func servings(_ r: Recipe) -> String {
        r.servingsGuessed == true ? "\(notSaved) (Plate plans it as \(r.servings))" : String(r.servings)
    }

    static func time(_ r: Recipe) -> String {
        guard let m = r.minutes, m > 0 else { return notSaved }
        let text = m < 60 ? "\(m) min" : (m % 60 == 0 ? "\(m / 60) hr" : "\(m / 60) hr \(m % 60) min")
        return "\(text) in total (prep and cook not saved separately)"
    }

    /// What the recipe stated. A figure of 0 is how Plate keeps one the recipe didn't give, so it says "not saved".
    static func macros(_ r: Recipe) -> String {
        guard let m = r.statedPerServing, [m.kcal, m.protein, m.carbs, m.fat, m.fibre].contains(where: { $0 > 0 }) else {
            return notSaved
        }
        return macroLine(m, missing: notSaved)
    }

    /// Plate's working-out from the ingredients, only when the recipe gave no macros of its own.
    static func estimate(_ r: Recipe) -> String? {
        if macros(r) != notSaved { return nil }
        let (total, coverage) = Nutrition.computed(r)
        guard total.kcal > 0 else { return nil }
        let per = total / Double(max(1, r.servings))
        return macroLine(per, missing: "0") + " (not from the recipe: worked out from \(Int((coverage * 100).rounded()))% of the ingredients)"
    }

    static func macroLine(_ m: Macros, missing: String) -> String {
        func grams(_ v: Double, _ name: String) -> String {
            v > 0 ? "\(Format.number(v, places: 1, fractions: false)) g \(name)" : "\(name) \(missing)"
        }
        let kcal = m.kcal > 0 ? "\(Int(m.kcal.rounded())) kcal" : "calories \(missing)"
        return [kcal, grams(m.protein, "protein"), grams(m.carbs, "carbs"), grams(m.fat, "fat"), grams(m.fibre, "fibre")]
            .joined(separator: ", ")
    }

    static func source(_ r: Recipe) -> String {
        if let url = r.source.url?.trimmingCharacters(in: .whitespacesAndNewlines), !url.isEmpty { return "<\(url)>" }
        return r.source.kind == .builtIn ? "\(notSaved) (one of Plate's own recipes)" : notSaved
    }

    // MARK: Ingredients

    static func ingredient(_ ing: RecipeIngredient) -> String {
        let name = oneLine(ing.name)
        var line: String
        if let q = ing.quantity, q.amount > 0 {
            let (amount, counted) = amount(q, food: FoodDatabase.food(ing.foodId))
            if counted, let r = amount.range(of: " (about ") {
                // "2 × onion (about 300 g)"
                line = "\(amount[..<r.lowerBound]) × \(name) \(amount[amount.index(after: r.lowerBound)...])"
            } else {
                line = counted ? "\(amount) × \(name)" : "\(amount) \(name)"
            }
        } else {
            line = "\(name) (amount \(notSaved))"
        }
        if let note = ing.note.map(oneLine), !note.isEmpty { line += ", \(note)" }
        if ing.optional { line += " (optional)" }
        if ing.isGuessed { line += " (amount guessed by AI: it isn't in the recipe)" }
        if let was = ing.convertedFrom { line += " (the recipe said \(Format.quantity(was)))" }
        return line
    }

    /// The amount in grams or ml where the unit converts exactly; otherwise as written, with grams beside it when
    /// Plate knows what one weighs. `counted` is true for a bare count ("2 × onion").
    static func amount(_ q: Quantity, food: Food?) -> (String, counted: Bool) {
        let written = Format.quantity(q)
        switch q.unit {
        case .g, .kg, .mg:
            return (Format.amount(q.amount * q.unit.factor, .g), false)
        case .ml, .l:
            return (Format.amount(q.amount * q.unit.factor, .ml), false)
        case .oz, .lb:
            return ("\(Format.amount(q.amount * q.unit.factor, .g)) (\(written))", false)
        case .cup, .floz:
            if let food, food.gramsPerMl != 1, food.unit == .g, let g = Units.grams(q, food: food) {
                return ("\(Format.amount(g, .g)) (\(written))", false)
            }
            return ("\(Format.amount(q.amount * q.unit.factor, .ml)) (\(written))", false)
        case .tsp, .tbsp:
            return ("\(written) (\(Format.amount(q.amount * q.unit.factor, .ml)))", false)
        case .pinch, .handful:
            return (written, false)
        case .can, .pack:
            if let food, food.unit != .piece, (q.unit == .can ? food.canSize != nil : !food.packs.isEmpty),
               let v = Units.amount(q, in: food.unit, food: food) {
                return ("\(written) (about \(Format.amount(v, food.unit)))", false)
            }
            return (written, false)
        case .piece, .clove, .slice, .bunch:
            var text = written
            if let food, food.gramsPerPiece != nil, let g = Units.amount(q, in: .g, food: food) {
                text += " (about \(Format.amount(g, .g)))"
            }
            return (text, q.unit == .piece)
        }
    }

    // MARK: Method

    /// The steps, tidied. More than 5 are joined into 5 groups in order, keeping every word.
    static func method(_ steps: [String]) -> [String] {
        let clean = steps.map { s -> String in
            var t = oneLine(s)
            if let r = t.range(of: #"^(step\s*)?\d{1,2}\s*[.):-]\s*"#, options: [.regularExpression, .caseInsensitive]) {
                t.removeSubrange(r)
            }
            return t
        }.filter { !$0.isEmpty }
        guard clean.count > 5 else { return clean }
        var groups: [String] = []
        var start = 0
        for g in 0..<5 {
            let size = clean.count / 5 + (g < clean.count % 5 ? 1 : 0)
            let part = clean[start..<(start + size)].map { s in
                s.last.map { ".!?".contains($0) } == true ? s : s + "."
            }
            groups.append(part.joined(separator: " "))
            start += size
        }
        return groups
    }

    // MARK: Helpers

    static func oneLine(_ s: String) -> String {
        s.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    static func plural(_ n: Int, _ word: String) -> String { "\(n) \(word)\(n == 1 || word == "more" ? "" : "s")" }

    static func day(_ date: Date, _ timeZone: TimeZone) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_GB")
        f.timeZone = timeZone
        f.dateFormat = "d MMMM yyyy"
        return f.string(from: date)
    }
}

/// Spots recipes that aren't vegetarian from their ingredients (and, as a hint to check, their name and method).
/// "Not vegetarian" is meat, fish, gelatine and the like; "check" is for things that often aren't, such as Parmesan
/// (made with animal rennet), Worcestershire sauce (anchovies) or a meat word Plate matched to a vegetarian food.
public enum VegetarianCheck {
    public struct Result: Hashable, Sendable {
        public var notVegetarian: [String]
        public var toCheck: [String]
        public var isVegetarian: Bool { notVegetarian.isEmpty && toCheck.isEmpty }
    }

    static let meat: Set<String> = [
        "chicken", "chickens", "beef", "steak", "steaks", "pork", "lamb", "mutton", "veal", "bacon", "lardons", "pancetta",
        "ham", "prosciutto", "salami", "chorizo", "pepperoni", "sausage", "sausages", "chipolata", "chipolatas",
        "frankfurter", "frankfurters", "hotdog", "hotdogs", "turkey", "duck", "goose", "venison", "rabbit", "pheasant",
        "meatball", "meatballs", "gammon", "brisket", "ribs", "liver", "lard", "dripping", "gelatine", "gelatin", "meat",
        "bone", "bones", "fish", "salmon", "tuna", "cod", "haddock", "pollock", "hake", "mackerel", "sardine", "sardines",
        "anchovy", "anchovies", "prawn", "prawns", "shrimp", "shrimps", "crab", "lobster", "mussel", "mussels", "clam",
        "clams", "squid", "calamari", "scallop", "scallops", "octopus", "bonito", "surimi", "crayfish", "kipper", "kippers",
        "trout", "seabass", "monkfish", "tilapia", "whitebait", "caviar", "oyster", "oysters", "hamburger", "hamburgers",
    ]
    static let meatPhrases = ["hot dog", "hot dogs", "sea bass", "sea bream", "parma ham", "spare ribs"]
    /// Often not vegetarian, so worth a look.
    static let doubtful: [String: String] = [
        "parmesan": "usually made with animal rennet", "parmigiano": "made with animal rennet",
        "pecorino": "usually made with animal rennet", "grana": "made with animal rennet",
        "gruyere": "usually made with animal rennet", "worcestershire": "usually contains anchovies",
        "dashi": "usually made with fish", "suet": "check it's vegetable suet", "mince": "check it's meat-free mince",
    ]
    /// Words that make a meat word vegetarian ("vegan chicken"). A meat word followed by "free" ("chicken-free") is dropped.
    static let vegetarianWords: Set<String> = [
        "vegan", "vegetarian", "veggie", "plantbased", "meatfree", "meatless", "quorn", "tofu", "seitan", "tvp", "mock",
        "faux", "fake", "jackfruit", "beyond", "linda", "cauldron",
    ]
    /// Words that mean it may be vegetarian but should be checked ("chicken-style seasoning", "chicken flavour stock").
    static let maybeWords: Set<String> = ["style", "flavour", "flavoured", "flavor", "flavored", "seasoning"]
    /// Things with a meat word in their name that are vegetarian.
    static let safePhrases = [
        "lambs lettuce", "lamb lettuce", "duck egg", "duck eggs", "kidney bean", "kidney beans", "chicken of the woods",
        "hen of the woods", "oyster mushroom", "oyster mushrooms", "mushroom oyster sauce",
    ]

    public static func check(_ r: Recipe) -> Result {
        var not: [String] = []
        var check: [String] = []
        for ing in r.ingredients {
            let name = RecipeExport.oneLine(ing.name)
            let food = FoodDatabase.food(ing.foodId)
            let isMeatFood = food.map { $0.category == .meat || $0.category == .fish } ?? false
            let text = words(ing.name + " " + (ing.note ?? ""))
            if isMeatFood {
                if !text.contains(where: vegetarianWords.contains) { not.append(name) }
                continue
            }
            switch look(text) {
            case .meat:
                // Plate's own meat-free foods ("Meat-free chicken pieces") took some meat words as aliases: worth a
                // look rather than a flag. Any other food ("beef stock cube" read as stock cubes) is still meat.
                if let food, words(food.name).contains(where: vegetarianWords.contains) {
                    check.append("\(name) (Plate read it as \(food.name.lowercased()))")
                } else {
                    not.append(name)
                }
            case .maybe: check.append("\(name) (check it's the vegetarian kind)")
            case .doubtful(let why): check.append("\(name) (\(why))")
            case .fine: break
            }
        }
        // The name and method only matter when the ingredients didn't already say so.
        if not.isEmpty {
            for (part, text) in [("name", r.name), ("method", r.steps.joined(separator: " "))] {
                let ws = words(text)
                if case .meat = look(ws), let w = firstMeatWord(ws) { check.append("the \(part) mentions \(w)") }
            }
        }
        return Result(notVegetarian: unique(not), toCheck: unique(check))
    }

    enum Verdict { case meat, maybe, doubtful(String), fine }

    static func look(_ ws: [String]) -> Verdict {
        let cleaned = withoutSafe(ws)
        let text = " " + cleaned.joined(separator: " ") + " "
        let hasMeat = cleaned.contains(where: meat.contains) || meatPhrases.contains { text.contains(" \($0) ") }
        let veggie = cleaned.contains(where: vegetarianWords.contains)
        if hasMeat && !veggie {
            return cleaned.contains(where: maybeWords.contains) ? .maybe : .meat
        }
        if !veggie, let why = cleaned.lazy.compactMap({ doubtful[$0] }).first { return .doubtful(why) }
        return .fine
    }

    static func firstMeatWord(_ ws: [String]) -> String? { withoutSafe(ws).first(where: meat.contains) }

    /// The words with vegetarian phrases ("lambs lettuce") and "<meat> free" taken out.
    static func withoutSafe(_ ws: [String]) -> [String] {
        var text = " " + ws.joined(separator: " ") + " "
        for p in safePhrases {
            while text.contains(" \(p) ") { text = text.replacingOccurrences(of: " \(p) ", with: " ") }
        }
        var out = text.split(separator: " ").map(String.init)
        var i = 0
        while i < out.count {
            if i + 1 < out.count, out[i + 1] == "free", meat.contains(out[i]) { out.removeSubrange(i...(i + 1)) } else { i += 1 }
        }
        return out
    }

    /// Lowercased words without accents or apostrophes; hyphens split words, and "meat-free" and "plant-based" stay one word.
    static func words(_ s: String) -> [String] {
        var t = s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_GB")).lowercased()
        for (a, b) in [("meat-free", "meatfree"), ("meat free", "meatfree"), ("plant-based", "plantbased"), ("plant based", "plantbased")] {
            t = t.replacingOccurrences(of: a, with: b)
        }
        t = t.replacingOccurrences(of: "'", with: "").replacingOccurrences(of: "’", with: "")
        return t.components(separatedBy: CharacterSet.letters.inverted).filter { !$0.isEmpty }
    }

    static func unique(_ xs: [String]) -> [String] {
        var seen = Set<String>()
        return xs.filter { seen.insert($0.lowercased()).inserted }
    }
}
