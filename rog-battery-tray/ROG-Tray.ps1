# ROG 外设电量 · 托盘版
# 托盘图标 = 当前电量最低设备的「数字电量 + 充电闪电」，颜色区分设备、低于 20% 变红；
# 点图标弹出面板，三件设备各自名称、独立配色、充电状态。

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()

# 隐藏本进程的控制台窗口（避免露出黑色命令行窗口抢焦点）
if (-not ('Win32b.W' -as [type])) {
    Add-Type -MemberDefinition '[DllImport("kernel32.dll")] public static extern IntPtr GetConsoleWindow(); [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);' -Name W -Namespace Win32b
}
$conHwnd = [Win32b.W]::GetConsoleWindow()
if ($conHwnd -ne [IntPtr]::Zero) { [Win32b.W]::ShowWindow($conHwnd, 0) | Out-Null }

$script:mutex = New-Object System.Threading.Mutex($false, 'ROGTrayBattery_v1')
if (-not $script:mutex.WaitOne(0)) { exit }

$script:root    = $PSScriptRoot
$script:py      = Join-Path $script:root 'runtime\python.exe'
$script:backend = Join-Path $script:root 'battery_backend.py'

. (Join-Path $script:root 'ROG-Icon.ps1')

$script:bg        = [System.Drawing.Color]::FromArgb(15, 20, 26)
$script:cardBg    = [System.Drawing.Color]::FromArgb(21, 28, 38)
$script:border    = [System.Drawing.Color]::FromArgb(40, 54, 70)
$script:textMain  = [System.Drawing.Color]::FromArgb(232, 238, 245)
$script:textMuted = [System.Drawing.Color]::FromArgb(136, 153, 172)
$script:red       = [System.Drawing.Color]::FromArgb(255, 90, 90)

$script:deviceColor = @{
    keyboard = [System.Drawing.Color]::FromArgb(56, 225, 255)   # 青
    mouse    = [System.Drawing.Color]::FromArgb(167, 139, 250)  # 紫
    headset  = [System.Drawing.Color]::FromArgb(74, 222, 128)   # 绿
}
$script:deviceGlyph = @{ keyboard = '⌨'; mouse = '🖱'; headset = '🎧' }
$script:deviceTitle = @{ keyboard = '键 盘'; mouse = '鼠 标'; headset = '耳 机' }
$script:lastData    = $null
$script:lastHide    = [datetime]::MinValue
$script:suppressHide = [datetime]::MinValue

if (-not ('Win32.Foreground' -as [type])) {
    Add-Type @"
using System;
using System.Runtime.InteropServices;
namespace Win32 {
  public class Foreground {
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hWnd);
  }
}
"@
}

function Get-DeviceColor {
    param($Dev)
    if ($null -ne $Dev.percent -and [int]$Dev.percent -lt 20) { return $script:red }
    return $script:deviceColor[$Dev.kind]
}

# ---------- 读取后端：后台起进程 + 读快照文件，界面绝不阻塞 ----------
$script:snapshot  = Join-Path $script:root 'snapshot.json'
$script:proc      = $null
$script:procStart = [datetime]::MinValue
$script:lastFetch = [datetime]::MinValue
$script:lastGen   = ''

function Start-Refresh {
    if ($script:proc) {
        try {
            if (-not $script:proc.HasExited) {
                if (((Get-Date) - $script:procStart).TotalSeconds -gt 12) {
                    try { $script:proc.Kill() } catch { }
                    $script:proc = $null
                }
                return
            }
        }
        catch { $script:proc = $null }
    }
    try {
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName        = $script:py
        $psi.Arguments       = '"' + $script:backend + '"'
        $psi.WorkingDirectory = $script:root
        $psi.UseShellExecute = $true
        $psi.WindowStyle     = 'Hidden'
        $script:proc      = [System.Diagnostics.Process]::Start($psi)
        $script:procStart = Get-Date
        $script:lastFetch = Get-Date
    }
    catch {
        $popupTime.Text = '读取失败'
    }
}

function Import-Snapshot {
    if (-not (Test-Path -LiteralPath $script:snapshot)) { return }
    try {
        $raw = [IO.File]::ReadAllText($script:snapshot, [Text.Encoding]::UTF8)
        if (-not $raw.Trim()) { return }
        $data = $raw | ConvertFrom-Json
    }
    catch { return }
    if (-not $data.generated) { return }
    if ($data.generated -eq $script:lastGen) { return }
    $script:lastGen = $data.generated
    Apply-Data $data
}

