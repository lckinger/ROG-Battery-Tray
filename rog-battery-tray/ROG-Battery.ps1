# ROG 外设电量 —— 只读读取键盘 / 鼠标 / 耳机电量
# 基于 MyFinder Device Battery 的 ROG 协议实现（asus_omni / asus_azoth / asus_headset）

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()

# 隐藏随脚本启动的控制台窗口（保留图形界面）
try {
    Add-Type -Namespace Win -Name ConsoleUtil -MemberDefinition @'
[DllImport("kernel32.dll")] public static extern IntPtr GetConsoleWindow();
[DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);
'@
    $hConsole = [Win.ConsoleUtil]::GetConsoleWindow()
    if ($hConsole -ne [IntPtr]::Zero) { [void][Win.ConsoleUtil]::ShowWindow($hConsole, 0) }
}
catch { }

$script:root    = $PSScriptRoot
$script:py      = Join-Path $script:root 'runtime\python.exe'
$script:backend = Join-Path $script:root 'battery_backend.py'

# ---------- 配色 ----------
$script:bg         = [System.Drawing.Color]::FromArgb(11, 15, 20)
$script:cardBg     = [System.Drawing.Color]::FromArgb(19, 26, 35)
$script:cardBorder = [System.Drawing.Color]::FromArgb(36, 50, 66)
$script:textMain   = [System.Drawing.Color]::FromArgb(232, 238, 245)
$script:textMuted  = [System.Drawing.Color]::FromArgb(138, 155, 174)
$script:accent     = [System.Drawing.Color]::FromArgb(56, 225, 255)
$script:green      = [System.Drawing.Color]::FromArgb(71, 224, 138)
$script:amber      = [System.Drawing.Color]::FromArgb(255, 194, 77)
$script:red        = [System.Drawing.Color]::FromArgb(255, 107, 107)
$script:trackBg    = [System.Drawing.Color]::FromArgb(30, 42, 56)

function Get-LevelColor {
    param([int]$Percent)
    if ($Percent -ge 60) { return $script:green }
    if ($Percent -ge 30) { return $script:amber }
    return $script:red
}

# ---------- 读取后端 ----------
function Invoke-BatteryData {
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName               = $script:py
    $psi.Arguments              = '"' + $script:backend + '"'
    $psi.WorkingDirectory       = $script:root
    $psi.UseShellExecute        = $false
    $psi.CreateNoWindow         = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError  = $true
    $psi.StandardOutputEncoding = [System.Text.Encoding]::UTF8
    $psi.EnvironmentVariables['PYTHONIOENCODING'] = 'utf-8'

    $proc = [System.Diagnostics.Process]::Start($psi)
    $out = $proc.StandardOutput.ReadToEnd()
    $err = $proc.StandardError.ReadToEnd()
    if (-not $proc.WaitForExit(10000)) { try { $proc.Kill() } catch {}; throw '读取超时' }
    if ($proc.ExitCode -ne 0) { throw (($err -split "`n")[0]) }
    $json = $out.Trim()
    if (-not $json) { throw '后端没有输出' }
    return $json | ConvertFrom-Json
}

# ---------- 窗口 ----------
$form = New-Object System.Windows.Forms.Form
$form.Text            = 'ROG 外设电量'
$form.ClientSize      = New-Object System.Drawing.Size(1000, 462)
$form.BackColor       = $script:bg
$form.ForeColor       = $script:textMain
$form.StartPosition   = 'CenterScreen'
$form.FormBorderStyle = 'FixedSingle'
$form.MaximizeBox     = $false
$form.Font            = New-Object System.Drawing.Font('Microsoft YaHei UI', 9)
$form.KeyPreview      = $true

$title = New-Object System.Windows.Forms.Label
$title.Text      = 'ROG 外设电量'
$title.Font      = New-Object System.Drawing.Font('Microsoft YaHei UI', 20, [System.Drawing.FontStyle]::Bold)
$title.ForeColor = $script:textMain
$title.AutoSize  = $false
$title.Location  = New-Object System.Drawing.Point(34, 24)
$title.Size      = New-Object System.Drawing.Size(420, 40)
$form.Controls.Add($title)

