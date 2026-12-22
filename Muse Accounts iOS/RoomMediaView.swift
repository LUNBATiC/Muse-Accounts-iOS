import SwiftUI

/// 这一条群聊在本机缓存的附件：可以再看一眼、再存一次，也可以从这里删掉。
struct RoomMediaView: View {
    let threadID: UUID?
    @Binding var previewURL: URL?

    @ObservedObject private var media = RoomMediaStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var shareItem: RoomShareItem?

    private var items: [RoomSharedAttachment] {
        guard let threadID else { return media.items }
        return media.attachments(threadID: threadID)
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if items.isEmpty {
                        Text("这条群聊还没有存过附件")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(items) { item in
                        row(item)
                    }
                } footer: {
                    Text("这些是发送时在本机留的一份；账号资料和登录会话都不在这里。")
                }
            }
            .navigationTitle("共享附件")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .sheet(item: $shareItem) { item in
                ActivityShareSheet(items: [item.url])
            }
        }
    }

    @ViewBuilder
    private func row(_ item: RoomSharedAttachment) -> some View {
        let url = media.fileURL(for: item)
        HStack(spacing: 10) {
            if item.isImage, let url, let image = UIImage(contentsOfFile: url.path) {
                Button {
                    previewURL = url
                } label: {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 52, height: 52)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                }
                .buttonStyle(.plain)
            } else {
                Image(systemName: item.isImage ? "photo" : "doc")
                    .font(.title3)
                    .frame(width: 52, height: 52)
                    .foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(item.filename)
                    .lineLimit(2)
                HStack(spacing: 6) {
                    Text(byteText(item.sizeBytes))
                    Text("·")
                    Text(AppTimeFormat.relativeFullChinese.localizedString(
                        for: item.addedAt,
                        relativeTo: Date()
                    ))
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if let url {
                Menu {
                    if item.isImage {
                        Button {
                            previewURL = url
                        } label: {
                            Label("预览", systemImage: "eye")
                        }
                    }
                    Button {
                        shareItem = RoomShareItem(url: url)
                    } label: {
                        Label("保存 / 分享", systemImage: "square.and.arrow.up")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .accessibilityLabel("附件操作")
            }
        }
        .swipeActions {
            Button(role: .destructive) {
                media.remove(id: item.id)
            } label: {
                Label("删除", systemImage: "trash")
            }
        }
    }

    private func byteText(_ bytes: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }
}
