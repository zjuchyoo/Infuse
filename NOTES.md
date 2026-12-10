# Infuse iOS / iPadOS 交接说明

个人自用的本地视频播放器（不上架、不分发），照安卓版 1.4 的功能做：本地播放 + 手势 + 亮度增强 + 删除 + 智能缩略图。
不做磁力下载、不做 AI 字幕。需求以《Infuse-iOS-需求说明.md》为准（用户手里有），安卓源码只作参考。

- 包名：`dev.local.infuse`（**固定不变**，否则覆盖安装会丢观看进度）
- 最低系统：iOS / iPadOS 17；用户设备：iPad Pro 11 英寸（2022，M2，iPadOS 27.2）、iPhone 18 Pro Max
- 播放内核：只用系统 AVPlayer（用户的片子以 MP4 为主；以后需要再加 FFmpeg 内核）
- 不联网、不收集数据；只申请「照片」权限
- 用户不懂编程：沟通用中文、少用术语；每个能用的版本都要 commit + push，并把 IPA 发给用户

## 编译（没有 Mac，全靠 GitHub Actions）

| 工作流 | 机器 | 什么时候跑 | 做什么 |
|---|---|---|---|
| `逻辑测试`（`.github/workflows/core-tests.yml`） | ubuntu-24.04（自带 Swift 6.x） | 推送 `Core/` 下的改动时自动跑 | `swift test --package-path Core` |
| `iOS 安装包`（`.github/workflows/ios.yml`） | `runner` 输入：macos-26（苹果芯片，默认）或 macos-26-intel；都是 Xcode 26.6 / iOS 26.5 SDK | 只手动触发 | XcodeGen 生成工程 → 编译不签名的 IPA → 上传；`publish=true` 时发 Release |

手动出包（在装了 gh 的电脑上）：

```
gh workflow run ios.yml --ref <分支> -f version=0.1 -f publish=true
```

- 版本号来自输入的 `version`，编译号（CFBundleVersion）= 该工作流的运行序号，保证每次递增。
- `publish=true` 会创建 tag `v<版本号>` 的 Release，说明取自 `release-notes/v<版本号>.md`（要先写好并推上去）。
- IPA 结构：`Payload/Infuse.app` 打成 zip 改名 `.ipa`，`CODE_SIGNING_ALLOWED=NO`，签名由用户自己处理。
- **额度**：私有仓库的 Mac 分钟按 10 倍计费，每月大约 200 分钟 Mac 时间。一次出包约 5~10 分钟。
  能在 Linux 上测的都放到 `Core/` 里测，攒齐改动再编 Mac。

## 目录结构

| 位置 | 内容 |
|---|---|
| `project.yml` | XcodeGen 配置；Info.plist 的内容也在这里（`App/Info.plist` 是生成的，不提交） |
| `App/InfuseApp.swift` | 入口；音频会话设为 `.playback`（静音模式下也有声音） |
| `App/Home/` | 首页（`HomeView`）和视频卡片（`VideoCard`、`ThumbnailView`） |
| `App/Library/` | 视频来源：相册（`PhotoSource`）、Infuse 文件夹（`FolderSource`）、缩略图（`ThumbnailLoader`） |
| `App/Playback/` | 打开视频（`PlayerItemLoader`）；0.1 版用系统播放界面（`SystemPlayer`） |
| `App/Resources/Assets.xcassets` | 图标（由安卓 `ic_launcher_foreground.png` 放大到 1024，白底）、强调色、启动背景色 |
| `Core/` | 纯逻辑代码（只能 `import Foundation`），既编进 App，也是一个 Swift 包供 Linux 测试 |
| `release-notes/` | 每个版本的中文更新说明（发布 Release 时用） |

## 版本记录

- 0.1（安装测试版）：编译流程；相册视频 + Infuse 文件夹视频的列表；系统播放器播放。

## 注意事项 / 踩过的坑

- 2026-12-10：苹果芯片（arm64）的云端 Mac 容量紧张，任务排队 15 分钟后报 "The job was not acquired by Runner of type hosted even after multiple attempts"（排队不扣额度）。
  改用 `-f runner=macos-26-intel` 立刻拿到机器，0.1 版整次编译约 2.5 分钟。
- 工程文件由 XcodeGen 生成，`*.xcodeproj` 和 `App/Info.plist` 都在 `.gitignore` 里；改 Info.plist 请改 `project.yml`。
- Swift 用 5 语言模式 + `SWIFT_STRICT_CONCURRENCY: minimal`：在 Windows/Linux 上没法编 iOS 代码，每次编译错误都要花 Mac 额度，先求稳。
- `Core/` 里的文件同时属于 App 模块和 `InfuseCore` 包：不要 `import UIKit/AVFoundation`，类型保持 internal 即可（测试用 `@testable import`）。
- 「文件」App 里的 Infuse 文件夹只有在里面有文件时才显示，所以第一次打开时会放一个「把视频放到这里.txt」（只放一次）。
- 相册视频的文件大小用的是 `PHAssetResource` 的 `fileSize`（没写进公开文档，读之前先用 `responds(to:)` 确认存在，避免崩溃）。
- 只存在 iCloud 上的相册视频：播放时 `isNetworkAccessAllowed = true`，由系统照片服务下载（用户选的方案 A）；缩略图不联网。
