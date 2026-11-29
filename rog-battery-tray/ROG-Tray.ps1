# ROG 外设电量 · 托盘版 v1.3
# 托盘图标：外圈环形电量 + 中间设备图标（不显示百分比），左键开关面板，右键弹黑底圆角菜单
# 面板：3 秒无操作自动隐藏；休眠 / 未连接设备整体灰显，且不参与托盘最低电量选择

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()

# ---------- 日志与容错 ----------
$script:root   = $PSScriptRoot
$script:logDir = Join-Path $script:root 'logs'
if (-not (Test-Path -LiteralPath $script:logDir)) { New-Item -ItemType Directory -Force -Path $script:logDir | Out-Null }
$script:logPath = Join-Path $script:logDir 'tray.log'

function Write-Log {
    param([string]$Msg)
    try {
        Add-Content -LiteralPath $script:logPath -Value ("[{0}] {1}" -f (Get-Date).ToString('yyyy-MM-dd HH:mm:ss'), $Msg) -Encoding UTF8
        $fi = Get-Item -LiteralPath $script:logPath -ErrorAction SilentlyContinue
        if ($fi -and $fi.Length -gt 400000) {
            $keep = Get-Content -LiteralPath $script:logPath -Encoding UTF8 -Tail 400
            Set-Content -LiteralPath $script:logPath -Value $keep -Encoding UTF8
        }
    } catch { }
}

function Invoke-Guard {
    param([string]$Name, [scriptblock]$Block)
    try { & $Block }
    catch { Write-Log ("ERR {0}: {1} (line {2})" -f $Name, $_.Exception.Message, $_.InvocationInfo.ScriptLineNumber) }
}

function Fmt-Hm  { param($s) $t = [string]$s; if ($t.Length -ge 16) { return $t.Substring(11, 5) } return '—' }
function Fmt-Hms { param($s) $t = [string]$s; if ($t.Length -ge 19) { return $t.Substring(11, 8) } return $t }

# 隐藏本进程的控制台窗口
if (-not ('Win32b.W' -as [type])) {
    Add-Type -MemberDefinition '[DllImport("kernel32.dll")] public static extern IntPtr GetConsoleWindow(); [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);' -Name W -Namespace Win32b
}
$conHwnd = [Win32b.W]::GetConsoleWindow()
if ($conHwnd -ne [IntPtr]::Zero) { [Win32b.W]::ShowWindow($conHwnd, 0) | Out-Null }

$script:mutex = New-Object System.Threading.Mutex($false, 'ROGTrayBattery_v1')
if (-not $script:mutex.WaitOne(0)) { exit }

$script:py      = Join-Path $script:root 'runtime\python.exe'
$script:backend = Join-Path $script:root 'battery_backend.py'
. (Join-Path $script:root 'ROG-Icon.ps1')

# ---------- 版本与在线更新 ----------
$script:Version     = '1.2.0'
$script:UpdateUrl   = 'https://gh-proxy.com/https://raw.githubusercontent.com/lckinger/ROG-Battery-Tray/main/version.json'
$script:CheckFile   = Join-Path $script:root 'update-check.json'
$script:UpdCache    = $null
$script:UpdManifest = $null
$script:updTimer    = $null
$script:checkStart  = [datetime]::MinValue
$script:UpdError    = ''

function Test-Newer {
    param([string]$Remote, [string]$Local)
    try {
        $rv = [version]$Remote
        $lv = [version]$Local
        return ($rv -gt $lv)
    } catch {
        return ($Remote -ne $Local)
    }
}

function Read-UpdateCache {
    if (-not (Test-Path -LiteralPath $script:CheckFile)) { return $null }
    try {
        $o = Get-Content -LiteralPath $script:CheckFile -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($o -and $o.ok -and $o.version) { return $o }
    } catch { }
    return $null
}

# 后台静默检查（独立进程，避免卡住界面）
function Start-UpdateChecker {
    try {
        Start-Process -FilePath 'powershell.exe' -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-File', ('"' + (Join-Path $script:root 'check-update.ps1') + '"')) -WindowStyle Hidden
    } catch { }
}


# ---------- 配色 ----------
$script:bg        = [System.Drawing.Color]::FromArgb(38, 39, 42)
$script:cardBg    = [System.Drawing.Color]::FromArgb(53, 55, 60)
$script:border    = [System.Drawing.Color]::FromArgb(38, 39, 42)
$script:textMain  = [System.Drawing.Color]::FromArgb(238, 240, 244)
$script:textMuted = [System.Drawing.Color]::FromArgb(166, 170, 178)
$script:grey      = [System.Drawing.Color]::FromArgb(126, 130, 138)
$script:red       = [System.Drawing.Color]::FromArgb(236, 64, 64)
$script:menuBg    = [System.Drawing.Color]::FromArgb(44, 45, 49)
$script:menuHover = [System.Drawing.Color]::FromArgb(66, 68, 73)

$script:deviceColor = @{
    keyboard = [System.Drawing.Color]::FromArgb(56, 225, 255)
    mouse    = [System.Drawing.Color]::FromArgb(167, 139, 250)
    headset  = [System.Drawing.Color]::FromArgb(74, 222, 128)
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

function New-RoundedRegion {
    param([int]$W, [int]$H, [int]$R)
    $p = New-Object System.Drawing.Drawing2D.GraphicsPath
    $p.AddArc(0, 0, $R, $R, 180, 90)
    $p.AddArc($W - $R, 0, $R, $R, 270, 90)
    $p.AddArc($W - $R, $H - $R, $R, $R, 0, 90)
    $p.AddArc(0, $H - $R, $R, $R, 90, 90)
    $p.CloseFigure()
    return New-Object System.Drawing.Region($p)
}

# ---------- 后端读取 ----------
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
        $psi.FileName         = $script:py
        $psi.Arguments        = '"' + $script:backend + '"'
        $psi.WorkingDirectory = $script:root
        $psi.UseShellExecute  = $true
        $psi.WindowStyle      = 'Hidden'
        $script:proc      = [System.Diagnostics.Process]::Start($psi)
        $script:procStart = Get-Date
        $script:lastFetch = Get-Date
    }
    catch { if ($script:popupTime) { $script:popupTime.Text = '读取失败' } }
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

