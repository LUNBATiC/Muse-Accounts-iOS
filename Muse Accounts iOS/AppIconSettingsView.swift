import SwiftUI
import UIKit

/// 自由挑选主屏幕上的 App 图标，和 App 内部的色调互不影响。
struct AppIconSettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var selected = AppIconChoice.active
    @State private var notice: String?

    /// 默认蓝紫（原图标）排在最前，其余按颜色和亮面、哑面分组排列。
    private var choices: [AppIconChoice] {
        AppIconChoice.allCases
    }

    private let columns = [GridItem(.adaptive(minimum: 92), spacing: 14)]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("点一个图标就会换到主屏幕；只换 App 图标，按钮、开关和页面的主题色不变。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    LazyVGrid(columns: columns, spacing: 18) {
                        ForEach(choices) { choice in
                            iconTile(choice)
                        }
                    }
                    if let notice {
                        Text(notice)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 14)
                .padding(.bottom, 24)
            }
            .navigationTitle("App 图标")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private func iconTile(_ choice: AppIconChoice) -> some View {
        let isSelected = selected == choice
        return Button {
            choose(choice)
        } label: {
            VStack(spacing: 7) {
                iconPreview(choice)
                    .frame(width: 68, height: 68)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(
                                isSelected ? Color.accentColor : Color.white.opacity(0.12),
                                lineWidth: isSelected ? 3 : 0.5
                            )
                    }
                    .overlay(alignment: .bottomTrailing) {
                        if isSelected {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 20))
                                .foregroundStyle(Color.accentColor, Color(.systemBackground))
                                .offset(x: 4, y: 4)
                        }
                    }
                Text(choice.title)
                    .font(.caption)
                    .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                    .lineLimit(1)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(choice.title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    @ViewBuilder
    private func iconPreview(_ choice: AppIconChoice) -> some View {
        if let name = choice.alternateIconName, let image = UIImage(named: name) {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
        } else if choice == .bluePurple, let image = UIImage(named: "AppIcon") {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
        } else {
            Color.black
                .overlay {
                    Text("m")
                        .font(.system(size: 34, weight: .heavy, design: .rounded))
                        .foregroundStyle(choice.color)
                }
        }
    }

    private func choose(_ choice: AppIconChoice) {
        Haptics.selectionChanged()
        notice = nil
        AppIconChoice.apply(choice) { error in
            if let error {
                notice = "暂时没换成这个图标：\(error.localizedDescription)"
            } else {
                selected = choice
            }
        }
    }
}
