# 托盘图标绘制：整块设备色圆角方块 + 中间百分比数字（16px 基准原生绘制，可等比放大）
# 数字 < 20% 自动改用红色底；设备休眠/未连接用深灰底 + 问号；充电时右下角加一个小闪电。

$script:iconCache = @{}
$script:iconRed   = [System.Drawing.Color]::FromArgb(236, 64, 64)
$script:iconGrey  = [System.Drawing.Color]::FromArgb(74, 78, 86)

function Get-ReadableTextColor {
    param($Color)
    $y = 0.299 * $Color.R + 0.587 * $Color.G + 0.114 * $Color.B
    if ($y -gt 160) { return [System.Drawing.Color]::FromArgb(24, 27, 32) }
    return [System.Drawing.Color]::FromArgb(252, 253, 255)
}

# 在给定字号下实测数字“墨迹”像素宽高（用于把数字撑到最大且不裁切）
function Measure-InkPx {
    param([string]$txt, [single]$em)
    $bw = [int][math]::Ceiling($em * 2.4) + 6
    $bh = [int][math]::Ceiling($em * 1.8) + 6
    $b = New-Object System.Drawing.Bitmap($bw, $bh, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $g = [System.Drawing.Graphics]::FromImage($b)
    $g.Clear([System.Drawing.Color]::FromArgb(0, 0, 0, 0))
    $g.TextRenderingHint = [System.Drawing.Text.TextRenderingHint]::SingleBitPerPixelGridFit
    $f = New-Object System.Drawing.Font('Bahnschrift', $em, [System.Drawing.FontStyle]::Bold, [System.Drawing.GraphicsUnit]::Pixel)
    $sf = New-Object System.Drawing.StringFormat
    $sf.Alignment = [System.Drawing.StringAlignment]::Center
    $sf.LineAlignment = [System.Drawing.StringAlignment]::Center
    $sf.FormatFlags = [System.Drawing.StringFormatFlags]::NoClip -bor [System.Drawing.StringFormatFlags]::NoWrap
    $g.DrawString($txt, $f, [System.Drawing.Brushes]::White, (New-Object System.Drawing.RectangleF(0, 0, $bw, $bh)), $sf)
    $g.Dispose(); $f.Dispose(); $sf.Dispose()

    $rect = New-Object System.Drawing.Rectangle(0, 0, $bw, $bh)
    $data = $b.LockBits($rect, [System.Drawing.Imaging.ImageLockMode]::ReadOnly, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $raw = New-Object byte[] ($data.Stride * $bh)
    [System.Runtime.InteropServices.Marshal]::Copy($data.Scan0, $raw, 0, $raw.Length)
    $b.UnlockBits($data); $b.Dispose()

    $minX = $bw; $maxX = -1; $minY = $bh; $maxY = -1
    for ($y = 0; $y -lt $bh; $y++) {
        $row = $y * $data.Stride
        for ($x = 0; $x -lt $bw; $x++) {
            if ($raw[$row + $x * 4 + 3] -gt 40) {
                if ($x -lt $minX) { $minX = $x }
                if ($x -gt $maxX) { $maxX = $x }
                if ($y -lt $minY) { $minY = $y }
                if ($y -gt $maxY) { $maxY = $y }
            }
        }
    }
    return @{ W = ($maxX - $minX + 1); H = ($maxY - $minY + 1); CX = (($minX + $maxX) / 2.0); CY = (($minY + $maxY) / 2.0); BW = $bw; BH = $bh }
}

function New-DeviceIconBmp {
    param([string]$Kind = 'none', [int]$Pct = -1, [bool]$Charging = $false, $Color, [int]$Size = 16)

    $bmp = New-Object System.Drawing.Bitmap($Size, $Size, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.SmoothingMode   = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $g.PixelOffsetMode = [System.Drawing.Drawing2D.PixelOffsetMode]::HighQuality
    $g.Clear([System.Drawing.Color]::Transparent)

    $s = $Size / 16.0

    # 底色：未知（-1）深灰；低于 20% 红色；其余设备色
    $fill = $Color
    if ($Pct -lt 0) { $fill = $script:iconGrey }
    elseif ($Pct -lt 20) { $fill = $script:iconRed }

    # 圆角方块（铺满画布，视觉上尽量大）
    $r = [single](3.8 * $s)
    $rect = New-Object System.Drawing.RectangleF((0.2 * $s), (0.2 * $s), (15.6 * $s), (15.6 * $s))
    $path = New-Object System.Drawing.Drawing2D.GraphicsPath
    $path.AddArc([single]$rect.X, [single]$rect.Y, [single]($r * 2), [single]($r * 2), 180, 90)
    $path.AddArc([single]($rect.Right - $r * 2), [single]$rect.Y, [single]($r * 2), [single]($r * 2), 270, 90)
    $path.AddArc([single]($rect.Right - $r * 2), [single]($rect.Bottom - $r * 2), [single]($r * 2), [single]($r * 2), 0, 90)
    $path.AddArc([single]$rect.X, [single]($rect.Bottom - $r * 2), [single]($r * 2), [single]($r * 2), 90, 90)
    $path.CloseFigure()
    $fillBrush = New-Object System.Drawing.SolidBrush($fill)
    $g.FillPath($fillBrush, $path)
    $fillBrush.Dispose()

    # 数字
    if ($Pct -lt 0) { $txt = '?' }
    elseif ($Pct -ge 100) { $txt = '100' }
    else { $txt = [string][math]::Max(0, $Pct) }

    # 按实测墨迹迭代逼近：宽最多 15.0px、高最多 15.0px（充电时 13.4px 给横杠让位）
    $boxW = 13.2 * $s
    $boxH = if ($Charging) { 11.8 * $s } else { 13.2 * $s }
    $em = [single]($boxH * 1.35)
    $m = $null
    for ($k = 0; $k -lt 5; $k++) {
        $m = Measure-InkPx $txt $em
        if ($m.W -le 0 -or $m.H -le 0) { break }
        $sc = [math]::Min($boxW / $m.W, $boxH / $m.H)
        if ($sc -ge 0.99) { break }
        $em = [single]($em * $sc)
    }

    $g.TextRenderingHint = [System.Drawing.Text.TextRenderingHint]::SingleBitPerPixelGridFit
    $font = New-Object System.Drawing.Font('Bahnschrift', $em, [System.Drawing.FontStyle]::Bold, [System.Drawing.GraphicsUnit]::Pixel)
    $sf = New-Object System.Drawing.StringFormat
    $sf.Alignment = [System.Drawing.StringAlignment]::Center
    $sf.LineAlignment = [System.Drawing.StringAlignment]::Center
    $sf.FormatFlags = [System.Drawing.StringFormatFlags]::NoClip -bor [System.Drawing.StringFormatFlags]::NoWrap

    # 数字深色；未连接（深灰底）时仍用白色，保证问号可见
    $tc = if ($Pct -lt 0) { [System.Drawing.Color]::FromArgb(255, 255, 255) } else { [System.Drawing.Color]::FromArgb(24, 27, 32) }
    $brush = New-Object System.Drawing.SolidBrush($tc)
    # 以墨迹包围盒中心对准图标中心（充电时整体略上移，给底部横杠留位）
    $tx = $Size / 2.0
    $ty = if ($Charging) { $Size * 0.44 } else { $Size / 2.0 }
    $dx = $tx - $m.CX
    $dy = $ty - $m.CY
    $drawRect = New-Object System.Drawing.RectangleF([single]$dx, [single]$dy, [single]$m.BW, [single]$m.BH)
    $g.DrawString($txt, $font, $brush, $drawRect, $sf)

    $font.Dispose(); $brush.Dispose(); $sf.Dispose(); $path.Dispose()

    if ($Charging) {
        # 充电状态：底部一条白色小横杠（不压数字）
        $bar = New-Object System.Drawing.RectangleF((5.9 * $s), (13.3 * $s), (4.2 * $s), (1.1 * $s))
        $barBrush = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(255, 250, 252, 255))
        $g.FillRectangle($barBrush, $bar)
        $barBrush.Dispose()
    }

    $g.Dispose()
    return $bmp
}

function Get-DeviceIcon {
    param([string]$Kind = 'none', [int]$Pct = -1, [bool]$Charging = $false, $Color, [int]$Size = 16)
    $key = "$Kind|$Pct|$Charging|$($Color.ToArgb())|$Size"
    if ($script:iconCache.ContainsKey($key)) { return $script:iconCache[$key] }
    $bmp  = New-DeviceIconBmp -Kind $Kind -Pct $Pct -Charging $Charging -Color $Color -Size $Size
    $icon = [System.Drawing.Icon]::FromHandle($bmp.GetHicon())
    $bmp.Dispose()
    $script:iconCache[$key] = $icon
    return $icon
}
