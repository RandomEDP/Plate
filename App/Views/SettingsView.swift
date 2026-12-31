import PlateCore
import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(CloudSync.self) private var cloud
    @Environment(\.dismiss) private var dismiss
    @State private var key = ""
    @State private var hasKey = Keychain.claudeKey != nil
    @State private var confirmReset = false
    @State private var exportingRecipes = false

    var body: some View {
        @Bindable var model = model
        NavigationStack {
            Form {
                Section("Household") {
                    TextField("Name", text: $model.household.name)
                    Stepper("Cooking for \(model.household.planSettings.people)", value: $model.household.planSettings.people, in: 1...12)
                }
                SharingSection()
                if let i = model.meIndex {
                    Section {
                        TextField("Your name", text: $model.household.members[i].name)
                        targetField("Calories", value: $model.household.members[i].targets.kcal, unit: "kcal")
                        targetField("Protein", value: $model.household.members[i].targets.protein, unit: "g")
                        targetField("Carbs", value: $model.household.members[i].targets.carbs, unit: "g")
                        targetField("Fat", value: $model.household.members[i].targets.fat, unit: "g")
                    } header: { Text("Daily targets") } footer: { Text("Used for the Today screen and to pick sensible portions when planning.") }
                }
                Section {
                    ForEach(Store.allCases) { store in
                        Toggle(store.title, isOn: Binding(
                            get: { model.household.stores.contains(store) },
                            set: { on in
                                if on { if !model.household.stores.contains(store) { model.household.stores.append(store) } }
                                else if model.household.stores.count > 1 { model.household.stores.removeAll { $0 == store } }
                            }))
                    }
                } header: { Text("Where you shop") } footer: { Text("New shopping lists compare packs at these shops. Prices are rough guides.") }

                Section {
                    Picker("AI", selection: Binding(get: { model.aiChoice }, set: { model.aiChoice = $0 })) {
                        ForEach(AIChoice.allCases) { Text($0.title).tag($0) }
                    }
                    Text(model.aiChoice.detail).font(.caption).foregroundStyle(.secondary)
                    LabeledContent("Apple Intelligence", value: AIService.appleStatus)
                        .font(.subheadline)
                } header: { Text("AI") } footer: {
                    Text("AI tidies up recipes from captions and suggests new dishes from what's in your kitchen. Everything else works without it.")
                }
                Section {
                    if hasKey {
                        LabeledContent("Claude API key", value: "Saved")
                        Picker("Model", selection: Binding(get: { model.claudeModel }, set: { model.claudeModel = $0 })) {
                            ForEach(ClaudeModel.allCases) { Text($0.title).tag($0) }
                        }
                        Button("Remove key", role: .destructive) { Keychain.claudeKey = nil; hasKey = false }
                    } else {
                        SecureField("sk-ant-…", text: $key)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        Button("Save key") { Keychain.claudeKey = key; key = ""; hasKey = Keychain.claudeKey != nil }
                            .disabled(!key.hasPrefix("sk-"))
                    }
                } header: { Text("Claude (optional)") } footer: {
                    Text("A Claude subscription can't be used by other apps, but an API key from console.anthropic.com can. It's kept in this iPhone's keychain and only sent to Anthropic.")
                }
                Section {
                    NavigationLink("Ingredient list") { IngredientListView() }
                } footer: {
                    Text("Every ingredient Plate knows (\(FoodDatabase.all.count)) and the unit recipes are put into: grams, ml or items.")
                }
                Section {
                    LabeledContent("Recipes", value: "\(model.recipes.count)")
                    Button("Export all recipes", systemImage: "square.and.arrow.up") { exportingRecipes = true }
                    LabeledContent("Items in the kitchen", value: "\(model.household.inventory.count)")
                    Button("Clear everything", role: .destructive) { confirmReset = true }
                } header: { Text("Data") } footer: {
                    Text("Kept on this iPhone, and in iCloud while sharing is on. Version \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "") (\(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "")). Food barcodes are looked up on Open Food Facts.")
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .sheet(isPresented: $exportingRecipes) { RecipeExportView() }
            .confirmationDialog("Clear your kitchen, recipes, plan, lists and food log?", isPresented: $confirmReset, titleVisibility: .visible) {
                Button("Clear everything", role: .destructive) { model.household = Household() }
            } message: {
                if cloud.isShared { Text("This household is shared, so it's cleared for everyone in it too.") }
            }
        }
    }

    func targetField(_ title: String, value: Binding<Double>, unit: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            TextField(title, value: value, format: .number)
                .keyboardType(.numberPad)
                .multilineTextAlignment(.trailing)
                .frame(maxWidth: 90)
            Text(unit).foregroundStyle(.secondary)
        }
    }
}

/// Every ingredient Plate knows, with the unit imported recipes are converted into.
struct IngredientListView: View {
    @State private var search = ""

    var foods: [Food] {
        let all = search.isEmpty ? FoodDatabase.all : FoodMatcher.search(search, limit: 200)
        return all.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    var body: some View {
        List(foods) { food in
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(food.name)
                    Text(food.category.title).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text(IngredientCatalogue.unitLabel(food)).font(.subheadline.weight(.medium))
                    if food.unit == .piece, let g = food.gramsPerPiece {
                        Text("about \(Format.number(g, places: g < 10 ? 1 : 0, fractions: false)) g each").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .searchable(text: $search, prompt: "Search ingredients")
        .navigationTitle("Ingredient list")
        .navigationBarTitleDisplayMode(.inline)
    }
}
