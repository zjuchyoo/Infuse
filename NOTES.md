# Nyx（原名 Infuse）iOS / iPadOS 交接说明

> 接手先读 `HANDOFF.md`（现在到哪了、接下来做什么），再读这里。

1.1.3 起 App 对外的名字叫 **Nyx**（原名 Infuse 是 Firecore 公司收费播放器的商标，旧图标也像它的，仓库公开前改掉）。
用户看得到的（桌面名字、「文件」App 里的文件夹名、首页文字、发布页标题、`Nyx-<版本>.ipa`）都叫 Nyx；
程序内部的仓库名、工程名、target、`PRODUCT_NAME`（所以 IPA 里是 `Payload/Infuse.app`）、Swift 类型名、`InfuseCore` 还叫 Infuse，用户看不到，不用改。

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
| `编译检查`（`.github/workflows/app-compile.yml`，1.4 起） | macos-26-intel | 推到 `claude/**`、改了 `App/`、`Core/Sources/`、`UITests/` 时自动跑 | 直接用编译器编 App 和界面测试（模拟器、Debug），两三分钟出结果，出错原因原样印在日志里 |
| `底层试验`（`.github/workflows/scrub-lab.yml`，1.4 起） | macos-26-intel | 推到 `claude/**`、改了备画面的底层文件时自动跑（约 7 分钟，新的一次会顶掉旧的） | 把 `tools/scrub-lab/main.swift` 和 App 里备画面的几个文件编成命令行小程序，在真的系统解码器上测对不对、快不快、抢不抢播放。每一步有时限（`with-limit.sh`）：卡住了先记下卡在哪一行，再停掉 |
| `界面自动测试`（`.github/workflows/ui-tests.yml`） | macos-26-intel（默认） | 只手动触发；改了手势、横竖屏、控制栏后、出版本前跑 | 生成两段测试视频放进模拟器相册 → 在 iPhone（或 `device=ipad` 时 iPad）模拟器上跑 `UITests/`；截图和日志在产物 `ui-test-results` 里；`demo=true` 时首页截图另推到 `screens-<device>` 分支；`compare=main`（或某个提交）时两个版本在同一台机器上轮流各跑两遍，机器快慢差很多，比快慢只能这样比；测着测着一分钟没动静，`tools/watch-hang.sh` 会记下 App 和模拟器桌面的主线程各停在哪（日志里搜 ◆），分清是谁卡住；不录屏（`tools/no-screen-recording.py`：Xcode 默认给每个测试从头录到尾，云端 Mac 没有编码芯片，录屏一项就占近两个核），放好视频后等电脑闲下来再开始测 |

写工作流和脚本的坑：Mac 自带的 bash 是 3.2，变量名后面直接跟中文（比如 `$load（`、`$name】`）会把中文的头一个字节算进变量名，开着 `set -u` 就报 `unbound variable` 退出，一律写成 `${load}（`。推之前查一遍：`grep -nP '\$[A-Za-z_]\w*[^\x00-\x7F]' <文件>`。

手动出包（在装了 gh 的电脑上）：

```
gh workflow run ios.yml --ref <分支> -f version=0.1 -f publish=true -f runner=macos-26-intel
gh workflow run ui-tests.yml --ref <分支>
```

- 手动触发的工作流文件必须先存在于 `main` 上，才能用 `gh workflow run` 触发（之后跑哪个分支的代码由 `--ref` 决定）。
- **没有 gh 时（比如云端会话）用「云端会话遥控」**（`.github/workflows/remote.yml` + `tools/remote-ci.sh`）：
  在工作分支（不能是 main）上改 `ci-request.txt`（每行一个请求：`ping` / `logic` / `build 1.1.2` / `build 1.1.2 publish` / `uitest`，
  每次改一下注释里的编号保证文件有变化），提交并推送；遥控工作流在 Linux 上启动对应的工作流、等结果，
  把结论（失败附出错的日志，编译成功附安装包核对）写进同一分支的 `ci-status/latest.md` 并推回去。
  之后 `git pull --rebase` 读结果（看文件里的「请求提交」是不是自己推的那个）。遥控本身跑在 Linux 上，不花 Mac 额度。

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
| `App/Home/` | 首页（`HomeView`：排序、「…」菜单、长按菜单、多选、添加文件夹、分享进来）、视频卡片（`VideoCard`、`ThumbnailView`）、`HomeSheets`（详细信息、已隐藏的视频、添加的文件夹） |
| `App/Library/` | 视频来源：相册（`PhotoSource`）、Nyx 文件夹和添加的文件夹（`FolderSource`，书签存在 `AddedFolders`，Application Support/folders.json）、智能缩略图（`ThumbnailLoader`，缓存在 Caches/Thumbnails）、首页设置（`LibrarySettings`：排序、短片过滤、已隐藏）、详细信息（`VideoDetails`）、删除和分享进来（`VideoLibrary`） |
| `App/Playback/` | 打开视频（`PlayerItemLoader`）、弹出播放界面、关掉后核对首页方向（`PlayerLauncher`、`HomeLayout`）、观看进度（`PlaybackStore`，存在 Application Support/playback.json） |
| `App/Player/PlayerViewController.swift` | 播放界面（纯 UIKit）：手势、控制栏、续播、自动暂停、横竖屏、转圈、画中画（1.3，`PictureInPictureKeeper` 也在这个文件里） |
| `App/Player/ScrubDriver.swift` | 拖动跳转：CADisplayLink（最高 120Hz）每帧问 Core 的 `ScrubCore` 要不要跳；跳转没完成时只追最新目标（QA1820） |
| `App/Player/ScrubFrameCache.swift` | 拖动用的「提前备好的画面」里和系统、界面打交道的事（1.5 起只剩这些）：什么时候能备、内存紧张、发烫、小窗、切到后台、调亮、从播放器抄画面、每半秒看一眼播放掉没掉帧 |
| `App/Player/ScrubShelf.swift` | 1.5：备好的画面放在这里，按 Core 的 `ScrubPlanner` 说的去备。不碰界面，云端 Mac 的底层试验直接用它，测到的就是 App 里跑的那一份 |
| `App/Player/ScrubFiller.swift` | 1.4：在后台把画面解出来（只读不解，自己用 `VTDecompressionSession` 解），随时能停、能让开、能放慢；1.5 起两种活：一整截（从关键帧到下一个关键帧）、一个个单独的关键帧。`KeyFrameFinder` 用 `AVSampleCursor` 看文件目录找关键帧 |
| `App/Player/ScrubPicture.swift` | 1.4：画面缩小、压缩（`PicturePacker`，H.264 全关键帧）和解开（`PictureUnpacker`）；`PictureLook` 记着颜色信息和像素宽高比。1.5 起量着实际大小调码率（Core `ScrubPictureDiet`） |
| `App/Player/ScrubViewer.swift` | 1.4：拖动时在自己的队列里把手指下的画面解开，亮度超过 100% 时按播放器同一张颜色表调亮 |
| `App/Player/Views/ScrubOverlayView.swift` | 1.2.1：拖动时盖在视频上显示备好的画面的一层（`AVSampleBufferDisplayLayer`，按视频方向转） |
| `App/Player/Views/ScrubStatsView.swift` | 1.4：「显示滑动数据」打开时左上角的几行小字；数字怎么算在 Core 的 `ScrubStats.swift` |
| `App/Player/KeyFrameProbe.swift` | 1.1.2：打开视频后在后台用 AVAssetReader（`outputSettings: nil`，不解码）读前 60 秒的样本，量关键帧间隔，交给 `ScrubDriver` |
| `App/Player/BrightnessController.swift`、`BoostRenderer.swift` | 亮度 0～200%：屏幕亮度 + 画面增亮（`AVVideoComposition` + `CIColorCubeWithColorSpace`，颜色表由 Core 生成） |
| `App/Player/Views/` | 进度条（`SeekBar`，含精调）、拖动提示（`ScrubHUDView`）、亮度条、双击提示、控制栏、小胶囊 |
| `App/Resources/Assets.xcassets` | 图标（1.1.3 起是「Nyx」斜体字标，源文件 `tools/icon/nyx-icon.svg`，做法写在文件开头；用户签名时会换成自己的图）、强调色、启动背景色 |
| `Core/` | 纯逻辑代码（只能 `import Foundation`），既编进 App，也是一个 Swift 包供 Linux 测试：`Scrubbing`（快进策略、滑动/精调换算）、`FrameCache`（前后 60 秒那套画面的目录、播放时的节奏、跟不跟得上、每张压多大）、`ScrubPlanner`（1.5：先备哪里、用多大力气、内存满了扔哪些）、`ScrubOverview`（1.5：整部片子那套）、`ScrubStats`（「显示滑动数据」）、`Brightness`（亮度拆分、增亮曲线、颜色表）、`Playback`（续播规则、双击累加、视频方向）、`Gestures`（左右滑还是上下滑、播放界面横竖屏）、`Formatting`、`Library`（排序、短片过滤、重名、缩略图缓存名）、`Thumbnails`（挑封面：候选时间点和打分） |
| `UITests/` | 界面自动测试（XCUITest）：手势、横竖屏、进度条（`PlayerUITests`）；画中画（`PipUITests`，只能在 iPad 模拟器上跑，iPhone 上跳过）；首页长按菜单、隐藏/恢复、排序、多选、短片过滤（`HomeUITests`）。读 Debug 编译里的「探针」`player.probe` / `home.probe`（正式包里没有） |
| `tools/` | `make-test-videos.swift`（生成测试视频）、`pick-simulator.py`（挑模拟器）、`icon/nyx-icon.svg`（图标源文件）、`remote-ci.sh`（云端会话遥控的执行脚本）；`scrub-lab/`（1.4 底层试验：小程序 `main.swift`、16 段各种毛病的短片、给命令加时限的 `with-limit.sh`）；`screens-from-log.py`（把界面测试日志里的截图还原出来）；`watch-hang.sh`（测试卡住时记下停在哪）、`no-screen-recording.py`（关掉测试录屏）；1.1.2 的拖动实验 `scrub-lab.swift` 在 `lab/scrub` 分支上；`scrub-sim/`（左右滑的模拟：按真机量到的快慢在电脑上比几种改法，`tools/scrub-sim/run.sh`） |
| `release-notes/` | 每个版本的中文更新说明（发布 Release 时用） |

