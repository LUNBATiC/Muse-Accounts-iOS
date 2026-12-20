import SwiftUI
import UIKit

/// The "更多选项" menu in the account-list toolbar: add an account, switch the
/// list/grid layout, toggle workspace grouping and collapse, manage workspaces,
/// settings, multi-select, previews, exports, sync and backups.
struct AccountListOptionsMenu: View {
    let layoutToggleTitle: String
    let layoutToggleIcon: String
    let isGroupingByWorkspace: Bool
    let areAllWorkspaceSectionsCollapsed: Bool
    let canToggleWorkspaceSections: Bool
    let visiblePreviewCount: Int
    let visibleAccountsWithNoteCount: Int
    let canExportTemplateNotes: Bool
    let canShareTemplateNotes: Bool
    let syncTitle: String
    let onAddAccount: () -> Void
    let onToggleLayout: () -> Void
    let onToggleGrouping: () -> Void
    let onToggleAllWorkspaceSections: () -> Void
    let onManageWorkspaces: () -> Void
    let onOpenSettings: () -> Void
    let onBeginSelection: () -> Void
    let onClearAllPreviews: () -> Void
    let onOpenBackgroundSettings: () -> Void
    let onOpenTintSettings: () -> Void
    let onExportBackup: () -> Void
    let onExportVisibleList: () -> Void
    let onExportVisibleNotes: () -> Void
    let onExportTemplateNotes: () -> Void
    let onShareTemplateNotes: () -> Void
    let onShareVisibleNotes: () -> Void
    let onShareVisibleList: () -> Void
    let onCopyVisibleList: () -> Void
    let onOpenSync: () -> Void
    let onBackupToICloud: () -> Void
    let onRestoreFromICloud: () -> Void
    let onImportBackup: () -> Void

    var body: some View {
        Menu {
            Button(action: onAddAccount) {
                Label("添加账号", systemImage: "plus")
            }
            Button(action: onToggleLayout) {
                Label(layoutToggleTitle, systemImage: layoutToggleIcon)
            }
            Button(action: onToggleGrouping) {
                Label(
                    isGroupingByWorkspace ? "取消按编组分类" : "按编组分类",
                    systemImage: isGroupingByWorkspace ? "folder.badge.minus" : "folder.badge.plus"
                )
            }
            Button(action: onToggleAllWorkspaceSections) {
                Label(
                    areAllWorkspaceSectionsCollapsed ? "全部展开" : "全部折叠",
                    systemImage: areAllWorkspaceSectionsCollapsed ? "chevron.down" : "chevron.up"
                )
            }
            .disabled(!canToggleWorkspaceSections)
            Button(action: onManageWorkspaces) {
                Label("管理编组", systemImage: "folder.badge.gearshape")
            }
            Divider()
            Button(action: onOpenSettings) {
                Label("设置", systemImage: "gearshape")
            }
            Divider()
            Button(action: onBeginSelection) {
                Label("多选账号", systemImage: "checkmark.circle")
            }
            Divider()
            Button(role: .destructive, action: onClearAllPreviews) {
                Label("清除全部消息预览", systemImage: "eraser")
            }
            Button {
            } label: {
                Label("当前列表有预览：\(visiblePreviewCount) 个账号", systemImage: "text.bubble")
            }
            .disabled(true)
            Button {
            } label: {
                Label("当前列表有备注：\(visibleAccountsWithNoteCount) 个账号", systemImage: "note.text")
            }
            .disabled(true)
            Divider()
            Button(action: onOpenBackgroundSettings) {
                Label("列表背景", systemImage: "photo")
            }
            Button(action: onOpenTintSettings) {
                Label("色调", systemImage: "paintpalette")
            }
            Divider()
            Button(action: onExportBackup) {
                Label("导出资料", systemImage: "square.and.arrow.up")
            }
            Button(action: onExportVisibleList) {
                Label("导出当前列表", systemImage: "line.3.horizontal.decrease.circle")
            }
            Button(action: onExportVisibleNotes) {
                Label("导出当前列表备注", systemImage: "square.and.arrow.up")
            }
            .disabled(visibleAccountsWithNoteCount == 0)
            Button(action: onExportTemplateNotes) {
                Label("按备注模板导出", systemImage: "note.text.badge.plus")
            }
            .disabled(!canExportTemplateNotes)
            Button(action: onShareTemplateNotes) {
                Label("按备注模板分享", systemImage: "square.and.arrow.up")
            }
            .disabled(!canShareTemplateNotes)
            Button(action: onShareVisibleNotes) {
                Label("分享当前列表备注", systemImage: "square.and.arrow.up")
            }
            .disabled(visibleAccountsWithNoteCount == 0)
            Button(action: onShareVisibleList) {
                Label("分享当前列表", systemImage: "square.and.arrow.up.on.square")
            }
            Button(action: onCopyVisibleList) {
                Label("复制当前列表", systemImage: "list.bullet.clipboard")
            }
            Button(action: onOpenSync) {
                Label(syncTitle, systemImage: "arrow.triangle.2.circlepath.icloud")
            }
            Button(action: onBackupToICloud) {
                Label("备份到 iCloud", systemImage: "icloud.and.arrow.up")
            }
            Button(action: onRestoreFromICloud) {
                Label("从 iCloud 恢复", systemImage: "icloud.and.arrow.down")
            }
            Button(action: onImportBackup) {
                Label("导入资料", systemImage: "square.and.arrow.down")
            }
        } label: {
            Image(systemName: "ellipsis")
        }
        .accessibilityLabel("更多选项")
    }
}
