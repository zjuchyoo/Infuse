#!/usr/bin/env python3
"""生成「底层试验」用的小片子（结构像从外面下载的各种视频），需要 ffmpeg（带 libx264、libx265）和 numpy。

    python3 tools/scrub-lab/make-films.py tools/scrub-lab/films

片子已经放在 tools/scrub-lab/films 里，平时不用重新生成；要加新的结构时改这里再跑一次。
每一帧的画面：
- 最上面一排 12 个黑白方块是帧号（二进制，左边是最高位），试验时靠它核对「画面对不对得上时间」；
- 底色每秒换一种（和 tools/make-test-videos.swift 同一组颜色）；
- 一块花纹一直在移动：参考画面用错了会花，能查出来。
"""
import pathlib
import subprocess
import sys

import numpy as np

COLORS = [(217, 77, 26), (26, 115, 217), (51, 166, 77), (166, 51, 166), (217, 191, 26), (77, 77, 89)]
BITS = 12
W, H = 320, 180


def frame(n: int, second: int, w: int = W, h: int = H) -> np.ndarray:
    picture = np.empty((h, w, 3), np.uint8)
    picture[:] = COLORS[second % len(COLORS)]
    size = 48
    x = (n * 3) % (w - size)
    y = h - size - 8 - (n % 40)
    picture[y : y + size, x : x + size] = TEXTURE
    block = w // 16
    for bit in range(BITS):
        on = (n >> (BITS - 1 - bit)) & 1
        left = block * 2 + bit * block
        picture[block : block * 2, left : left + block] = 255 if on else 0
    return picture


rng = np.random.default_rng(7)
TEXTURE = np.kron(rng.integers(30, 225, (12, 12, 3), dtype=np.uint8), np.ones((4, 4, 1), np.uint8))


def make(path: pathlib.Path, fps: str, seconds: float, codec: list[str], w=W, h=H, extra_input=(), after=None):
    rate = eval(fps)  # 只会是脚本里写死的 "24000/1001" 这种
    count = int(seconds * rate)
    command = [
        "ffmpeg", "-hide_banner", "-loglevel", "error", "-y",
        "-f", "rawvideo", "-pix_fmt", "rgb24", "-s", f"{w}x{h}", "-r", fps, "-i", "-",
        *extra_input, *codec, str(path),
    ]
    process = subprocess.Popen(command, stdin=subprocess.PIPE)
    for n in range(count):
        process.stdin.write(frame(n, int(n / rate), w, h).tobytes())
    process.stdin.close()
    if process.wait() != 0:
        raise SystemExit(f"生成 {path.name} 失败")


BT709 = ["-vf", "scale=out_color_matrix=bt709:out_range=tv,format=yuv420p",
         "-color_primaries", "bt709", "-color_trc", "bt709", "-colorspace", "bt709"]
FAST = ["-movflags", "+faststart"]


def x264(params: str, more=()):
    return [*BT709, "-c:v", "libx264", "-preset", "medium", "-crf", "24", "-x264-params", params, *more]


