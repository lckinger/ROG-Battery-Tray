# ROG 外设电量 · 托盘版 v1.3.0
# 托盘图标：数字电量（颜色代表设备），左键开关面板，右键弹黑底圆角菜单
# 面板：3 秒无操作自动隐藏；休眠 / 未连接设备整体灰显，且不参与托盘最低电量选择
# v1.3.0：设备可改名（点名字改）、扬声器/耳机切换 + 静音、音源绑定下拉、菜单项悬停高亮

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
. (Join-Path $script:root 'ROG-Audio.ps1')

# ---------- 版本与在线更新 ----------
$script:Version     = '1.3.0'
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
$script:pillAccent   = [System.Drawing.Color]::FromArgb(167, 139, 250)
$script:pillAccentFg = [System.Drawing.Color]::FromArgb(24, 27, 32)

$script:deviceColor = @{
    keyboard = [System.Drawing.Color]::FromArgb(56, 225, 255)
    mouse    = [System.Drawing.Color]::FromArgb(167, 139, 250)
    headset  = [System.Drawing.Color]::FromArgb(74, 222, 128)
}
$script:deviceGlyph = @{ keyboard = '⌨'; mouse = '🖱'; headset = '🎧' }
$script:deviceTitle = @{ keyboard = '键 盘'; mouse = '鼠 标'; headset = '耳 机' }

# ---------- 本地设置（设备名 / 音源绑定） ----------
$script:settingsPath = Join-Path $script:root 'settings.json'
$script:settings = @{ names = @{}; speakerId = ''; headsetId = '' }
$script:dialogOpen = $false
$script:comboBusy  = $false

function Load-Settings {
    try {
        if (-not (Test-Path -LiteralPath $script:settingsPath)) { return }
        $raw = [IO.File]::ReadAllText($script:settingsPath, [Text.Encoding]::UTF8)
        if (-not $raw.Trim()) { return }
        $o = $raw | ConvertFrom-Json
        $s = @{ names = @{}; speakerId = ''; headsetId = '' }
        if ($o.names) {
            foreach ($k in @('keyboard', 'mouse', 'headset')) {
                $v = [string]$o.names.$k
                if ($v) { $s.names[$k] = $v }
            }
        }
        if ($o.speakerId) { $s.speakerId = [string]$o.speakerId }
        if ($o.headsetId) { $s.headsetId = [string]$o.headsetId }
        $script:settings = $s
    }
    catch { Write-Log ('设置读取失败：' + $_.Exception.Message) }
}

function Save-Settings {
    try {
        $o = [ordered]@{ names = [ordered]@{}; speakerId = $script:settings.speakerId; headsetId = $script:settings.headsetId }
        foreach ($k in @('keyboard', 'mouse', 'headset')) {
            $o.names[$k] = [string]$script:settings.names[$k]
        }
        $json = $o | ConvertTo-Json -Depth 4
        [IO.File]::WriteAllText($script:settingsPath, $json, (New-Object Text.UTF8Encoding($false)))
    }
    catch { Write-Log ('设置写入失败：' + $_.Exception.Message) }
}

function Get-DeviceDisplayName {
    param([string]$Kind)
    $n = [string]$script:settings.names[$Kind]
    if ($n) { return $n }
    return $script:deviceTitle[$Kind]
}

Load-Settings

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
$script:H = 356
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
$script:hint.Text      = '3 秒无操作自动收起 · 点设备名可改名'
$script:hint.ForeColor = [System.Drawing.Color]::FromArgb(110, 126, 144)
$script:hint.BackColor = $script:bg
$script:hint.Font      = New-Object System.Drawing.Font('Microsoft YaHei UI', 8)
$script:hint.AutoSize  = $false
$script:hint.Location  = New-Object System.Drawing.Point(16, 332)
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
    $name.AutoEllipsis = $true
    $name.Cursor    = [System.Windows.Forms.Cursors]::Hand
    $name.Location  = New-Object System.Drawing.Point(48, 9)
    $name.Size      = New-Object System.Drawing.Size(150, 26)
    $name.Tag       = $Kind
    $name.add_Click({ param($s, $e) Invoke-Guard 'rename-click' { Show-RenameDialog ([string]$s.Tag) } })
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

# ---------- 音频控制（扬声器 / 耳机切换、静音；音源选择在右键菜单里） ----------
$script:audioUi     = @()
$script:audioList   = @()
$script:audioAccent = [System.Drawing.Color]::FromArgb(74, 222, 128)
$script:segBg       = [System.Drawing.Color]::FromArgb(62, 64, 70)
$script:segActive   = [System.Drawing.Color]::FromArgb(82, 85, 93)
$script:segIcon     = [System.Drawing.Color]::FromArgb(120, 125, 134)
$script:pickDlg     = $null
$script:iconFont    = 'Segoe MDL2 Assets'