$subtitle = New-Object System.Windows.Forms.Label
$subtitle.Text      = '键盘 · 鼠标 · 耳机　|　只读查询，不改设备设置'
$subtitle.ForeColor = $script:textMuted
$subtitle.AutoSize  = $false
$subtitle.Location  = New-Object System.Drawing.Point(37, 66)
$subtitle.Size      = New-Object System.Drawing.Size(460, 22)
$form.Controls.Add($subtitle)

$btnRefresh = New-Object System.Windows.Forms.Button
$btnRefresh.Text      = '刷 新 (F5)'
$btnRefresh.Size      = New-Object System.Drawing.Size(120, 34)
$btnRefresh.Location  = New-Object System.Drawing.Point(842, 30)
$btnRefresh.FlatStyle = 'Flat'
$btnRefresh.FlatAppearance.BorderColor = $script:cardBorder
$btnRefresh.FlatAppearance.BorderSize  = 1
$btnRefresh.BackColor = [System.Drawing.Color]::FromArgb(24, 33, 44)
$btnRefresh.ForeColor = $script:accent
$btnRefresh.Font      = New-Object System.Drawing.Font('Microsoft YaHei UI', 9.5)
$btnRefresh.Cursor    = [System.Windows.Forms.Cursors]::Hand
$form.Controls.Add($btnRefresh)

$chkAuto = New-Object System.Windows.Forms.CheckBox
$chkAuto.Text      = '每 30 秒自动刷新'
$chkAuto.ForeColor = $script:textMuted
$chkAuto.AutoSize  = $true
$chkAuto.Checked   = $true
$chkAuto.Location  = New-Object System.Drawing.Point(700, 38)
$form.Controls.Add($chkAuto)

$script:refs = @{}

