# 交接：接着做 Nyx（原名 Infuse）

给接手的 AI 助手看（Claude Code 云端会话、Claude Duet 等都一样）。**先读这个文件，再读 `NOTES.md`（完整说明）。**

Nyx 是用户个人自用的 iOS / iPadOS 本地视频播放器（不上架），代码在 GitHub 仓库 `zjuchyoo/Infuse`（仓库名没改，App 的名字从 1.1.3 起叫 Nyx）。

## 用户的情况和规矩（一定要遵守）

- 用户不懂编程，没有 Mac。**所有对用户说的话（包括进度说明）一律用中文、少用术语。**
- 设备：iPhone 18 Pro Max、iPad Pro 11 英寸（2022，iPadOS 27.2）。片子以 MP4 为主，大多是从外面下载的（关键帧稀疏）。
- 用户最在意：左右滑快进和拖进度条时，画面跟手、丝滑、不卡、不漏帧。
- 包名 `dev.local.infuse` **永远不能变**（变了覆盖安装会丢观看进度）。程序内部的工程名、target、`PRODUCT_NAME`、Swift 类型名
  也还叫 Infuse，用户看不到，不用改；用户看得到的名字（桌面名字、文件夹名、首页文字、发布页、安装包文件名）都叫 Nyx。
- IPA 不签名，只交付 IPA，签名用户自己做（用户签名时会自己换图标，App 自带图标好不好看不重要，但不能像别人家的产品）。
- 每个能用的版本都要 commit 并 push，附中文更新说明（`release-notes/v<版本号>.md`）。用户以前因为代码只存在临时机器上，丢过 5 个版本。
- 能自动测的都自动测，用户装上只试手感。
- App 不联网、不收集数据。用户的邮箱是隐私，不要写进仓库、不要发给任何外部服务。

## 现在到哪了（2026-12-11）

- **1.1.2 已发布**（左右滑更丝滑：精确跳转耗时分往前/往后量，关键帧间隔按视频实测）。逻辑测试、界面测试 12/12 都过了。
  **还在等用户试手感的反馈。**
- **1.1.3（改名 Nyx + 新图标）2026-12-11 已发布**（接力成功：新会话从 `main` 编译发布，run 48798843979）。
  发布页 https://github.com/zjuchyoo/Infuse/releases/tag/v1.1.3 ，`Nyx-1.1.3.ipa` 已核对（包名 `dev.local.infuse`、版本 1.1.3、显示名 Nyx）并交给用户。
  等用户确认覆盖安装后进度还在、「文件」里的视频都到了 Nyx 文件夹。
- 12-11 11:54 `main` 上那次「逻辑测试」失败是没分到机器（一步都没跑），不是代码问题，同样的代码在工作分支上测过。
- 以后 Nyx 的更新和优化都在用户 Claude Duet 里的「nyx」频道做。
- **仓库 2026-12-11 已改成公开**，GitHub Actions 免费不限时，不用再省额度（界面测试也可以照常跑）。
- 工作分支 `claude/cool-einstein-llglgv`，已用 `--no-ff` 合并到 `main`。

## 接下来要做的

1. 确认仓库还是公开的（`gh api repos/zjuchyoo/Infuse --jq .visibility` 是 `public`）。
2. ~~编译并发布 1.1.3~~ 已完成（2026-12-11）。以后出版本照这个做法：触发 `ios.yml`（`publish=true`、`runner=macos-26-intel`），
   发布后从 Releases 下载 IPA 核对包名、版本、显示名，再发给用户。
3. **等用户对 1.1.2 手感的反馈**：如果往回滑还卡，做 `NOTES.md`「版本记录 → 1.1.2」第 5 条说的第二步（往回拖时的已解码画面缓存）。
4. 之后按 `NOTES.md`「接下来」做 1.2（首页：智能缩略图、排序、长按菜单等）。

## 编译和测试

- 能用 `gh` 的话按 `NOTES.md` 里的命令做（云端会话里 `gh api` 能用，`gh auth status` 会误报，别管它），一律加 `-f runner=macos-26-intel`。
- 没有 `gh`、只能推送代码时，用「云端会话遥控」：在工作分支（不能是 main）上改 `ci-request.txt`，提交推送，
  几分钟后 `git pull --rebase` 读 `ci-status/latest.md`（写法见 `tools/remote-ci.sh` 开头）。
- 逻辑测试（`Core/`，纯 Swift）在 Linux 上就能跑：`swift test --package-path Core`；推送 `Core/` 的改动时云端也会自动跑。
- 仓库已公开，Actions 不限时。万一以后又改回私有：Mac 分钟按 10 倍计费，每月约 200 分钟，界面测试一轮 30 多分钟，要省着用。
