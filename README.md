# Muse Accounts iOS（Muse Turbo）

一个本地优先的 iOS Muse 多账号管理 App：在每个账号独立的网页会话里登录 Muse，账号名称、备注、工作区、收藏等资料只保存在本机，Muse 密码与验证码始终只在 Muse 页面里输入。

## 功能

- 账号列表与网格两种布局，每个账号使用独立的 `WKWebsiteDataStore` 会话
- 搜索、工作区 / 网站 / 收藏 / 置顶 / 归档 / 备注 / 预览 / 最近访问等多重筛选与排序
- 账号私有备注（编辑、复制、分享、导出、导入、模板），收藏与置顶
- 最近消息预览缓存、隐藏、长度、过期与分享 / 导出
- 最近访问页面记录、搜索、筛选、置顶、重命名与导入导出
- 多选批量操作：收藏、置顶、归档、移动工作区、清除会话 / 预览 / 备注 / 最近访问、复制、分享、导出、删除
- JSON 备份 / 恢复（含设置与最近访问页面，不含任何登录凭据或会话数据）、iCloud 与钥匙串备份、云同步
- 隐私锁（Face ID / 密码）与自动锁定延迟
- 账号页：主页 / 刷新 / 复制地址、页内查找、最近访问页面

## 构建

需要 Xcode 26 或更新版本（项目部署目标 iOS 17+）。

```bash
xcodebuild \
  -project "Muse Accounts iOS.xcodeproj" \
  -scheme "Muse Accounts iOS" \
  -configuration Release \
  -sdk iphoneos \
  -destination 'generic/platform=iOS' \
  IPHONEOS_DEPLOYMENT_TARGET=17.0 \
  CODE_SIGNING_ALLOWED=NO \
  build
```

也可以在 Xcode 中打开 `Muse Accounts iOS.xcodeproj`，选择模拟器或自己的设备运行。

## 自动打包

推送到 `main` 会触发 GitHub Actions（`.github/workflows/build-unsigned-ipa.yml`）自动构建未签名 IPA，并发布到 `unsigned-ios` Release 页面：

<https://github.com/LUNBATiC/Muse-Accounts-iOS/releases/tag/unsigned-ios>

IPA 为未签名版本，安装前请用你自己的证书签名。

## 项目结构

- `Muse Accounts iOS/Muse Accounts iOS/`：App 源码（SwiftUI）
  - `ContentView.swift`：账号列表、筛选排序、批量操作与各弹窗
  - `MuseWebView.swift` / `MusePagePool.swift`：账号独立网页会话
  - `ProfileStore.swift` / `MuseProfile.swift`：本地数据模型与存储
  - `RecentlyVisitedPages.swift`：最近访问页面
  - `AccountListSettingsView.swift`：设置页
  - `ProfileBackup.swift` / `ICloudBackup.swift` / `KeychainBackup.swift`：备份与恢复
  - `GlassSurface.swift` / `Atmosphere.swift`：界面玻璃质感与氛围

## 参与贡献

欢迎一起改进这个 App！

1. Fork 本仓库并创建你的分支：`git checkout -b feature/你的功能`
2. 只提交与你的改动相关的文件，保持现有功能与本地数据格式兼容
3. 在 Xcode 中确认项目可以正常构建、运行
4. 提交 Pull Request，说明改动内容与测试方式

发现 Bug 或有新想法，也欢迎直接开 Issue 讨论。

## 许可

本项目采用 [MIT License](LICENSE) 开源。