## 版本记录

- 0.1（安装测试版）：编译流程；相册视频 + Infuse 文件夹视频的列表；系统播放器播放。用户确认能装能播。
- 1.0（播放器）：自己的播放界面和全部手势（左右滑快进、进度条精调、左半屏亮度 0～200%、双击 ±10 秒、长按 2 倍速）、
  续播、首页「没看过」小圆点和进度条、iPhone 横竖屏跟随视频。分支 `ios-1.0`，合并到 `main`。

- 1.1（修 1.0 的反馈）：控制栏隐藏时左右滑没反应 → 手势挂根视图 + 按按下点判断方向；横屏视频不自动横屏 → 主动请求转屏；
  右上角「横屏 / 竖屏」文字按钮；图标三角形摆正（`tools/draw-icon.ps1`）；加界面自动测试（`UITests/`）。分支 `ios-1.1`。
  界面测试第三轮 12 个全部通过（run 48584805661，提交 b7ed0e2，Intel Mac 约 22 分钟：编译 11 分钟、测试 6 分钟）。
  苹果芯片的 `macos-26` 两次都排不上队（3 分钟、15 分钟都没开始），一律用 `macos-26-intel`。

- 1.1.1（修 1.1 的反馈：「左右滑有反应了，但帧率很低，比拖进度条卡很多」）：精确帧 / 关键帧的门槛改成按实测的
  精确跳转耗时自动调（`ScrubSeekPolicy.exactLimit`），往前往后同一个门槛，安卓版的 8 / 1.2 秒/秒只作下限，封顶 60 秒/秒；
  拖动提示的文字没变就不重排。分支 `ios-1.1.1`。
  安装包是 run 48743362341 编的（编译号 5，提交 46dd7d3）；之后只改了测试流程，没动 App 代码，所以没重编，直接发布这一份。
  界面测试 run 48748780921：11/12 通过。没过的「双击」测试是点开视频后模拟器卡了 19 秒、视频 20 秒内没准备好，没走到双击那一步；
  测试等待时间已改成 40 / 60 秒。探针：慢滑 `seeks=19/0 cost=120`（全是精确跳转），快滑 `seeks=1/7 cost=95`（甩的时候用关键帧），
  Intel 模拟器上精确跳转一次约 0.1 秒，真机应该快得多。

- 1.1.2（云端会话做的，分支 `claude/cool-einstein-llglgv`，已发布 v1.1.2）。用户对 1.1.1 的反馈：「还是一卡一卡的，左右滑动的过程中画面都是一帧一帧生硬变化的，
  不像拖进度条一样画面帧率很高很丝滑。手机从外部下载的视频，不是拍的。」
  先在云端 Mac 上做了实验（分支 `lab/scrub` 的 `tools/scrub-lab.swift` + `.github/workflows/scrub-lab.yml`，run 48764938225，
  Intel 虚拟机约 4 分钟）。用关键帧间隔 10 秒、带 B 帧的 H.264（模拟下载的片子；360p 和 720p 各一段）量 AVPlayer。
  虚拟机是软件解码，绝对值只作参考，看的是规律：
  - 冷启动的精确 seek（从远处跳来）：离前一个关键帧越远越慢，360p 19→164 毫秒、720p 84→257 毫秒（偏移 0→9.9 秒）；关键帧 seek 约 5 毫秒。
  - **连续往前的小步精确 seek（每次 +0.25 秒）只要 9～13 毫秒**：AVPlayer 接着上次的解码往下走，不从关键帧重来，每秒能换 80～100 张画面。
    （1.1.1 注释里「往前往后一样费力」是错的。）
  - 连续往后的小步精确 seek：每次都从关键帧重解，离关键帧越远越慢（164→9 毫秒），平均 85～125 毫秒，每秒 8～12 张。
  - 倍速播放：1×、2× 每秒 29 张；4× 以上几乎不出新画面（每秒 0.5～3 张）；倒放 -1×/-2× 每秒 3～6 张，-4× 以上只出关键帧。
    → 「往前拖时用高倍速播放代替跳转」不可行。
  - 模拟手指匀速拖 3 秒：连续精确 seek 在每秒 5 秒视频时 66～73 张/秒、20 秒/秒时 51～56 张/秒（落后 0.6～0.8 秒）、
    40 秒/秒时 360p 35 张/秒、720p 只有 12 张/秒且越落越远（解码跟不上了）；
    连续关键帧 seek 只有 1～4 张/秒 —— **这就是用户看到的「一帧一帧生硬变化」**；倍速追手指 0.3～3.7 张/秒。
  - AVAssetReader 顺序解码约 630 帧/秒，第一帧就是请求的时间点（内部从关键帧解起，96 毫秒后出第一帧）。
  1.1.1 错在哪：门槛 = 关键帧间隔 ÷ 精确 seek 耗时，但耗时用的是冷启动那次（100～250 毫秒），关键帧间隔又按 2 秒估，
  算出来掉到下限 8 秒/秒，左右滑的常见速度（10～40 秒/秒）全走了关键帧。
  1.1.2 的改法（已做）：
  1. 精确 seek 耗时分方向测（`ScrubSeekPolicy.forwardCost / backwardCost`，旧 7 成 + 新 3 成平滑；默认 30 / 100 毫秒）。
     只记拖动中途、能代表这个方向的：往后的都记；往前的只记紧跟在精确 seek 后面的（跟在关键帧 seek 后面的要从关键帧重解，不记）；
     每次拖动的第一跳、松手的最后一跳、双击 / 续播这些单次跳转都不记（冷启动）。哪一跳记到哪里由 `ScrubCore` 自己判断，
     `ScrubDriver` 照旧只在精确 seek 完成时调 `recordExactSeek(duration:)`。
  2. 关键帧间隔按视频实测：`App/Player/KeyFrameProbe.swift`（只读本机文件：`AVURLAsset` 且 `isFileURL`；iCloud 流媒体、
     慢动作这类 `AVComposition` 读不了，按 5 秒估）。读够 9 个关键帧就提前停。估法在 Core 的 `KeyFrameInterval.estimate`：
     取「相邻关键帧平均间隔」和「(读到的位置 − 第一个关键帧) ÷ 个数」里大的那个（前密后疏、只有一个关键帧时后者更准）。
  3. 门槛 = 关键帧间隔 ÷ 这个方向的实测耗时（带滞后 0.6），左右滑不封顶；**拖进度条保留 1.1.1 的每秒 60 秒封顶**
     （`ScrubSource.seekBar`，`beginScrubbing(source:)`）。理由：拖进度条在每秒 60～几百秒时，精确 seek 每步跨好几秒，
     要从关键帧重解，开头会有一两次慢的 seek 才切到关键帧；用户说拖进度条丝滑，不冒这个险。安卓版的 8 / 1.2 仍是下限。
  4. Core 测试补了：分方向测耗时、冷启动不记、关键帧 seek 后的往前不记、进度条封顶、关键帧间隔估法，
     以及一个「假播放器」模拟（耗时照实验）：关键帧 10 秒、每秒 24 秒视频，往前每秒换 56 张画面、往后约 9 张（1.1.1 约 2～3 张）。
     界面测试 `testSlowSwipeStillSeeks` 加了一条：打开视频后探针的 `gop=` 要量出数来（测试视频最多 2 秒一个关键帧）。
     探针：`cost=往前/往后毫秒`，`gop=关键帧间隔秒`（还没量完是 `-`，读不了是 `none`）。
  5. 还没做（等用户反馈）：如果往回拖还嫌卡，做第二步：往回拖时用 AVAssetReader 把当前位置之前那一段解码成小图缓存，盖一层图层显示
     （需求说明 104 行：往回拖时保留最近 60 秒的已解码内容）。
  逻辑测试这次在云端会话里用 Docker 的 `swift:6.1-noble` 镜像本地跑（`dockerd` 要先手动起来），不花 Actions 额度。
  云端会话里 `gh api` 能用（`gh auth status` 会误报 token 无效，别管它）：直接
  `gh api -X POST repos/zjuchyoo/Infuse/actions/workflows/ios.yml/dispatches -f ref=<分支> -f 'inputs[version]=1.1.2' -f 'inputs[publish]=true' -f 'inputs[runner]=macos-26-intel'`
  触发，不用遥控。但 Actions 产物（IPA、截图）存在 blob.core.windows.net 上，云端会话下载不了；发布后从 Releases 下载可以。
  编译：run 48771478648（编译号 6，不发布，约 2 分钟，没有警告）；发布：run 48771896872（编译号 7，提交 25ca51f）。
  因为额度只剩约 38 分钟、界面测试一轮要 30 多分钟，这次**先发布、后跑界面测试**（run 48772297658），保证用户先拿到安装包。
  界面测试 run 48772297658：**12/12 通过**（约 32 分钟：编译 16 分钟、测试 10 分钟），包括新加的「gop= 要量出 0.05～2.6 秒」，
  说明 KeyFrameProbe 在模拟器上能读。探针的打印值在产物里，云端会话下载不了，没看到具体数字。

- 1.1.3（改名 Nyx）：只改用户看得到的名字和图标，播放功能和 1.1.2 一样。
  1. `project.yml`：`CFBundleDisplayName: Nyx`（「文件」App 里的文件夹名跟着它变成 Nyx，里面的东西不变）、相册权限说明、版本 1.1.3。
  2. 首页、文件夹空白提示里的「Infuse」都改成「Nyx」；`ios.yml` 出的包叫 `Nyx-<版本>.ipa`，发布页标题「Nyx <版本>」。
  3. 新图标：深夜蓝底（#232248→#07070E 径向渐变）+ 白到淡银紫的 Playfair Display Bold Italic「Nyx」，字宽占 62%，按笔画做了视觉居中，
     加了 ±1.5 色阶颗粒防色阶。旧图标的 `tools/draw-icon.ps1` 删了。用户觉得自带图标一般般，签名时会换成自己的图，不用再打磨。
  4. 还没编译发布：用户想让下一个助手（Claude Duet）来发，试试能不能接力。改名不动播放代码，不用跑界面测试。

