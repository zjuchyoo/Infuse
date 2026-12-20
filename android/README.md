# Nyx 安卓版

照 iOS 版 1.3.6 的功能做的安卓版（Kotlin + Jetpack Compose + Media3 ExoPlayer），个人自用、侧载安装。

- 包名 `dev.local.nyx`（以后不能改，改了覆盖安装会丢观看进度）；最低安卓 8.0（API 26），目标 API 35。
- `core/`：纯逻辑（排序、短片过滤、封面打分、拖动快进规则、亮度曲线……），从 iOS 的 `Core/` 照搬，`./gradlew :core:test` 在电脑上就能测。
- `app/`：界面和播放器。首页 `ui/home/`，播放页 `player/`，数据 `data/`。

## 编译

云端会话的机器下不了安卓开发包（dl.google.com 被拦），所以在 GitHub Actions 上编：`.github/workflows/android.yml`。
推送 `android/` 的改动（main 以外的分支）自动跑：逻辑测试 → 正式包（没签名）+ 调试包 → 模拟器冒烟测试。

- 编好的包推到 `android-build` 分支（`app-release-unsigned.apk`、`app-debug.apk`、`build.log`、`build-info.txt`）。
- 模拟器测试的截图和结果推到 `screens-android` 分支（`steps.txt` 是每一项过没过，`probe-log.txt` 是调试包每秒打的状态）。
- 手动触发：`gh api -X POST repos/zjuchyoo/Infuse/actions/workflows/android.yml/dispatches -f ref=<分支> -f 'inputs[version]=1.3.6'`（工作流文件要先在 main 上）。

## 签名

签名文件**不在仓库里**（仓库是公开的）。它存在用户 Claude Duet「nyx」频道的项目文件夹 `nyx-android/signing/` 里
（`nyx-release.p12` + `password.txt`）。以后每个版本都要用**同一个**签名文件签，不然覆盖安装会失败。

签名用 `tools/sign-apk.sh`（用 Maven Central 上的 apksig 库，不需要安卓开发包）：

```
tools/sign-apk.sh app-release-unsigned.apk Nyx-<版本>.apk <签名文件.p12> <密码文件>
```

## 和 iOS 版不一样的地方

- 视频来源：系统媒体库里的全部视频（相当于 iOS 的「相册」）+ 添加的文件夹；分享进来的视频存到 `Movies/Nyx`。
- 删除媒体库的视频：安卓 11 起移到系统回收站（系统会再确认一次）。
- 往回拖的「已解码画面缓存」（iOS 1.2.1～1.3.4）没有搬：安卓用 Media3 的拖动模式（scrubbing mode）+ 同样的精确帧 / 关键帧规则。
- 画面增亮（亮度超过 100%）用 Media3 的颜色查找表，曲线和 iOS 一样；手机不支持时亮度最高 100%。