# ---------- 弹出面板 ----------
$script:W = 336
$script:H = 336
$script:popup = New-Object System.Windows.Forms.Form
$script:popup.Text            = 'ROG 外设电量面板'
$script:popup.FormBorderStyle = 'None'
$script:popup.ShowInTaskbar   = $false
$script:popup.TopMost         = $true
$script:popup.StartPosition   = 'Manual'
$script:popup.ClientSize      = New-Object System.Drawing.Size($script:W, $script:H)
$script:popup.BackColor       = $script:bg
$script:popup.Region          = New-RoundedRegion -W $script:W -H $script:H -R 22

$script:popup.add_Paint({
    param($s, $e)
    Invoke-Guard 'popup-paint' {
        $g = $e.Graphics
        $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
        $w = $script:popup.ClientSize.Width
        $h = $script:popup.ClientSize.Height
        # 外圈不加线框：用底色再铺一遍，保证边缘干净
        $p = New-Object System.Drawing.Drawing2D.GraphicsPath
        $p.AddArc(0, 0, 24, 24, 180, 90)
        $p.AddArc($w - 24, 0, 24, 24, 270, 90)
        $p.AddArc($w - 24, $h - 24, 24, 24, 0, 90)
        $p.AddArc(0, $h - 24, 24, 24, 90, 90)
        $p.CloseFigure()
        $b = New-Object System.Drawing.SolidBrush($script:bg)
        $g.FillPath($b, $p)
        $b.Dispose(); $p.Dispose()
    }
})

$script:popupTitle = New-Object System.Windows.Forms.Label
$script:popupTitle.Text      = 'ROG 外设电量'
$script:popupTitle.Font      = New-Object System.Drawing.Font('Microsoft YaHei UI', 13.5, [System.Drawing.FontStyle]::Bold)
$script:popupTitle.ForeColor = $script:textMain
$script:popupTitle.BackColor = $script:bg
$script:popupTitle.AutoSize  = $false
$script:popupTitle.Location  = New-Object System.Drawing.Point(20, 12)
$script:popupTitle.Size      = New-Object System.Drawing.Size(220, 30)
$script:popup.Controls.Add($script:popupTitle)

$script:popupTime = New-Object System.Windows.Forms.Label
$script:popupTime.Text      = '正在读取…'
$script:popupTime.ForeColor = $script:textMuted
$script:popupTime.BackColor = $script:bg
$script:popupTime.Font      = New-Object System.Drawing.Font('Microsoft YaHei UI', 9)
$script:popupTime.AutoSize  = $false
$script:popupTime.Location  = New-Object System.Drawing.Point(168, 18)
$script:popupTime.Size      = New-Object System.Drawing.Size(148, 22)
$script:popupTime.TextAlign = 'MiddleRight'
$script:popup.Controls.Add($script:popupTime)

$script:hint = New-Object System.Windows.Forms.Label
$script:hint.Text      = '3 秒无操作自动收起 · 左键托盘开关 · 右键菜单'
$script:hint.ForeColor = [System.Drawing.Color]::FromArgb(110, 126, 144)
$script:hint.BackColor = $script:bg
$script:hint.Font      = New-Object System.Drawing.Font('Microsoft YaHei UI', 8.5)
$script:hint.AutoSize  = $false
$script:hint.Location  = New-Object System.Drawing.Point(16, 306)
$script:hint.Size      = New-Object System.Drawing.Size(304, 18)
$script:popup.Controls.Add($script:hint)

$script:rows = @{}

function New-Row {
    param($Kind, $Y)
    $row = New-Object System.Windows.Forms.Panel
    $row.Location  = New-Object System.Drawing.Point(16, $Y)
    $row.Size      = New-Object System.Drawing.Size(304, 72)
    $row.BackColor = $script:cardBg
    $row.Region    = New-RoundedRegion -W 304 -H 72 -R 16

    # 左侧色条改为不可见占位（保留引用，避免逻辑分支改动）
    $bar = New-Object System.Windows.Forms.Panel
    $bar.Location  = New-Object System.Drawing.Point(0, 0)
    $bar.Size      = New-Object System.Drawing.Size(3, 72)
    $bar.BackColor = $script:cardBg
    $bar.Visible   = $false
    $row.Controls.Add($bar)

    $glyph = New-Object System.Windows.Forms.Label
    $glyph.Text      = $script:deviceGlyph[$Kind]
    $glyph.Font      = New-Object System.Drawing.Font('Segoe UI Emoji', 14)
    $glyph.ForeColor = $script:deviceColor[$Kind]
    $glyph.BackColor = $script:cardBg
    $glyph.AutoSize  = $false
    $glyph.Location  = New-Object System.Drawing.Point(12, 19)
    $glyph.Size      = New-Object System.Drawing.Size(30, 30)
    $row.Controls.Add($glyph)

    $name = New-Object System.Windows.Forms.Label
    $name.Text      = $script:deviceTitle[$Kind]
    $name.Font      = New-Object System.Drawing.Font('Microsoft YaHei UI', 11.5, [System.Drawing.FontStyle]::Bold)
    $name.ForeColor = $script:deviceColor[$Kind]
    $name.BackColor = $script:cardBg
    $name.AutoSize  = $false
    $name.Location  = New-Object System.Drawing.Point(48, 9)
    $name.Size      = New-Object System.Drawing.Size(150, 26)
    $row.Controls.Add($name)

    $model = New-Object System.Windows.Forms.Label
    $model.Text      = ''
    $model.Font      = New-Object System.Drawing.Font('Microsoft YaHei UI', 8.5)
    $model.ForeColor = $script:textMuted
    $model.BackColor = $script:cardBg
    $model.AutoSize  = $false
    $model.Location  = New-Object System.Drawing.Point(48, 39)
    $model.Size      = New-Object System.Drawing.Size(158, 20)
    $row.Controls.Add($model)

    $pct = New-Object System.Windows.Forms.Label
    $pct.Text      = '—'
    $pct.Font      = New-Object System.Drawing.Font('Segoe UI', 18, [System.Drawing.FontStyle]::Bold)
    $pct.ForeColor = $script:deviceColor[$Kind]
    $pct.BackColor = $script:cardBg
    $pct.AutoSize  = $false
    $pct.Location  = New-Object System.Drawing.Point(170, 8)
    $pct.Size      = New-Object System.Drawing.Size(118, 34)
    $pct.TextAlign = 'MiddleRight'
    $row.Controls.Add($pct)

    $state = New-Object System.Windows.Forms.Label
    $state.Text      = ''
    $state.Font      = New-Object System.Drawing.Font('Microsoft YaHei UI', 8.5)
    $state.ForeColor = $script:textMuted
    $state.BackColor = $script:cardBg
    $state.AutoSize  = $false
    $state.Location  = New-Object System.Drawing.Point(152, 45)
    $state.Size      = New-Object System.Drawing.Size(136, 18)
    $state.TextAlign = 'MiddleRight'
    $row.Controls.Add($state)

    $script:popup.Controls.Add($row)
    $script:rows[$Kind] = @{ Row = $row; Bar = $bar; Glyph = $glyph; Name = $name; Model = $model; Pct = $pct; State = $state }
}

