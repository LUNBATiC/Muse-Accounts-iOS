import PhotosUI
import SwiftUI
import UIKit

struct AccountListBackgroundSettingsView: View {
    @ObservedObject var store: AccountListBackgroundStore

    @Environment(\.dismiss) private var dismiss
    @State private var selectedPhoto: PhotosPickerItem?
    @State private var isLoadingPhoto = false
    @State private var isShowingError = false

    var body: some View {
        NavigationStack {
            Form {
                Section("预览") {
                    if let imageData = store.imageData, let image = UIImage(data: imageData) {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFill()
                            .frame(maxWidth: .infinity)
                            .frame(height: 180)
                            .clipped()
                            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: 16, style: .continuous)
                                    .strokeBorder(.primary.opacity(0.1), lineWidth: 1)
                            }
                    } else {
                        ContentUnavailableView("尚未设置背景", systemImage: "photo")
                            .frame(maxWidth: .infinity)
                    }
                }

                Section {
                    PhotosPicker(selection: $selectedPhoto, matching: .images) {
                        Label(store.imageData == nil ? "从相册选择" : "更换背景图片", systemImage: "photo")
                    }
                    .disabled(isLoadingPhoto)

                    if store.imageData != nil {
                        Button("移除背景图片", systemImage: "trash", role: .destructive) {
                            store.removeImage()
                        }
                    }
                } header: {
                    Text("背景图片")
                } footer: {
                    Text("图片会保存在此设备上，并显示在账号、我的、消息、群聊与笔记本页面的背景后方。")
                }
            }
            .onChange(of: selectedPhoto) { _, photo in
                guard let photo else { return }
                isLoadingPhoto = true
                Task {
                    defer {
                        isLoadingPhoto = false
                        selectedPhoto = nil
                    }
                    guard let data = try? await photo.loadTransferable(type: Data.self),
                          store.setImage(from: data) else {
                        isShowingError = true
                        return
                    }
                }
            }
            .navigationTitle("列表背景")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .alert("无法设置背景图片", isPresented: $isShowingError) {
                Button("好", role: .cancel) {}
            } message: {
                Text("请尝试选择另一张图片。")
            }
        }
    }
}