function New-Segment {
    param($Parent, [string]$Key, [int]$X, [int]$Y, [int]$W, [int]$H, [int]$Glyph, [string]$Text, [scriptblock]$OnClick)

    $panel = New-Object System.Windows.Forms.Panel
    $panel.Location  = New-Object System.Drawing.Point($X, $Y)
    $panel.Size      = New-Object System.Drawing.Size($W, $H)
    $panel.BackColor = $script:segBg
    $panel.Region    = New-RoundedRegion -W $W -H $H -R 9
    $panel.Cursor    = [System.Windows.Forms.Cursors]::Hand

    $fnt = New-Object System.Drawing.Font('Microsoft YaHei UI', 9.5)
    $tw  = [System.Windows.Forms.TextRenderer]::MeasureText($Text, $fnt).Width
    $gw  = 18
    $gap = 6
    $sx  = [int](($W - ($gw + $gap + $tw)) / 2)
    if ($sx -lt 6) { $sx = 6 }

    $ico = New-Object System.Windows.Forms.Label
    $ico.Text      = [string][char]$Glyph
    $ico.Font      = New-Object System.Drawing.Font($script:iconFont, 10)
    $ico.ForeColor = $script:segIcon
    $ico.BackColor = $script:segBg
    $ico.AutoSize  = $false
    $ico.TextAlign = 'MiddleCenter'
    $ico.Location  = New-Object System.Drawing.Point($sx, 0)
    $ico.Size      = New-Object System.Drawing.Size($gw, $H)
    $ico.Cursor    = [System.Windows.Forms.Cursors]::Hand
    $panel.Controls.Add($ico)

    $lbl = New-Object System.Windows.Forms.Label
    $lbl.Text      = $Text
    $lbl.Font      = $fnt
    $lbl.ForeColor = $script:textMuted
    $lbl.BackColor = $script:segBg
    $lbl.AutoSize  = $false
    $lbl.TextAlign = 'MiddleLeft'
    $lbl.Location  = New-Object System.Drawing.Point(($sx + $gw + $gap), 0)
    $lbl.Size      = New-Object System.Drawing.Size(($tw + 8), $H)
    $lbl.Cursor    = [System.Windows.Forms.Cursors]::Hand
    $panel.Controls.Add($lbl)

    $bar = New-Object System.Windows.Forms.Panel
    $bar.Location  = New-Object System.Drawing.Point([int](($W - 26) / 2), ($H - 6))
    $bar.Size      = New-Object System.Drawing.Size(26, 2)
    $bar.BackColor = $script:segBg
    $panel.Controls.Add($bar)
    $bar.BringToFront()

    $st = @{ Panel = $panel; Ico = $ico; Label = $lbl; Bar = $bar; Key = $Key; Active = $false; OnClick = $OnClick }
    foreach ($c in @($panel, $ico, $lbl, $bar)) { $c.Tag = $st }

    $enter = {
        param($s, $e)
        $st = $s.Tag
        if ($st.Active) { return }
        $c = $script:segActive
        foreach ($x in @($st.Panel, $st.Ico, $st.Label, $st.Bar)) { $x.BackColor = $c }
        $st.Label.ForeColor = [System.Drawing.Color]::FromArgb(214, 219, 226)
    }
    $leave = {
        param($s, $e)
        $st = $s.Tag
        if ($st.Active) { return }
        $p = [System.Windows.Forms.Cursor]::Position
        $r = New-Object System.Drawing.Rectangle($st.Panel.PointToScreen([System.Drawing.Point]::Empty), $st.Panel.Size)
        if ($r.Contains($p)) { return }
        foreach ($x in @($st.Panel, $st.Ico, $st.Label, $st.Bar)) { $x.BackColor = $script:segBg }
        $st.Label.ForeColor = $script:textMuted
        $st.Ico.ForeColor = $script:segIcon
    }
    $click = {
        param($s, $e)
        Invoke-Guard 'seg-click' {
            $st = $s.Tag
            Reset-AutoHide
            if ($st.OnClick) { & $st.OnClick }
        }
    }
    foreach ($c in @($panel, $ico, $lbl, $bar)) {
        $c.add_MouseEnter($enter); $c.add_MouseLeave($leave); $c.add_Click($click)
    }

    $Parent.Controls.Add($panel)
    $script:audioUi += $st
    return $st
}

function Set-SegmentState {
    param($St, [bool]$On)
    if (-not $St) { return }
    $St.Active = $On
    $bg = if ($On) { $script:segActive } else { $script:segBg }
    foreach ($c in @($St.Panel, $St.Ico, $St.Label, $St.Bar)) { $c.BackColor = $bg }
    $St.Label.ForeColor = if ($On) { [System.Drawing.Color]::FromArgb(242, 245, 249) } else { $script:textMuted }
    $St.Ico.ForeColor   = if ($On) { $script:audioAccent } else { $script:segIcon }
    $St.Bar.BackColor   = if ($On) { $script:audioAccent } else { $bg }
}

function Update-AudioUi {
    Invoke-Guard 'audio-ui' {
        $segS = $script:audioUi | Where-Object { $_.Key -eq 'speaker' } | Select-Object -First 1
        $segH = $script:audioUi | Where-Object { $_.Key -eq 'headset' } | Select-Object -First 1
        $mut  = $script:audioUi | Where-Object { $_.Key -eq 'mute' } | Select-Object -First 1
        if (-not $segS) { return }
        if ($script:audioAsync -and -not $script:audioAsync.IsCompleted) { return }
        $def = Get-AudioDefaultId
        $spk = [string]$script:settings.speakerId
        $hd  = [string]$script:settings.headsetId
        Set-SegmentState $segS ($def -and $def -eq $spk)
        Set-SegmentState $segH ($def -and $def -eq $hd)

        if ($mut) {
            $m = Get-AudioMuteState $def
            if ($m -eq 1) {
                $mut.Label.Text      = [string][char]0xE74F
                $mut.Label.ForeColor = $script:red
            }
            else {
                $mut.Label.Text      = [string][char]0xE767
                $mut.Label.ForeColor = [System.Drawing.Color]::FromArgb(206, 211, 219)
            }
        }
    }
}

