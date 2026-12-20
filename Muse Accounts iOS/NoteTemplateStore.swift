import Foundation
import SwiftUI

/// One reusable private note template kept only on this device.
struct NoteTemplate: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var text: String
}

/// Saves a small set of reusable note templates locally. Templates are separate
/// from account notes: editing or deleting one never touches any account.
@MainActor
final class NoteTemplateStore: ObservableObject {
    static let shared = NoteTemplateStore()

    @Published private(set) var templates: [NoteTemplate] = []

    private let storageKey = "muse-accounts:ios:note-templates:v1"

    private init() {
        load()
    }

    private func load() {
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              let stored = try? JSONDecoder().decode([NoteTemplate].self, from: data) else {
            return
        }
        templates = stored
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(templates) else { return }
        UserDefaults.standard.set(data, forKey: storageKey)
    }

    /// Adds a new template; a blank text changes nothing.
    func add(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        templates.append(NoteTemplate(text: trimmed))
        save()
    }

    /// Renames one template's text; a blank text changes nothing.
    func update(_ id: UUID, text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let index = templates.firstIndex(where: { $0.id == id }) else { return }
        templates[index].text = trimmed
        save()
    }

    /// Moves one template beside another and saves the new order locally.
    func move(_ id: UUID, relativeTo targetID: UUID, after: Bool) {
        guard id != targetID,
              let sourceIndex = templates.firstIndex(where: { $0.id == id }),
              let targetIndex = templates.firstIndex(where: { $0.id == targetID }),
              sourceIndex != targetIndex else { return }
        let moving = templates.remove(at: sourceIndex)
        guard let newTargetIndex = templates.firstIndex(where: { $0.id == targetID }) else {
            templates.append(moving)
            save()
            return
        }
        let insertIndex = after ? newTargetIndex + 1 : newTargetIndex
        templates.insert(moving, at: min(insertIndex, templates.count))
        save()
    }

    /// Adds a copy of one template at the end of the list; the original stays as it is.
    func duplicate(_ id: UUID) {
        guard let template = templates.first(where: { $0.id == id }) else { return }
        templates.append(NoteTemplate(text: template.text))
        save()
    }

    /// Merges templates carried by a backup: existing templates are kept and
    /// blank or duplicate texts are skipped.
    @discardableResult
    func merge(_ texts: [String]) -> (added: Int, skipped: Int) {
        var added = 0
        var skipped = 0
        for raw in texts {
            let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else {
                skipped += 1
                continue
            }
            if templates.contains(where: { $0.text == text }) {
                skipped += 1
                continue
            }
            templates.append(NoteTemplate(text: text))
            added += 1
        }
        if added > 0 {
            save()
        }
        return (added, skipped)
    }

    func delete(_ id: UUID) {
        templates.removeAll { $0.id == id }
        save()
    }

    /// Deletes every template whose text no account's private note uses and
    /// returns how many were removed; used templates stay as they are.
    @discardableResult
    func deleteUnused(usedTexts: Set<String>) -> Int {
        let before = templates.count
        templates.removeAll { !usedTexts.contains($0.text) }
        let removed = before - templates.count
        if removed > 0 {
            save()
        }
        return removed
    }
}

/// Remembers which saved note template fills the note field of a new account.
/// Nothing is written to any account until the new account is saved.
enum DefaultNoteTemplate {
    static let storageKey = "muse-accounts:ios:default-note-template:v1"

    /// The chosen template while it still exists; nil means 不套用.
    @MainActor
    static var current: NoteTemplate? {
        guard let raw = UserDefaults.standard.string(forKey: storageKey),
              let id = UUID(uuidString: raw) else { return nil }
        return NoteTemplateStore.shared.templates.first { $0.id == id }
    }

    /// Restores a backed-up choice by its template text; when the backup has
    /// none or the template is missing, 不套用 stays chosen.
    @MainActor
    static func restore(text: String?) {
        guard let text,
              let template = NoteTemplateStore.shared.templates.first(where: { $0.text == text }) else {
            UserDefaults.standard.removeObject(forKey: storageKey)
            return
        }
        UserDefaults.standard.set(template.id.uuidString, forKey: storageKey)
    }
}
