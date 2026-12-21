import SwiftUI
import UIKit

/// The "…" menu in the account-list toolbar: only what changes how the current
/// list is shown — layout, grouping, collapse, selection, groups, filters, messages,
/// sign-in checks and list settings. The home screen itself stays clean.
struct AccountListOptionsMenu: View {
    let layoutToggleTitle: String
    let layoutToggleIcon: String
    let isGroupingByWorkspace: Bool
    let areAllWorkspaceSectionsCollapsed: Bool
    let canToggleWorkspaceSections: Bool
    let activeFilterCount: Int
    let newMessageCount: Int
    let needsReLoginCount: Int
    let hasOpenNeedsReLoginPages: Bool
    let isRecheckingNeedsLogin: Bool
    let recheckProgress: Int
    let recheckTotal: Int
    let onToggleLayout: () -> Void
    let onToggleGrouping: () -> Void
    let onToggleAllWorkspaceSections: () -> Void
    let onManageWorkspaces: () -> Void
    let onBeginSelection: () -> Void
    let onOpenListSettings: () -> Void
    let onOpenFilters: () -> Void
    let onClearFilters: () -> Void
    let onOpenMessages: () -> Void
    let onOpenSync: () -> Void
    let onShowNeedsReLogin: () -> Void
    let onOpenNeedsReLogin: () -> Void
    let onCloseNeedsReLoginPages: () -> Void
    let onRecheckNeedsReLogin: () -> Void

    var body: some View {
        Menu {
            Button(action: onOpenFilters) {
                Label(
                    activeFilterCount > 0 ? "筛选（\(activeFilterCount) 项）" : "筛选",
                    systemImage: "line.3.horizontal.decrease.circle"
                )
            }
            if activeFilterCount > 0 {
                Button(action: onClearFilters) {
                    Label("清除筛选", systemImage: "xmark.circle")
                }
            }
            Divider()
            Button(action: onOpenMessages) {
                Label(
                    newMessageCount > 0 ? "消息（\(newMessageCount)）" : "消息",
                    systemImage: "text.bubble"
                )
            }
            Button(action: onOpenSync) {
                Label("云同步", systemImage: "arrow.triangle.2.circlepath")
            }
            if needsReLoginCount > 0 || isRecheckingNeedsLogin {
                Menu {
                    Button(action: onShowNeedsReLogin) {
                        Label("只看需重新登录", systemImage: "person.crop.circle.badge.exclamationmark")
                    }
                    Button(action: onOpenNeedsReLogin) {
                        Label("打开需重新登录账号", systemImage: "arrow.up.forward.app")
                    }
                    Button(action: onCloseNeedsReLoginPages) {
                        Label("关闭已打开的登录页", systemImage: "xmark.circle")
                    }
                    .disabled(!hasOpenNeedsReLoginPages)
                    Button(action: onRecheckNeedsReLogin) {
                        Label(
                            isRecheckingNeedsLogin
                                ? "正在检查 \(recheckProgress)/\(recheckTotal)"
                                : "重新检查登录状态",
                            systemImage: "arrow.clockwise"
                        )
                    }
                    .disabled(isRecheckingNeedsLogin)
                } label: {
                    Label("需重新登录（\(needsReLoginCount)）", systemImage: "exclamationmark.triangle")
                }
            }
            Divider()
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