- 1.2（首页）：播放界面没动（只把 `close()` 改成可带完成回调，好让「分享进来」时先关掉正在放的视频再开新的）。
  1. 智能封面：`Core/Thumbnails.swift` 的 `ThumbnailPicker`。取 8 个时间点（时长 8%～72%；短于 20 秒取 15%～85%），
     每帧缩成 64×36 算亮度、对比度、清晰度（相邻像素差）、色彩、黑/白像素占比，黑屏、白屏、淡入淡出、糊的、几乎全黑的不要，
     剩下的打分挑最高。App 里 `ThumbnailLoader`：先显示缓存，没有就先用相册系统小图/第一帧，再后台挑好换上；同时最多挑 2 个；
     缓存文件名由 id+大小+时长算（`ThumbnailKey`，改了算法就把前缀 `v2` 加一）。相册里只在 iCloud 的视频不下载（`isNetworkAccessAllowed=false`）。
  2. 实况/短片过滤：`ShortClipFilter`，默认藏 5 秒以内（用户没给需求说明原文，这是我定的默认），「…」→「实况和短片」可改。
  3. 排序：最新添加/最早添加/名称（`localizedStandardCompare`，第2集在第10集前）/时长/大小/最近播放；同分按添加时间、再按 id，保证稳定。
  4. 长按菜单：多选 / 不再显示 / 详细信息 / 删除。已隐藏的 id 存 UserDefaults（`home.hiddenIDs`），「…」→「已隐藏的视频」恢复。
     删除：文件直接删（先确认）；相册视频交给 `PHAssetChangeRequest.deleteAssets`（系统再确认，进「最近删除」）；同时清进度、隐藏、缩略图缓存。
  5. 添加文件夹：`.fileImporter([.folder])` → 安全书签（`AddedFolders`）；扫描包括子文件夹，id 是 `folder:<UUID>/<相对路径>`，
     进度跟着 id 走。不能加 Nyx 文件夹本身或它里面的文件夹。iCloud 没下载的文件不列（和 Nyx 文件夹一样）。
  6. 分享进来：没做分享扩展（要 App Group、要用户多签一个扩展，太麻烦），用 `CFBundleDocumentTypes`（public.movie，`LSHandlerRank Alternate`）
     让 Nyx 出现在「分享」/「用其他应用打开」里；`onOpenURL` 把文件拷进 Nyx 文件夹（重名加「 2」，同名同大小直接用已有的），然后自动播放。
  7. Core 测试 85 个（Docker `swift:6.1-noble` 本地跑）；界面测试加了 `HomeUITests` 5 个。
  8. 踩的坑：长按菜单里点「多选」后，再点另一张卡片，「已选」变成 0（Debug 记录里明明勾上了第二张）。最后这样修好：
     多选状态从 HomeView 的 `@State` 挪到一个 `SelectionModel`（`@StateObject`）里；从长按菜单进多选时等 0.35 秒菜单收完；
     多选时换一种卡片（`onTapGesture` 勾选、没有长按菜单）。Debug 包在「已选 N 个」的 accessibilityValue 里记下多选过程，
     界面测试失败时会打出来（`start:… tap:… n=…`）。界面测试 `testMultiSelect` 抓到的。
  9. 界面测试第一轮跑超了 45 分钟被取消，第二轮测试程序没起来（云端模拟器的问题），所以工作流改成：每个测试最多 5 分钟、
     边跑边打印、整轮最多 75 分钟、测试程序没起来自动重来一次、可以用 `only` 只跑一部分。
     苹果芯片的 `macos-26` 快一倍，但刚装好后第一次打开首页要等很久（第一个测试 `testHideAndRestore` 两次都等不到视频），而且常排不上队；
     intel 上同一个测试能过。首页找不到视频时测试会把界面结构打进日志（「首页界面结构」）。

- 1.2.1（往回滑更顺，2026-12-12 发布，run 48935432470，编译号 13；界面测试 18/18 run 48933383794）：用户试 1.2 的反馈「已有的都没问题，往回滑比上一版好一些，但还是卡顿」。做了 1.1.2 第 5 条说的第二步。
  1. 卡在哪：AVPlayer 往回的精确 seek 每次都从前一个关键帧重解（实验 85～125 毫秒），每秒最多 8～12 张，1.1.2 只是不再误走关键帧 seek。
  2. 缓存（`ScrubFrameCache` + Core `ScrubFrameIndex` / `ScrubPrefetch`）：每秒视频存 15 张（`spacing` 1/15 秒），长边 720 的 420v 小图
     （640×360 的片子不放大），内存上限 8GB 以上 200MB、3GB 以上 120MB、其余 60MB（`ProcessInfo.physicalMemory`），
     约合当前位置之前 20 多秒（窗口 = 张数上限 × 间隔 × 0.85，最多 30 秒）。超了按离「锚点」（手指 / 播放位置）的距离扔，锚点之后的按两倍距离算、先扔。
     来源两个：播放和拖动时 30Hz 的 CADisplayLink 从 `AVPlayerItemVideoOutput` 取播放器画出来的画面（不多解码）；
     不在播放时（暂停、拖动中、松手后）用 AVAssetReader 在后台解锚点之前的空档，离锚点最近的先解，一段 2～8 秒（按关键帧间隔），
     同一时间只解一段；锚点离开正在解的那段超过 1 秒就取消重来。解完还有空档的地方记下来不再解（片头之前、坏的片段）。
     切到后台、内存警告时清空（内存警告后上限减半，最少 40MB）；画面挂上 `videoComposition`（亮度超过 100% 的增亮）时清空并停用，拿掉后恢复。
     只缓存本机文件（`AVURLAsset` 且 `isFileURL`）。
  3. 显示：`ScrubCore.action(at:seekInFlight:cache:)` 返回 `.seek` 或 `.showCached`。往回拖（比上次跳到的位置 / 开始拖动时的位置早）
     而且手指下 `maxGap`（0.25 秒，低帧率视频 2.5 帧）以内有缓存画面时，不让播放器跳，`ScrubOverlayView` 盖上那张小图；
     已经在显示缓存时往前拖回来也接着用缓存（播放器还停在老地方，从那跳是冷启动）。缓存不用等播放器的跳转完成。
     走出缓存范围就照常让播放器跳，那一跳是冷启动、不记耗时；跳转完成、而且不在显示缓存时拿掉盖层。
     手停 90 毫秒、松手时一定精确跳到手指下（正在显示缓存也跳），跳好后拿掉盖层，换回原画。往前拖不用缓存（快、而且是原画）。
     盖层底色透明（小图还没画出来的那一刻透出播放器画面），拿掉时清掉最后一张（下次不闪旧画面）；视频带方向（`preferredTransform`）时盖层跟着转。
  4. 测试：Core 新增 `FrameCacheTests` 23 个（共 108 个，Docker `swift:6.1-noble`）。界面测试加 `testBackwardSwipeShowsDecodedFrameCache`：
     往前滑 → 等后台解好 ≥150 张 → 往回滑 → 探针 `hits=` 增加；启动参数 `-uiTestingKeepScrubOverlay`（Debug）让松手后盖层留着、
     藏起播放器画面，截图取色和测试视频那一秒的底色比（防黑屏、错位）。探针新加 `cache=张数;hits=换过几次缓存画面;overlay=最后盖上的时间`。
  5. 没做：增亮时也缓存（要用 `AVAssetReaderVideoCompositionOutput` 带上同一个 composition，强度一变就要重解）；双击 -10 秒用缓存。

- 1.3（画中画，2026-12-12 发布，run 48970864489，编译号 15）：用户在「双指缩放 / 倍速选择 / 画中画」里只要画中画（另外两个觉得不实用）。
  1. 做法：`AVPictureInPictureController(playerLayer:)` 挂在播放界面的 `AVPlayerLayer` 上（不换播放器，手势、增亮、往回拖缓存都不动），
     `canStartPictureInPictureAutomaticallyFromInline = true`：播放中回桌面 / 切 App 自动变小窗。`project.yml` 加 `UIBackgroundModes: [audio]`（画中画必须）。
  2. 小窗按钮（控制栏右上，横竖屏按钮左边，`player.pip`；设备不支持就藏起来，不能开时变灰）：点了先开始播放、开小窗，
     小窗起来后收起播放界面回首页（`hideForPictureInPicture`，iPhone 转回首页方向，记下原方向）。收起后播放界面由 `PictureInPictureKeeper.hidden` 留着。
  3. 还原：小窗上点「还原」（`restoreUserInterfaceForPictureInPictureStop`）或在首页再点同一个视频（`PlayerLauncher` → `restoreFromPictureInPicture`）
     都把同一个播放界面弹回来，进度接着走；点别的视频先 `close()` 关掉小窗再开新的。播放界面没收起时（自动小窗），用户直接点开 Nyx（`didBecomeActive`）就关掉小窗。
     小窗上点叉而播放界面收起着：整个 `close()`（存进度）。`close()` 在没被弹出时不调 `dismiss`，直接收尾。
  4. 和原有功能：切后台时恢复屏幕亮度、存进度，小窗在播就不暂停；自动小窗有时比「进后台」通知晚到，所以等 1.2 秒，小窗没起来再暂停（播放中有后台音频，不会被挂起）。
     小窗上点播放 / 暂停：监听 `player.rate` 同步 `wantsToPlay` 和按钮。小窗期间往回拖缓存停用并清空（`ScrubFrameCache.setSuspended`），结束后从当前位置重新补。
     增亮（`videoComposition`）在小窗里照样生效。拔耳机、来电照旧暂停。
  5. 测试：iPhone 模拟器不支持画中画（探针 `pip=unsupported`），新加的 `PipUITests` 两个在 iPhone 上自动跳过；
     在 iPad 模拟器（iPad Pro 11-inch (M5)）上都过了（run 48966140113）：回桌面 4 秒再回来，`pipStarts=1`、一直在播、进度往前走、回来后小窗自动关；
     点小窗按钮 → 播放界面收起 → 首页再点同一个视频 → 弹回、接着播、进度接上。小窗刚起来时模拟器截图会卡 2 分钟报错，测试里那一步不截图。
     探针新加 `pip=unsupported/off/active;pipPossible=0/1;pipStarts=次数`。
     原有的 `testBackwardSwipeShowsDecodedFrameCache` 这天在 1.3 分支和 main 上的 1.2.1 原版（run 48970817968）都是 `hits=3`（1.2.1 发布时是 5），
     缓存画面照样盖上、位置也对，是云端模拟器这次报的手指移动少了，门槛从「多于 3」改成「至少 3」。当时是在 1.3 分支上临时给 `ui-tests.yml` 加了选 iPad 的选项跑的，合并前改回了 main 的版本，免得和首页美化分支（`claude/nyx-home-look`，它也加了 `device` 选项）冲突；那个分支合并后用 `-f inputs[device]=ipad` 就能测画中画。
  6. 没做：锁屏和控制中心里的「正在播放」信息、耳机线控（没接 `MPNowPlayingInfoCenter` / `MPRemoteCommandCenter`）。

