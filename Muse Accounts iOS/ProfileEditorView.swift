import PhotosUI
import SwiftUI
import UIKit

struct ProfileEditorView: View {
    let profile: MuseProfile?
    let onSave: (String, String, String, Data?) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var note: String
    @State private var group: String
    @State private var avatarData: Data?
    @State private var selectedPhoto: PhotosPickerItem?

    init(profile: MuseProfile?, onSave: @escaping (String, String, String, Data?) -> Void) {
        self.profile = profile
        self.onSave = onSave
        _name = State(initialValue: profile?.name ?? "")
        _note = State(initialValue: profile?.note ?? "")
        _group = State(initialValue: profile?.group ?? "")
        _avatarData = State(initialValue: profile?.avatarData)
    }

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("头像") {
                    HStack(spacing: 16) {
                        ProfileAvatarView(
                            name: trimmedName.isEmpty ? (profile?.name ?? "") : trimmedName,
                            imageData: avatarData,
                            size: 64
                        )

                        VStack(alignment: .leading, spacing: 8) {
                            PhotosPicker(selection: $selectedPhoto, matching: .images) {
                                Label(avatarData == nil ? "从相册选择" : "更换头像", systemImage: "photo")
                            }
                            .buttonStyle(.bordered)

                            if avatarData != nil {
                                Button("移除头像", role: .destructive) {
                                    avatarData = nil
                                    selectedPhoto = nil
                                }
                                .font(.subheadline)
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }

                Section("账号") {
                    TextField("账号名称", text: $name)
                        .textInputAutocapitalization(.words)
                        .autocorrectionDisabled()
                }

                Section("工作区") {
                    TextField("可选，例如：个人或团队", text: $group)
                        .textInputAutocapitalization(.words)
                }

                Section("备注") {
                    TextEditor(text: $note)
                        .frame(minHeight: 90)
                }
            }
            .onChange(of: selectedPhoto) { _, photo in
                guard let photo else { return }
                Task {
                    guard let data = try? await photo.loadTransferable(type: Data.self),
                          let image = UIImage(data: data),
                          let processedData = Self.makeAvatarData(from: image) else { return }
                    avatarData = processedData
                }
            }
            .navigationTitle(profile == nil ? "添加账号" : "编辑账号")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        onSave(trimmedName, note, group, avatarData)
                        dismiss()
                    }
                    .disabled(trimmedName.isEmpty)
                }
            }
        }
    }

    private static func makeAvatarData(from image: UIImage) -> Data? {
        guard image.size.width > 0, image.size.height > 0 else { return nil }

        let dimension: CGFloat = 256
        let scale = max(dimension / image.size.width, dimension / image.size.height)
        let scaledSize = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let origin = CGPoint(
            x: (dimension - scaledSize.width) / 2,
            y: (dimension - scaledSize.height) / 2
        )
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: dimension, height: dimension))
        let thumbnail = renderer.image { _ in
            image.draw(in: CGRect(origin: origin, size: scaledSize))
        }
        return thumbnail.jpegData(compressionQuality: 0.8)
    }
}
