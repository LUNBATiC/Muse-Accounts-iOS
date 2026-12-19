import SwiftUI

/// The saved private note shown on an account's grid tile. A long note is shown
/// as a short line and can be tapped to expand in place and tapped again to
/// collapse; accounts without a note show no line.
struct ProfileTileNoteLine: View {
    let profile: MuseProfile
    let isExpanded: Bool
    let onToggleExpansion: () -> Void
    let alignment: Alignment

    private var trimmedNote: String {
        profile.note.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var canExpand: Bool {
        trimmedNote.count > 24
    }

    private var displayedText: String {
        isExpanded ? trimmedNote : String(trimmedNote.prefix(24))
    }

    var body: some View {
        if !trimmedNote.isEmpty {
            if canExpand {
                line
                    .contentShape(Rectangle())
                    .onTapGesture(perform: onToggleExpansion)
            } else {
                line
            }
        }
    }

    private var line: some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Image(systemName: "note.text")
                .font(.caption)
            Text(displayedText)
                .font(.caption)
                .foregroundStyle(Color.primary.opacity(0.84))
                .lineLimit(isExpanded ? nil : 1)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if canExpand {
                Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: alignment)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("备注：\(trimmedNote)")
    }
}
