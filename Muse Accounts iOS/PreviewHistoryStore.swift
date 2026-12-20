import Foundation
import SwiftUI

/// One captured latest-message preview, kept so an account's message history survives the
/// next message arriving.
struct PreviewHistoryEntry: Codable, Identifiable, Equatable {
    var id: UUID = UUID()
    let profileID: UUID
    let text: String
    let capturedAt: Date
}

/// Keeps a short history of each account's message previews, newest first. It only reads
/// what the app already captures: nothing is fetched, and clearing it never touches an
/// account, a session or the cached preview itself.
@MainActor
final class PreviewHistoryStore: ObservableObject {
    static let shared = PreviewHistoryStore()

    /// Newest first, across every account.
    @Published private(set) var entries: [PreviewHistoryEntry] = []

    /// Enough to look back through a conversation without growing without bound.
    private let limitPerProfile = 40
    private let limitTotal = 600

    private var saveTask: Task<Void, Never>?

    private init() {
        load()
    }

    private var storageURL: URL {
        let directory = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MuseAccounts", isDirectory: true)
        return directory.appendingPathComponent("preview-history.json")
    }

    private func load() {
        guard let data = try? Data(contentsOf: storageURL),
              let stored = try? JSONDecoder().decode([PreviewHistoryEntry].self, from: data) else {
            return
        }
        entries = stored.sorted { $0.capturedAt > $1.capturedAt }
    }

    /// Appends a preview when it differs from the account's newest entry.
    func record(profileID: UUID, text: String, at date: Date = Date()) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if entries.first(where: { $0.profileID == profileID })?.text == trimmed {
            return
        }
        entries.insert(
            PreviewHistoryEntry(profileID: profileID, text: trimmed, capturedAt: date),
            at: 0
        )
        trim()
        scheduleSave()
    }

    private func trim() {
        var keptPerProfile: [UUID: Int] = [:]
        var kept: [PreviewHistoryEntry] = []
        for entry in entries {
            let count = keptPerProfile[entry.profileID, default: 0]
            guard count < limitPerProfile else { continue }
            keptPerProfile[entry.profileID] = count + 1
            kept.append(entry)
            if kept.count >= limitTotal { break }
        }
        entries = kept
    }

    /// One account's history, newest first.
    func entries(for profileID: UUID) -> [PreviewHistoryEntry] {
        entries.filter { $0.profileID == profileID }
    }

    func count(for profileID: UUID) -> Int {
        entries.reduce(0) { $0 + ($1.profileID == profileID ? 1 : 0) }
    }

    /// How many accounts have a saved history, for the settings line.
    var accountCount: Int {
        Set(entries.map(\.profileID)).count
    }

    func clear(profileID: UUID) {
        let before = entries.count
        entries.removeAll { $0.profileID == profileID }
        if entries.count != before {
            scheduleSave()
        }
    }

    /// Removes one saved entry, for a swipe in the history list.
    func remove(entryID: UUID) {
        let before = entries.count
        entries.removeAll { $0.id == entryID }
        if entries.count != before {
            scheduleSave()
        }
    }

    func clearAll() {
        guard !entries.isEmpty else { return }
        entries.removeAll()
        scheduleSave()
    }

    /// Drops history older than the given number of days; returns how many entries went.
    @discardableResult
    func clear(olderThan days: Int) -> Int {
        guard days > 0, let cutoff = Calendar.current.date(byAdding: .day, value: -days, to: Date()) else {
            return 0
        }
        let before = entries.count
        entries.removeAll { $0.capturedAt < cutoff }
        let removed = before - entries.count
        if removed > 0 { scheduleSave() }
        return removed
    }

    /// A profile's history as a Markdown file, newest first.
    func markdown(for profile: MuseProfile) -> String {
        let history = entries(for: profile.id)
        guard !history.isEmpty else { return "" }
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        var lines = ["# \(profile.name) 的消息记录", ""]
        if !profile.group.isEmpty {
            lines.append("工作区：\(profile.group)")
        }
        lines.append("网站：\(profile.siteHost)")
        lines.append("")
        for entry in history {
            lines.append("## \(formatter.string(from: entry.capturedAt))")
            lines.append("")
            lines.append(entry.text)
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            save()
        }
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(entries) else { return }
        let directory = storageURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: storageURL, options: [.atomic, .completeFileProtection])
    }
}
