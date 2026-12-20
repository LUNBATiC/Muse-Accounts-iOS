import ImageIO
import PhotosUI
import SwiftUI
import UIKit

struct ProfileEditorView: View {
    let profile: MuseProfile?
    let onSave: (String, String, String, Data?, String) -> Void

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var templates = NoteTemplateStore.shared
    @State private var name: String
    @State private var note: String
    @State private var group: String
    @State private var avatarData: Data?
    @State private var siteAddress: String
    @State private var usesCustomSite: Bool
    @State private var selectedPhoto: PhotosPickerItem?

    init(profile: MuseProfile?, onSave: @escaping (String, String, String, Data?, String) -> Void) {
        self.profile = profile
        self.onSave = onSave
        let site = profile?.siteAddress ?? ""
        _name = State(initialValue: profile?.name ?? "")
        _note = State(initialValue: profile?.note ?? (profile == nil ? (DefaultNoteTemplate.current?.text ?? "") : ""))
        _group = State(initialValue: profile?.group ?? "")
        _avatarData = State(initialValue: profile?.avatarData)
        _siteAddress = State(initialValue: site)
        _usesCustomSite = State(initialValue: profile.map { !MuseSite.isMuse($0.siteAddress) } ?? false)
    }

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Muse when untouched, otherwise the entered https address; nil when the entry is not a valid https URL.
    private var resolvedSiteAddress: String? {
        guard usesCustomSite else { return MuseSite.defaultAddress }
        return MuseSite.validated(siteAddress)
    }

    private var siteAddressError: String? {
        guard usesCustomSite, resolvedSiteAddress == nil else { return nil }
        return "请填写以 https:// 开头的有效地址。"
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

                Section {
                    Picker("打开网站", selection: $usesCustomSite) {
                        Text("Muse").tag(false)
                        Text("自定义网站").tag(true)
                    }
                    .pickerStyle(.segmented)

                    if usesCustomSite {
                        TextField("https://example.com", text: $siteAddress)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.URL)
                        Menu {
                            ForEach(SiteAdapter.sitePresets, id: \.address) { preset in
                                Button(preset.name) {
                                    usesCustomSite = true
                                    siteAddress = preset.address
                                }
                            }
                        } label: {
                            Label("选择常见站点", systemImage: "square.grid.2x2")
                        }
                        if let siteAddressError {
                            Text(siteAddressError)
                                .font(.caption)
                                .foregroundStyle(.red)
                        }
                    }
                } header: {
                    Text("网站")
                } footer: {
                    Text("这个账号会在自己独立的网页会话里打开这里选的网站；Muse 以外不会抓取消息预览。")
                }

                Section("工作区") {
                    TextField("可选，例如：个人或团队", text: $group)
                        .textInputAutocapitalization(.words)
                }

                Section("备注") {
                    if !templates.templates.isEmpty {
                        Menu {
                            ForEach(templates.templates) { template in
                                Button(template.text) {
                                    note = template.text
                                }
                            }
                        } label: {
                            Label("套用备注模板", systemImage: "note.text")
                        }
                    }
                    TextEditor(text: $note)
                        .frame(minHeight: 90)
                }
            }
            .onChange(of: usesCustomSite) { _, isCustom in
                if isCustom, MuseSite.isMuse(siteAddress) {
                    siteAddress = ""
                }
            }
            .onChange(of: selectedPhoto) { _, photo in
                guard let photo else { return }
                Task {
                    guard let data = try? await photo.loadTransferable(type: Data.self),
                          let processedData = Self.makeAvatarData(from: data) else { return }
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
                        guard let resolvedSiteAddress else { return }
                        onSave(trimmedName, note, group, avatarData, resolvedSiteAddress)
                        dismiss()
                    }
                    .disabled(trimmedName.isEmpty || resolvedSiteAddress == nil)
                }
            }
        }
    }

    private static func makeAvatarData(from data: Data) -> Data? {
        guard let imageSource = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 256,
            kCGImageSourceCreateThumbnailWithTransform: true
        ]
        guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(imageSource, 0, options as CFDictionary) else {
            return nil
        }
        return UIImage(cgImage: thumbnail).jpegData(compressionQuality: 0.8)
    }
}
