import SwiftUI
import UniformTypeIdentifiers

/// The native “模板使用情况” sheet: how many accounts' private notes match each
/// saved template, busiest first. Opening a row shows those accounts; templates,
/// account notes and Muse sessions stay as they are.
struct NoteTemplateUsageView: View {
    @ObservedObject private var store = NoteTemplateStore.shared
    let profiles: [MuseProfile]
    let onOpenAccount: (UUID) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var templateForDetail: NoteTemplate?
    @State private var exportDocument = VisitedPagesTextDocument()
    @State private var isExporting = false

    /// Every template with how many accounts' note matches it, busiest first.
    private var usage: [(template: NoteTemplate, count: Int)] {
        store.templates
            .map { template in
                let count = profiles.filter {
                    $0.note.trimmingCharacters(in: .whitespacesAndNewlines) == template.text
                }.count
                return (template, count)
            }
            .enumerated()
            .sorted { first, second in
                if first.element.count != second.element.count {
                    return first.element.count > second.element.count
                }
                return first.offset < second.offset
            }
            .map { $0.element }
    }

    private var inUseCount: Int {
        usage.filter { $0.count > 0 }.count
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("共有 \(store.templates.count) 条模板，其中 \(inUseCount) 条正被账号的备注使用。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                Section {
                    if usage.isEmpty {
                        Text("还没有备注模板。先在「备注模板」里添加一条。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(usage, id: \.template.id) { entry in
                            Button {
                                templateForDetail = entry.template
                            } label: {
                                usageRow(template: entry.template, count: entry.count)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                } footer: {
                    Text("点一行可查看正在使用它的账号；这里只做统计，不会改动模板、账号备注或 Muse 会话。")
                }
            }
            .navigationTitle("模板使用情况")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        exportDocument = VisitedPagesTextDocument(text: usageExportText)
                        isExporting = true
                    } label: {
                        Image(systemName: "square.and.arrow.up")
                    }
                    .disabled(usage.isEmpty)
                    .accessibilityLabel("导出模板使用情况")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") {
                        dismiss()
                    }
                }
            }
            .sheet(item: $templateForDetail) { template in
                NoteTemplateDetailView(
                    template: template,
                    profiles: profiles.filter {
                        $0.note.trimmingCharacters(in: .whitespacesAndNewlines) == template.text
                    },
                    onOpenAccount: onOpenAccount
                )
            }
            .fileExporter(
                isPresented: $isExporting,
                document: exportDocument,
                contentType: .plainText,
                defaultFilename: "Muse-Accounts-模板使用情况"
            ) { _ in }
        }
    }

    /// One line per template, busiest first: the template's text, how many
    /// accounts use it and their names. Only the statistics are written.
    private var usageExportText: String {
        usage.map { entry in
            let names = matchingProfiles(for: entry.template).map { flattened($0.name) }
            let accounts = names.isEmpty ? "无" : names.joined(separator: "、")
            return "\(flattened(entry.template.text))｜\(entry.count) 个账号｜\(accounts)"
        }
        .joined(separator: "\n")
    }

    private func matchingProfiles(for template: NoteTemplate) -> [MuseProfile] {
        profiles.filter { $0.note.trimmingCharacters(in: .whitespacesAndNewlines) == template.text }
    }

    /// Keeps one exported line per account or template even with line breaks inside.
    private func flattened(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
    }

    private func usageRow(template: NoteTemplate, count: Int) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(template.text)
                .foregroundStyle(.primary)
                .lineLimit(3)
                .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 10) {
                Text("\(count) 个账号")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Color.secondary.opacity(0.18))
                        Capsule()
                            .fill(Color.accentColor)
                            .frame(width: max(0, proxy.size.width * fraction(for: count)))
                    }
                }
                .frame(height: 6)

                if count > 0 {
                    Image(systemName: "chevron.right")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
    }

    /// The share of all accounts whose note matches this template.
    private func fraction(for count: Int) -> CGFloat {
        guard !profiles.isEmpty else { return 0 }
        return min(1, CGFloat(count) / CGFloat(profiles.count))
    }
}