New-Row -Kind 'keyboard' -Y 50
New-Row -Kind 'mouse'    -Y 130
New-Row -Kind 'headset'  -Y 210

# ---------- 渲染 ----------
function Apply-Data {
    param($data)
    $script:lastData = $data
    if ($data.generated) { $script:popupTime.Text = "更新 $(Fmt-Hms $data.generated)" }

    foreach ($dev in $data.devices) {
        $r = $script:rows[$dev.kind]
        if (-not $r) { continue }

        $color = $script:grey
        $pctText = '—'
        $stateText = '未连接'

        if ($dev.present) {
            if ($dev.stale) {
                $color = $script:grey
                if ($null -ne $dev.percent) { $pctText = "$($dev.percent)%" }
                $stateText = "休眠 · 上次 $(Fmt-Hm $dev.cached_at)"
            }
            else {
                $color = Get-DeviceColor $dev
                if ($null -ne $dev.percent) { $pctText = "$($dev.percent)%" }
                if ($dev.charging -eq $true) { $stateText = '⚡ 充电中' }
                elseif ($dev.charging -eq $false) { $stateText = '● 电池供电' }
                else { $stateText = '○ 充电未知' }
            }
        }

        $r.Bar.BackColor   = $color
        $r.Glyph.ForeColor = $color
        $r.Name.ForeColor  = $color
        $r.Pct.ForeColor   = $color
        $r.State.ForeColor = if ($color -eq $script:grey) { $script:grey } else { $script:textMuted }

        $m = [string]$dev.model
        if ($m.Length -gt 26) { $m = $m.Substring(0, 25) + '…' }
        $r.Model.Text = $m
        $r.Pct.Text   = $pctText
        $r.State.Text = $stateText
    }

    # 托盘只从「在线且未休眠」的设备里挑电量最低的
    $low = $null
    foreach ($dev in $data.devices) {
        if (-not $dev.present) { continue }
        if ($dev.stale) { continue }
        if ($null -eq $dev.percent) { continue }
        if ($null -eq $low -or [int]$dev.percent -lt [int]$low.percent) { $low = $dev }
    }

    if ($low) {
        $charging = ($low.charging -eq $true)
        $script:ni.Icon = Get-DeviceIcon -Kind $low.kind -Pct ([int]$low.percent) -Charging $charging -Color (Get-DeviceColor $low)
        $chargeText = ''
        if ($charging) { $chargeText = ' · 充电中' }
        $script:ni.Text = "$($script:deviceTitle[$low.kind].Replace(' ','')) $($low.percent)%$chargeText"
    }
    else {
        $script:ni.Icon = Get-DeviceIcon -Kind 'none' -Pct (-1) -Charging $false -Color $script:grey
        $script:ni.Text = 'ROG 外设电量 · 设备未连接'
    }
    $script:popup.Refresh()
}

# ---------- 面板显隐 + 3 秒自动收起（面板与右键菜单共用） ----------
$script:autoHide = New-Object System.Windows.Forms.Timer
$script:autoHide.Interval = 3000
$script:autoHide.add_Tick({
    Invoke-Guard 'autohide' {
        $script:autoHide.Stop()
        if ($script:menu.Visible) { Hide-Menu }
        if ($script:popup.Visible) { Hide-Panel }
    }
})

function Hide-Menu {
    try { if ($script:menu.Visible) { $script:menu.Hide() } } catch { }
}

function Reset-AutoHide {
    if ($script:popup.Visible -or $script:menu.Visible) {
        $script:autoHide.Stop()
        $script:autoHide.Start()
    }
}

if (-not ('Win32.MouseState' -as [type])) {
    Add-Type @"
using System;
using System.Runtime.InteropServices;
namespace Win32 {
  public class MouseState {
    [DllImport("user32.dll")] public static extern short GetAsyncKeyState(int vKey);
  }
}
"@
}

# 菜单/面板外点击即隐藏（120ms 轮询按键上升沿）
$script:prevClick = $false
$script:clickWatch = New-Object System.Windows.Forms.Timer
$script:clickWatch.Interval = 120
$script:clickWatch.add_Tick({
    Invoke-Guard 'clickwatch' {
        $menuOn = $script:menu.Visible
        if (-not $menuOn) { $script:prevClick = $false; return }
        $p = [System.Windows.Forms.Cursor]::Position
        $b = $script:menu.Bounds
        if ($b.Contains($p)) { $script:prevClick = $false; return }
        $down = ([Win32.MouseState]::GetAsyncKeyState(0x01) -band 0x8000) -ne 0
        if (-not $down) { $down = ([Win32.MouseState]::GetAsyncKeyState(0x02) -band 0x8000) -ne 0 }
        if ($down -and -not $script:prevClick) { Hide-Menu }
        $script:prevClick = $down
    }
})
$script:clickWatch.Start()