# 后台跑 COM 切换，界面不阻塞
$script:audioRs    = $null
$script:audioPs    = $null
$script:audioAsync = $null
$script:audioBusyId = ''
$script:audioBusyLabel = ''

function Start-AudioSwitchJob {
    param([string]$Id)
    try {
        if (-not $script:audioRs) {
            $script:audioRs = [runspacefactory]::CreateRunspace()
            $script:audioRs.ApartmentState = 'MTA'
            $script:audioRs.ThreadOptions = 'ReuseThread'
            $script:audioRs.Open()
        }
    }
    catch { return $false }
    if ($script:audioAsync -and -not $script:audioAsync.IsCompleted) { return $true }
    try { if ($script:audioPs) { $script:audioPs.Dispose() } } catch { }
    $ps = [powershell]::Create()
    $ps.Runspace = $script:audioRs
    [void]$ps.AddScript({
        param([string]$TargetId)
        try {
            $api = $null
            foreach ($a in [AppDomain]::CurrentDomain.GetAssemblies()) {
                try { $tp = $a.GetType('RogAudio.Api'); if ($tp) { $api = $tp; break } } catch { }
            }
            if (-not $api) { return -4 }
            if ($api::GetDeviceState($TargetId) -le 0) { return -2 }
            return $api::SetDefault($TargetId)
        }
        catch { return ('ERR ' + $_.Exception.Message) }
    }).AddArgument($Id)
    $script:audioPs = $ps
    $script:audioAsync = $ps.BeginInvoke()
    return $true
}

function Switch-AudioOutput {
    param([string]$Key)
    $id = ''
    if ($Key -eq 'speaker') { $id = [string]$script:settings.speakerId } else { $id = [string]$script:settings.headsetId }
    if (-not $id) { return }
    # 先立刻点亮选中段，视觉零延迟
    $segS = $script:audioUi | Where-Object { $_.Key -eq 'speaker' } | Select-Object -First 1
    $segH = $script:audioUi | Where-Object { $_.Key -eq 'headset' } | Select-Object -First 1
    Set-SegmentState $segS ($Key -eq 'speaker')
    Set-SegmentState $segH ($Key -eq 'headset')
    $script:audioBusyId = $id
    $script:audioBusyLabel = if ($Key -eq 'speaker') { '扬声器' } else { '耳机' }
    if (-not (Start-AudioSwitchJob $id)) { Write-Log '音频切换线程不可用，回退同步切换'; [void](Set-AudioDefault $id); Update-AudioUi; return }
    $script:audioPoll.Start()
}

function Toggle-AudioMute {
    $def = Get-AudioDefaultId
    if (-not $def) { return }
    $m = Get-AudioMuteState $def
    $to = ($m -ne 1)
    if (Set-AudioMuteState $def $to) { Write-Log ("静音 -> {0}" -f $to) }
    Update-AudioUi
}

$script:audioPoll = New-Object System.Windows.Forms.Timer
$script:audioPoll.Interval = 80
$script:audioPoll.add_Tick({
    Invoke-Guard 'audio-poll' {
        if (-not $script:audioAsync) { $script:audioPoll.Stop(); return }
        if (-not $script:audioAsync.IsCompleted) { return }
        $script:audioPoll.Stop()
        $hr = -3
        $col = $null
        $rv = $null
        try { $col = @($script:audioPs.EndInvoke($script:audioAsync)) } catch { Write-Log ("EndInvoke 异常：" + $_.Exception.Message); $col = $null }
        if ($col) { $rv = $col[$col.Count - 1] }
        if ($rv -is [string]) { Write-Log ("音频后台异常：" + $rv); $hr = -3 } else { try { $hr = [int]$rv } catch { $hr = -3 } }
        $script:audioAsync = $null
        $id = [string]$script:audioBusyId
        $label = if ($script:audioBusyLabel) { $script:audioBusyLabel } else { '扬声器' }
        $name = ''
        foreach ($d in @($script:audioList)) { if ($d.Id -eq $id) { $name = [string]$d.Name; break } }
        if ($hr -eq 0) {
            if ($name) { Write-Log ("音频切到 {0}：{1}" -f $label, $name) } else { Write-Log ("音频切到 {0}" -f $label) }
        }
        else { Write-Log ("音频切换失败（hr={0}）" -f $hr) }
        Update-AudioUi
    }
})