function New-Card {
    param($Kind, $X, $Glyph, $Title)

    $card = New-Object System.Windows.Forms.Panel
    $card.Location  = New-Object System.Drawing.Point($X, 108)
    $card.Size      = New-Object System.Drawing.Size(296, 262)
    $card.BackColor = $script:cardBg
    $card.add_Paint({
        param($s, $e)
        $g = $e.Graphics
        $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
        $w = $s.Width - 1; $h = $s.Height - 1; $d = 16
        $p = New-Object System.Drawing.Drawing2D.GraphicsPath
        $p.AddArc(0, 0, $d, $d, 180, 90)
        $p.AddArc(($w - $d), 0, $d, $d, 270, 90)
        $p.AddArc(($w - $d), ($h - $d), $d, $d, 0, 90)
        $p.AddArc(0, ($h - $d), $d, $d, 90, 90)
        $p.CloseFigure()
        $b = New-Object System.Drawing.SolidBrush($script:cardBg)
        $g.FillPath($b, $p)
        $pen = New-Object System.Drawing.Pen($script:cardBorder, 1)
        $g.DrawPath($pen, $p)
        $b.Dispose(); $pen.Dispose(); $p.Dispose()
    })

    $ico = New-Object System.Windows.Forms.Label
    $ico.Text      = $Glyph
    $ico.Font      = New-Object System.Drawing.Font('Segoe UI Emoji', 15)
    $ico.ForeColor = $script:accent
    $ico.AutoSize  = $false
    $ico.Location  = New-Object System.Drawing.Point(18, 14)
    $ico.Size      = New-Object System.Drawing.Size(34, 34)
    $card.Controls.Add($ico)

    $lblKind = New-Object System.Windows.Forms.Label
    $lblKind.Text      = $Title
    $lblKind.Font      = New-Object System.Drawing.Font('Microsoft YaHei UI', 11.5, [System.Drawing.FontStyle]::Bold)
    $lblKind.ForeColor = $script:textMain
    $lblKind.AutoSize  = $false
    $lblKind.Location  = New-Object System.Drawing.Point(56, 18)
    $lblKind.Size      = New-Object System.Drawing.Size(210, 28)
    $card.Controls.Add($lblKind)

    $lblModel = New-Object System.Windows.Forms.Label
    $lblModel.Text      = '正在读取…'
    $lblModel.Font      = New-Object System.Drawing.Font('Microsoft YaHei UI', 8.5)
    $lblModel.ForeColor = $script:textMuted
    $lblModel.AutoSize  = $false
    $lblModel.Location  = New-Object System.Drawing.Point(18, 52)
    $lblModel.Size      = New-Object System.Drawing.Size(262, 20)
    $card.Controls.Add($lblModel)

    $lblPct = New-Object System.Windows.Forms.Label
    $lblPct.Text      = '—'
    $lblPct.Font      = New-Object System.Drawing.Font('Segoe UI', 30, [System.Drawing.FontStyle]::Bold)
    $lblPct.ForeColor = $script:textMuted
    $lblPct.AutoSize  = $false
    $lblPct.Location  = New-Object System.Drawing.Point(16, 74)
    $lblPct.Size      = New-Object System.Drawing.Size(190, 58)
    $card.Controls.Add($lblPct)

    $lblBadge = New-Object System.Windows.Forms.Label
    $lblBadge.Text      = '未连接'
    $lblBadge.Font      = New-Object System.Drawing.Font('Microsoft YaHei UI', 9)
    $lblBadge.ForeColor = $script:textMuted
    $lblBadge.AutoSize  = $false
    $lblBadge.Location  = New-Object System.Drawing.Point(18, 140)
    $lblBadge.Size      = New-Object System.Drawing.Size(240, 22)
    $card.Controls.Add($lblBadge)

    $track = New-Object System.Windows.Forms.Panel
    $track.Location  = New-Object System.Drawing.Point(18, 196)
    $track.Size      = New-Object System.Drawing.Size(260, 8)
    $track.BackColor = $script:cardBg
    $track.Tag       = 0
    $track.add_Paint({
        param($s, $e)
        $g = $e.Graphics
        $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
        $w = $s.Width; $h = $s.Height; $d = 6
        $bgPath = New-Object System.Drawing.Drawing2D.GraphicsPath
        $bgPath.AddArc(0, 0, $d, $h, 90, 180)
        $bgPath.AddArc(($w - $d), 0, $d, $h, 270, 180)
        $bgPath.CloseFigure()
        $bgBrush = New-Object System.Drawing.SolidBrush($script:trackBg)
        $g.FillPath($bgBrush, $bgPath)
        $pct = 0
        if ($null -ne $s.Tag) { $pct = [int]$s.Tag }
        if ($pct -gt 0) {
            $fillW = [math]::Max(6, [math]::Round(($w - 2) * $pct / 100))
            $fPath = New-Object System.Drawing.Drawing2D.GraphicsPath
            $fPath.AddArc(0, 0, $d, $h, 90, 180)
            $fPath.AddArc(($fillW - $d), 0, $d, $h, 270, 180)
            $fPath.CloseFigure()
            $color = Get-LevelColor $pct
            $fBrush = New-Object System.Drawing.SolidBrush($color)
            $g.FillPath($fBrush, $fPath)
            $fBrush.Dispose(); $fPath.Dispose()
        }
        $bgBrush.Dispose(); $bgPath.Dispose()
    })
    $card.Controls.Add($track)

    $lblFoot = New-Object System.Windows.Forms.Label
    $lblFoot.Text      = ''
    $lblFoot.Font      = New-Object System.Drawing.Font('Microsoft YaHei UI', 8)
    $lblFoot.ForeColor = $script:textMuted
    $lblFoot.AutoSize  = $false
    $lblFoot.Location  = New-Object System.Drawing.Point(18, 216)
    $lblFoot.Size      = New-Object System.Drawing.Size(262, 20)
    $card.Controls.Add($lblFoot)

    $form.Controls.Add($card)
    $script:refs[$Kind] = @{
        Percent = $lblPct; Model = $lblModel; Badge = $lblBadge
        Track = $track; Foot = $lblFoot; Kind = $lblKind
    }
}

New-Card -Kind 'keyboard' -X 34  -Glyph '⌨' -Title '键 盘'
New-Card -Kind 'mouse'    -X 352 -Glyph '🖱' -Title '鼠 标'
New-Card -Kind 'headset'  -X 670 -Glyph '🎧' -Title '耳 机'

