import SwiftUI

/// Lets a long-press or an odd site be read anyway: shows every adapter in effect, and
/// takes a JSON override so selectors can be fixed without a new app version.
struct SiteAdapterSettingsView: View {
    @Environment(\.dismiss) private var dismiss

    @State private var draft = SiteAdapter.overridesJSON()
    @State private var errorMessage: String?
    @State private var savedMessage: String?

    private var adapters: [SiteAdapter] {
        SiteAdapter.effective()
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ForEach(adapters) { adapter in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(adapter.name)
                                .font(.subheadline.weight(.semibold))
                            Text(adapter.hostPatterns.joined(separator: "、"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text("\(adapter.messageSelectors.count) 个消息选择器 · \(adapter.assistantSelectors.count) 个回复选择器")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                        .padding(.vertical, 2)
                    }
                } header: {
                    Text("当前生效的站点适配")
                } footer: {
                    Text("Muse 与常见 AI 站点已内置；没有适配的站点会用「通用」选择器尽力读取。")
                }

                Section {
                    TextEditor(text: $draft)
                        .font(.system(.caption, design: .monospaced))
                        .frame(minHeight: 200)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    if let errorMessage {
                        Text(errorMessage)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                    if let savedMessage {
                        Text(savedMessage)
                            .font(.caption)
                            .foregroundStyle(.green)
                    }
                } header: {
                    Text("自定义覆盖（JSON）")
                } footer: {
                    Text("留空表示只用内置规则。格式为数组，每项含 id、name、hostPatterns，可选 messageSelectors、assistantSelectors、transientWords；同 id 会替换内置规则，新 id 会新增一条。")
                }

                Section {
                    Button("保存并检查") {
                        save()
                    }
                    Button("恢复内置规则", role: .destructive) {
                        SiteAdapter.resetOverrides()
                        draft = ""
                        errorMessage = nil
                        savedMessage = "已恢复内置规则"
                    }
                }
            }
            .navigationTitle("站点适配")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }

    private func save() {
        do {
            try SiteAdapter.saveOverrides(json: draft)
            errorMessage = nil
            savedMessage = "已保存，之后打开的账号会按新规则读取"
            draft = SiteAdapter.overridesJSON()
        } catch {
            savedMessage = nil
            errorMessage = error.localizedDescription
        }
    }
}