- 1.3.1（首页美化，2026-12-12 发布，run 49003913536，编译号 16）：用户说首页「太单调」，只改首页的样子，不加功能（1.2 的智能封面、排序、短片过滤、长按菜单、多选、添加文件夹、分享进来都保留）。
  1. 「夜空」风格：`Theme.swift` 加了 `NightBackground`（深色背景 + 顶部紫蓝渐变 + 右上角暖橙光 + 46 颗固定位置的星星）、`warmGradient`、`hairline` 等颜色。
  2. 标题：用户在 6 种系统自带的文艺字体里选了 B「Bodoni 斜体」（`BodoniSvtyTwoITCTT-BookIta`，46pt，iOS 自带不用打包），标题文字「Nyx」；
     原来标题上方的小月亮 +「NYX」字样按用户说的「原图标删掉」去掉了。多选时标题是「选择视频」（系统粗体 30pt），标题区固定最小高度 56，进出多选不跳。
     6 种字体的预览图由 `tools/font-previews.swift` + `.github/workflows/font-previews.yml`（推到非 main 分支时自动跑，图推到 `screens-fonts` 分支）生成。
  3. 卡片（`VideoCard.swift` 重写）：圆角 14、阴影、底部渐暗、「未看」标签、时长胶囊、圆头进度条、来源/清晰度/大小一行；按下缩小（`PressableCardStyle`）。
  4. 顶部（`HomeView.swift`）：排序胶囊按钮（短名字，完整名字在 accessibilityValue）+「N 个视频」、来源统计一行、圆形「…」菜单；多选时「全选 / 完成」胶囊按钮。
     iPad（regular 宽度）卡片最小宽 230、间距更大。空白页是弯月插画 + 三行说明。
  5. 测试：新加 `HomeLookUITests`（只在有演示视频时拍 7 张首页截图，没有就跳过）；`ui-tests.yml` 加了 `device`（iphone / ipad）和 `demo`（放 8 段风景演示视频，
     `tools/make-demo-videos.swift`）两个选项，`demo` 时截图推到 `screens-iphone` / `screens-ipad` 分支（云端会话下载不了产物，从分支 clone 看图）。
     `-f inputs[device]=ipad` 现在也能测 1.3 的画中画。合并了 main 上的 1.3。
     出版本前：iPhone 全部 21 项（首页截图那项没演示视频时跳过、画中画 2 项在 iPhone 上跳过）run 48996550000 + 重跑超时的 1 项 run 48999721686 都过；
     iPad 上画中画 2 项过（run 48996557689）。那次 iPad 上播放测试的横竖屏几项本来就是按 iPhone 写的（iPad 不强制横竖屏），不算问题。

- 1.4（直接在画面上左右滑更顺，2026-12-22）：用户要「拉动进度条、直接左右滑动都要超丝滑流畅」。分两版：1.4 先做左右滑，整条进度条放到下一版。只改 iOS。
  1. **问题**：关键帧稀疏（10 秒左右一个）的片子，AVPlayer 每换一张画面都要从前一个关键帧解起。1.3.7 只备往回的二十多秒（没压缩，一张 0.45 MB，200 MB 就满），
     往前滑、往回滑得远一点都靠播放器跳；亮度超过 100% 时整个关掉。
  2. **做法**：后台把当前位置前后各 60 秒（左右滑一整屏）的每一帧都解出来，缩到长边 1280、压成 H.264 全关键帧（一张约 53 KB，前后各 60 秒约 150 MB，上限 260 MB；内存小的机器自动降档），
     手指动时只解开手指下那一张换上，播放器不跳；松手再精确跳过去、换回原画。
     - `ScrubFiller`：AVAssetReader 用 `outputSettings: nil` 只读不解，自己用 VideoToolbox 解。能停在任意两张之间，播放器要跳时马上让开（1.3.3 的教训：同一时间最多一段在解）。
     - 节奏（Core `ScrubPrefetch.pace / rest`）：播放器在跳就停；播放中解 4 张歇一会儿，最多用一半时间；暂停时全速；低电量模式、手机很烫时播放中不备。
     - 播放中备得比播得还慢，备它只会抢播放：量 2.5 秒，备出来的不到用掉时间的 1.1 倍就先停（Core `ScrubKeepUp`），只靠播放时顺手抄（和 1.3.7 一样），隔 10、20、40、60 秒再试。
       播放中每半秒重新安排一次；刚播过正在备的这一段时接着解（`slackWhilePlaying`），不从头换一段。
     - 离当前位置最近的先备；手指往哪边走先备哪边；内存满了先扔离得远的。
     - 暂停时一次只开口要 1 秒（`ScrubPrefetch.pieceLength`）：解码自己会走到下一个关键帧，得到的就是整整一段，前后轮着来。
       原来一次要 10 秒，手指停在两个关键帧中间时会跨到第二段，先把后面 20 秒解完才轮到前面的：同机对比（run 51137206649）「跳到新地方、等 5 秒再慢慢往回滑」，
       1.4 换 8～16 张，1.3.7 有 19～27 张。`ScrubFiller` 开始时报告实际从哪解到哪（`began`），手指还在这一截里就不换地方。
       关键帧密的片子、播放中、退路用的系统解码，还是一次要一整段。
     - 亮度超过 100%：存的是原样的画面，解开后用播放器同一张颜色表调亮（`BoostRenderer.brightened`），颜色和播放时一样。
     - 「显示滑动数据」（首页「…」菜单，平时关）：每秒换几张、最长卡多久、松手后多久停好、前后备好几秒、占多少内存、压一张和解一张各要多久。
  3. **用不上的**：iCloud 没下载的、「照片」里编辑过的、只有杜比视界一种画面的（dvh1 / dvhe / dav1，自己解出来偏色）；HDR 片子亮度超过 100% 时（播放器会先换算成普通亮度，小图做不到一模一样）。
  4. **底层试验查出来的坑**（`tools/scrub-lab`，日志里能看到每一轮的数字）：
     - 直接读出来的画面，`PresentationTimeStamp` 是文件内部时间，和播放器差两三帧；要用 `CMSampleBufferGetOutputPresentationTimeStamp`。
     - AVAssetReader 从半路读起时，会悄悄丢掉「不显示、也没人参考」的画面（HEVC 一段少一成多）。正好从关键帧读起就不丢，所以先用 `AVSampleCursor` 找到关键帧。
     - 编码器会攒十几张才交，`MaxFrameDelayCount` 不管用，只有 `VTCompressionSessionCompleteFrames` 才交。凡是「等这一张回来再送下一张」的写法都会互相等死。所以每 8 张收一次，边播边抄的每张都收。
     - 不要在 VideoToolbox 的回调里缩小、压缩，会把解码器堵住；解好的先放着，拿回自己的队列里做。
     - 60 帧的片子隔一张存一张，要按「第几帧」挑，不能先到先得（有 B 帧时解码顺序是跳着的，会忽密忽疏）。
     - 开放式片段（open GOP）：关键帧后面还有几张时间在它前面的，要多解到下一个关键帧之后才停。
     - 片子没写 YUV 矩阵时，播放器按画面大小猜；缩小后会猜成另一种，颜色就偏了，要按原尺寸猜好写死（`PictureLook`）。
     - 像素不是正方形的片子（DVD 转的）亮度超过 100% 时右边空一条黑的，1.4 顺手修了（`BoostRenderer.render`）。
     - `AVAssetTrack.canProvideSampleCursors` 只有电脑系统有，手机上编不过。底层试验跑在 macOS 上发现不了，所以加了「编译检查」。
     - 后台任务的优先级不能放到最低（`.utility`）：播放时处理器忙，最低的一直排不上队，模拟器上 7 秒只备了 5 张。现在抄画面用 `.userInitiated`，备画面播放中 `.default`、暂停时 `.userInitiated`。
     - 手指一按下就先让后台停手（`fingerDown`），等真正开始滑再让就晚了，头一下跳转要排在它手上那几张后面。
     - 一下跳到别处后，马上改备手指旁边的（`ScrubPrefetch.shouldSwitch`），不等原来那一段备完。
     - 调亮的第一张最慢（要现准备显卡程序）。「热身」用的空画面，颜色信息要写得和片子一样，不然准备出来的是另一套程序，白热身。
  5. **顺手修：回首页偶尔停在转之前的方向**。界面测试里，横着看完关掉，方向记录显示系统已经转成竖屏，首页却还按横屏排版（1.3.7 的 run 50890933497 就有过两次，当时以为是模拟器留下的手机方向）。
     原因：`turnToReturnOrientation` 最多等 1 秒；机器很忙、转一次要 1 秒多时，转到一半就 `dismiss`，首页按转之前的大小排版。现在系统已经开始转（`viewWillTransition` 来过）就等它转完再退。
     兜底（系统没转、转了没消息）是半秒看一眼：没开始转看 3 眼，在转看 10 眼。数看了几眼、不数过了几秒：主线程一卡好几秒时，按秒数一醒来就「超时」，其实还没转完。
     云端一台特别慢的机器上，原来「最多 4 秒」的兜底先到、转到一半就退，首页整个横躺在屏幕上（run 51149742828）；`testClosingWaitsForASlowTurn` 用 `-uiTestingSlowTurn` 照着卡 5 秒：
     同机轮流各跑两次（run 51167083574），旧写法两次首页都横着，新写法两次都对。
     同一台慢机器上轮流实测（run 51114541343，转屏四项）：1.3.7 跑 16 次有 10 次首页方向不对，改完跑 10 次还剩 1 次——屏幕转完、播放界面也退了，首页还是没重新排版。
     所以又加了一道：转动收拾完的下一轮再退；首页报告自己是横着排还是竖着排（`HomeLayout.isLandscape`），退出时核对三次，和窗口对不上才让每一层重新铺满、重新量一遍。
     改完同样四项各跑 4 次（run 51132961125）16 次全过；核对那一道一次也没用上（方向记录里没有 `stale`），留着防万一。
     **顺手修：小窗里播着直接点开 Nyx，视频偶尔停住**。iPad 模拟器上碰到过一次（run 51118246642：回来时还在播，小窗关掉就停在 23.95 秒，离片尾还远）。
     Nyx 自己关小窗时，系统会顺手把播放器停下；同机对比（run 51125923166）新旧两版都没再出现，分不清是不是 1.4 才有的。
     现在 Nyx 关小窗时记住「正在播」（`resumesAfterPip`），关掉以后发现停了就接着播；用户按暂停、来电话、拔耳机、已到片尾、又离开了 Nyx，都不接着播。
     测试用 `-uiTestingPauseWhenPipStops` 照着系统的样子停一下。
  6. **模拟器和云端 Mac 没有编码、解码芯片**，压一张要 40～60 毫秒（播放时处理器全占满，能到一秒），真机只要几毫秒。
     `PicturePacker` 一直量着压一张要等多久（Core `ScrubPackingSpeed`）：连着三次算账都超过 20 毫秒，就改存没压缩的小图（和 1.3.7 一样长边 720、每秒 15 张，前后各约 19 秒）。
     一开始只在打开视频时试压几张，够快就再也不量；同机对比（run 51124573958）第二轮正好赶上开头清闲，判成「够快」，后面一直拖着，备好以后滑还不如 1.3.7，所以改成一直量。
     所以界面测试用启动参数分别测两种：`-uiTestingSmallPictures`（很小的压缩画面，强制压缩）、`-uiTestingPlainPictures`（没压缩的）；边播边备那项不带参数，走自动的路。
  7. **测试**：Core 共 147 项。底层试验 15 段短片（另有一段 MPEG-4 云端 Mac 自己也解不了，跳过；B 帧、开放式片段、剪切过、可变帧率、晚开始、竖拍、非方形像素、HEVC、HDR……）逐帧核对：张数、时间、画面、调亮后的颜色都和播放器一样。
     云端模拟器快慢差很多，慢的时候问一次探针要好几秒，边播边测的几项会赶上片子放完（80 秒、90 秒），看着像 App 停住了。
     所以测试视频加长到 170、175 秒（要不到 3 分钟，首页过滤短片那项要用），播放中备到多远、备不过来停过几次改由 App 自己记（探针 `best=`、`gaveUp=`）。
     **和 1.3.7 同机轮流比**（云端模拟器、10 秒一个关键帧的 720p 片子，两轮；数字是滑一下换了几张画面）：
     - 暂停时（run 51148414210）：刚跳到新地方马上慢慢往回 1 / 4 → 34 / 28 张，马上慢慢往前 1 / 4 → 22 / 7 张，等 5 秒再往回 11 / 23 → 31 / 21 张；备好以后往前 23 / 29、往回 33 / 33 张。
     - 边播边滑（run 51148417382）：往回 32～33 → 28～40 张，差不多：模拟器压缩一张要几十毫秒，播放中来不及备，1.4 退回顺手抄的老办法。真机压缩只要几毫秒，这一项要在真机上看。
     - 松手后多久停好（四台机器、210 次，runs 51164813926、51164818550、51173361706、51173371956）：主要看落点离前一个关键帧多远，每远 1 秒多 80 毫秒，所以要按同样远的比。
       1.4 平常用和 1.3.7 分不出高下（快 75 毫秒，95% 的把握在快 168 到慢 33 之间）；前后备满了快 250 毫秒；还在备的时候一样（慢 17，快 95 到慢 150 之间）。超过 1.5 秒的，1.3.7 有 13%，1.4 有 4%。
       一开始直接比平均（474 对 1021 毫秒）看着像 1.4 慢了一倍，其实是两版停的位置不一样。原来那段片子只有 75 秒，测到一半就放完了，后面几次是停着滑的，所以加长到 175 秒重测。
     **最后一轮界面测试**（App 代码 77237e4 起没再动过）：iPhone 左右滑等 6 项 51174328284、播放页其他 12 项 51174339196、首页＋转屏＋封面 51167088736（首页 3 项碰上模拟器卡住，51177018371 重跑两遍全过）；
     iPad 播放 15 项 51174350735（另 3 项只在 iPhone 上测）、小窗和封面 7 项 51174360648（「拖动选帧」碰上模拟器卡住，51188480243 重跑三遍全过）。底层试验 51187718138。
     **模拟器卡住**：长按菜单那几项（`testHideAndRestore`、`testLongPressMenuAndDetails`、`testMultiSelect`）偶尔几分钟不动，接着报 `Timed out while evaluating UI query`、`Failed to terminate dev.local.infuse`。
     和 1.3.7 同机轮流比（runs 51185783981、51187723163），两版都会卡，样子一样：1.3.7 过 21 次、没过 4 次；1.4 过 13 次、没过 3 次。
     卡住时抓到的都是录屏进程 `VTEncoderXPCService` 占 170% 上下（Xcode 15 起界面测试默认从头录到尾，云端 Mac 没有编码芯片），电脑排队的活 340～360。
     1692f09 起不再录屏（`tools/no-screen-recording.py`），并等电脑闲下来再开始测。
     关掉录屏、等电脑闲下来以后，五台机器同时轮流比（runs 51203005831、51203015514、51203024372、51203032974、51203041855）：两版各 90 次，全过，一次没卡（平均 31 和 30 秒一项，录屏时是 68 和 49 秒）。
     所以卡住的是被录屏拖垮的模拟器，不是 Nyx；以前几版记录里 `testLongPressMenuAndDetails` 超时多半也是这个。
     **发布** run 51212196238（编译号 24，提交 9322557），从发布页下载回来核对过：包名 `dev.local.infuse`、版本 1.4、显示名 Nyx、iPhone 和 iPad 通用、iOS 17 起、后台音频、没签名、没混进测试开关、没有网址。
