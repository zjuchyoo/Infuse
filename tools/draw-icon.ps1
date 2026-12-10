# 画 Infuse 图标：橙色「折带」播放三角，上下完全对称、尖角在正中线上。
# 先按 2 倍大小画，再高质量缩到 1024，边缘更顺滑。输出不带透明通道的 PNG（白底）。
param([string]$OutPath, [string]$PreviewPath, [string]$OldIconPath)
Add-Type -AssemblyName System.Drawing
$S = 2.0
function P([double]$x, [double]$y) { [System.Drawing.PointF]::new([single]($x * $S), [single]($y * $S)) }
function C([int]$r, [int]$g, [int]$b) { [System.Drawing.Color]::FromArgb(255, $r, $g, $b) }

$W = 146.0; $R = $W / 2          # 笔画粗细（和原图差不多）
$h = 281.0; $d = 416.0           # 三角形中心线：半高、宽（外轮廓和原图一样大）
$xL = 512 - 0.45 * $d            # 视觉居中：播放三角略往右放
$A = @($xL, (512 - $h)); $B = @($xL, (512 + $h)); $T = @(($xL + $d), 512.0)

$size = [int](1024 * $S)
$big = [System.Drawing.Bitmap]::new($size, $size, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
$g = [System.Drawing.Graphics]::FromImage($big)
$g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
$g.PixelOffsetMode = [System.Drawing.Drawing2D.PixelOffsetMode]::HighQuality
$g.CompositingQuality = [System.Drawing.Drawing2D.CompositingQuality]::HighQuality
$g.Clear([System.Drawing.Color]::White)

# 一笔：从 from 到 to，圆头；stops 是「沿笔画的距离（从 from 算起，可为负）→ 颜色」
function Stroke($from, $to, $stops) {
    $dx = $to[0] - $from[0]; $dy = $to[1] - $from[1]
    $len = [Math]::Sqrt($dx * $dx + $dy * $dy)
    $ux = $dx / $len; $uy = $dy / $len
    $total = $len + 2 * $R
    $g1 = P ($from[0] - $ux * $R) ($from[1] - $uy * $R)
    $g2 = P ($to[0] + $ux * $R) ($to[1] + $uy * $R)
    $colors = @(); $positions = @()
    foreach ($stop in $stops) {
        $positions += [single](($stop[0] + $R) / $total)
        $colors += $stop[1]
    }
    $brush = [System.Drawing.Drawing2D.LinearGradientBrush]::new($g1, $g2, $colors[0], $colors[-1])
    $blend = [System.Drawing.Drawing2D.ColorBlend]::new($colors.Count)
    $blend.Colors = [System.Drawing.Color[]]$colors
    $blend.Positions = [single[]]$positions
    $brush.InterpolationColors = $blend
    $pen = [System.Drawing.Pen]::new($brush, [single]($W * $S))
    $pen.StartCap = [System.Drawing.Drawing2D.LineCap]::Round
    $pen.EndCap = [System.Drawing.Drawing2D.LineCap]::Round
    $g.DrawLine($pen, (P $from[0] $from[1]), (P $to[0] $to[1]))
    $pen.Dispose(); $brush.Dispose()
}

$dark = C 226 28 0       # 折痕处的深红
$orange = C 255 106 0    # 主橙色
$back = C 255 98 0       # 竖笔（最底层）略深
$light = C 255 164 20    # 下笔末端的亮橙
$top = C 255 116 16

$lenSide = 2 * $h
$lenDiag = [Math]::Sqrt($d * $d + $h * $h)
# 1. 竖笔（最底层）：上下两端被压住的地方是深红
Stroke $A $B @(@((-$R), $dark), @(70, $dark), @(230, $back), @(($lenSide - 230), $back), @(($lenSide - 70), $dark), @(($lenSide + $R), $dark))
# 2. 上斜笔：压住竖笔顶端，往尖角处变深（被下斜笔压住）
Stroke $A $T @(@((-$R), $top), @(250, $orange), @(($lenDiag - 75), $dark), @(($lenDiag + $R), $dark))
# 3. 下斜笔（最上层）：从尖角的橙色渐变到左下角的亮橙
Stroke $T $B @(@((-$R), (C 255 100 0)), @(70, $orange), @($lenDiag, $light), @(($lenDiag + $R), $light))

$out = [System.Drawing.Bitmap]::new(1024, 1024, [System.Drawing.Imaging.PixelFormat]::Format24bppRgb)
$g2 = [System.Drawing.Graphics]::FromImage($out)
$g2.Clear([System.Drawing.Color]::White)
$g2.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
$g2.PixelOffsetMode = [System.Drawing.Drawing2D.PixelOffsetMode]::HighQuality
$g2.CompositingQuality = [System.Drawing.Drawing2D.CompositingQuality]::HighQuality
$attr = [System.Drawing.Imaging.ImageAttributes]::new()
$attr.SetWrapMode([System.Drawing.Drawing2D.WrapMode]::TileFlipXY)
$g2.DrawImage($big, [System.Drawing.Rectangle]::new(0, 0, 1024, 1024), 0, 0, $size, $size, [System.Drawing.GraphicsUnit]::Pixel, $attr)
$out.Save($OutPath, [System.Drawing.Imaging.ImageFormat]::Png)

# 对比图：左旧右新，按 iPhone 图标的圆角裁剪，深色背景，中间画一条辅助中线
if ($PreviewPath) {
    $old = [System.Drawing.Bitmap]::FromFile($OldIconPath)
    $pw = 1200; $ph = 640; $tile = 440; $gap = 120
    $pv = [System.Drawing.Bitmap]::new($pw, $ph, [System.Drawing.Imaging.PixelFormat]::Format24bppRgb)
    $gp = [System.Drawing.Graphics]::FromImage($pv)
    $gp.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $gp.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
    $gp.Clear((C 28 28 40))
    $x0 = ($pw - 2 * $tile - $gap) / 2; $y0 = 70
    $font = [System.Drawing.Font]::new("Microsoft YaHei", 30, [System.Drawing.FontStyle]::Bold, [System.Drawing.GraphicsUnit]::Pixel)
    $white = [System.Drawing.SolidBrush]::new([System.Drawing.Color]::White)
    $fmt = [System.Drawing.StringFormat]::new(); $fmt.Alignment = [System.Drawing.StringAlignment]::Center
    $i = 0
    foreach ($img in @($old, $out)) {
        $x = $x0 + $i * ($tile + $gap)
        $r = 0.225 * $tile
        $path = [System.Drawing.Drawing2D.GraphicsPath]::new()
        $path.AddArc([single]$x, [single]$y0, [single](2 * $r), [single](2 * $r), 180, 90)
        $path.AddArc([single]($x + $tile - 2 * $r), [single]$y0, [single](2 * $r), [single](2 * $r), 270, 90)
        $path.AddArc([single]($x + $tile - 2 * $r), [single]($y0 + $tile - 2 * $r), [single](2 * $r), [single](2 * $r), 0, 90)
        $path.AddArc([single]$x, [single]($y0 + $tile - 2 * $r), [single](2 * $r), [single](2 * $r), 90, 90)
        $path.CloseFigure()
        $gp.SetClip($path)
        $gp.DrawImage($img, [System.Drawing.Rectangle]::new([int]$x, [int]$y0, $tile, $tile))
        $gp.ResetClip()
        $guide = [System.Drawing.Pen]::new([System.Drawing.Color]::FromArgb(150, 0, 170, 255), 2)
        $guide.DashStyle = [System.Drawing.Drawing2D.DashStyle]::Dash
        $gp.DrawLine($guide, [single]($x - 20), [single]($y0 + $tile / 2), [single]($x + $tile + 20), [single]($y0 + $tile / 2))
        $label = if ($i -eq 0) { "原来" } else { "新的" }
        $gp.DrawString($label, $font, $white, [System.Drawing.RectangleF]::new([single]$x, [single]($y0 + $tile + 40), [single]$tile, 60), $fmt)
        $i++
    }
    $pv.Save($PreviewPath, [System.Drawing.Imaging.ImageFormat]::Png)
    $old.Dispose()
}
Write-Output "ok"