# 自动绑定：耳机位优先找 ROG 棱镜，扬声器位用当前默认或另一台
function Sync-AudioSettings {
    Invoke-Guard 'audio-sync' {
        $list = @(Get-AudioDeviceList)
        $script:audioList = $list
        $ids = @($list | ForEach-Object { $_.Id })
        $spk = [string]$script:settings.speakerId
        $hd  = [string]$script:settings.headsetId

        if ($hd -and ($ids -notcontains $hd)) { $hd = '' }
        if ($spk -and ($ids -notcontains $spk)) { $spk = '' }

        if (-not $hd) {
            foreach ($d in $list) { if ($d.Name -match 'DELTA|ROG|棱镜') { $hd = $d.Id; break } }
        }
        if (-not $spk) {
            $def = Get-AudioDefaultId
            if ($def -and $def -ne $hd) { $spk = $def }
            else { foreach ($d in $list) { if ($d.Id -ne $hd) { $spk = $d.Id; break } } }
        }
        $changed = ($spk -ne [string]$script:settings.speakerId) -or ($hd -ne [string]$script:settings.headsetId)
        $script:settings.speakerId = $spk
        $script:settings.headsetId = $hd
        if ($changed) { Save-Settings }
        Update-AudioUi
    }
}

function Close-AudioPicker {
    if ($script:pickDlg) { try { $script:pickDlg.Close() } catch { } }
    $script:pickDlg = $null
}

# 音源选择浮层：分「扬声器音源 / 耳机音源」两组，名称取系统声音设置里的自定义名
function Show-SourcePicker {
    param($AnchorRect)
    Close-AudioPicker
    Sync-AudioSettings
    $list = @($script:audioList)
    if ($list.Count -eq 0) { return }

    $W    = 330
    $rowH = 30
    $gap  = 2
    $headH = 22
    $H = 8 + $headH + ($list.Count * ($rowH + $gap)) + 8 + $headH + ($list.Count * ($rowH + $gap)) + 10

    $f = New-Object System.Windows.Forms.Form
    $f.Text            = 'ROG 音源'
    $f.FormBorderStyle = 'None'
    $f.ShowInTaskbar   = $false
    $f.TopMost         = $true
    $f.StartPosition   = 'Manual'
    $f.ClientSize      = New-Object System.Drawing.Size($W, $H)
    $f.BackColor       = $script:bg
    $f.Region          = New-RoundedRegion -W $W -H $H -R 16

    $wa = [System.Windows.Forms.Screen]::FromPoint([System.Windows.Forms.Cursor]::Position).WorkingArea
    $x = $AnchorRect.Left - $W - 8
    $y = $AnchorRect.Top + 6
    if ($x -lt $wa.Left) { $x = $AnchorRect.Right + 8 }
    if ($x + $W -gt $wa.Right) { $x = $wa.Right - $W - 4 }
    if ($y + $H -gt $wa.Bottom) { $y = $wa.Bottom - $H - 8 }
    if ($y -lt $wa.Top) { $y = $wa.Top + 4 }
    $f.Location = New-Object System.Drawing.Point($x, $y)

    $f.add_Deactivate({ Invoke-Guard 'pick-deactivate' { Close-AudioPicker } })
    $f.add_KeyDown({ param($s, $e) if ($e.KeyCode -eq 'Escape') { Close-AudioPicker } })

    $def = Get-AudioDefaultId
    $script:pickRows = @()
    $rowIndex = 0

    foreach ($grp in @(@{ Key = 'speaker'; Title = '扬声器音源' }, @{ Key = 'headset'; Title = '耳机音源' })) {
        if ($rowIndex -gt 0) { $headY = 8 + $headH + $list.Count * ($rowH + $gap) + 8 } else { $headY = 8 }
        $rowIndex++

        $h = New-Object System.Windows.Forms.Label
        $h.Text      = $grp.Title
        $h.Font      = New-Object System.Drawing.Font('Microsoft YaHei UI', 8.5)
        $h.ForeColor = [System.Drawing.Color]::FromArgb(140, 148, 160)
        $h.BackColor = $script:bg
        $h.AutoSize  = $false
        $h.TextAlign = 'MiddleLeft'
        $h.Location  = New-Object System.Drawing.Point(14, $headY)
        $h.Size      = New-Object System.Drawing.Size(200, $headH)
        $f.Controls.Add($h)

        $curId = if ($grp.Key -eq 'speaker') { [string]$script:settings.speakerId } else { [string]$script:settings.headsetId }

        for ($i = 0; $i -lt $list.Count; $i++) {
            $dev = $list[$i]
            $rowY = $headY + $headH + $i * ($rowH + $gap)

            $row = New-Object System.Windows.Forms.Panel
            $row.Location  = New-Object System.Drawing.Point(8, $rowY)
            $row.Size      = New-Object System.Drawing.Size(($W - 16), $rowH)
            $row.BackColor = $script:bg
            $row.Region    = New-RoundedRegion -W ($W - 16) -H $rowH -R 9
            $row.Cursor    = [System.Windows.Forms.Cursors]::Hand

            $on = ($dev.Id -eq $curId)
            $live = ($dev.Id -eq $def)

            $ck = New-Object System.Windows.Forms.Label
            $ck.Text      = if ($on) { [string][char]0xE73E } else { '' }
            $ck.Font      = New-Object System.Drawing.Font($script:iconFont, 9)
            $ck.ForeColor = $script:audioAccent
            $ck.BackColor = $script:bg
            $ck.AutoSize  = $false
            $ck.TextAlign = 'MiddleCenter'
            $ck.Location  = New-Object System.Drawing.Point(($W - 42), 5)
            $ck.Size      = New-Object System.Drawing.Size(18, 20)
            $row.Controls.Add($ck)

            $short = [string]$dev.Name

            $baseFg = [System.Drawing.Color]::FromArgb(168, 175, 186)

            $lbl = New-Object System.Windows.Forms.Label
            $lbl.Text      = $short
            $lbl.TextAlign = 'MiddleLeft'
            $lbl.BackColor = $script:bg
            $lbl.ForeColor = if ($on) { $script:audioAccent } else { $baseFg }
            $lbl.Font      = New-Object System.Drawing.Font('Microsoft YaHei UI', 9)
            $lbl.AutoSize  = $false
            $lbl.AutoEllipsis = $true
            $lbl.Location  = New-Object System.Drawing.Point(12, 5)
            $lbl.Size      = New-Object System.Drawing.Size(($W - 60), 20)
            $lbl.Cursor    = [System.Windows.Forms.Cursors]::Hand
            $row.Controls.Add($lbl)

            $st = @{ Row = $row; Label = $lbl; Check = $ck; Id = [string]$dev.Id; Grp = $grp.Key; BaseFg = $baseFg }
            $row.Tag = $st; $lbl.Tag = $st; $ck.Tag = $st
            $script:pickRows += $st

            $enter = {
                param($s, $e)
                $st = $s.Tag
                foreach ($c in @($st.Row, $st.Label, $st.Check)) { $c.BackColor = [System.Drawing.Color]::FromArgb(58, 60, 66) }
            }
            $leave = {
                param($s, $e)
                $st = $s.Tag
                $p = [System.Windows.Forms.Cursor]::Position
                $r = New-Object System.Drawing.Rectangle($st.Row.PointToScreen([System.Drawing.Point]::Empty), $st.Row.Size)
                if ($r.Contains($p)) { return }
                foreach ($c in @($st.Row, $st.Label, $st.Check)) { $c.BackColor = $script:bg }
            }
            $pick = {
                param($s, $e)
                Invoke-Guard 'pick-click' {
                    $st = $s.Tag
                    Set-SlotDevice $st.Grp $st.Id
                    Update-PickerRows
                }
            }
            foreach ($c in @($row, $lbl, $ck)) {
                $c.add_MouseEnter($enter); $c.add_MouseLeave($leave); $c.add_Click($pick)
            }

            $f.Controls.Add($row)
        }
    }

    $script:pickDlg = $f
    $f.Show()
    $f.BringToFront()
    $f.Activate()
}

