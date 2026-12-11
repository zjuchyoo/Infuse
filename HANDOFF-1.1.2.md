# 交接：接着做 Infuse 1.1.2（给云端会话看）

在这个仓库里接着做 Infuse 1.1.2（个人自用的 iOS 视频播放器）。
目标：修好用户反馈的「左右滑一帧一帧、不如拖进度条丝滑」，编出不签名的 IPA，发布到 Releases，再用中文告诉用户。
全部做完、用户确认后，这个文件可以删掉。

## 用户的情况和规矩

- 用户不懂编程，没有 Mac。**所有对用户说的话（包括进度说明）一律用中文、少用术语。**
- 设备：iPhone 18 Pro Max、iPad Pro 11 英寸（2022，iPadOS 27.2）。
- App 只用 AVPlayer。片子以 MP4 为主，大多是从外面下载的，关键帧稀疏。
- 用户最在意：左右滑快进和拖进度条时，画面跟手、丝滑、不卡、不漏帧。
- 包名 `dev.local.infuse` 永远不能变。
- IPA 不签名，只交付 IPA，签名和审核用户自己做。
- 每个能用的版本都要 commit 并 push，附中文更新说明。用户以前因为代码只存在临时机器上，丢过 5 个版本。
- 能自动测的都自动测，用户装上只试手感。
- App 不联网、不收集数据。
- 用户的邮箱是隐私，不要发给任何外部服务。

## 先读 `NOTES.md`

它是完整的交接说明。重点看「版本记录 → 1.1.2」，那里写了拖动实验的结论和这次的改法。

1.1.1 为什么卡：
- 门槛是按冷启动那次精确跳转的耗时（100～250 毫秒）算的，关键帧间隔又假设成 2 秒，算出来掉到下限：每秒 8 秒视频。
- 左右滑的常见速度是每秒 10～40 秒视频，于是全走了关键帧跳转。
- 下载的片子关键帧很稀疏，所以每秒只换 1～4 张画面。

实验结论（run 48764938225，分支 `lab/scrub`）：
- 连续往前的小步精确跳转只要 9～13 毫秒，因为 AVPlayer 会接着上次的解码往下走。
- 往后跳时，每次都从关键帧重新解码，要 85～125 毫秒。
- 4 倍速以上播放几乎不出新画面，所以「用倍速播放代替跳转」不可行。

改法：
- **精确跳转耗时**：往前、往后各自实测。冷启动的第一次不算，或者权重很低。
- **关键帧间隔**：按这个视频实测。
  - 打开视频时，在后台用 AVAssetReader（`outputSettings: nil`）读前 60 秒的样本，看 `kCMSampleAttachmentKey_NotSync`。
  - 写法参考 `lab/scrub` 分支上 `tools/scrub-lab.swift` 的 `structure(of:)`。
  - 读不了的视频（比如 iCloud 上还没下载的）按 5 秒估。
- **门槛** = 关键帧间隔 ÷ 这个方向的实测耗时。带滞后，去掉每秒 60 秒的封顶。
- **不能变差**：拖进度条的手感，用户说它现在是丝滑的。
- **第二步**：如果往回拖还卡，再给往回拖加解码缓存（需求说明：往回拖时保留最近 60 秒的已解码内容）。

相关代码：
- `Core/Sources/InfuseCore/Scrubbing.swift`：`ScrubSeekPolicy`、`ScrubCore`。注意 `Core/` 里只能 `import Foundation`。
- `App/Player/ScrubDriver.swift`
- `App/Player/PlayerViewController.swift`：DEBUG 探针里有 `seeks=` 和 `cost=`。
- 测试：`Core/Tests/InfuseCoreTests/ScrubbingTests.swift`，要补上新逻辑的测试。

## 分支

- 从 `main` 开始，在自己的工作分支上做（不能直接在 main 上用遥控）。
- 也可以用已有的 `ios-1.1.2`：它只比 main 旧一点，多一次遥控测试的提交，用之前先把 main 合进去。
- 每做完一步都提交并推送。代码一定要推到仓库里。

## 编译和测试

这里编不了 iOS 代码。
- 有能用的 `gh`，就按 NOTES.md 里的命令做，一律加 `-f runner=macos-26-intel`。
- 没有就用「云端会话遥控」（`.github/workflows/remote.yml` + `tools/remote-ci.sh`，已经测通）：
  1. 在你的工作分支（不能是 main）上改 `ci-request.txt`。请求每行一个：`ping` / `logic` / `build 1.1.2` / `build 1.1.2 publish` / `uitest`。
     每次都改一下注释里的编号，保证文件有变化。
  2. 提交并推送。
  3. 等结果：logic 约 1 分钟，build 约 5 分钟，uitest 约 35 分钟。然后 `git pull --rebase`，读 `ci-status/latest.md`，
     先核对里面的「请求提交」是不是你刚推的那个。
  4. 遥控会往分支推结果提交，所以每次推送前都要先 `git pull --rebase`。
- 本月 Mac 额度只剩约 40 分钟：
  - 顺序：先 logic；再 build（不发布），确认能编过；最后 build publish。
  - 界面测试这个版本最多跑一轮。

## 出版本

1. `project.yml` 里的 `MARKETING_VERSION` 改成 1.1.2。
2. 写 `release-notes/v1.1.2.md`（中文、白话），在 NOTES.md 里记一笔版本记录。
3. 用 `build 1.1.2 publish` 编译并发布。
4. 能推送 main 的话，用 `--no-ff` 合并到 main 并推送。
5. 完成后告诉用户 Releases 链接 https://github.com/zjuchyoo/Infuse/releases/tag/v1.1.2 ，
   附上中文更新说明和「请重点试」。能拿到 IPA 文件就直接发给用户。