- 1.5（播放时滑动更顺，整条进度条也顺，2026-12-25 开工）：1.4 的反馈见下一条，方案用户看过说「可以，开工吧」。只改 iOS。
  1. **两套画面**，一共最多 260 MB（8GB 以上内存的手机：前后 60 秒 200 MB、整部片子 60 MB；`PicturePacker.Recipe.forThisDevice`）：
     - 当前位置前后各 60 秒，每一帧都有（`ScrubFrameIndex`）：左右滑用；
     - 整部片子疏疏的一套（`ScrubOverview`）：拖进度条用，左右滑滑出备好的范围时也先拿它顶上。先备每个关键帧（单独解，一张几毫秒），再在关键帧之间补密。
       目标是整条进度条 800 张上下（差不多一个点一张）：10 分钟的片子补到每 0.8 秒一张，模拟里 15～30 秒补完（边放边补半分钟到一分钟）；
       两小时的长片只有关键帧就够了（4～7 秒）；半小时以上、关键帧又隔得很远的，只补当前位置前后一截。解一帧要 8 毫秒以上的慢机器不补。
  2. **先备哪里**（`ScrubPlanner.nextErrand`）：手指旁边 5 秒的每一帧 → 前后 60 秒的关键帧 → 前后 60 秒隔 0.33 秒先备一张（B 帧跳过不解，快得多），和整部片子别的关键帧轮着来 → 前后 60 秒的每一帧 → 整部片子的关键帧之间。
     手指滑得比后台备得还快时（每秒 8 秒片子以上），不在后面追，到手指前面赶得上的那个关键帧去等它（`chase`）；眼看就要备到手指下（0.5 秒内）就等它，不让播放器跳（`isComing`）：播放器解的也是这一截，它一跳后台就得让开。
  3. **用多大力气**（`ScrubPlanner.pace`、`ScrubFillRhythm`：解 50 毫秒歇一会儿）：
     - 播放中前后没备够 45 秒：赶（留给播放器它要的 1.6 倍，最多用 85% 的时间）；够了：慢（最多用一半，和 1.4 一样）；
     - 手指在动：接着备，手上只放两张；播放器精确跳、在缓冲：一律停（1.3.3 的教训）；播放器跳关键帧：趁机备整部片子的关键帧；
     - 暂停：全速。省电模式、手机很烫：播放中不备，暂停时慢慢备；
     - 刚跳完、刚开始放的 0.3 秒不赶；**长按 2 倍速时不赶**；**播放掉帧就不赶**：每半秒看一眼系统说的实际每秒放几张（`currentVideoFrameRate`），连着两次不到片子的 85%，接下来 20 秒只慢慢备；
     - 放着放着自己停下来等数据（不是刚跳完、刚开始放）：接下来 20 秒也只慢慢备。片子在网络硬盘上（`volumeIsLocal` 是假）就不备整部片子那套：那要把文件从头读到尾，和播放抢网速；
     - 边播边备要是备得比播得还慢，停下，隔 10 / 20 / 40 / 60 秒再试（`ScrubKeepUp`，1.4 就有）。
  4. **每张压小**：编码器给的码率在全是关键帧时会超出很多，1.5 量着实际大小调（`ScrubPictureDiet`），每张 48 KB 上下，前后各 60 秒约 131 MB。
     1080p 24 / 30 帧的片子前后各 60 秒都放得下；60 帧的放不下，自动缩到放得下为止（`reachCap`）。
  5. 手指停在备好的画面上，等 0.25 秒播放器才精确跳过去（原来 0.09 秒，滑滑停停时会和换图抢解码器）。
  6. 「显示滑动数据」：最长那次卡后面写着「没备好」还是「换得慢」；加了「整部片子 N 张，隔 X 秒」「播放每秒 N 张，片子 M 张」。
     **1.4 的「最长卡」数大了**：手指走到屏幕上那一张就停住时，已经跟上了，1.4 却一直数到播放器跳完，凭空多一百多毫秒。1.5 改对了，两版的「最长卡」不能直接比。
  7. 代码搬了家：规则全在 Core（`ScrubPlanner`），存画面和安排在 `ScrubShelf`（不碰界面，底层试验直接用），`ScrubFrameCache` 只剩和系统、界面打交道的事。
     `tools/scrub-sim` 用的也是 Core 里真正的规则，里面的 `Driver` 照着 `ScrubDriver` 写，改一边要改另一边。