function Set-SlotDevice {
    param([string]$Key, [string]$Id)
    $curId = if ($Key -eq 'speaker') { [string]$script:settings.speakerId } else { [string]$script:settings.headsetId }
    $wasActive = ((Get-AudioDefaultId) -eq $curId)
    if ($Key -eq 'speaker') { $script:settings.speakerId = $Id } else { $script:settings.headsetId = $Id }
    Save-Settings
    if ($wasActive -and $Id -ne $curId) {
        $script:audioBusyId = $Id
        $script:audioBusyLabel = if ($Key -eq 'speaker') { '扬声器' } else { '耳机' }
        if (-not (Start-AudioSwitchJob $Id)) { [void](Set-AudioDefault $Id); Update-AudioUi }
        else { $script:audioPoll.Start() }
    }
    $nm = ''
    foreach ($d in @($script:audioList)) { if ($d.Id -eq $Id) { $nm = [string]$d.Name; break } }
    Write-Log ("音源绑定 {0} -> {1}" -f $Key, $nm)
}

# 勾选状态就地刷新，浮层不关闭
function Update-PickerRows {
    Invoke-Guard 'pick-refresh' {
        if (-not $script:pickRows) { return }
        foreach ($st in $script:pickRows) {
            $bound = if ($st.Grp -eq 'speaker') { [string]$script:settings.speakerId } else { [string]$script:settings.headsetId }
            $on = ($st.Id -eq $bound)
            try {
                $st.Check.Text = if ($on) { [string][char]0xE73E } else { '' }
                $st.Label.ForeColor = if ($on) { $script:audioAccent } else { $st.BaseFg }
            }
            catch { }
        }
    }
}

# 分段控件容器
$script:segHost = New-Object System.Windows.Forms.Panel
$script:segHost.Location  = New-Object System.Drawing.Point(16, 290)
$script:segHost.Size      = New-Object System.Drawing.Size(260, 36)
$script:segHost.BackColor = $script:segBg
$script:segHost.Region    = New-RoundedRegion -W 260 -H 36 -R 12
$script:popup.Controls.Add($script:segHost)

New-Segment -Parent $script:segHost -Key 'speaker' -X 4   -Y 4 -W 124 -H 28 -Glyph 0xE767 -Text '扬声器' -OnClick { Switch-AudioOutput 'speaker' } | Out-Null
New-Segment -Parent $script:segHost -Key 'headset' -X 132 -Y 4 -W 124 -H 28 -Glyph 0xE7F6 -Text '耳机'   -OnClick { Switch-AudioOutput 'headset' } | Out-Null

# 静音/解除静音：独立圆形图标按钮
$script:muteBtn = New-Object System.Windows.Forms.Panel
$script:muteBtn.Location  = New-Object System.Drawing.Point(284, 290)
$script:muteBtn.Size      = New-Object System.Drawing.Size(36, 36)
$script:muteBtn.BackColor = $script:cardBg
$script:muteBtn.Region    = New-RoundedRegion -W 36 -H 36 -R 18
$script:muteBtn.Cursor    = [System.Windows.Forms.Cursors]::Hand