function Show-Panel {
    if ($script:menu) { $script:menu.Hide() }
    $wa = [System.Windows.Forms.Screen]::PrimaryScreen.WorkingArea
    $script:popup.Location = New-Object System.Drawing.Point(($wa.Right - $script:popup.Width - 12), ($wa.Bottom - $script:popup.Height - 12))
    $script:popup.Show()
    $script:popup.BringToFront()
    $script:suppressHide = (Get-Date).AddMilliseconds(1200)
    try { [Win32.Foreground]::SetForegroundWindow($script:popup.Handle) | Out-Null } catch { }
    $script:popup.Activate()
    $script:popup.Refresh()
    Reset-AutoHide
}

function Hide-Panel {
    $script:lastHide = Get-Date
    $script:autoHide.Stop()
    $script:popup.Hide()
}

function Add-IdleReset {
    param($ctrl)
    try {
        $ctrl.add_MouseEnter({ Reset-AutoHide })
        $ctrl.add_MouseMove({ Reset-AutoHide })
        $ctrl.add_MouseDown({ Reset-AutoHide })
    } catch { }
}

function Register-Idle {
    param($ctrl)
    Add-IdleReset $ctrl
    foreach ($ch in $ctrl.Controls) { Register-Idle $ch }
}
Register-Idle $script:popup

# ---------- 右键菜单（黑底白字、圆角） ----------
$script:menuW = 150
$script:menuH = 212
$script:menu = New-Object System.Windows.Forms.Form
$script:menu.Text            = 'ROG 菜单'
$script:menu.FormBorderStyle = 'None'
$script:menu.ShowInTaskbar   = $false
$script:menu.TopMost         = $true
$script:menu.StartPosition   = 'Manual'
$script:menu.ClientSize      = New-Object System.Drawing.Size($script:menuW, $script:menuH)
$script:menu.BackColor       = $script:menuBg
$script:menu.Region          = New-RoundedRegion -W $script:menuW -H $script:menuH -R 20
$script:menu.add_Paint({
    param($s, $e)
    Invoke-Guard 'menu-paint' {
        $g = $e.Graphics
        $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
        # 外圈不加线框，整块深灰底色
        $p = New-Object System.Drawing.Drawing2D.GraphicsPath
        $p.AddArc(0, 0, 22, 22, 180, 90)
        $p.AddArc($script:menuW - 22, 0, 22, 22, 270, 90)
        $p.AddArc($script:menuW - 22, $script:menuH - 22, 22, 22, 0, 90)
        $p.AddArc(0, $script:menuH - 22, 22, 22, 90, 90)
        $p.CloseFigure()
        $b = New-Object System.Drawing.SolidBrush($script:menuBg)
        $g.FillPath($b, $p)
        $b.Dispose(); $p.Dispose()
    }
})
$script:menu.add_Deactivate({
    Invoke-Guard 'menu-deactivate' { if ($script:menu.Visible) { $script:menu.Hide() } }
})

function Exit-App {
    Write-Log 'menu: exit'
    try { Set-Content -LiteralPath (Join-Path $script:root 'quit.marker') -Value (Get-Date).ToString('o') -Encoding UTF8 } catch { }
    try { Close-UpdateDialog } catch { }
    try { $script:ni.Visible = $false; $script:ni.Dispose() } catch { }
    foreach ($t in @($script:watch, $script:sched, $script:trayCheck, $script:autoHide, $script:clickWatch, $script:updTimer)) { try { if ($t) { $t.Stop() } } catch { } }
    $script:ctx.ExitThread()
}

$script:menuItems = @(
    @{ Text = '显示面板'; Run = { Show-Panel } },
    @{ Text = '立即刷新'; Run = { Start-Refresh } },
    @{ Text = '检查更新'; Key = 'update'; Run = { Start-UpdateFlow } },
    @{ Text = '文本查询'; Run = { Start-Process -FilePath (Join-Path $script:root '命令行读取.cmd') } },
    @{ Text = '退出';     Run = { Exit-App } }
)

$idx = 0
foreach ($mi in $script:menuItems) {
    $itemW = 134
    $itemPanel = New-Object System.Windows.Forms.Panel
    $itemPanel.Location  = New-Object System.Drawing.Point(8, (8 + $idx * 40))
    $itemPanel.Size      = New-Object System.Drawing.Size($itemW, 36)
    $itemPanel.BackColor = $script:menuBg
    $itemPanel.Region    = New-RoundedRegion -W $itemW -H 36 -R 12

    $itemLabel = New-Object System.Windows.Forms.Label
    $itemLabel.Text      = $mi.Text
    $itemLabel.Font      = New-Object System.Drawing.Font('Microsoft YaHei UI', 10.5)
    $itemLabel.ForeColor = [System.Drawing.Color]::FromArgb(240, 245, 250)
    $itemLabel.BackColor = $script:menuBg
    $itemLabel.AutoSize  = $false
    $itemLabel.Location  = New-Object System.Drawing.Point(10, 7)
    $itemLabel.Size      = New-Object System.Drawing.Size(64, 22)
    $itemPanel.Controls.Add($itemLabel)

    # 「检查更新」右侧显示版本号 + 有新版本时的红点
    if ($mi.Key -eq 'update') {
        $script:updVerLabel = New-Object System.Windows.Forms.Label
        $script:updVerLabel.Text      = 'v' + $script:Version
        $script:updVerLabel.Font      = New-Object System.Drawing.Font('Microsoft YaHei UI', 8.5)
        $script:updVerLabel.ForeColor = $script:textMuted
        $script:updVerLabel.BackColor = $script:menuBg
        $script:updVerLabel.AutoSize  = $false
        $script:updVerLabel.TextAlign = 'MiddleRight'
        $script:updVerLabel.Location  = New-Object System.Drawing.Point(76, 8)
        $script:updVerLabel.Size      = New-Object System.Drawing.Size(46, 20)
        $itemPanel.Controls.Add($script:updVerLabel)

        $script:updDot = New-Object System.Windows.Forms.Panel
        $script:updDot.Location  = New-Object System.Drawing.Point(124, 15)
        $script:updDot.Size      = New-Object System.Drawing.Size(6, 6)
        $script:updDot.BackColor = $script:red
        $script:updDot.Region    = New-RoundedRegion -W 6 -H 6 -R 3
        $script:updDot.Tag       = 'dot'
        $script:updDot.Visible   = $false
        $itemPanel.Controls.Add($script:updDot)
    }

    $script:menu.Controls.Add($itemPanel)

    $itemPanel.Tag = $idx
    $itemLabel.Tag = $idx

    $click = {
        param($s, $e)
        Invoke-Guard 'menu-click' {
            $i = [int]$s.Tag
            Write-Log ("menu: click {0}" -f $script:menuItems[$i].Text)
            $script:menu.Hide()
            & $script:menuItems[$i].Run
        }
    }
    $itemPanel.add_Click($click)
    $itemLabel.add_Click($click)

    $idx++
}

