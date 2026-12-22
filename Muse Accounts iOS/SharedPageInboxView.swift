import SwiftUI

/// 回到 App 后处理 Safari 分享的网页：可以保存到笔记，或选一个保存过的群聊发过去。
struct SharedPageInboxView: View {
    @ObservedObject private var inbox = SharedPageInbox.shared
    @Environment(\.dismiss) private var dismiss

    @State private var threads: [RoomThreadSummary] = []
    @State private var selectedThreadID: UUID?
    @State private var notice: String?
    @State private var errorMessage: String?
    @State private var isSending = false

    private var item: SharedPageItem? {
        inbox.pending.first
    }

    var body: some View {
        NavigationStack {
            Form {
                if let item {
                    Section("分享的网页") {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(alignment: .top, spacing: 8) {
                                Image(systemName: "globe")
                                    .foregroundStyle(.secondary)
                                    .padding(.top, 2)
                                Text(item.trimmedURL.isEmpty ? item.trimmedTitle : item.displayTitle)
                                    .font(.headline)
                                    .lineLimit(item.trimmedURL.isEmpty ? 6 : 3)
                                    .textSelection(.enabled)
                            }
                            if !item.trimmedURL.isEmpty {
                                Text(item.trimmedURL)
                                    .font(.footnote.monospaced())
                                    .foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                            } else {
                                Text("这次只分享了文字，没有链接。")
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                            Text("来自 Safari；分享扩展只传了标题和链接，不改账号、Cookie 或登录状态。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 4)
                    }

                    Section {
                        Button {
                            saveToNote(item)
                        } label: {
                            Label("保存到笔记", systemImage: "book.closed")
                        }
                    } header: {
                        Text("笔记")
                    } footer: {
                        Text("会新建一条笔记：标题用网页标题，正文用链接；不改账号或 Muse 会话。")
                    }

                    Section {
                        if threads.isEmpty {
                            Text("还没有保存过的群聊，先在 AI 群聊里开一场并保存发言。")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        } else {
                            Picker("群聊", selection: $selectedThreadID) {
                                ForEach(threads) { thread in
                                    Text("\(thread.displayTitle)（\(thread.turnCount) 条发言）")
                                        .tag(Optional(thread.id))
                                }
                            }
                            Button {
                                sendToRoom(item)
                            } label: {
                                Label(isSending ? "正在发送…" : "发给这个群聊", systemImage: "paperplane")
                            }
                            .disabled(isSending || selectedThreadID == nil)
                        }
                    } header: {
                        Text("群聊")
                    } footer: {
                        Text("会把网页标题和链接作为主持人消息发到所选群聊，让这条群聊的成员继续回答；不改账号、Cookie 或登录状态。")
                    }

                    if let errorMessage {
                        Section {
                            Text(errorMessage)
                                .font(.footnote)
                                .foregroundStyle(.red)
                        }
                    } else if let notice {
                        Section {
                            Text(notice)
                                .font(.footnote)
                                .foregroundStyle(.green)
                        }
                    }

                    if inbox.pending.count > 1 {
                        Section {
                            Text("还有 \(inbox.pending.count - 1) 个分享的网页，处理完这个会接着显示。")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                } else {
                    Section {
                        VStack(spacing: 8) {
                            Image(systemName: "checkmark.circle")
                                .font(.largeTitle)
                                .foregroundStyle(.green)
                            Text(notice ?? "已处理完分享的网页。")
                                .font(.subheadline)
                                .multilineTextAlignment(.center)
                            Text("从 Safari 分享网页到「发送到 Muse 账号」，再回到这里选择保存到笔记或发给某个群聊。")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                    }
                }
            }
            .navigationTitle("分享的网页")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("稍后") { dismiss() }
                }
            }
            .onAppear {
                inbox.reload()
                inbox.markCurrentAsOffered()
                loadThreads()
            }
        }
    }

    private func loadThreads() {
        threads = ChatHistoryDatabase.shared.roomThreadSummaries(limit: 50)
        if let selectedThreadID, threads.contains(where: { $0.id == selectedThreadID }) {
            return
        }
        selectedThreadID = threads.first?.id
    }

    private func saveToNote(_ item: SharedPageItem) {
        Haptics.buttonTap()
        errorMessage = nil
        let note = inbox.saveAsNote(item)
        notice = "已保存到笔记「\(note.displayTitle)」。"
    }

    private func sendToRoom(_ item: SharedPageItem) {
        guard let threadID = selectedThreadID,
              threads.contains(where: { $0.id == threadID }) else {
            errorMessage = "请选择一个群聊。"
            return
        }
        Haptics.buttonTap()
        errorMessage = nil
        isSending = true
        let outcome = inbox.sendToGroup(item, threadID: threadID)
        isSending = false
        switch outcome {
        case .sent(_, let topic, _):
            notice = "已发到群聊「\(topic)」，成员正在回答。"
        case .busy:
            errorMessage = "这条群聊还在回答，等它说完再发。"
        case .failed(let reason):
            errorMessage = reason
        }
    }
}