def main():
    out = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else "films")
    out.mkdir(parents=True, exist_ok=True)
    film = "bframes=3:b-pyramid=normal:ref=4"

    # 1. 最常见的下载电影：23.976 帧、10 秒一个关键帧、有 B 帧、MP4 自带编辑列表
    make(out / "h264-film.mp4", "24000/1001", 40, x264(f"keyint=250:scenecut=0:{film}", FAST))
    # 2. 关键帧跟着换场走（间隔忽长忽短）
    make(out / "h264-scenes.mp4", "25", 40, x264(f"keyint=250:min-keyint=20:scenecut=60:{film}", FAST))
    # 3. 开放式片段：关键帧后面的几张要靠上一段才能解
    make(out / "h264-opengop.mp4", "24", 40, x264(f"keyint=48:scenecut=0:open-gop=1:{film}", FAST))
    # 4. 整部只有开头一个关键帧
    make(out / "h264-one-key.mp4", "30", 40, x264(f"keyint=infinite:scenecut=0:{film}", FAST))
    # 5. 60 帧
    make(out / "h264-60fps.mp4", "60", 25, x264(f"keyint=300:scenecut=0:{film}", FAST))
    # 6. 没有编辑列表
    make(out / "h264-no-edit.mp4", "24", 30,
         x264(f"keyint=240:scenecut=0:{film}", ["-use_editlist", "0", "-movflags", "+faststart"]))
    # 7. 分段式 MP4（网页下载工具常见）
    make(out / "h264-fragmented.mp4", "24", 30,
         x264(f"keyint=96:scenecut=0:{film}", ["-movflags", "frag_keyframe+empty_moov+default_base_moof"]))
    # 8. 没写颜色信息
    make(out / "h264-untagged.mp4", "24", 20,
         ["-vf", "scale=out_color_matrix=bt709:out_range=tv,format=yuv420p", "-c:v", "libx264", "-crf", "20",
          "-x264-params", f"keyint=120:scenecut=0:{film}", *FAST], w=1280, h=720)
    # 9. 像素不是正方形（DVD 那种）
    make(out / "h264-anamorphic.mp4", "25", 20,
         ["-vf", "scale=out_color_matrix=bt601:out_range=tv,setsar=64/45,format=yuv420p",
          "-color_primaries", "bt470bg", "-color_trc", "bt709", "-colorspace", "bt470bg",
          "-c:v", "libx264", "-crf", "22", "-x264-params", f"keyint=100:scenecut=0:{film}", *FAST], w=352, h=288)
    # 10. HEVC（默认就是开放式片段）
    make(out / "hevc-film.mp4", "24000/1001", 40,
         [*BT709, "-c:v", "libx265", "-tag:v", "hvc1", "-crf", "26",
          "-x265-params", "log-level=error:keyint=250:scenecut=0:bframes=4:b-pyramid=1:ref=4", *FAST])
    # 11. HEVC 10 位 HDR
    make(out / "hevc-hdr.mp4", "24", 30,
         ["-vf", "scale=out_color_matrix=bt2020:out_range=tv,format=yuv420p10le",
          "-color_primaries", "bt2020", "-color_trc", "smpte2084", "-colorspace", "bt2020nc",
          "-c:v", "libx265", "-tag:v", "hvc1", "-crf", "24",
          "-x265-params",
          "log-level=error:keyint=120:scenecut=0:bframes=4:colorprim=bt2020:transfer=smpte2084:colormatrix=bt2020nc",
          *FAST])
    # 12. 老格式 MPEG-4
    make(out / "mpeg4.mp4", "25", 20, [*BT709, "-c:v", "mpeg4", "-q:v", "4", "-g", "125", "-bf", "2", *FAST])
    # 13. 每帧间隔不一样（录屏、直播回放）
    make(out / "h264-vfr.mp4", "24", 30,
         ["-vf", "scale=out_color_matrix=bt709:out_range=tv,format=yuv420p,settb=1/90000,setpts='(N+0.35*sin(N*1.7))/24/TB'",
          "-color_primaries", "bt709", "-color_trc", "bt709", "-colorspace", "bt709",
          "-fps_mode", "passthrough", "-video_track_timescale", "90000", "-enc_time_base", "1/90000",
          "-c:v", "libx264", "-crf", "24", "-x264-params", f"keyint=200:scenecut=0:{film}", *FAST])
    # 14. 画面比声音晚开始 0.6 秒（时间线开头是空的）
    film1 = out / "h264-film.mp4"
    run("-f", "lavfi", "-t", "41", "-i", "anullsrc=r=44100:cl=mono", "-itsoffset", "0.6", "-i", str(film1),
        "-map", "0:a", "-map", "1:v", "-c:v", "copy", "-c:a", "aac", "-b:a", "24k", *FAST, str(out / "h264-late-start.mp4"))
    # 15. 无损剪切过（从片段中间剪开，开头几秒靠编辑列表藏起来）
    run("-ss", "13.3", "-i", str(film1), "-c", "copy", *FAST, str(out / "h264-trimmed.mp4"))
    # 16. 手机竖着拍的（文件里写着要转 90 度）
    run("-display_rotation", "90", "-i", str(out / "h264-60fps.mp4"), "-c", "copy", *FAST, str(out / "h264-rotated.mp4"))


def run(*arguments):
    subprocess.run(["ffmpeg", "-hide_banner", "-loglevel", "error", "-y", *arguments], check=True)


main()