- 1.4 装上以后的真机反馈（2026-12-25），下一版要改的：用户说「体感来看播放时要比暂停时略卡一些。而且波动比较大，两者都有这种现象，基本流畅偶有卡顿」，发来 iPhone 18 Pro Max 上「显示滑动数据」的两张截图：

  | | 每秒换 | 最长卡 | 松手后停好 | 备好前 / 后 | 占 | 压一张 | 解一张 |
  |---|---|---|---|---|---|---|---|
  | 暂停 | 83 张 | 185 毫秒 | 68 毫秒 | 53 / 51 秒 | 259 MB | 1.0 毫秒 | 3.2 毫秒 |
  | 播放 | 73 张 | 179 毫秒 | 100 毫秒 | 13 / 11 秒 | 259 MB | 1.5 毫秒 | 3.3 毫秒 |

  **不是硬件带不动**：30 帧的片子每张有 33 毫秒，压和解加起来不到 5 毫秒，播放时也没慢多少。卡的是**滑出了备好的范围**，那里要播放器现跳一次，正好 0.1～0.2 秒。
  为什么会滑出去（`tools/scrub-sim/run.sh`，用 Core 里真正的规则、按上面的快慢在电脑上照跑，约半分钟）：
  1. 播放时备得太慢：`ScrubPrefetch.rest` 最多只用一半时间，`GentleRhythm.batch` 一批只有 4 张、每批都要等编码器全交出来。到新地方以后，前后各备好 30 秒要 15～30 秒（60 帧的片子一分半），暂停时只要 2～5 秒。
     所以播放时滑到新地方、放 10 秒再滑，七到九成会卡一下（超过 0.1 秒），暂停时不会。
  2. 手指动的时候后台基本停工（`pace` 里 `fingerMoving`），连着快滑几下就跑到边上了。暂停时偶尔卡一下主要是这个。
  3. 每张比原定的大：259 MB 的上限只够前后 52 秒，倒推每张 80 KB 上下（原定 48 KB），真机的编码芯片全是关键帧时超出 `AverageBitRate` 很多。整屏划一下是 60 秒，会差一截。
  另外「占 259 MB、却只备好前 13 后 11 秒」不是毛病：滑走以后原来那一段先留着，超过上限才扔。
  **改法**（模拟里比过，效果是最后一列；还没动 App，等用户说开工）：

  | 1080p、30 帧，到新地方放 10 秒再滑，卡过 0.1 秒的 | 解一张原片 1 毫秒 | 2.5 毫秒（往慢里估） |
  |---|---|---|
  | 1.4 | 71% | 93% |
  | 每张压到 48 KB，手指动时也接着备 | 46% | 93% |
  | 再加：播放时到新地方先像暂停时那样全力备，前后各够 45 秒再放慢 | 0 | 0 |

  - 全力备那几秒会不会影响播放，只能先在底层试验里量、再到真机看；解得慢的片子（4K 60 帧，解一张占播放器的两成）要少排几张，别让播放器等。省电模式、手机烫的时候照旧不备。
  - 播放器中途那次精确跳（手指停 90 毫秒，`ScrubCore.settleDelay`）会和解开画面抢解码器。模拟里如果每张因此多等 80 毫秒以上，滑滑停停有一半会卡；备好的画面够清楚，可以改成停 250 毫秒左右再跳。
  - 整部片子的粗画面（每个关键帧一张，做整条进度条要用的那套）也能在没备好的地方先顶上：连着快滑、60 帧的片子靠它从 11～12% 降到 0。
  - 「显示滑动数据」要加上最长那次卡在哪（没备好、还是换图慢）和开始滑时前后备好了多少；现在的「备好前 / 后」是滑完以后的，看不出原因。
- 点一下屏幕出现控制栏时画面不再变暗（2026-12-25，跟着下一版发）：1.4 的反馈，用户要「亮度不变」。原因是 `PlayerControlsView` 底下垫了一整屏 30% 的黑色（`scrim`），去掉了。
  去掉后白按钮、白字在很亮的画面上看不清（阴影不够），所以按钮、片名、时间各垫一小块 45% 的黑（`addBackdrop`，和右上角原来的小胶囊一样），进度条轨道加一圈深色的边。
  测试 `testControlsDoNotDimPortraitPicture`、`testControlsDoNotDimLandscapePicture`：停在同一帧，控制栏出现前后截图里六个点的颜色要一样。横屏时截图是竖着存的，取点前先摆正（`AppDriver.colors`）。
- 1.3.7（修回首页时横竖屏来回跳，2026-12-21）：用户说从播放页返回首页时，横屏和竖屏快速变化几次。只改 iOS。
  原因（模拟器上逐帧记录复现）：`close()` 把方向设成「打开前首页的方向」`homeOrientation`、`requestGeometryUpdate`，**同时**马上 `dismiss`。转动和退出动画叠在一起，
  手机一直竖着拿时也是 竖→横→竖 3 次（P→R→P）；手机横着拿时目标方向和手机不一致：首页（iPhone 支持竖和横、跟着手机转）出来后又被手机方向拉回去（R→P→R），或者干脆停在竖屏。
  修法：`turnToReturnOrientation`——目标是手机现在的方向（`UIDevice.current.orientation`，横的两种算横屏；平放、读不出来时才用 `homeOrientation`），和现在一样就直接退；
  不一样就先转，`viewWillTransition` 的转场结束后才 `dismiss`（最多等 1 秒兜底）。收成小窗回首页（`hideForPictureInPicture`）同样处理；转动没完就点「还原」则不退了、转回原方向；转动中点关闭会取消那次收起。iPad 不变（不强制方向）。
  测量工具（Debug）：`App/Support/OrientationLog.swift` 用 `CADisplayLink` 逐帧看 `interfaceOrientation`，变化和 `close` / `pipHide` / `dismissed` 事件记成一串（`P@秒 R@秒 close@秒 …`），首页探针 `home.orientLog` 给测试读。
  新测试 `ReturnHomeOrientationUITests`（数点关闭后方向变了几次，≤1，且首页停在手机的方向）：转横手机后关、手机竖着关、手机横着开竖视频后关。
  旧代码 run 50886325838 三项都失败（3 次 / 3 次 / 停错方向），新代码 run 50886550279 三项都过（0 / 1 / 1 次）。
  坑：模拟器上跑全量时，前面测试留下的模拟「手机方向」会让这几项停错方向（真手机的方向来自重力感应，不受影响），所以这些测试点关闭前用 `XCUIDevice` 再摆一次手机方向；方向记录里的 `d1`/`d3` 是系统报的手机方向。iPad 上跳过。
  界面测试：全量 iPhone run 50890933497（除上面的坑外全过）、重跑回首页 3 项 run 50899519599 和播放页全部 run 50899523709 都过；iPad 全量 run 50890937285（横竖屏几项本来按 iPhone 写），iPad 小窗重跑 run 50903935429 过。发布 run 50908161526（编译号 22）。
- 1.3.6（修重选缩略图点错位，2026-12-17）：用户装了 1.3.5 说少数视频在「重选缩略图」点「拖动选帧」实际点中了推荐右上角那张，点推荐画面也错位，大多数视频没事。
  原因：候选格子是 16:9，图片 `.scaledToFill()` 放在 `.overlay` 里，竖拍视频铺满时上下各超出一大截；`clipShape` 只裁画面不裁点按范围，超出的部分盖住了上面的分段按钮和上一排（后画的在上面）。1.3.2 起就有，1.3.5 上面加了分段按钮才容易碰到。首页卡片早有 `.contentShape(Rectangle())`，没事。
  修法：图片 `.allowsHitTesting(false)`，卡片 `.contentShape(圆角框)`；「现在的封面」小图也不接点按。
  测试 `testPortraitVideoTapsHitTheRightPlace`（竖拍视频：点「拖动选帧」应该切过去、不选中候选；切回推荐点第 3 张记住的就是第 3 张）：旧代码上 run 50133191386 重现（「拖动选帧」被盖住点不到），新代码 iPhone run 50133236837（封面四项全过）、iPad run 50133242626 过。发布 run 50138253937（编译号 21）。
- 1.3.5（选封面三种办法，2026-12-17）：用户说「重选缩略图」有时推荐的几张都不满意，换来换去也没有称心的；又担心自己拖着选会选到糊的。用户确认做三种办法，都和 1.3.2 自己选的存法一样（`ThumbnailChoices.choose`）。
  1. **推荐候选挑清楚的**：`ThumbnailChoiceSession.suggestion(near:)` 在每个时间点前后 `ThumbnailPicker.choiceRadius`（最多 0.5 秒、不超过候选间隔的 1/4）均匀截 5 帧（零容差、`AVAssetImageGenerator.images(for:)` 一次按顺序截），
     `ThumbnailLoader.quality` 缩成 240×135 算清晰度（Core `ThumbnailPicker.sharpness`：灰度拉普拉斯方差）和能不能用（`isUsable`＝打分的一票否决），`sharpestIndex` 挑最清楚的，差不多（3% 内）取离时间点近的。时间点、「换一批」规则没变。
  2. **拖动选帧**：「重选缩略图」上面加分段「推荐 / 拖动选帧」（默认推荐）。`FramePicker`：拖动中预览用容差 2 秒的截图器、同时只截一张、总截最新位置；松手（或 ±1/±5 秒按钮、非手指调节停 0.35 秒）后 `pick(near:)` 在前后 0.5 秒截 9 帧挑最清楚的，显示大图和时间，点「用这张当封面」才存。
     一开始停在自己选过的那秒，没选过在 30%。三种截图器（推荐 / 松手 / 预览）各自一个，互不排队。
  3. **播放页「设为封面」**：控制栏右上角（小窗按钮左边）胶囊按钮，只在视频准备好且暂停时显示。按下用零容差截 `playerItem.currentTime()` 那一帧（屏幕上那帧），「照片」里编辑过的视频带上它自己的 `videoComposition`（增亮不算），存好提示「已设为封面（时间）」。
     只在暂停时截一帧，不碰 `ScrubDriver`、后台解码（1.3.3 的「最多一个后台解码」没动）。
  4. 测试：Core 加 `SharpestNearbyTests`（5 项，共 118 项）。界面测试 `ThumbnailChoiceUITests` 加 `testDragTimelinePicksNearbyFrameAndSavesIt`（切到拖动选帧 → 拖到 70% → 挑出的帧离时间轴不超过 0.55 秒 → +1秒 → 用这张 → 卡片颜色对）
     和 `testSetCoverFromPausedPlayer`（暂停有按钮；前进 20 秒设为封面 → 卡片记住的秒数和暂停位置差 ≤0.1、颜色对；再打开点播放 → 按钮藏起来）。
     视频在播时模拟器上的点按要好几秒才落下，控制栏早自己淡出了，所以测试里不在播放中去点暂停（一开始这么写，iPhone、iPad 都点不中）。大图的 `accessibilityValue` 是「挑出的秒数@时间轴秒数」，推荐页有 `thumbPick.probe`（Debug：附近找帧的次数:平均毫秒:最长:平均帧数）。
     老测试因为候选截得慢了，改成一次读出现有的几张再比。
  5. 实测（Intel 模拟器）：推荐候选附近找帧平均 0.8–1.5 秒一张（5 帧），真机硬件解码应快得多；拖动选帧挑出的帧离时间轴 0.1–0.4 秒。
     界面测试 runs：iPhone 50068155869、50070876438，iPad 50056872595、50070881240，全量 iPhone 50056948953。发布 run 50076142176（编译号 20）。