$muteIcon = New-Object System.Windows.Forms.Label
$muteIcon.Text      = [string][char]0xE767
$muteIcon.Font      = New-Object System.Drawing.Font($script:iconFont, 13)
$muteIcon.ForeColor = [System.Drawing.Color]::FromArgb(206, 211, 219)
$muteIcon.BackColor = $script:cardBg
$muteIcon.Dock      = 'Fill'
$muteIcon.TextAlign = 'MiddleCenter'
$muteIcon.Cursor    = [System.Windows.Forms.Cursors]::Hand
$script:muteBtn.Controls.Add($muteIcon)
$script:popup.Controls.Add($script:muteBtn)

$script:audioUi += @{ Panel = $script:muteBtn; Label = $muteIcon; Key = 'mute'; Active = $false }
$script:muteBtn.Tag = $script:audioUi[-1]; $muteIcon.Tag = $script:audioUi[-1]

$mEnter = {
    param($s, $e)
    $st = $s.Tag
    $st.Panel.BackColor = [System.Drawing.Color]::FromArgb(66, 68, 73)
    $st.Label.BackColor = [System.Drawing.Color]::FromArgb(66, 68, 73)
}
$mLeave = {
    param($s, $e)
    $st = $s.Tag
    $p = [System.Windows.Forms.Cursor]::Position
    $r = New-Object System.Drawing.Rectangle($st.Panel.PointToScreen([System.Drawing.Point]::Empty), $st.Panel.Size)
    if ($r.Contains($p)) { return }
    $st.Panel.BackColor = $script:cardBg
    $st.Label.BackColor = $script:cardBg
}
$mClick = {
    param($s, $e)
    Invoke-Guard 'mute-click' { Reset-AutoHide; Toggle-AudioMute }
}
foreach ($c in @($script:muteBtn, $muteIcon)) {
    $c.add_MouseEnter($mEnter); $c.add_MouseLeave($mLeave); $c.add_Click($mClick)
}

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
        $r.Name.Text       = Get-DeviceDisplayName $dev.kind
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
        $nm = (Get-DeviceDisplayName $low.kind) -replace ' ', ''
        if ($nm.Length -gt 20) { $nm = $nm.Substring(0, 20) }
        $script:ni.Text = "$nm $($low.percent)%$chargeText"
    }
    else {
        $script:ni.Icon = Get-DeviceIcon -Kind 'none' -Pct (-1) -Charging $false -Color $script:grey
        $script:ni.Text = 'ROG 外设电量 · 设备未连接'
    }
    $script:popup.Refresh()
}

# ---------- 重命名设备（点面板里的设备名打开） ----------
$script:renameDlg = $null