# ---------- 托盘 ----------
$script:ni = New-Object System.Windows.Forms.NotifyIcon
$script:ni.Visible = $false
$script:ni.Text = 'ROG 外设电量'

$menu = New-Object System.Windows.Forms.ContextMenuStrip
$menu.ShowImageMargin = $false
$itemShow    = $menu.Items.Add('显示面板')
$itemRefresh = $menu.Items.Add('立即刷新')
[void]$menu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator))
$itemText = $menu.Items.Add('文本查询（命令行窗口）')
$itemExit = $menu.Items.Add('退出')
$script:ni.ContextMenuStrip = $menu

# ---------- 弹出面板 ----------
$script:popup = New-Object System.Windows.Forms.Form
$script:popup.Text            = 'ROG 外设电量面板'
$script:popup.FormBorderStyle = 'None'
$script:popup.ShowInTaskbar   = $false
$script:popup.TopMost         = $true
$script:popup.StartPosition   = 'Manual'
$script:popup.ClientSize      = New-Object System.Drawing.Size(360, 296)
$script:popup.BackColor       = $script:bg

$round = New-Object System.Drawing.Drawing2D.GraphicsPath
$round.AddArc(0, 0, 18, 18, 180, 90)
$round.AddArc(342, 0, 18, 18, 270, 90)
$round.AddArc(342, 278, 18, 18, 0, 90)
$round.AddArc(0, 278, 18, 18, 90, 90)
$round.CloseFigure()
$script:popup.Region = New-Object System.Drawing.Region($round)
$script:popup.add_Paint({
    param($s, $e)
    $g = $e.Graphics
    $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $p = New-Object System.Drawing.Drawing2D.GraphicsPath
    $p.AddArc(0, 0, 18, 18, 180, 90)
    $p.AddArc(342, 0, 18, 18, 270, 90)
    $p.AddArc(342, 278, 18, 18, 0, 90)
    $p.AddArc(0, 278, 18, 18, 90, 90)
    $p.CloseFigure()
    $pen = New-Object System.Drawing.Pen($script:border, 1)
    $g.DrawPath($pen, $p)
    $pen.Dispose(); $p.Dispose()
})

$popupTitle = New-Object System.Windows.Forms.Label
$popupTitle.Text      = 'ROG 外设电量'
$popupTitle.Font      = New-Object System.Drawing.Font('Microsoft YaHei UI', 11, [System.Drawing.FontStyle]::Bold)
$popupTitle.ForeColor = $script:textMain
$popupTitle.BackColor = $script:bg
$popupTitle.AutoSize  = $false
$popupTitle.Location  = New-Object System.Drawing.Point(18, 12)
$popupTitle.Size      = New-Object System.Drawing.Size(180, 24)
$script:popup.Controls.Add($popupTitle)

$popupTime = New-Object System.Windows.Forms.Label
$popupTime.Text      = '正在读取…'
$popupTime.ForeColor = $script:textMuted
$popupTime.BackColor = $script:bg
$popupTime.Font      = New-Object System.Drawing.Font('Microsoft YaHei UI', 8)
$popupTime.AutoSize  = $false
$popupTime.Location  = New-Object System.Drawing.Point(190, 18)
$popupTime.Size      = New-Object System.Drawing.Size(150, 18)
$popupTime.TextAlign = 'MiddleRight'
$script:popup.Controls.Add($popupTime)

$hint = New-Object System.Windows.Forms.Label
$hint.Text      = '点击托盘图标开关本面板 · F5 刷新 · 点空白处关闭'
$hint.ForeColor = [System.Drawing.Color]::FromArgb(100, 116, 132)
$hint.BackColor = $script:bg
$hint.Font      = New-Object System.Drawing.Font('Microsoft YaHei UI', 7.5)
$hint.AutoSize  = $false
$hint.Location  = New-Object System.Drawing.Point(18, 272)
$hint.Size      = New-Object System.Drawing.Size(330, 16)
$script:popup.Controls.Add($hint)

$script:rows = @{}

