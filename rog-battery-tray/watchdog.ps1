# ROG 外设电量 · 看护进程（自愈）
# 由「启动 ROG 电量.bat」在开机时拉起；每 10 秒检查一次心跳文件：
#   心跳超过 90 秒没更新（崩溃 / 卡死 / 被结束）→ 结束残留实例并重启托盘程序；
#   检测到用户从托盘菜单「退出」留下的 quit.marker → 看护自己退出，彻底停掉。

$ErrorActionPreference = 'Continue'
$root    = $PSScriptRoot
$logDir  = Join-Path $root 'logs'
if (-not (Test-Path -LiteralPath $logDir)) { New-Item -ItemType Directory -Force -Path $logDir | Out-Null }
$logPath = Join-Path $logDir 'watchdog.log'

function WLog {
    param([string]$M)
    try {
        Add-Content -LiteralPath $logPath -Value ("[{0}] {1}" -f (Get-Date).ToString('yyyy-MM-dd HH:mm:ss'), $M) -Encoding UTF8
        $fi = Get-Item -LiteralPath $logPath -ErrorAction SilentlyContinue
        if ($fi -and $fi.Length -gt 200000) {
            $keep = Get-Content -LiteralPath $logPath -Encoding UTF8 -Tail 300
            Set-Content -LiteralPath $logPath -Value $keep -Encoding UTF8
        }
    } catch { }
}

$mutex = New-Object System.Threading.Mutex($false, 'ROGTrayBattery_watchdog_v1')
if (-not $mutex.WaitOne(0)) { exit }

$tray   = Join-Path $root 'ROG-Tray.ps1'
$beat   = Join-Path $root 'heartbeat.txt'
$marker = Join-Path $root 'quit.marker'

WLog ("看护启动（pid={0}）" -f $PID)

function Get-TrayPids {
    try {
        return @(Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -ErrorAction SilentlyContinue |
                 Where-Object { $_.CommandLine -and $_.CommandLine -match 'ROG-Tray\.ps1' } |
                 Select-Object -ExpandProperty ProcessId)
    } catch { return @() }
}

function Test-TrayAlive {
    if (@(Get-TrayPids).Count -eq 0) { return $false }
    if (-not (Test-Path -LiteralPath $beat)) { return $false }
    try {
        $age = ((Get-Date) - (Get-Item -LiteralPath $beat).LastWriteTime).TotalSeconds
        return ($age -lt 90)
    } catch { return $false }
}

function Start-Tray {
    try {
        Start-Process -FilePath 'powershell.exe' -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-File', ('"' + $tray + '"')) -WindowStyle Hidden
        WLog '已拉起托盘程序'
    } catch { WLog ("拉起失败：" + $_.Exception.Message) }
}

function Stop-HungTray {
    try {
        foreach ($p in (Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -ErrorAction SilentlyContinue)) {
            if ($p.CommandLine -and $p.CommandLine -match 'ROG-Tray\.ps1') {
                WLog ("结束无心跳实例 pid={0}" -f $p.ProcessId)
                try { Stop-Process -Id $p.ProcessId -Force -ErrorAction SilentlyContinue } catch { }
            }
        }
    } catch { }
}

if (-not (Test-TrayAlive)) { WLog '首轮没有心跳，直接拉起'; Start-Tray; Start-Sleep -Seconds 12 }

while ($true) {
    try {
        if (Test-Path -LiteralPath $marker) {
            $age = 9999
            try { $age = ((Get-Date) - (Get-Item -LiteralPath $marker).LastWriteTime).TotalSeconds } catch { }
            Remove-Item -LiteralPath $marker -Force -ErrorAction SilentlyContinue
            if ($age -lt 60) {
                WLog '用户在托盘菜单选择「退出」，看护一并停止'
                break
            }
        }
        if (-not (Test-TrayAlive)) {
            WLog '心跳超时（>90s），判定托盘已退出或卡死，准备重启'
            Stop-HungTray
            Start-Sleep -Seconds 2
            Start-Tray
            Start-Sleep -Seconds 15
        }
    }
    catch { WLog ("ERR " + $_.Exception.Message) }
    Start-Sleep -Seconds 10
}

WLog '看护退出'