function Show-RenameDialog {
    param([string]$Kind)
    if (-not $script:deviceTitle.ContainsKey($Kind)) { return }
    if ($script:renameDlg) { try { $script:renameDlg.Close() } catch { } ; $script:renameDlg = $null }

    $W = 300; $H = 176
    $f = New-Object System.Windows.Forms.Form
    $f.Text            = 'ROG 改名'
    $f.FormBorderStyle = 'None'
    $f.ShowInTaskbar   = $false
    $f.TopMost         = $true
    $f.StartPosition   = 'Manual'
    $f.ClientSize      = New-Object System.Drawing.Size($W, $H)
    $f.BackColor       = $script:bg
    $f.Region          = New-RoundedRegion -W $W -H $H -R 18

    $wa = [System.Windows.Forms.Screen]::PrimaryScreen.WorkingArea
    $f.Location = New-Object System.Drawing.Point([int](($wa.Left + $wa.Right - $W) / 2), [int](($wa.Top + $wa.Bottom - $H) / 2))

    $title = New-Object System.Windows.Forms.Label
    $title.Text      = '重命名 · ' + $script:deviceTitle[$Kind]
    $title.ForeColor = $script:textMain
    $title.BackColor = $script:bg
    $title.Font      = New-Object System.Drawing.Font('Microsoft YaHei UI', 11.5, [System.Drawing.FontStyle]::Bold)
    $title.AutoSize  = $false
    $title.Location  = New-Object System.Drawing.Point(20, 16)
    $title.Size      = New-Object System.Drawing.Size(260, 26)

    $card = New-Object System.Windows.Forms.Panel
    $card.Location  = New-Object System.Drawing.Point(20, 52)
    $card.Size      = New-Object System.Drawing.Size(260, 34)
    $card.BackColor = $script:cardBg
    $card.Region    = New-RoundedRegion -W 260 -H 34 -R 10

    $box = New-Object System.Windows.Forms.TextBox
    $box.BorderStyle = 'None'
    $box.BackColor   = $script:cardBg
    $box.ForeColor   = $script:textMain
    $box.Font        = New-Object System.Drawing.Font('Microsoft YaHei UI', 10.5)
    $box.Location    = New-Object System.Drawing.Point(10, 7)
    $box.Size        = New-Object System.Drawing.Size(240, 22)
    $box.MaxLength   = 20
    $cur = [string]$script:settings.names[$Kind]
    if (-not $cur) { $cur = $script:deviceTitle[$Kind] }
    $box.Text = $cur
    $card.Controls.Add($box)

    $tip = New-Object System.Windows.Forms.Label
    $tip.Text      = '留空或填回默认名即恢复「' + $script:deviceTitle[$Kind] + '」，最多 20 字'
    $tip.ForeColor = [System.Drawing.Color]::FromArgb(120, 126, 136)
    $tip.BackColor = $script:bg
    $tip.Font      = New-Object System.Drawing.Font('Microsoft YaHei UI', 8)
    $tip.AutoSize  = $false
    $tip.Location  = New-Object System.Drawing.Point(20, 92)
    $tip.Size      = New-Object System.Drawing.Size(260, 16)

    $host2 = New-Object System.Windows.Forms.Panel
    $host2.Location  = New-Object System.Drawing.Point(20, 120)
    $host2.Size      = New-Object System.Drawing.Size(260, 36)
    $host2.BackColor = $script:bg

    $f.Controls.Add($title)
    $f.Controls.Add($card)
    $f.Controls.Add($tip)
    $f.Controls.Add($host2)

    $save = {
        Invoke-Guard 'rename-save' {
            $ctx = $script:renameContext
            if (-not $ctx) { return }
            $v = ([string]$ctx.Box.Text).Trim()
            if ($v.Length -gt 20) { $v = $v.Substring(0, 20) }
            $defName = $script:deviceTitle[$ctx.Kind]
            if ($v -eq $defName -or $v -eq ($defName -replace ' ', '')) { $v = '' }
            if ($v) { $script:settings.names[$ctx.Kind] = $v }
            else { $script:settings.names.Remove($ctx.Kind) }
            Save-Settings
            $r = $script:rows[$ctx.Kind]
            if ($r) { $r.Name.Text = Get-DeviceDisplayName $ctx.Kind }
            if ($script:lastData) { Apply-Data $script:lastData }
            try { $ctx.Form.Close() } catch { }
            $script:renameDlg = $null
            $script:dialogOpen = $false
            Reset-AutoHide
        }
    }

    $script:renameContext = @{ Form = $f; Box = $box; Kind = $Kind; Save = $save }

    New-UiButton -Parent $host2 -X 0 -Y 0 -W 88 -H 36 -Text '恢复默认' -BgColor $script:cardBg -FgColor $script:textMuted -FontSize 9.5 -OnClick {
        $ctx = $script:renameContext
        if ($ctx) {
            $ctx.Box.Text = ($script:deviceTitle[$ctx.Kind] -replace ' ', '')
            & $ctx.Save
        }
    } | Out-Null

    New-UiButton -Parent $host2 -X 102 -Y 0 -W 72 -H 36 -Text '取消' -BgColor $script:cardBg -FgColor $script:textMain -FontSize 9.5 -OnClick {
        try { $script:renameContext.Form.Close() } catch { }
        $script:renameDlg = $null
        $script:dialogOpen = $false
        Reset-AutoHide
    } | Out-Null

    New-UiButton -Parent $host2 -X 186 -Y 0 -W 74 -H 36 -Text '保存' -BgColor $script:pillAccent -FgColor $script:pillAccentFg -FontSize 9.5 -Bold $true -OnClick { & $script:renameContext.Save } | Out-Null

    $box.add_KeyDown({
        param($s, $e)
        if ($e.KeyCode -eq 'Enter') { $e.SuppressKeyPress = $true; Invoke-Guard 'rename-enter' { & $script:renameContext.Save } }
    })
    $f.add_KeyDown({
        param($s, $e)
        if ($e.KeyCode -eq 'Escape') { try { $script:renameContext.Form.Close() } catch { }; $script:renameDlg = $null; $script:dialogOpen = $false; Reset-AutoHide }
    })
    $f.add_FormClosed({
        Invoke-Guard 'rename-closed' { $script:renameDlg = $null; $script:dialogOpen = $false }
    })

    $script:renameDlg = $f
    $script:dialogOpen = $true
    try { $script:autoHide.Stop() } catch { }
    $f.Show()
    $f.BringToFront()
    $f.Activate()
    $box.Focus()
    $box.SelectionStart = $box.Text.Length
}

# ---------- 面板显隐 + 3 秒自动收起（面板与右键菜单共用） ----------
$script:autoHide = New-Object System.Windows.Forms.Timer
$script:autoHide.Interval = 3000
$script:autoHide.add_Tick({
    Invoke-Guard 'autohide' {
        $script:autoHide.Stop()
        if ($script:dialogOpen -or $script:comboOpen) { return }
        $mp = [System.Windows.Forms.Cursor]::Position
        if ($script:menu.Visible) {
            $inside = $false
            try { if ($script:menu.Bounds.Contains($mp)) { $inside = $true } } catch { }
            try { if ($script:pickDlg -and $script:pickDlg.Bounds.Contains($mp)) { $inside = $true } } catch { }
            if ($inside) { $script:autoHide.Start(); return }
            Hide-Menu
        }
        if ($script:popup.Visible) {
            $insideP = $false
            try { if ($script:popup.Bounds.Contains($mp)) { $insideP = $true } } catch { }
            if ($insideP) { $script:autoHide.Start(); return }
            Hide-Panel
        }
    }
})

