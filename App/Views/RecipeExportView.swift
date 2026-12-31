import PlateCore
import SwiftUI
import UIKit

/// Recipes → Export: every recipe as one Markdown file to save to Files or send on (Ethan, 31 December 2026, for meal
/// planning elsewhere). It only reads the recipes; the file is made in the app's temporary folder.
struct RecipeExportView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var includeBuiltIn = false
    @State private var file: URL?
    @State private var text = ""
    @State private var problem: String?
    @State private var copied = false

    var own: [Recipe] { model.recipes.filter { !model.isBuiltIn($0) } }
    var builtIn: [Recipe] { model.recipes.filter { model.isBuiltIn($0) } }
    var chosen: [Recipe] { includeBuiltIn ? own + builtIn : own }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("Your saved recipes", value: "\(own.count)")
                    if !builtIn.isEmpty {
                        Toggle("Also include Plate's own \(builtIn.count)", isOn: $includeBuiltIn)
                    }
                } footer: {
                    Text("One Markdown file with every recipe: meal type, servings, time, ingredients in grams or ml where they convert, the method in up to 5 steps, macros per serving, the link it came from and a flag on anything that isn't vegetarian. Anything Plate doesn't have says \"not saved\". Your recipes aren't changed.")
                }
                Section {
                    if let file {
                        ShareLink(item: file, preview: SharePreview(file.lastPathComponent)) {
                            Label("Save or share \(chosen.count) recipe\(chosen.count == 1 ? "" : "s")", systemImage: "square.and.arrow.up")
                        }
                        Button(copied ? "Copied" : "Copy as text", systemImage: copied ? "checkmark" : "doc.on.doc") {
                            UIPasteboard.general.string = text
                            copied = true
                        }
                    } else if let problem {
                        Text(problem).foregroundStyle(.red)
                    } else {
                        ProgressView()
                    }
                } footer: {
                    Text("Choose Save to Files to keep the file, or send it to another app.")
                }
            }
            .navigationTitle("Export all recipes")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .task(id: includeBuiltIn) { make() }
        }
    }

    func make() {
        copied = false
        let now = Date()
        text = RecipeExport.markdown(chosen, date: now)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(RecipeExport.fileName(date: now))
        do {
            try text.write(to: url, atomically: true, encoding: .utf8)
            file = url
            problem = nil
        } catch {
            file = nil
            problem = "Couldn't make the file (\(error.localizedDescription)). Close this and try again."
        }
    }
}