- 1.3.4（画面上左右滑：往前滑过已缓存的地方直接用缓存，2026-12-13）：用户装了 1.3.3 说进度条和原来一样顺了，但不用进度条直接左右滑还略卡、往回更卡。这轮先实测再动手。
  1. 实测工具（分支 `claude/nyx-1.3.4-swipe-measure` 起、合进本版）：`ScrubDriver.stats`（`ScrubStats`）在探针里给 `sw=t<滑动毫秒> c<换画面次数>/<其中用缓存> g<最长不换画面毫秒> f<往前精确跳 次:均:最长> b<往后精确跳> k<关键帧跳> j<滑动中同时最多几个后台解码> m<开始时缓存张数>`，
     `behind=` 当前位置前 15 秒缓存了几张。`tools/make-test-videos.swift sparse` 生成 1280×720、75 秒（1.4 起 175 秒）、10 秒一个关键帧、3 Mbps 的 `sparse.mp4`；`ui-tests.yml` 加 `sparse` 选项只放进 Documents。
     新测试 `SwipeMeasureUITests`（小视频 / 稀疏视频 × 暂停 / 播放中），只打印「实测探针」行、断言很松；没有稀疏视频时那两项跳过。
  2. 实测（Intel 模拟器，稀疏视频，暂停；runs 49127297911、49130228961、49132955378 基线）：
     - 滑动时同时在跑的后台解码始终 1 个（j1），1.3.3 的毛病左右滑没有。
     - 慢往前（没缓存）：每次精确跳 140–190 毫秒（最长 270–455），一次滑动换 4–5 次画面。解码本身的成本，压不了。
     - 往前滑后马上往回：只缓存了往前时显示过的 4–6 张，往回要精确跳一次 755–839 毫秒（从前一个关键帧解过来），最长 0.3–0.8 秒不动。**这是关键帧稀疏的上限。**
     - 暂停 5 秒后再往回：全用缓存（c25–29），最长间隔 80–147 毫秒，是顺的。
     - **能修的一处**：往前滑过刚缓存好的地方，旧 `ScrubCore` 只有往回才看缓存，往前仍一下下精确跳（f5:256–262 毫秒，c5，最长 565–576 毫秒不动）。
  3. 改法：`ScrubCore.usesCache(for:)` 往前也用缓存，但只在往前精确跳慢（`policy.forwardCost > slowForwardCost = 0.05` 秒）时，快的片子照旧直接跳（画面更准）。
     改后同场景 c29/27、最长 288 毫秒（run 49132957642）。松手 / 停下仍精确跳到那一帧。Core 测试 `testForwardDragUsesCacheWhenForwardSeeksAreSlow`，共 113 项过。
  4. 试过没留下的：
     - 播放中也在后台提前解前面的画面（`schedulePrefetch` 去掉 `!isPlaying`、限速 90/180 张每秒）：模拟器上前 15 秒的缓存张数和只靠播放时顺手存差不多（run 49138894629、49144858288），看不出帮助，撤回。
       顺带发现：在播放中滑动叫停的那个后台解码，稀疏视频上 8 秒后还没退出（`copyNextSampleBuffer` 先要默默解到起点，期间看不到取消标记），这期间开不了新的。
     - 从主线程 `cancelReading()` 让它立刻停：模拟器上四个测试都闪退（和 1.3.3 记的一样），撤回。**别再试这条路。**
  5. 全量界面测试 run 49147996999（sparse=true）：27 项里 22 过、3 跳过；`testBackwardSwipeShowsDecodedFrameCache`（1.3.3 时新旧都过不了）和 `testSwipeWhilePlayingAfterControlsAutoHide`（滑动手势没被认出来，`pan none`）失败，PlayerUITests 在本分支和 main 上各重跑一次对照（见 HANDOFF）。
- 1.3.3（修拖进度条很卡，2026-12-13）：用户装了 1.3.2 说其他都没问题，但进度条「基本拖不动，滑动停下来后画面还要一会才能跳到正确的画面」。1.3.2 那次的原因是看代码推断的，没打中要害。
  1. 真正的原因在 1.2.1 的往回拖缓存（`ScrubFrameCache.schedulePrefetch`）：拖动中每次手指移动都会 `anchorMoved`，正在解的那段离手指超过 1 秒就 `cancel()` 再开一个新的 `DecodeJob`。
     进度条一整条 = 整部片子，手指每动一下都超过 1 秒，于是每个触摸事件都开一个新的 `AVAssetReader`（每个都起一个解码会话）；而 `cancel()` 只是设个标志，要等当前 `copyNextSampleBuffer` 解完才退出。
     结果一秒能叠出几十个读文件 + 解码的任务，和 AVPlayer 的跳转抢硬件解码器：拖动中跳转排不上、松手那次精确跳转也要等它们退完。左右滑一屏才 60 秒，叠得少，所以用户只觉得进度条卡。
  2. 改法：`stopJob()` 叫停的那个记在 `stoppingJob`，它真正退出前不开新的（同一时间最多一个解码；没有从主线程直接 `cancelReading()`，那样试过两次 App 在模拟器上闪退，改回在解码线程里每张检查一次停不停）；
     拖动中手指在动不开新的（`anchorMoved` 停 0.25 秒后才算手停）；`ScrubDriver.send` 时 `playerSeekStarted(exact:)`，精确跳转先停掉后台解码，跳完 `playerSeekEnded()` 再接着补。
  3. 探针加 `jobs=开过几次后台解码/同时最多几个在跑`、`land=上次松手后多少毫秒画面停到手指下`。新测试 `testSeekBarDragsDoNotPileUpBackgroundDecoding`：来回拖 4 次进度条，同时在跑的解码 ≤ 1、每次松手后 1.5 秒内停好。
     实测（模拟器，80 秒小视频）：1.3.2 原版同时最多 7 个解码，往前精确跳转一次从 30 毫秒涨到 222 毫秒，松手后停好 285/202/97/29 毫秒（run 49094375448）；
     改后最多 1 个，往前跳一次 69 毫秒，停好 142/99/53/33 毫秒（run 49097341641）。真机上视频更长、手指的触摸事件更多，旧版叠得只会更多。
- 1.3.2（自己选缩略图 + 修拖进度条偶尔没反应，2026-12-12）：
  1. 用户装了 1.3.1 说有些自动挑的缩略图不好，要在长按菜单「删除」旁边加「重选缩略图」，从几张里自己选，选定后记住不变，没选的照旧。
     长按菜单最后一组是「重选缩略图」「删除」。页面 `Home/ThumbnailChoiceView.swift`：截 12 张候选（`ThumbnailPicker.choiceTimes`：整段 3%～95% 分 12 格，
     第 0 批取每格正中，「换一批」依次取格子的 1/4、3/4、最前，4 批循环），截好一张显示一张；容差 ≤1 秒且 ≤ 间隔的 1/4，截到同一帧（差 <0.04 秒）的只留一张。
     点一张就存、关页面；选过的显示「你选的（时间）」、那张标「现在用的」、有「恢复自动挑选」。只在 iCloud 上的相册视频截不了，页面上说明。
     存法：图在 Application Support/ChosenThumbnails/`ThumbnailKey.choiceFileName`（不带算法版本号，改自动挑选算法不会丢用户选的），
     第几秒在 UserDefaults `home.chosenThumbnails`（`ThumbnailChoices`）。编号 = 视频编号 + 大小 + 时长，重启、重新扫描都不变；删视频一起删。
     `ThumbnailLoader.cached` 先看自己选的。卡片的 `accessibilityValue` 是「自选封面 秒数」（测试用）。测试开关 `-uiTestingResetThumbnails`。
     新界面测试 `ThumbnailChoiceUITests`：选第 3 张 → 卡片颜色对 → 关掉重开还在 → 恢复自动挑选。
  2. 用户反馈「随便打开一个视频拖进度条偶尔没反应、卡顿，感觉是进度条在卡，可能是视频多了」。没真机，按代码查到的主线程负担修：
     - 播放中每 5 秒存一次进度，`PlaybackStore` 一改就通知首页，盖在播放界面下面看不见的首页也要把全部视频重新排序、重算统计（视频越多越久），
       还在主线程把全部观看记录编码写盘。现在播放界面开着时（`viewDidAppear` 到 `viewWillDisappear`）存进度不通知首页，关掉 / 收成小窗时补一次；写盘挪到后台串行队列。
     - 手指正在拖（进度条或左右滑）时不存进度。
     - 播放界面开着时回到前台（比如下拉控制中心）不再立刻刷新清单，等播放界面关掉再刷（`PlayerScreen.isShowing` / `didHide`）。
     - 进度条能按到的范围上面多 14pt、下面多 8pt（以前按得偏上一点完全没反应）。
     播放、拖动的手感代码（`ScrubDriver`、`ScrubCore`、缓存）没动。