function Hide-Menu {
    try { if ($script:pickDlg) { Close-AudioPicker } } catch { }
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
$script:clickWatch.Interval = 40
$script:clickWatch.add_Tick({
    Invoke-Guard 'clickwatch' {
        $menuOn  = $script:menu.Visible
        $panelOn = $script:popup.Visible
        if (-not $menuOn -and -not $panelOn) { $script:prevClick = $false; return }
        if ($script:suppressHide -and (Get-Date) -lt $script:suppressHide) { $script:prevClick = $false; return }
        $p = [System.Windows.Forms.Cursor]::Position
        $inAny = $false
        if ($menuOn) { try { if ($script:menu.Bounds.Contains($p)) { $inAny = $true } } catch { } }
        if ($panelOn) { try { if ($script:popup.Bounds.Contains($p)) { $inAny = $true } } catch { } }
        if ($script:pickDlg) { try { if ($script:pickDlg.Bounds.Contains($p)) { $inAny = $true } } catch { } }
        if ($script:dialogOpen) { $inAny = $true }
        if ($inAny) { $script:prevClick = $false; return }
        $down = ([Win32.MouseState]::GetAsyncKeyState(0x01) -band 0x8000) -ne 0
        if (-not $down) { $down = ([Win32.MouseState]::GetAsyncKeyState(0x02) -band 0x8000) -ne 0 }
        if ($down -and -not $script:prevClick) {
            if ($menuOn) { Hide-Menu }
            if ($panelOn -and -not $script:dialogOpen) { Hide-Panel }
        }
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
    $script:suppressHide = (Get-Date).AddMilliseconds(300)
    try { [Win32.Foreground]::SetForegroundWindow($script:popup.Handle) | Out-Null } catch { }
    $script:popup.Activate()
    $script:popup.Refresh()
    Invoke-Guard 'audio-sync' { Sync-AudioSettings }
    Reset-AutoHide
}

function Hide-Panel {
    $script:lastHide = Get-Date
    $script:autoHide.Stop()
    try { if ($script:pickDlg) { Close-AudioPicker } } catch { }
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
$script:menuH = 252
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
    Invoke-Guard 'menu-deactivate' { if ($script:pickDlg) { return }; if ($script:menu.Visible) { $script:menu.Hide() } }
})

function Exit-App {
    Write-Log 'menu: exit'
    try { Set-Content -LiteralPath (Join-Path $script:root 'quit.marker') -Value (Get-Date).ToString('o') -Encoding UTF8 } catch { }
    try { Close-UpdateDialog } catch { }
    try { $script:ni.Visible = $false; $script:ni.Dispose() } catch { }
    foreach ($t in @($script:watch, $script:sched, $script:trayCheck, $script:autoHide, $script:clickWatch, $script:updTimer, $script:audioPoll)) { try { if ($t) { $t.Stop() } } catch { } }
    $script:ctx.ExitThread()
}

$script:menuItems = @(
    @{ Text = '显示面板'; Run = { Show-Panel } },
    @{ Text = '立即刷新'; Run = { Start-Refresh; Show-Panel } },
    @{ Text = '检查更新'; Key = 'update'; Run = { Start-UpdateFlow } },
    @{ Text = '音源选择'; Key = 'audio'; Run = { Show-SourcePicker $script:lastMenuBounds } },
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
            $script:lastMenuBounds = $script:menu.Bounds
            if ($script:menuItems[$i].Key -ne 'audio') { $script:menu.Hide() }
            & $script:menuItems[$i].Run
        }
    }
    $itemPanel.add_Click($click)
    $itemLabel.add_Click($click)

    # 鼠标悬停：整行变亮（圆角底），移出恢复，红点不受影响
    $hoverOn = {
        param($s, $e)
        $pp = $s
        if ($s.Parent -and $s.Parent -is [System.Windows.Forms.Panel]) { $pp = $s.Parent }
        if (-not $pp -or -not $pp.Tag -or $pp.Tag -is [hashtable]) { return }
        $pp.BackColor = $script:menuHover
        foreach ($c in $pp.Controls) { if ($c -is [System.Windows.Forms.Label]) { $c.BackColor = $script:menuHover } }
        Reset-AutoHide
    }
    $hoverOff = {
        param($s, $e)
        $pp = $s
        if ($s.Parent -and $s.Parent -is [System.Windows.Forms.Panel]) { $pp = $s.Parent }
        if (-not $pp) { return }
        $p = [System.Windows.Forms.Cursor]::Position
        $r = New-Object System.Drawing.Rectangle($pp.PointToScreen([System.Drawing.Point]::Empty), $pp.Size)
        if ($r.Contains($p)) { return }
        $pp.BackColor = $script:menuBg
        foreach ($c in $pp.Controls) { if ($c -is [System.Windows.Forms.Label]) { $c.BackColor = $script:menuBg } }
    }
    $itemPanel.add_MouseEnter($hoverOn)
    $itemLabel.add_MouseEnter($hoverOn)
    $itemPanel.add_MouseLeave($hoverOff)
    $itemLabel.add_MouseLeave($hoverOff)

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
        foreach ($t in @($script:watch, $script:sched, $script:trayCheck, $script:autoHide, $script:clickWatch, $script:updTimer, $script:audioPoll)) { try { if ($t) { $t.Stop() } } catch { } }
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
        if ($script:dialogOpen -or $script:comboOpen) { return }
        if ((Get-Date) -lt $script:suppressHide) { return }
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