# ---------- 更新：菜单状态 / 弹窗 / 下载 ----------
function Update-MenuState {
    $c = Read-UpdateCache
    $script:UpdCache = $c
    if ($c -and (Test-Newer ([string]$c.version) $script:Version)) {
        if ($script:updVerLabel) {
            $script:updVerLabel.Text      = 'v' + [string]$c.version
            $script:updVerLabel.ForeColor = $script:red
        }
        if ($script:updDot) { $script:updDot.Visible = $true }
        $script:UpdManifest = $c
    }
    else {
        if ($script:updVerLabel) {
            $script:updVerLabel.Text      = 'v' + $script:Version
            $script:updVerLabel.ForeColor = $script:textMuted
        }
        if ($script:updDot) { $script:updDot.Visible = $false }
        $script:UpdManifest = $null
    }
}

function New-UiButton {
    param(
        $Parent, [int]$X, [int]$Y, [int]$W, [int]$H, [string]$Text,
        $BgColor, $FgColor, [single]$FontSize = 10.5, [bool]$Bold = $false, [int]$Radius = 12, [scriptblock]$OnClick
    )
    $panel = New-Object System.Windows.Forms.Panel
    $panel.Location  = New-Object System.Drawing.Point($X, $Y)
    $panel.Size      = New-Object System.Drawing.Size($W, $H)
    $panel.BackColor = $BgColor
    $panel.Region    = New-RoundedRegion -W $W -H $H -R $Radius

    $lbl = New-Object System.Windows.Forms.Label
    $lbl.Text      = $Text
    $lbl.TextAlign = [System.Drawing.ContentAlignment]::MiddleCenter
    $lbl.Dock      = 'Fill'
    $lbl.BackColor = $BgColor
    $lbl.ForeColor = $FgColor
    $style = [System.Drawing.FontStyle]::Regular
    if ($Bold) { $style = [System.Drawing.FontStyle]::Bold }
    $lbl.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', $FontSize, $style)
    $panel.Controls.Add($lbl)

    $hover = [System.Drawing.Color]::FromArgb(
        [math]::Min(255, [int]$BgColor.R + 16),
        [math]::Min(255, [int]$BgColor.G + 16),
        [math]::Min(255, [int]$BgColor.B + 16))

    # 用 Tag 携带自身状态，避免闭包在函数返回后取不到变量
    $panel.Tag = @{ Bg = $BgColor; Hover = $hover; Act = $OnClick }

    $enter = {
        param($s, $e)
        $pp = $s
        if ($s.Parent -and $s.Parent -is [System.Windows.Forms.Panel]) { $pp = $s.Parent }
        $m = $pp.Tag
        $pp.BackColor = $m.Hover
        foreach ($c in $pp.Controls) { $c.BackColor = $m.Hover }
    }
    $leave = {
        param($s, $e)
        $pp = $s
        if ($s.Parent -and $s.Parent -is [System.Windows.Forms.Panel]) { $pp = $s.Parent }
        $m = $pp.Tag
        $pp.BackColor = $m.Bg
        foreach ($c in $pp.Controls) { $c.BackColor = $m.Bg }
    }
    $panel.add_MouseEnter($enter)
    $panel.add_MouseLeave($leave)
    $lbl.add_MouseEnter($enter)
    $lbl.add_MouseLeave($leave)
    $panel.add_Click({
        param($s, $e)
        $pp = $s
        if ($s.Parent -and $s.Parent -is [System.Windows.Forms.Panel]) { $pp = $s.Parent }
        $m = $pp.Tag
        if ($m -and $m.Act) { & $m.Act }
    })
    $lbl.add_Click({
        param($s, $e)
        $pp = $s.Parent
        $m = $pp.Tag
        if ($m -and $m.Act) { & $m.Act }
    })
    $Parent.Controls.Add($panel)
    return $panel
}

function Close-UpdateDialog {
    try {
        if ($script:udlg) {
            foreach ($k in @('Timer', 'Poll')) {
                $t = $script:udlg.$k
                if ($t) { try { $t.Stop(); $t.Dispose() } catch { } }
            }
            $script:udlg.Form.Close()
        }
    } catch { }
    $script:udlg = $null
}

