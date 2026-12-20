import SwiftUI

/// One account's saved message previews, newest first. Reading only: nothing here changes
/// the account, its session or the cached preview.
struct PreviewHistoryView: View {
    @Environment(\.dismiss) private var dismiss

    let profile: MuseProfile
    var onExportMarkdown: ((String) -> Void)?

    @ObservedObject private var history = PreviewHistoryStore.shared
    @State private var isShowingClearConfirmation = false

    private var entries: [PreviewHistoryEntry] {
        history.entries(for: profile.id)
    }

    var body: some View {
        NavigationStack {
            List {
                if entries.isEmpty {
                    Section {
                        Text("还没有保存的消息记录。打开这个账号并收到消息后，这里会留下每次预览的文字。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Section {
                        ForEach(entries) { entry in
                            VStack(alignment: .leading, spacing: 5) {
                                Text(entry.capturedAt, style: .relative)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                Text(entry.text)
                                    .font(.subheadline)
                                    .textSelection(.enabled)
                            }
                            .padding(.vertical, 2)
                            .contextMenu {
                                Button {
                                    UIPasteboard.general.string = entry.text
                                } label: {
                                    Label("复制这条", systemImage: "doc.on.doc")
                                }
                            }
                        }
                        .onDelete { offsets in
                            for index in offsets {
                                guard entries.indices.contains(index) else { continue }
                                history.remove(entryID: entries[index].id)
                            }
                        }
                    } header: {
                        Text("最近 \(entries.count) 条")
                    } footer: {
                        Text("只记录从页面抓到的新消息预览，最多保留 \(40) 条；清除不会改动账号、会话或已缓存的预览。")
                    }
                }
            }
            .navigationTitle("\(profile.name) 的消息记录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Menu {
                        Button {
                            UIPasteboard.general.string = entries.map(\.text).joined(separator: "\n\n")
                        } label: {
                            Label("复制全部", systemImage: "doc.on.doc")
                        }
                        .disabled(entries.isEmpty)
                        Button {
                            onExportMarkdown?(history.markdown(for: profile))
                        } label: {
                            Label("导出为 Markdown", systemImage: "square.and.arrow.up")
                        }
                        .disabled(entries.isEmpty)
                        Divider()
                        Button(role: .destructive) {
                            isShowingClearConfirmation = true
                        } label: {
                            Label("清除这条账号的记录", systemImage: "eraser")
                        }
                        .disabled(entries.isEmpty)
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityLabel("更多操作")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .confirmationDialog(
                "清除 \(profile.name) 的 \(entries.count) 条消息记录？",
                isPresented: $isShowingClearConfirmation,
                titleVisibility: .visible
            ) {
                Button("清除记录", role: .destructive) {
                    history.clear(profileID: profile.id)
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("只删除这里保存的历史文字；账号、备注、资料、设置、缓存的消息预览和 Muse 会话都会保留。")
            }
        }
    }
}