function New-Row {
    param($Kind, $Y)
    $row = New-Object System.Windows.Forms.Panel
    $row.Location  = New-Object System.Drawing.Point(12, $Y)
    $row.Size      = New-Object System.Drawing.Size(336, 68)
    $row.BackColor = $script:cardBg

    $bar = New-Object System.Windows.Forms.Panel
    $bar.Location  = New-Object System.Drawing.Point(0, 0)
    $bar.Size      = New-Object System.Drawing.Size(3, 68)
    $bar.BackColor = $script:deviceColor[$Kind]
    $row.Controls.Add($bar)

    $glyph = New-Object System.Windows.Forms.Label
    $glyph.Text      = $script:deviceGlyph[$Kind]
    $glyph.Font      = New-Object System.Drawing.Font('Segoe UI Emoji', 12)
    $glyph.ForeColor = $script:deviceColor[$Kind]
    $glyph.BackColor = $script:cardBg
    $glyph.AutoSize  = $false
    $glyph.Location  = New-Object System.Drawing.Point(14, 16)
    $glyph.Size      = New-Object System.Drawing.Size(28, 28)
    $row.Controls.Add($glyph)

    $name = New-Object System.Windows.Forms.Label
    $name.Text      = $script:deviceTitle[$Kind]
    $name.Font      = New-Object System.Drawing.Font('Microsoft YaHei UI', 10.5, [System.Drawing.FontStyle]::Bold)
    $name.ForeColor = $script:deviceColor[$Kind]
    $name.BackColor = $script:cardBg
    $name.AutoSize  = $false
    $name.Location  = New-Object System.Drawing.Point(46, 12)
    $name.Size      = New-Object System.Drawing.Size(150, 24)
    $row.Controls.Add($name)

    $model = New-Object System.Windows.Forms.Label
    $model.Text      = ''
    $model.Font      = New-Object System.Drawing.Font('Microsoft YaHei UI', 7.5)
    $model.ForeColor = $script:textMuted
    $model.BackColor = $script:cardBg
    $model.AutoSize  = $false
    $model.Location  = New-Object System.Drawing.Point(46, 38)
    $model.Size      = New-Object System.Drawing.Size(166, 18)
    $row.Controls.Add($model)

    $pct = New-Object System.Windows.Forms.Label
    $pct.Text      = '—'
    $pct.Font      = New-Object System.Drawing.Font('Segoe UI', 16, [System.Drawing.FontStyle]::Bold)
    $pct.ForeColor = $script:deviceColor[$Kind]
    $pct.BackColor = $script:cardBg
    $pct.AutoSize  = $false
    $pct.Location  = New-Object System.Drawing.Point(236, 10)
    $pct.Size      = New-Object System.Drawing.Size(88, 32)
    $pct.TextAlign = 'MiddleRight'
    $row.Controls.Add($pct)

    $state = New-Object System.Windows.Forms.Label
    $state.Text      = ''
    $state.Font      = New-Object System.Drawing.Font('Microsoft YaHei UI', 7.5)
    $state.ForeColor = $script:textMuted
    $state.BackColor = $script:cardBg
    $state.AutoSize  = $false
    $state.Location  = New-Object System.Drawing.Point(212, 42)
    $state.Size      = New-Object System.Drawing.Size(112, 16)
    $state.TextAlign = 'MiddleRight'
    $row.Controls.Add($state)

    $script:popup.Controls.Add($row)
    $script:rows[$Kind] = @{ Bar = $bar; Glyph = $glyph; Name = $name; Model = $model; Pct = $pct; State = $state }
}

New-Row -Kind 'keyboard' -Y 44
New-Row -Kind 'mouse'    -Y 116
New-Row -Kind 'headset'  -Y 188