function Do-Update {
    param($Cache)
    Invoke-Guard 'update-download' {
        $files = @($Cache.files)
        if ($files.Count -eq 0) { throw '清单里没有文件' }
        $tmpDir = Join-Path $script:root 'update-tmp'
        if (Test-Path -LiteralPath $tmpDir) { Remove-Item -LiteralPath $tmpDir -Recurse -Force -ErrorAction SilentlyContinue }
        New-Item -ItemType Directory -Force -Path $tmpDir | Out-Null

        $i = 0
        foreach ($f in $files) {
            $i++
            $rel = [string]$f.path
            $script:udlg.Status.Text = "正在下载更新 $i / $($files.Count)：$rel"
            [System.Windows.Forms.Application]::DoEvents()
            $tmp = Join-Path $tmpDir ([System.IO.Path]::GetFileName($rel))
            Invoke-WebRequest -Uri ([string]$f.url) -OutFile $tmp -TimeoutSec 20 -UseBasicParsing
            $fi = Get-Item -LiteralPath $tmp -ErrorAction SilentlyContinue
            if (-not $fi -or $fi.Length -lt 200) { throw "下载失败：$rel" }
        }

        # 备份旧文件
        $bakDir = Join-Path $script:root ('backup\' + $Cache.version)
        New-Item -ItemType Directory -Force -Path $bakDir | Out-Null
        foreach ($f in $files) {
            $rel = [string]$f.path
            $dst = Join-Path $script:root $rel
            if (Test-Path -LiteralPath $dst) {
                $bak = Join-Path $bakDir ([System.IO.Path]::GetFileName($rel))
                Copy-Item -LiteralPath $dst -Destination $bak -Force
            }
        }

        # 落盘
        foreach ($f in $files) {
            $rel = [string]$f.path
            $dst = Join-Path $script:root $rel
            $tmp = Join-Path $tmpDir ([System.IO.Path]::GetFileName($rel))
            Copy-Item -LiteralPath $tmp -Destination $dst -Force
        }
        Set-Content -LiteralPath (Join-Path $script:root 'version.txt') -Value ([string]$Cache.version) -Encoding UTF8
        Remove-Item -LiteralPath $tmpDir -Recurse -Force -ErrorAction SilentlyContinue

        $script:udlg.Status.Text = '更新完成，正在重启…'
        $script:udlg.Status.ForeColor = $script:deviceColor['headset']
        [System.Windows.Forms.Application]::DoEvents()
        Write-Log ("更新完成：{0} → {1}" -f $script:Version, $Cache.version)

        Start-Sleep -Milliseconds 300
        try {
            Start-Process -FilePath 'powershell.exe' -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-File', ('"' + (Join-Path $script:root 'apply-update.ps1') + '"'), [string]$PID) -WindowStyle Hidden
        } catch { }

        Close-UpdateDialog
        try { $script:ni.Visible = $false; $script:ni.Dispose() } catch { }
        foreach ($t in @($script:watch, $script:sched, $script:trayCheck, $script:autoHide, $script:clickWatch, $script:updTimer)) { try { if ($t) { $t.Stop() } } catch { } }
        $script:ctx.ExitThread()
    }
}

function Set-UpdateDialogState {
    param([string]$Mode = 'latest')
    if (-not $script:udlg) { return }
    $d = $script:udlg
    try {
        foreach ($c in @($d.Host.Controls)) { $c.Dispose() }
        $d.Host.Controls.Clear()
    } catch { }

    $c = $script:UpdCache
    if ($Mode -ne 'checking' -and -not $c) { $Mode = 'error' }

    $secBg = [System.Drawing.Color]::FromArgb(53, 55, 60)
    $priBg = [System.Drawing.Color]::FromArgb(167, 139, 250)
    $priFg = [System.Drawing.Color]::FromArgb(24, 27, 32)

    switch ($Mode) {
        'checking' {
            $d.Title.Text  = '正在检查更新…'
            $d.Sub.Text    = '当前版本 ' + $script:Version
            $d.Body.Text   = '正在获取最新版本信息，请稍候。'
            $d.Status.Text = ''
            New-UiButton -Parent $d.Host -X 0 -Y 0 -W 352 -H 40 -Text '关闭' -BgColor $secBg -FgColor $script:textMain -OnClick { Close-UpdateDialog } | Out-Null
        }
        'new' {
            $d.Title.Text = '发现新版本 v' + [string]$c.version
            $dt = ''
            if ($c.date) { $dt = ' · 发布于 ' + [string]$c.date }
            $d.Sub.Text    = '当前版本 v' + $script:Version + $dt
            $d.Body.Text   = [string]$c.notes
            $d.Status.Text = ''
            New-UiButton -Parent $d.Host -X 0 -Y 0 -W 160 -H 40 -Text '关闭' -BgColor $secBg -FgColor $script:textMain -OnClick { Close-UpdateDialog } | Out-Null
            New-UiButton -Parent $d.Host -X 192 -Y 0 -W 160 -H 40 -Text '立即更新' -BgColor $priBg -FgColor $priFg -Bold $true -OnClick {
                $script:udlg.Status.Text = '准备下载…'
                $script:udlg.Status.ForeColor = $script:textMuted
                Do-Update -Cache $script:UpdCache
            } | Out-Null
        }
        'error' {
            $d.Title.Text  = '检查更新失败'
            $d.Sub.Text    = '当前版本 v' + $script:Version
            $d.Body.Text   = "无法连接更新服务器，请检查网络后重试。`r`n`r`n" + [string]$script:UpdError
            $d.Status.Text = ''
            New-UiButton -Parent $d.Host -X 0 -Y 0 -W 160 -H 40 -Text '关闭' -BgColor $secBg -FgColor $script:textMain -OnClick { Close-UpdateDialog } | Out-Null
            New-UiButton -Parent $d.Host -X 192 -Y 0 -W 160 -H 40 -Text '重新检查' -BgColor $secBg -FgColor $script:textMain -OnClick { Start-UpdateFlow } | Out-Null
        }
        default {
            $d.Title.Text = '已是最新版本'
            $d.Sub.Text = '当前版本 v' + $script:Version
            if ($c -and $c.version -and ([version][string]$c.version -ge [version]$script:Version)) {
                $d.Sub.Text = '当前版本 v' + $script:Version + ' · 最新 v' + [string]$c.version
            }
            $d.Body.Text   = '没有发现新版本，你正在使用最新版本。'
            $d.Status.Text = (Get-Date).ToString('HH:mm') + ' 已检查'
            $d.Status.ForeColor = $script:textMuted
            New-UiButton -Parent $d.Host -X 0 -Y 0 -W 352 -H 40 -Text '关闭' -BgColor $secBg -FgColor $script:textMain -OnClick { Close-UpdateDialog } | Out-Null
        }
    }
    if ($d.Body.Text.Length -gt 220) { $d.Body.ScrollBars = 'Vertical' } else { $d.Body.ScrollBars = 'None' }
    $d.Form.Refresh()
}

function Show-UpdateDialog {
    param([string]$Mode = 'latest')

    Close-UpdateDialog

    $W = 392; $H = 336
    $f = New-Object System.Windows.Forms.Form
    $f.Text            = 'ROG 更新'
    $f.FormBorderStyle = 'None'
    $f.ShowInTaskbar   = $false
    $f.TopMost         = $true
    $f.StartPosition   = 'Manual'
    $f.ClientSize      = New-Object System.Drawing.Size($W, $H)
    $f.BackColor       = $script:bg
    $f.Region          = New-RoundedRegion -W $W -H $H -R 26

    $wa = [System.Windows.Forms.Screen]::FromPoint([System.Windows.Forms.Cursor]::Position).WorkingArea
    $f.Location = New-Object System.Drawing.Point([int](($wa.Left + $wa.Right - $W) / 2), [int](($wa.Top + $wa.Bottom - $H) / 2))

    $title = New-Object System.Windows.Forms.Label
    $title.AutoSize  = $false
    $title.BackColor = $script:bg
    $title.ForeColor = $script:textMain
    $title.Font      = New-Object System.Drawing.Font('Microsoft YaHei UI', 14, [System.Drawing.FontStyle]::Bold)
    $title.Location  = New-Object System.Drawing.Point(20, 18)
    $title.Size      = New-Object System.Drawing.Size(352, 30)

    $sub = New-Object System.Windows.Forms.Label
    $sub.AutoSize  = $false
    $sub.BackColor = $script:bg
    $sub.ForeColor = $script:textMuted
    $sub.Font      = New-Object System.Drawing.Font('Microsoft YaHei UI', 9.5)
    $sub.Location  = New-Object System.Drawing.Point(20, 52)
    $sub.Size      = New-Object System.Drawing.Size(352, 20)

    $card = New-Object System.Windows.Forms.Panel
    $card.Location  = New-Object System.Drawing.Point(20, 84)
    $card.Size      = New-Object System.Drawing.Size(352, 158)
    $card.BackColor = $script:cardBg
    $card.Region    = New-RoundedRegion -W 352 -H 158 -R 14

    $body = New-Object System.Windows.Forms.TextBox
    $body.Multiline   = $true
    $body.ReadOnly    = $true
    $body.TabStop     = $false
    $body.ScrollBars  = 'Vertical'
    $body.BorderStyle = 'None'
    $body.BackColor   = $script:cardBg
    $body.ForeColor   = [System.Drawing.Color]::FromArgb(222, 226, 232)
    $body.Font        = New-Object System.Drawing.Font('Microsoft YaHei UI', 9.5)
    $body.Location    = New-Object System.Drawing.Point(12, 12)
    $body.Size        = New-Object System.Drawing.Size(328, 134)
    $card.Controls.Add($body)

    $status = New-Object System.Windows.Forms.Label
    $status.AutoSize  = $false
    $status.BackColor = $script:bg
    $status.ForeColor = $script:textMuted
    $status.Font      = New-Object System.Drawing.Font('Microsoft YaHei UI', 9)
    $status.Location  = New-Object System.Drawing.Point(20, 250)
    $status.Size      = New-Object System.Drawing.Size(352, 18)

    $btnHost = New-Object System.Windows.Forms.Panel
    $btnHost.Location  = New-Object System.Drawing.Point(20, 278)
    $btnHost.Size      = New-Object System.Drawing.Size(352, 40)
    $btnHost.BackColor = $script:bg

    $f.Controls.Add($title)
    $f.Controls.Add($sub)
    $f.Controls.Add($card)
    $f.Controls.Add($status)
    $f.Controls.Add($btnHost)

    $f.add_KeyDown({ param($s, $e) if ($e.KeyCode -eq 'Escape') { Close-UpdateDialog } })

    $script:udlg = @{ Form = $f; Body = $body; Status = $status; Title = $title; Sub = $sub; Host = $btnHost; Timer = $null; Poll = $null }
    Set-UpdateDialogState -Mode $Mode

    $f.Show()
    $f.BringToFront()
    $f.Activate()

    if ($Mode -eq 'checking') {
        $poll = New-Object System.Windows.Forms.Timer
        $poll.Interval = 500
        $poll.add_Tick({
            Invoke-Guard 'update-poll' {
                if (-not $script:udlg) { return }
                $start = $script:checkStart
                if (-not $start) { $start = Get-Date }
                $got = $false
                if (Test-Path -LiteralPath $script:CheckFile) {
                    try {
                        $mt = (Get-Item -LiteralPath $script:CheckFile).LastWriteTime
                        if ($mt -and $mt -ge $start.AddSeconds(-1)) { $got = $true }
                    } catch { }
                }
                $elapsed = ((Get-Date) - $start).TotalSeconds
                if (-not ($got -or $elapsed -ge 12)) { return }
                if ($script:udlg.Poll) { try { $script:udlg.Poll.Stop(); $script:udlg.Poll.Dispose() } catch { } }
                if ($got) {
                    $cc = Read-UpdateCache
                    $script:UpdCache = $cc
                    if (-not $cc) {
                        try { $o = Get-Content -LiteralPath $script:CheckFile -Raw -Encoding UTF8 | ConvertFrom-Json; if ($o -and $o.error) { $script:UpdError = [string]$o.error } } catch { }
                        Set-UpdateDialogState -Mode 'error'
                    }
                    elseif (Test-Newer ([string]$cc.version) $script:Version) { Set-UpdateDialogState -Mode 'new' }
                    else { Set-UpdateDialogState -Mode 'latest' }
                }
                else {
                    Set-UpdateDialogState -Mode 'latest'
                }
            }
        })
        $script:udlg.Poll = $poll
        $poll.Start()
    }
}

function Start-UpdateFlow {
    Invoke-Guard 'update-flow' {
        if ($script:menu.Visible) { $script:menu.Hide() }
        if ($script:popup.Visible) { Hide-Panel }
        $script:checkStart = Get-Date
        try { if (Test-Path -LiteralPath $script:CheckFile) { Remove-Item -LiteralPath $script:CheckFile -Force -ErrorAction SilentlyContinue } } catch { }
        Start-UpdateChecker
        Show-UpdateDialog -Mode 'checking'
    }
}


function Show-Menu {
    Update-MenuState
    # 缓存超过 3 小时就顺手在后台再查一次
    try {
        $stale = $true
        if ($script:UpdCache -and $script:UpdCache.ts) { $stale = ([datetime]$script:UpdCache.ts) -lt (Get-Date).AddHours(-3) }
        if ($stale) { Start-UpdateChecker }
    } catch { }
    $p = [System.Windows.Forms.Cursor]::Position
    $wa = [System.Windows.Forms.Screen]::FromPoint($p).WorkingArea
    $x = $p.X - $script:menuW + 8
    $y = $p.Y - $script:menuH - 8
    if ($x -lt $wa.Left) { $x = $wa.Left }
    if ($x + $script:menuW -gt $wa.Right) { $x = $wa.Right - $script:menuW }
    if ($y -lt $wa.Top) { $y = $p.Y + 12 }
    if ($script:popup.Visible) { Hide-Panel }
    $script:menu.Location = New-Object System.Drawing.Point($x, $y)
    $script:menu.Show()
    $script:menu.BringToFront()
    $script:prevClick = $true
    Reset-AutoHide
}

Register-Idle $script:menu

# ---------- 托盘事件 ----------
$script:ni.add_MouseClick({
    param($s, $e)
    Invoke-Guard 'tray-click' {
        if ($e.Button -eq [System.Windows.Forms.MouseButtons]::Right) { Show-Menu; return }
        if ($e.Button -eq [System.Windows.Forms.MouseButtons]::Left) {
            if ($script:popup.Visible) { Hide-Panel }
            elseif (((Get-Date) - $script:lastHide).TotalMilliseconds -gt 350) { Show-Panel; Start-Refresh }
        }
    }
})

$script:popup.add_Deactivate({
    Invoke-Guard 'popup-deactivate' {
        if (-not $script:popup.Visible) { return }
        if ((Get-Date) -lt $script:suppressHide) { return }
        if ($script:proc) { return }
        Hide-Panel
    }
})
$script:popup.add_KeyDown({
    param($s, $e)
    Invoke-Guard 'popup-keydown' {
        if ($e.KeyCode -eq 'F5') { Start-Refresh }
        elseif ($e.KeyCode -eq 'Escape') { Hide-Panel }
    }
})

# 每 0.7 秒看一次后台进程是否读完
$watch = New-Object System.Windows.Forms.Timer
$watch.Interval = 700
$watch.add_Tick({
    Invoke-Guard 'watch-tick' {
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
    }
})
$watch.Start()

# 每 20 秒：刷新 + 写心跳
$sched = New-Object System.Windows.Forms.Timer
$sched.Interval = 20000
$sched.add_Tick({
    Invoke-Guard 'sched-tick' {
        try { Set-Content -LiteralPath (Join-Path $script:root 'heartbeat.txt') -Value (Get-Date).ToString('o') -Encoding UTF8 } catch { }
        if (-not $script:proc) { Start-Refresh }
    }
})
$sched.Start()

# 每 20 秒：explorer 重启后把图标注册回来
if (-not ('Win32b.Shell' -as [type])) {
    Add-Type -MemberDefinition '[DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern IntPtr FindWindow(string lpClassName, string lpWindowName);' -Name Shell -Namespace Win32b
}
$script:shellHwnd = [Win32b.Shell]::FindWindow('Shell_TrayWnd', $null)
$trayCheck = New-Object System.Windows.Forms.Timer
$trayCheck.Interval = 20000
$trayCheck.add_Tick({
    Invoke-Guard 'tray-check' {
        $h = [Win32b.Shell]::FindWindow('Shell_TrayWnd', $null)
        if ($h -ne $script:shellHwnd) {
            Write-Log ("explorer 重启：tray hwnd {0} -> {1}，重新注册图标" -f $script:shellHwnd, $h)
            $script:shellHwnd = $h
            $script:ni.Visible = $false
            $script:ni.Visible = $true
        }
    }
})
$trayCheck.Start()

[System.Windows.Forms.Application]::add_ThreadException({
    param($s, $e)
    Write-Log ("UI 异常已拦截: " + $e.Exception.Message + " | " + $e.Exception.StackTrace)
})

$script:ctx = New-Object System.Windows.Forms.ApplicationContext
$script:ni.Icon    = Get-DeviceIcon -Kind 'none' -Pct (-1) -Charging $false -Color $script:grey
$script:ni.Visible = $true
Write-Log ("tray 启动（pid={0}，v{1}）" -f $PID, $script:Version)
try { Set-Content -LiteralPath (Join-Path $script:root 'heartbeat.txt') -Value (Get-Date).ToString('o') -Encoding UTF8 } catch { }
Invoke-Guard 'boot-import' { Import-Snapshot }
Invoke-Guard 'boot-refresh' { Start-Refresh }
Invoke-Guard 'boot-show' { Show-Panel }

# 启动 6 秒后在后台查一次版本，之后每 6 小时刷新
$script:updTimer = New-Object System.Windows.Forms.Timer
$script:updTimer.Interval = 6000
$script:updTimer.add_Tick({
    Invoke-Guard 'update-boot' {
        $script:updTimer.Interval = 21600000
        Start-UpdateChecker
    }
})
$script:updTimer.Start()

[System.Windows.Forms.Application]::Run($script:ctx)
Write-Log ("tray 退出（pid={0}，正常结束 Application.Run）" -f $PID)
