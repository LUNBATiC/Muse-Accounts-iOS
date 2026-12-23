import SwiftUI

/// The "更多操作" menu of multi-select mode, grouped by what each action
/// touches: account details, message previews, data, visited pages, Muse
/// sessions and deletion. Every action applies to the current selection.
struct BatchActionsMenu: View {
    let hasSelection: Bool
    let hasProfiles: Bool
    let shouldUnpinSelection: Bool
    let shouldUnarchiveSelection: Bool
    let accountsWithNoteCount: Int
    let accountsWithQuotaCount: Int
    let accountsWithOpenedRecordCount: Int
    let accountsWithReadableQuotaCount: Int
    let accountsWithVisitedPagesCount: Int
    let accountsWithDirectMessagesCount: Int
    let hasNoteTemplates: Bool
    let onPin: () -> Void
    let onArchive: () -> Void
    let onMoveToWorkspace: () -> Void
    let onDuplicate: () -> Void
    let onCopySiteAddresses: () -> Void
    let onSetWebsite: () -> Void
    let onSetNote: () -> Void
    let onApplyNoteTemplate: () -> Void
    let onCopyNotes: () -> Void
    let onExportNotes: () -> Void
    let onShareNotes: () -> Void
    let onClearNotes: () -> Void
    let onClearQuotas: () -> Void
    let onClearOpenedRecords: () -> Void
    let onRefreshQuotas: () -> Void
    let onClearPreviews: () -> Void
    let onExportSelection: () -> Void
    let onCopySummaries: () -> Void
    let onShareSelection: () -> Void
    let onClearVisitedPages: () -> Void
    let onExportDirectChat: () -> Void
    let onClearDirectMessages: () -> Void
    let onClearSessions: () -> Void
    let onClearAllSessions: () -> Void
    let onDelete: () -> Void

    var body: some View {
        Menu {
            Section("账号") {
                Button(action: onPin) {
                    Label(
                        shouldUnpinSelection ? "取消置顶" : "置顶",
                        systemImage: shouldUnpinSelection ? "pin.slash" : "pin"
                    )
                }
                .disabled(!hasSelection)

                Button(action: onArchive) {
                    Label(
                        shouldUnarchiveSelection ? "取消归档" : "归档",
                        systemImage: shouldUnarchiveSelection ? "archivebox.fill" : "archivebox"
                    )
                }
                .disabled(!hasSelection)

                Button(action: onMoveToWorkspace) {
                    Label("移动到工作区", systemImage: "folder")
                }
                .disabled(!hasSelection)

                Button(action: onDuplicate) {
                    Label("复制账号", systemImage: "plus.square.on.square")
                }
                .disabled(!hasSelection)

                Button {
                    Haptics.buttonTap()
                    onCopySiteAddresses()
                } label: {
                    Label("复制网站地址", systemImage: "globe")
                }
                .disabled(!hasSelection)

                Button {
                    Haptics.buttonTap()
                    onSetWebsite()
                } label: {
                    Label("批量设置网站", systemImage: "globe")
                }
                .disabled(!hasSelection)

                BatchNoteMenuItems(
                    hasSelection: hasSelection,
                    accountsWithNoteCount: accountsWithNoteCount,
                    hasNoteTemplates: hasNoteTemplates,
                    onSet: onSetNote,
                    onApplyTemplate: onApplyNoteTemplate,
                    onCopy: onCopyNotes,
                    onExport: onExportNotes,
                    onShare: onShareNotes,
                    onClear: onClearNotes
                )

                Button(role: .destructive, action: onClearOpenedRecords) {
                    Label("清除打开记录", systemImage: "clock.arrow.circlepath")
                }
                .disabled(accountsWithOpenedRecordCount == 0)

                Button {
                    Haptics.buttonTap()
                    onRefreshQuotas()
                } label: {
                    Label("刷新用量", systemImage: "arrow.clockwise")
                }
                .disabled(accountsWithReadableQuotaCount == 0)

                Button(role: .destructive, action: onClearQuotas) {
                    Label("清除用量", systemImage: "gauge.with.dots.needle.33percent")
                }
                .disabled(accountsWithQuotaCount == 0)

                Button {
                    Haptics.buttonTap()
                    onExportDirectChat()
                } label: {
                    Label("导出直连对话", systemImage: "square.and.arrow.up")
                }
                .disabled(accountsWithDirectMessagesCount == 0)

                Button(role: .destructive, action: onClearDirectMessages) {
                    Label("清除直连对话", systemImage: "bubble.left.and.bubble.right")
                }
                .disabled(accountsWithDirectMessagesCount == 0)
            }

            Section("消息预览") {
                Button(role: .destructive, action: onClearPreviews) {
                    Label("清除消息预览", systemImage: "text.bubble")
                }
                .disabled(!hasSelection)
            }

            Section("数据") {
                Button {
                    Haptics.buttonTap()
                    onExportSelection()
                } label: {
                    Label("导出所选", systemImage: "square.and.arrow.up")
                }
                .disabled(!hasSelection)

                Button {
                    Haptics.buttonTap()
                    onCopySummaries()
                } label: {
                    Label("复制摘要", systemImage: "list.bullet.clipboard")
                }
                .disabled(!hasSelection)

                Button {
                    Haptics.buttonTap()
                    onShareSelection()
                } label: {
                    Label("分享所选", systemImage: "square.and.arrow.up")
                }
                .disabled(!hasSelection)
            }

            Section("最近访问") {
                Button(role: .destructive, action: onClearVisitedPages) {
                    Label("清除最近访问", systemImage: "clock.arrow.circlepath")
                }
                .disabled(accountsWithVisitedPagesCount == 0)
            }

            Section("Muse 会话") {
                Button(role: .destructive, action: onClearSessions) {
                    Label("清除会话", systemImage: "eraser")
                }
                .disabled(!hasSelection)

                Button(role: .destructive, action: onClearAllSessions) {
                    Label("清除全部会话", systemImage: "eraser.line.dashed")
                }
                .disabled(!hasProfiles)
            }

            Section {
                Button(role: .destructive, action: onDelete) {
                    Label("删除账号", systemImage: "trash")
                }
                .disabled(!hasSelection)
            }
        } label: {
            Label("更多操作", systemImage: "ellipsis.circle")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)
    }
}