# ---------- 渲染 ----------
function Apply-Data {
    param($data)
    $script:lastData = $data
    if ($data.generated) { $popupTime.Text = "更新 $($data.generated.Substring(11))" }

    foreach ($dev in $data.devices) {
        $r = $script:rows[$dev.kind]
        $color = Get-DeviceColor $dev
        $r.Bar.BackColor   = $color
        $r.Glyph.ForeColor = $color
        $r.Name.ForeColor  = $color
        $r.Pct.ForeColor   = $color
        $m = [string]$dev.model; if ($m.Length -gt 24) { $m = $m.Substring(0, 23) + '…' }
        $r.Model.Text      = $m
        if ($dev.present -and $null -ne $dev.percent) {
            $r.Pct.Text = "$($dev.percent)%"
            if ($dev.stale) { $r.State.Text = "休眠 · 上次 $($dev.cached_at.Substring(11,5))" }
            elseif ($dev.charging -eq $true) { $r.State.Text = '⚡ 充电中' }
            elseif ($dev.charging -eq $false) { $r.State.Text = '● 电池供电' }
            else { $r.State.Text = '○ 充电未知' }
        }
        else {
            $r.Pct.Text   = '—'
            $r.State.Text = '未连接'
        }
    }

    # 托盘：取电量最低的一件（休眠的用上次读数）
    $low = $null
    foreach ($dev in $data.devices) {
        if ($null -eq $dev.percent) { continue }
        if ($null -eq $low -or [int]$dev.percent -lt [int]$low.percent) { $low = $dev }
    }
    if ($low) {
        $charging = ($low.charging -eq $true)
        $icon = Get-DeviceIcon -Pct ([int]$low.percent) -Charging $charging -Color (Get-DeviceColor $low)
        $script:ni.Icon = $icon
        $chargeText = ''
        if ($charging) { $chargeText = ' · 充电中' }
        elseif ($low.stale) { $chargeText = ' · 休眠（上次读数）' }
        $script:ni.Text = "$($script:deviceTitle[$low.kind].Replace(' ','')) $($low.percent)%$chargeText"
    }
}

function Show-Panel {
    $wa = [System.Windows.Forms.Screen]::PrimaryScreen.WorkingArea
    $script:popup.Location = New-Object System.Drawing.Point(($wa.Right - $script:popup.Width - 12), ($wa.Bottom - $script:popup.Height - 12))
    $script:popup.Show()
    $script:popup.BringToFront()
    $script:suppressHide = (Get-Date).AddMilliseconds(1200)
    try { [Win32.Foreground]::SetForegroundWindow($script:popup.Handle) | Out-Null } catch { }
    $script:popup.Activate()
    $script:popup.Refresh()
}

function Hide-Panel {
    $script:lastHide = Get-Date
    $script:popup.Hide()
}

$script:ni.add_MouseClick({
    param($s, $e)
    if ($e.Button -eq [System.Windows.Forms.MouseButtons]::Left) {
        if ($script:popup.Visible) { Hide-Panel }
        elseif (((Get-Date) - $script:lastHide).TotalMilliseconds -gt 350) { Show-Panel; Start-Refresh }
    }
})
$itemShow.add_Click({ Show-Panel; Start-Refresh })
$itemRefresh.add_Click({ Start-Refresh })
$itemText.add_Click({ Start-Process -FilePath (Join-Path $script:root '命令行读取.cmd') })
$itemExit.add_Click({
    $script:ni.Visible = $false
    $script:ni.Dispose()
    $watch.Stop()
    $sched.Stop()
    $script:ctx.ExitThread()
})

$script:popup.add_Deactivate({
    if (-not $script:popup.Visible) { return }
    if ((Get-Date) -lt $script:suppressHide) { return }
    if ($script:proc) { return }        # 后台读取进程切换焦点，不算用户点击别处
    Hide-Panel
})
$script:popup.add_KeyDown({
    param($s, $e)
    if ($e.KeyCode -eq 'F5') { Start-Refresh }
    elseif ($e.KeyCode -eq 'Escape') { Hide-Panel }
})

# 每 0.7 秒看一次后台进程是否读完，读完就取快照刷新界面
$watch = New-Object System.Windows.Forms.Timer
$watch.Interval = 700
$watch.add_Tick({
    if (-not $script:proc) { return }
    try {
        if ($script:proc.HasExited) {
            $script:proc.Dispose(); $script:proc = $null; $script:suppressHide = (Get-Date).AddMilliseconds(900)
            Import-Snapshot
        }
        elseif (((Get-Date) - $script:procStart).TotalSeconds -gt 12) {
            try { $script:proc.Kill() } catch { }
            $script:proc = $null
            Import-Snapshot
        }
    }
    catch { $script:proc = $null }
})
$watch.Start()

# 每 30 秒自动读一轮（不阻塞界面）
$sched = New-Object System.Windows.Forms.Timer
$sched.Interval = 30000
$sched.add_Tick({ if (-not $script:proc) { Start-Refresh } })
$sched.Start()

$script:ctx = New-Object System.Windows.Forms.ApplicationContext
$script:ni.Icon    = Get-DeviceIcon -Pct (-1) -Charging $false -Color $script:textMuted
$script:ni.Visible = $true
Import-Snapshot
Start-Refresh
Show-Panel

[System.Windows.Forms.Application]::Run($script:ctx)