$status = New-Object System.Windows.Forms.Label
$status.Text      = '正在读取…'
$status.ForeColor = $script:textMuted
$status.AutoSize  = $false
$status.Location  = New-Object System.Drawing.Point(37, 392)
$status.Size      = New-Object System.Drawing.Size(520, 22)
$form.Controls.Add($status)

$hint = New-Object System.Windows.Forms.Label
$hint.Text      = '协议来源 MyFinder Device Battery（asus_omni / asus_azoth / asus_headset）'
$hint.ForeColor = [System.Drawing.Color]::FromArgb(95, 110, 126)
$hint.Font      = New-Object System.Drawing.Font('Microsoft YaHei UI', 8)
$hint.AutoSize  = $false
$hint.Location  = New-Object System.Drawing.Point(37, 418)
$hint.Size      = New-Object System.Drawing.Size(700, 20)
$form.Controls.Add($hint)

function Update-Readings {
    $form.Cursor = [System.Windows.Forms.Cursors]::WaitCursor
    $btnRefresh.Enabled = $false
    try {
        $data = Invoke-BatteryData
    }
    catch {
        $status.Text      = "读取失败：$($_.Exception.Message)"
        $status.ForeColor = $script:red
        return
    }
    finally {
        $form.Cursor = [System.Windows.Forms.Cursors]::Default
        $btnRefresh.Enabled = $true
    }

    foreach ($dev in $data.devices) {
        $r = $script:refs[$dev.kind]
        if (-not $r) { continue }
        if ($dev.present -and $null -ne $dev.percent) {
            $pct = [int]$dev.percent
            $r.Percent.Text      = "$pct%"
            $r.Model.Text        = $dev.model
            if ($dev.stale) {
                $r.Percent.ForeColor = $script:textMuted
                $r.Badge.Text        = "○ 设备休眠　上次 $($dev.cached_at.Substring(11,5))"
                $r.Badge.ForeColor   = $script:textMuted
                $r.Foot.Text         = "$($dev.transport)　$($dev.pid)　显示上次读数"
            }
            else {
                $r.Percent.ForeColor = Get-LevelColor $pct
                if ($dev.charging -eq $true) {
                    $r.Badge.Text = '⚡ 充电中'; $r.Badge.ForeColor = $script:green
                }
                elseif ($dev.charging -eq $false) {
                    $r.Badge.Text = '● 电池供电'; $r.Badge.ForeColor = $script:textMuted
                }
                else {
                    $r.Badge.Text = '○ 充电状态未知'; $r.Badge.ForeColor = $script:textMuted
                }
                $r.Foot.Text = "$($dev.transport)　$($dev.pid)"
            }
            $r.Track.Tag = $pct
            $r.Track.Invalidate()
        }
        else {
            $r.Percent.Text      = '—'
            $r.Percent.ForeColor = $script:textMuted
            $r.Model.Text        = $dev.model
            $r.Badge.Text        = '未连接 / 休眠'; $r.Badge.ForeColor = $script:textMuted
            $r.Track.Tag = 0
            $r.Track.Invalidate()
            $r.Foot.Text = "$($dev.transport)　无回复"
        }
    }
    $status.Text      = "上次读取  $($data.generated)　·　三个设备 · 只读查询"
    $status.ForeColor = $script:textMuted
}

$btnRefresh.add_Click({ Update-Readings })
$form.add_KeyDown({ param($s, $e) if ($e.KeyCode -eq 'F5') { Update-Readings } })
$form.add_Shown({
    # 深色标题栏（Win10/11）
    try {
        Add-Type -Namespace Win -Name Dwm -MemberDefinition @'
[DllImport("dwmapi.dll")] public static extern int DwmSetWindowAttribute(IntPtr hwnd, int attr, ref int val, int size);
'@
        $v = 1
        [void][Win.Dwm]::DwmSetWindowAttribute($form.Handle, 20, [ref]$v, 4)
    }
    catch { }
    Update-Readings
})

$timer = New-Object System.Windows.Forms.Timer
$timer.Interval = 30000
$timer.add_Tick({ if ($chkAuto.Checked) { Update-Readings } })
$timer.Start()

[System.Windows.Forms.Application]::Run($form)
