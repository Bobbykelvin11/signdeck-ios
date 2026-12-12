import SwiftUI

/// Edits top-level Info.plist keys. Changes are collected into the plan and applied at signing time.
struct PlistEditorView: View {
    let appURL: URL
    @Binding var edits: [String: InfoPlist.ScalarValue]
    @Binding var removals: [String]
    @Environment(\.dismiss) private var dismiss

    @State private var info: InfoPlist?
    @State private var search = ""
    @State private var editing: EditTarget?

    struct EditTarget: Identifiable {
        var id: String { key.isEmpty ? "new" : key }
        var key: String
        var kind: InfoPlist.ScalarKind
        var text: String
        var isNew: Bool
    }

    private var keys: [String] {
        var all = Set(info?.sortedKeys ?? [])
        all.formUnion(edits.keys)
        return all.filter { search.isEmpty || $0.localizedCaseInsensitiveContains(search) }.sorted()
    }

    var body: some View {
        List {
            Section {
                Button { editing = EditTarget(key: "", kind: .string, text: "", isNew: true) } label: { Label("Add key", systemImage: "plus") }
            }
            Section {
                ForEach(keys, id: \.self) { key in
                    let removed = removals.contains(key)
                    let edited = edits[key]
                    let original = info?.scalar(key)
                    Button {
                        guard !removed else { return }
                        if let v = edited ?? original {
                            editing = EditTarget(key: key, kind: v.kind, text: v.kind == .bool ? (v.displayText == "YES" ? "YES" : "NO") : v.displayText, isNew: false)
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text(key).font(.caption.monospaced().weight(.semibold)).strikethrough(removed)
                                if edited != nil { Text("edited").font(.caption2).foregroundStyle(.orange) }
                                if removed { Text("will be removed").font(.caption2).foregroundStyle(.red) }
                            }
                            Text(edited?.displayText ?? info?.summary(key) ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        }
                    }
                    .foregroundStyle(.primary)
                    .swipeActions {
                        if removed || edited != nil {
                            Button("Undo") { removals.removeAll { $0 == key }; edits[key] = nil }.tint(.gray)
                        } else {
                            Button("Delete", role: .destructive) { removals.append(key) }
                        }
                    }
                }
            } footer: {
                Text("Text, YES/NO and number keys can be edited. Arrays and dictionaries can be deleted but not edited here.")
            }
        }
        .searchable(text: $search)
        .navigationTitle("Info.plist")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        .task { info = try? InfoPlist(contentsOf: appURL.appendingPathComponent("Info.plist")) }
        .sheet(item: $editing) { target in
            KeyEditSheet(target: target) { key, value in
                edits[key] = value
                removals.removeAll { $0 == key }
            }
        }
    }
}

private struct KeyEditSheet: View {
    @State var target: PlistEditorView.EditTarget
    let onSave: (String, InfoPlist.ScalarValue) -> Void
    @Environment(\.dismiss) private var dismiss

    var parsed: InfoPlist.ScalarValue? { InfoPlist.ScalarValue.parse(target.text, as: target.kind) }

    var body: some View {
        NavigationStack {
            Form {
                if target.isNew {
                    TextField("Key name", text: $target.key).textInputAutocapitalization(.never).autocorrectionDisabled()
                } else {
                    Text(target.key).font(.callout.monospaced())
                }
                Picker("Type", selection: $target.kind) {
                    Text("Text").tag(InfoPlist.ScalarKind.string)
                    Text("YES/NO").tag(InfoPlist.ScalarKind.bool)
                    Text("Integer").tag(InfoPlist.ScalarKind.integer)
                    Text("Decimal").tag(InfoPlist.ScalarKind.real)
                }
                if target.kind == .bool {
                    Toggle("Value", isOn: Binding(get: { parsed == .bool(true) }, set: { target.text = $0 ? "YES" : "NO" }))
                } else {
                    TextField("Value", text: $target.text).textInputAutocapitalization(.never).autocorrectionDisabled()
                        .keyboardType(target.kind == .string ? .default : .numbersAndPunctuation)
                    if parsed == nil { Text("That isn't a valid \(target.kind.rawValue).").font(.caption).foregroundStyle(.red) }
                }
            }
            .navigationTitle(target.isNew ? "Add key" : "Edit key")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        if let v = parsed { onSave(target.key.trimmingCharacters(in: .whitespaces), v); dismiss() }
                    }
                    .disabled(parsed == nil || target.key.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .onAppear { if target.kind == .bool && target.text.isEmpty { target.text = "NO" } }
        }
        .presentationDetents([.medium])
    }
}
