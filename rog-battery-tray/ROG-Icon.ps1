# 托盘图标绘制：数字电量 + 充电闪电，颜色随设备/低电告警
# 按 16px 原生绘制（96 DPI 托盘），再按 Size 同比放大，避免缩放把数字糊掉。
$script:iconCache = @{}

function New-DeviceIconBmp {
    param([int]$Pct, [bool]$Charging, $Color, [int]$Size = 16)

    $bmp = New-Object System.Drawing.Bitmap($Size, $Size, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $g   = [System.Drawing.Graphics]::FromImage($bmp)
    $g.SmoothingMode     = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $g.TextRenderingHint = [System.Drawing.Text.TextRenderingHint]::AntiAlias
    $g.Clear([System.Drawing.Color]::Transparent)

    $s = $Size / 16.0
    $text = if ($Pct -lt 0) { '--' } else { [string]$Pct }
    if ($text.Length -ge 3) { $basePx = if ($Charging) { 5.5 } else { 6.5 } }
    else                    { $basePx = if ($Charging) { 7.5 } else { 9.0 } }

    $font  = New-Object System.Drawing.Font('Segoe UI', [single]($basePx * $s), [System.Drawing.FontStyle]::Bold, [System.Drawing.GraphicsUnit]::Pixel)
    $brush = New-Object System.Drawing.SolidBrush($Color)
    $tight = [System.Drawing.StringFormat]::GenericTypographic

    $boxW = if ($Charging) { 10.5 * $s } else { [single]$Size }
    $sz = $g.MeasureString($text, $font, 1000, $tight)
    $x = [single][math]::Max(0, (($boxW - $sz.Width) / 2))
    $y = [single][math]::Max(0, ((($Size - $sz.Height) / 2)))
    $g.DrawString($text, $font, $brush, $x, $y, $tight)

    if ($Charging) {
        # 右上角闪电（16px 基准坐标）
        $pts = @(
            (New-Object System.Drawing.PointF((15.5 * $s), (1.0 * $s))),
            (New-Object System.Drawing.PointF((10.8 * $s), (7.0 * $s))),
            (New-Object System.Drawing.PointF((13.2 * $s), (7.0 * $s))),
            (New-Object System.Drawing.PointF((11.7 * $s), (12.0 * $s))),
            (New-Object System.Drawing.PointF((16.0 * $s), (5.5 * $s))),
            (New-Object System.Drawing.PointF((13.5 * $s), (5.5 * $s)))
        )
        $g.FillPolygon($brush, $pts)
    }

    $font.Dispose(); $brush.Dispose(); $g.Dispose()
    return $bmp
}

function Get-DeviceIcon {
    param([int]$Pct, [bool]$Charging, $Color, [int]$Size = 16)
    $key = "$Pct|$Charging|$($Color.ToArgb())|$Size"
    if ($script:iconCache.ContainsKey($key)) { return $script:iconCache[$key] }
    $bmp  = New-DeviceIconBmp -Pct $Pct -Charging $Charging -Color $Color -Size $Size
    $icon = [System.Drawing.Icon]::FromHandle($bmp.GetHicon())
    $bmp.Dispose()
    $script:iconCache[$key] = $icon
    return $icon
}
