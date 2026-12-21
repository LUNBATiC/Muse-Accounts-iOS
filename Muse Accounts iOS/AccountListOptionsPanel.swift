import SwiftUI

/// The dropdown panel version of the account-list options, shown over the list.
struct AccountListOptionsPanel: View {
    let layoutToggleTitle: String
    let layoutToggleIcon: String
    let isGridLayout: Bool
    let gridColumnCount: Int
    let isGroupingByWorkspace: Bool
    let visibleAccountsWithNoteCount: Int
    let visibleAccountsWithQuotaCount: Int
    let visibleAccountsWithOpenedRecordCount: Int
    let canExportTemplateNotes: Bool
    let canShareTemplateNotes: Bool
    let syncTitle: String
    let onAddAccount: () -> Void
    let onToggleLayout: () -> Void
    let onSetGridColumnCount: (Int) -> Void
    let onToggleGrouping: () -> Void
    let onManageWorkspaces: () -> Void
    let onOpenSettings: () -> Void
    let onBeginSelection: () -> Void
    let onClearAllPreviews: () -> Void
    let onOpenBackgroundSettings: () -> Void
    let onOpenTintSettings: () -> Void
    let onOpenIconSettings: () -> Void
    let onExportBackup: () -> Void
    let onExportVisibleList: () -> Void
    let onExportVisibleNotes: () -> Void
    let onExportVisibleQuotas: () -> Void
    let onShareVisibleQuotas: () -> Void
    let onExportVisibleOpenedRecords: () -> Void
    let onExportTemplateNotes: () -> Void
    let onExportSiteAccounts: () -> Void
    let onShareSiteAccounts: () -> Void
    let onShareTemplateNotes: () -> Void
    let onShareVisibleNotes: () -> Void
    let onShareVisibleList: () -> Void
    let onCopyVisibleList: () -> Void
    let onOpenSync: () -> Void
    let onBackupToICloud: () -> Void
    let onRestoreFromICloud: () -> Void
    let onImportBackup: () -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                optionButton("添加账号", "plus", action: onAddAccount)
                Divider()
                optionButton(layoutToggleTitle, layoutToggleIcon, action: onToggleLayout)
                if isGridLayout {
                    Divider()
                    gridColumnOptions
                }
                Divider()
                optionButton(
                    isGroupingByWorkspace ? "取消按编组分类" : "按编组分类",
                    isGroupingByWorkspace ? "folder.badge.minus" : "folder.badge.plus",
                    action: onToggleGrouping
                )
                Divider()
                optionButton("管理编组", "folder.badge.gearshape", action: onManageWorkspaces)
                Divider()
                optionButton("设置", "gearshape", action: onOpenSettings)
                Divider()
                optionButton("多选账号", "checkmark.circle", action: onBeginSelection)
                Divider()
                optionButton("清除全部消息预览", "eraser", destructive: true, action: onClearAllPreviews)
                Divider()
                optionButton("列表背景", "photo", action: onOpenBackgroundSettings)
                optionButton("色调", "paintpalette", action: onOpenTintSettings)
                optionButton("App 图标", "app.badge", action: onOpenIconSettings)
                Divider()
                optionButton("导出资料", "square.and.arrow.up", action: onExportBackup)
                Divider()
                optionButton("导出当前列表", "line.3.horizontal.decrease.circle", action: onExportVisibleList)
                Divider()
                optionButton("导出当前列表备注", "square.and.arrow.up", action: onExportVisibleNotes)
                    .disabled(visibleAccountsWithNoteCount == 0)
                Divider()
                optionButton(
                    "导出当前列表用量",
                    "gauge.with.dots.needle.33percent",
                    action: onExportVisibleQuotas
                )
                    .disabled(visibleAccountsWithQuotaCount == 0)
                Divider()
                optionButton(
                    "分享当前列表用量",
                    "square.and.arrow.up",
                    action: onShareVisibleQuotas
                )
                    .disabled(visibleAccountsWithQuotaCount == 0)
                    .disabled(visibleAccountsWithQuotaCount == 0)
                Divider()
                optionButton(
                    "导出当前列表打开记录",
                    "clock",
                    action: onExportVisibleOpenedRecords
                )
                    .disabled(visibleAccountsWithOpenedRecordCount == 0)
                Divider()
                optionButton("按备注模板导出", "note.text.badge.plus", action: onExportTemplateNotes)
                    .disabled(!canExportTemplateNotes)
                Divider()
                optionButton("按网站导出", "globe", action: onExportSiteAccounts)
                Divider()
                optionButton("按网站分享", "square.and.arrow.up", action: onShareSiteAccounts)
                Divider()
                optionButton("按备注模板分享", "square.and.arrow.up", action: onShareTemplateNotes)
                    .disabled(!canShareTemplateNotes)
                Divider()
                optionButton("分享当前列表备注", "square.and.arrow.up", action: onShareVisibleNotes)
                    .disabled(visibleAccountsWithNoteCount == 0)
                Divider()
                optionButton("分享当前列表", "square.and.arrow.up.on.square", action: onShareVisibleList)
                Divider()
                optionButton("复制当前列表", "list.bullet.clipboard", action: onCopyVisibleList)
                Divider()
                optionButton(syncTitle, "arrow.triangle.2.circlepath.icloud", action: onOpenSync)
                Divider()
                optionButton("备份到 iCloud", "icloud.and.arrow.up", action: onBackupToICloud)
                Divider()
                optionButton("从 iCloud 恢复", "icloud.and.arrow.down", action: onRestoreFromICloud)
                Divider()
                optionButton("导入资料", "square.and.arrow.down", action: onImportBackup)
            }
            .padding(.vertical, 10)
        }
        .glassSurface(cornerRadius: 30)
        .padding(.horizontal, 18)
        .padding(.vertical, 28)
        .presentationDetents([.fraction(0.8)])
        .presentationBackground(.clear)
        .presentationDragIndicator(.hidden)
    }

    /// 网格布局每行放两个还是三个账号。
    private var gridColumnOptions: some View {
        VStack(spacing: 0) {
            optionButton(
                "每行两个",
                gridColumnCount == 2 ? "checkmark.circle.fill" : "square.grid.2x2",
                action: { onSetGridColumnCount(2) }
            )
            optionButton(
                "每行三个",
                gridColumnCount == 3 ? "checkmark.circle.fill" : "square.grid.3x3",
                action: { onSetGridColumnCount(3) }
            )
        }
    }

    private func optionButton(
        _ title: String,
        _ icon: String,
        destructive: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(role: destructive ? .destructive : nil, action: {
            Haptics.buttonTap()
            action()
        }) {
            Label(title, systemImage: icon)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
