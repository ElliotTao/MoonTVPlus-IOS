<p align="center">
  <img src="MoonTVPlus/Assets.xcassets/AppIcon.appiconset/MoonTVPlus.png" width="112" height="112" alt="MoonTV 应用图标">
</p>

<h1 align="center">MoonTVPlus-iOS</h1>

<p align="center">
  <img src="https://img.shields.io/badge/iOS-16%2B-24292F?logo=apple&amp;logoColor=white" alt="iOS 16+">
  <img src="https://img.shields.io/badge/Swift-F05138?logo=swift&amp;logoColor=white" alt="Swift">
  <img src="https://img.shields.io/badge/SwiftUI-007AFF" alt="SwiftUI">
  <img src="https://img.shields.io/badge/KSPlayer-2.3.4-12804D" alt="KSPlayer 2.3.4">
</p>

MoonTVPlus-iOS 是一款基于 SwiftUI 开发的 MoonTVPlus 第三方原生 iOS 客户端，支持 iPhone 和 iPad，集影视浏览、聚合搜索、多源播放、观看记录同步和 DLNA 投屏于一体。

## ✨ 功能特性

- **影视发现** — 浏览豆瓣推荐，按类型、地区、年代等条件筛选电影、剧集、动漫和综艺。
- **聚合搜索** — 一次搜索多个视频源，合并同名影片，也可按来源筛选结果。
- **智能选源** — 查看各片源的画质、加载速度和延迟，播放时可随时换源。
- **播放控制** — 支持倍速、手势操作、自动连播、跳过片头片尾、切换字幕与音轨、定时关闭。
- **广告过滤** — 在本机识别并过滤 HLS 播放列表中的广告片段。
- **多任务播放** — 切换到其他应用时，可通过画中画继续观看，或在后台收听音频。
- **DLNA 投屏** — 发现局域网内的电视，在手机上查看播放进度、暂停、继续或结束投屏。
- **数据同步** — 与服务端同步收藏夹和播放历史，从上次观看的位置继续播放。
- **个性化设置** — 切换浅色或深色外观，调整播放偏好及豆瓣数据和图片的加载方式。

## 📲 安装与使用

- **设备要求** — iPhone 需运行 iOS 16.0 或更高版本，iPad 需运行 iPadOS 16.0 或更高版本。
- **站点要求** — 准备一个可通过 HTTPS 访问的 MoonTVPlus 站点和账号。客户端仅支持普通用户名和密码登录，暂不支持单密码模式或要求 Turnstile 人机验证的站点。

### 获取 IPA

1. 登录 GitHub，打开 [Build iOS IPA 工作流](https://github.com/ElliotTao/MoonTVPlus-IOS/actions/workflows/build-ios.yml)。
2. 选择最近一次成功的构建，在页面底部的 **Artifacts** 区域下载 `MoonTV-v<版本号>-unsigned.ipa`。
3. 下载的 IPA 尚未签名，请自行签名后再安装到 iPhone 或 iPad 上。

### 首次登录与投屏

打开 **MoonTV**，在「连接服务器」页面填写站点地址（例如 `https://tv.example.com`）、用户名和密码，点击「登录」。

投屏时，请让 iPhone 或 iPad 与电视连接同一 Wi-Fi，并在电视上开启 DLNA。播放视频时点击「投屏」，按提示允许访问本地网络，再选择电视。

## 🛠 本地开发

项目使用 SwiftUI 构建界面，使用 KSPlayer 2.3.4 播放视频。首次构建前，需用 XcodeGen 从 [project.yml](project.yml) 生成 Xcode 工程。当前 [CI 工作流](.github/workflows/build-ios.yml) 使用 Xcode 16.4 和 XcodeGen 2.44.1。

在已安装 Xcode 和 Homebrew 的 macOS 上，进入仓库根目录运行以下命令。

```bash
brew install xcodegen
xcodegen generate
open MoonTVPlus.xcodeproj
```

- **运行** — 等待 Xcode 解析依赖，选择 `MoonTVPlus` Scheme 和模拟器，按 `⌘R` 运行。
- **真机调试** — 在 `MoonTVPlus` Target 的 **Signing & Capabilities** 中选择自己的 Team，启用自动签名，按需修改 Bundle Identifier，再选择已连接的设备运行。
- **单元测试** — 选择 `MoonTVPlus` Scheme 和模拟器，通过 **Product → Test**（`⌘U`）运行 `MoonTVPlusTests`。

## 🙏 致谢与声明

感谢 [MoonTVPlus](https://github.com/mtvpls/MoonTVPlus) 提供服务端、[KSPlayer](https://github.com/kingslay/KSPlayer) 提供视频播放支持，以及 [XcodeGen](https://github.com/yonaskolb/XcodeGen) 提供工程生成工具。

本客户端需要连接用户自行配置的 MoonTVPlus 服务端。影视内容由所连接的服务端及其视频源提供。
