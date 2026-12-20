import SwiftUI
import UIKit

/// The "…" menu in the account-list toolbar: only what changes how the current
/// list is shown — layout, grouping, collapse, selection, groups and list settings.
struct AccountListOptionsMenu: View {
    let layoutToggleTitle: String
    let layoutToggleIcon: String
    let isGroupingByWorkspace: Bool
    let areAllWorkspaceSectionsCollapsed: Bool
    let canToggleWorkspaceSections: Bool
    let onToggleLayout: () -> Void
    let onToggleGrouping: () -> Void
    let onToggleAllWorkspaceSections: () -> Void
    let onManageWorkspaces: () -> Void
    let onBeginSelection: () -> Void
    let onOpenListSettings: () -> Void

    var body: some View {
        Menu {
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
            Divider()
            Button(action: onBeginSelection) {
                Label("多选账号", systemImage: "checkmark.circle")
            }
            Button(action: onManageWorkspaces) {
                Label("管理编组", systemImage: "folder.badge.gearshape")
            }
            Divider()
            Button(action: onOpenListSettings) {
                Label("列表设置", systemImage: "slider.horizontal.3")
            }
        } label: {
            Image(systemName: "ellipsis")
        }
        .accessibilityLabel("更多视图选项")
    }
}
