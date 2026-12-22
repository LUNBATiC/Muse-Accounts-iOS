import SwiftUI
import Translation

extension View {
    /// 用 iOS 自带的翻译面板翻译这段文字；系统版本太早时改走分享面板里的翻译入口。
    @ViewBuilder
    func appTranslationPresentation(
        isPresented: Binding<Bool>,
        text: String
    ) -> some View {
        if #available(iOS 17.4, *) {
            self.translationPresentation(isPresented: isPresented, text: text)
        } else {
            self.sheet(isPresented: isPresented) {
                TranslationShareFallbackSheet(text: text)
            }
        }
    }
}

/// 系统没有 App 内翻译时，把文字交给系统分享面板里的“翻译”操作。
private struct TranslationShareFallbackSheet: View {
    let text: String

    @Environment(\.dismiss) private var dismiss
    @State private var isShowingShareSheet = false

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 14) {
                Text("当前系统版本没有 App 内翻译，可以通过系统分享面板里的“翻译”操作翻译这段文字。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)

                ScrollView {
                    Text(text)
                        .font(.callout)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(12)
                .background(
                    .regularMaterial,
                    in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                )

                Button {
                    isShowingShareSheet = true
                } label: {
                    Label("通过分享面板翻译", systemImage: "square.and.arrow.up")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(16)
            .navigationTitle("翻译")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .sheet(isPresented: $isShowingShareSheet) {
                ActivityShareSheet(items: [text])
            }
        }
    }
}
