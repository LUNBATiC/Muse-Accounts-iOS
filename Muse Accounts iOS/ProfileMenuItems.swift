import SwiftUI
import UIKit

/// The latest-message actions in an account's actions menu: copy and share the
/// cached preview as plain text, following the preview privacy rules.
struct ProfileMessageMenuItems: View {
    let profile: MuseProfile
    let areMessagePreviewsRevealed: Bool
    let onShare: (String) -> Void

    var body: some View {
        Button {
            Haptics.buttonTap()
            if let preview = profile.latestMessagePreview {
                UIPasteboard.general.string = preview
            }
        } label: {
            Label("复制最近消息", systemImage: "doc.on.doc")
        }
        .disabled(profile.latestMessagePreview == nil)
        Button {
            Haptics.buttonTap()
            if let preview = profile.latestMessagePreview {
                onShare(preview)
            }
        } label: {
            Label("分享最近消息", systemImage: "square.and.arrow.up")
        }
        .disabled(
            profile.latestMessagePreview == nil
                || profile.isMessagePreviewHidden
                || !areMessagePreviewsRevealed
        )
    }
}

/// The private-note actions in an account's actions menu: copy, export, share,
/// edit and clear only that one account's saved note.
struct ProfileNoteMenuItems: View {
    let profile: MuseProfile
    let hasSavedNote: Bool
    let onExport: (String) -> Void
    let onShare: (String) -> Void
    let onEdit: () -> Void
    let onClear: () -> Void

    private var trimmedNote: String {
        profile.note.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        Button {
            Haptics.buttonTap()
            guard !trimmedNote.isEmpty else { return }
            UIPasteboard.general.string = trimmedNote
        } label: {
            Label("复制备注", systemImage: "note.text")
        }
        .disabled(!hasSavedNote)
        Button {
            Haptics.buttonTap()
            guard !trimmedNote.isEmpty else { return }
            onExport(trimmedNote)
        } label: {
            Label("导出备注", systemImage: "square.and.arrow.up")
        }
        .disabled(!hasSavedNote)
        Button {
            Haptics.buttonTap()
            guard !trimmedNote.isEmpty else { return }
            onShare(trimmedNote)
        } label: {
            Label("分享备注", systemImage: "square.and.arrow.up")
        }
        .disabled(!hasSavedNote)
        Button {
            Haptics.buttonTap()
            onEdit()
        } label: {
            Label("编辑备注", systemImage: "pencil")
        }
        Button(role: .destructive) {
            Haptics.buttonTap()
            onClear()
        } label: {
            Label("清除备注", systemImage: "eraser")
        }
        .disabled(!hasSavedNote)
    }
}

/// The visited-pages actions in an account's actions menu: reopen its newest
/// saved page and clear that account's saved pages.
struct ProfileVisitedPagesMenuItems: View {
    let profileID: UUID
    let onOpenNewest: (VisitedPage) -> Void
    let onClear: () -> Void

    private var hasPages: Bool {
        !VisitedPageStore.shared.pages(for: profileID).isEmpty
    }

    var body: some View {
        Button {
            Haptics.buttonTap()
            if let page = VisitedPageStore.shared.pages(for: profileID).first {
                onOpenNewest(page)
            }
        } label: {
            Label("打开最近访问的页面", systemImage: "clock.arrow.circlepath")
        }
        .disabled(!hasPages)
        Button(role: .destructive) {
            Haptics.buttonTap()
            onClear()
        } label: {
            Label("清除最近访问", systemImage: "eraser")
        }
        .disabled(!hasPages)
    }
}

/// The website, summary and visibility actions in an account's actions menu.
struct ProfileSummaryMenuItems: View {
    let profile: MuseProfile
    let summary: String
    let onShare: () -> Void
    let onExport: () -> Void
    let onTogglePreviewHidden: () -> Void

    var body: some View {
        Button {
            Haptics.buttonTap()
            UIPasteboard.general.string = profile.siteAddress
        } label: {
            Label("复制网站地址", systemImage: "globe")
        }
        Button {
            Haptics.buttonTap()
            UIPasteboard.general.string = summary
        } label: {
            Label("复制资料摘要", systemImage: "list.bullet.rectangle")
        }
        Button {
            Haptics.buttonTap()
            onShare()
        } label: {
            Label("分享资料摘要", systemImage: "square.and.arrow.up")
        }
        Button {
            Haptics.buttonTap()
            onExport()
        } label: {
            Label("导出此账号", systemImage: "square.and.arrow.up")
        }
        Button {
            Haptics.buttonTap()
            onTogglePreviewHidden()
        } label: {
            Label(
                profile.isMessagePreviewHidden ? "在此账号显示消息预览" : "在此账号隐藏消息预览",
                systemImage: profile.isMessagePreviewHidden ? "eye" : "eye.slash"
            )
        }
    }
}

/// The private-note actions in the batch "更多操作" menu: set one note on every
/// selected account, export, share or clear the selected accounts' notes.
struct BatchNoteMenuItems: View {
    let hasSelection: Bool
    let accountsWithNoteCount: Int
    let hasNoteTemplates: Bool
    let onSet: () -> Void
    let onApplyTemplate: () -> Void
    let onCopy: () -> Void
    let onExport: () -> Void
    let onShare: () -> Void
    let onClear: () -> Void

    var body: some View {
        Button {
            Haptics.buttonTap()
            onSet()
        } label: {
            Label("设置备注", systemImage: "note.text")
        }
        .disabled(!hasSelection)
        Button {
            Haptics.buttonTap()
            onApplyTemplate()
        } label: {
            Label("套用备注模板", systemImage: "note.text.badge.plus")
        }
        .disabled(!hasSelection || !hasNoteTemplates)
        Button {
            Haptics.buttonTap()
            onCopy()
        } label: {
            Label("复制备注", systemImage: "doc.on.doc")
        }
        .disabled(accountsWithNoteCount == 0)
        Button {
            Haptics.buttonTap()
            onExport()
        } label: {
            Label("导出备注", systemImage: "square.and.arrow.up")
        }
        .disabled(accountsWithNoteCount == 0)
        Button {
            Haptics.buttonTap()
            onShare()
        } label: {
            Label("分享备注", systemImage: "square.and.arrow.up")
        }
        .disabled(accountsWithNoteCount == 0)
        Button(role: .destructive) {
            onClear()
        } label: {
            Label("清除备注", systemImage: "eraser")
        }
        .disabled(accountsWithNoteCount == 0)
    }
}
