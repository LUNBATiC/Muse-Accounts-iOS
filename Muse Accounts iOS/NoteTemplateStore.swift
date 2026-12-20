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

    func delete(_ id: UUID) {
        templates.removeAll { $0.id == id }
        save()
    }
}