- 安卓版 1.3.6（2026-12-20，分支 `claude/nyx-android`）：照 iOS 1.3.6 的功能用 Kotlin + Compose + Media3 重写，见 `android/README.md`。
  `android/core` 从 `Core/` 照搬（排序、短片过滤、封面打分、拖动规则、亮度曲线），26 项测试。没搬：往回拖的已解码画面缓存（用 Media3 的 scrubbing mode 代替）。
  模拟器冒烟测试 `tools/android-smoke.sh`（API 34，run 50592827025）：27 项过 26 项（双击那项是测试计时误差，截图里「10 秒 »」对），首页、自动播放、横竖屏、左右滑前后、长按 2 倍速、亮度到 200%（画面增亮）、暂停设为封面、进度条和精调、小窗（按钮、接着播、首页点回全屏）、重选缩略图、竖拍、正式包（R8 压缩后）都过。
  踩的坑：小窗按钮后再 `startActivity(首页)` 会把首页塞进小窗（已去掉）；暂停回调里弹控制栏要排除拖动；模拟器精确跳转很慢（10 秒关键帧要 1 秒多），等画面超过 0.5 秒也记进耗时，快速拖动才会改用关键帧。
  交付：编译号 11（提交 e5a4a29），签名后在项目文件夹 `nyx-android/1.3.6/Nyx-1.3.6.apk`（sha256 81ef08fa…）。真机没试过。

### 接下来

- 等用户试 1.2.1 往回滑的手感（特别是滑的时候画面会糊一点、手机竖拍的视频方向对不对），以及 1.2 首页（封面、分享进来、添加文件夹）。
- 以后可以做：音轨和字幕选择、章节刻度、双指缩放、倍速选择、iPad 多列（1.3 只做了画中画，用户说双指缩放和倍速不太实用）。

## 注意事项 / 踩过的坑

- 2026-12-10：苹果芯片（arm64）的云端 Mac 容量紧张，任务排队 15 分钟后报 "The job was not acquired by Runner of type hosted even after multiple attempts"（排队不扣额度）。
  改用 `-f runner=macos-26-intel` 立刻拿到机器，0.1 版整次编译约 2.5 分钟。
- 2026-12-11：Intel 云端 Mac 的镜像从 20260824 换成 20261208（Xcode 26.6、iOS 26.5 模拟器都没变）后，
  `simctl privacy grant photos` 不报错，但 App 显示「没有相册权限」，界面测试 12 个全卡在「首页没有测试视频」（run 48743357386）。
  现在测试视频同时放进相册和 App 的 Documents（Infuse 文件夹），测试点第一张卡片；流程里会打出 TCC 里的相册权限记录。
  下一轮 TCC 里是 `kTCCServicePhotos|dev.local.infuse|2|4`（允许），第一次打开 App 却照样弹了相册权限框，测试点了「Allow Full Access」。
  推测上一轮是弹框出现在测试 8 秒的等待之后，被 XCUITest 自带的弹框处理点成了「不允许」。放一份到 Infuse 文件夹后就不怕了。
- 2026-12-11 仓库已改成公开（用户自己在网页上改的，云端会话改不了仓库设置，代理会拒绝）。公开仓库的 GitHub Actions 不限时、免费，
  下面两条额度记录只对私有仓库有用。
- 云端 Mac 额度：2026-12-11 做完 1.1.2 后，本月大约用了 198 分钟（编译 2 + 发布 3 + 界面测试 33），**本月基本用完**，
  1 月 1 日重置之前不要再跑 Mac 任务（逻辑测试在 Linux 上，不受影响）。
- 云端 Mac 额度（更早的记录）：2026-12-11 按每个 Mac 任务的时长（分钟向上取整）加起来是 156 分钟，加上拖动实验约 160 分钟（免费约 200 分钟/月，
  每月 1 日重置）。界面测试一轮 25～35 分钟，是大头：每个版本尽量只跑一轮；只改测试流程、不动 App 代码时不重编安装包。
  本月剩下约 40 分钟：够编几次安装包（每次 2～3 分钟），最多再跑一轮界面测试。
- 工程文件由 XcodeGen 生成，`*.xcodeproj` 和 `App/Info.plist` 都在 `.gitignore` 里；改 Info.plist 请改 `project.yml`。
- Swift 用 5 语言模式 + `SWIFT_STRICT_CONCURRENCY: minimal`：在 Windows/Linux 上没法编 iOS 代码，每次编译错误都要花 Mac 额度，先求稳。
- `Core/` 里的文件同时属于 App 模块和 `InfuseCore` 包：不要 `import UIKit/AVFoundation`，类型保持 internal 即可（测试用 `@testable import`）。
- 「文件」App 里的 Infuse 文件夹只有在里面有文件时才显示，所以第一次打开时会放一个「把视频放到这里.txt」（只放一次）。
- 相册视频的文件大小用的是 `PHAssetResource` 的 `fileSize`（没写进公开文档，读之前先用 `responds(to:)` 确认存在，避免崩溃）。
- 只存在 iCloud 上的相册视频：播放时 `isNetworkAccessAllowed = true`，由系统照片服务下载（用户选的方案 A）；缩略图不联网。
- 文件视频的编号（观看进度用它当钥匙）是「相对 Infuse 文件夹的路径」，不能用完整路径：App 每次更新后容器路径会变。
- 在 Windows 上没法编 iOS 代码，并发相关的写法统一成不会报错的几种：
  KVO 用 Combine（`publisher(for:)` + `receive(on: .main)` + `sink`）；`addPeriodicTimeObserver` 的回调里用 `MainActor.assumeIsolated`；
  可能在后台线程发来的通知（音频路由/打断、播放结束）用 `@objc nonisolated` + `Task { @MainActor in }`；延时用 `Task.sleep`。
- 播放器状态不是 `.readyToPlay` 之前不要 seek（会抛异常）。续播位置在 ready 之后才跳；ready 之前也不要存进度（会把进度存成 0）。
- 画面增亮只在亮度超过 100% 时才挂 `videoComposition`，回到 100% 以内松手就拿掉（省电，也不影响 HDR 视频的原始效果）。
  视频自带 `videoComposition`（「照片」里编辑过）时不叠加，亮度上限 100%。暂停时改强度要原地精确 seek 一下画面才会重画。
- 屏幕亮度只在用户调过之后才改，离开播放界面 / 进后台时恢复原值，回到前台再设回去。
- 快进策略（1.1.1，1.1.2 改过，见版本记录）：手指「每秒拖过多少秒视频」决定用精确帧还是关键帧。左右滑（全宽 60 秒）的常见速度是每秒 10～40 秒视频，
  比拖进度条（整条 = 整部片子）慢得多；用关键帧时只有越过新的关键帧画面才会变，这个速度下每秒只换几张，看起来「帧率很低」。
  iOS 的 AVPlayer 精确 seek 每次都从前一个关键帧解码，往前往后一样费力（不像 ExoPlayer 往前省力），所以
  门槛 = 关键帧间隔（按 2 秒估）÷ 实测精确 seek 耗时（`ScrubDriver` 每次精确跳转完成时测，交给 `ScrubCore.recordExactSeek`）。
  界面测试的探针里有 `seeks=精确/关键帧次数` 和 `cost=精确跳转毫秒`（1.1.2 起是 `cost=往前/往后` 和 `gop=关键帧间隔`）。
  （1.1.2 的实验推翻了「往前往后一样费力」和「用高倍速播放代替跳转」两个想法，见版本记录里的 1.1.2。）
- 系统边缘手势：`preferredScreenEdgesDeferringSystemGestures = .all`，同时上下边缘（安全区，至少 20pt）开始的滑动不当成播放手势，
  这样边缘第一次滑只出小横条、第二次才触发系统，调亮度不会误退出。
- 1.1 起，播放界面的手势识别器全部挂在根视图上（1.0 挂在一层透明的兄弟视图上）。控制栏是不接收空白处触摸的透明层
  （`PassthroughView`），淡出后整个 `isHidden`。为了拖进度条、点按钮时不同时触发滑动 / 单击手势，
  `gestureRecognizer(_:shouldReceive:)` 里凡是落在 `UIControl` 上的触摸一律不收（界面测试 `testSeekBarDragDoesNotAlsoSwipe` 盯着）。
- 判断左右滑还是上下滑：用「手指按下的位置（在 shouldReceive 里记下）→ 开始滑动那一刻的位置」，不要用 `.began` 时的
  `translation`；都拿不到时用速度（`Core/Gestures.swift`）。1.0 用的是 `.began` 时的 translation，用户在真机上
  「不点出控制栏，左右滑没反应」。
- 横竖屏：iOS 16 以后系统不会因为弹出的播放界面只支持横屏就自动转过去，要在 viewWillAppear / viewDidAppear 里
  `setNeedsUpdateOfSupportedInterfaceOrientations()` + `requestGeometryUpdate`；关掉前转回打开前首页的方向。
  注意：模拟器（iOS 26.5）上 1.0 的写法其实能自动转，用户的 iPhone（iOS 27.2）上不转，所以两种都要做。
- 界面测试在模拟器里跑，读 Debug 编译里的探针（`player.probe`：位置、是否在播、横竖屏、控制栏、亮度、
  开始滑动那一刻的位移和速度）。控制栏播放中 4 秒自动隐藏，而云端模拟器读一次界面要好几秒，播放中的测试根本来不及点按钮
  （第二轮 12 个测试挂了 9 个都是这个原因）。所以测试默认带启动参数 `-uiTestingStartPaused`（只在 Debug 编译生效）：
  打开视频后先不播，暂停时控制栏一直显示。只有「边播边滑」那个测试真的播放。
- 探针里的整数（亮度）不能用 `String(format: "%.0f", 整数)`，读出来永远是 0，要用 `"\(整数)"`。
- 云端 Intel Mac 的模拟器第一次启动要 6~7 分钟，模拟器 Debug 编译约 7 分钟；工作流里两件事同时做。
  这台电脑下载 GitHub 产物很慢（约 40KB/s），测试截图压缩包十几 MB 要几分钟。
