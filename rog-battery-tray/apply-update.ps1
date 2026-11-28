# 更新后重启：等旧托盘进程退出，再以隐藏窗口拉起新版本
param([int]$OldPid = 0)
$root = $PSScriptRoot
$log  = Join-Path $root 'logs\update.log'

for ($i = 0; $i -lt 80; $i++) {
    if ($OldPid -le 0) { break }
    if (-not (Get-Process -Id $OldPid -ErrorAction SilentlyContinue)) { break }
    Start-Sleep -Milliseconds 400
}
Start-Sleep -Milliseconds 600

try {
    Start-Process -FilePath 'powershell.exe' -ArgumentList @(
        '-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden',
        '-File', ('"' + (Join-Path $root 'ROG-Tray.ps1') + '"')
    ) -WindowStyle Hidden
    Add-Content -LiteralPath $log -Value ("[{0}] 更新后已拉起新版托盘" -f (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')) -Encoding UTF8
}
catch {
    Add-Content -LiteralPath $log -Value ("[{0}] 拉起失败：{1}" -f (Get-Date).ToString('yyyy-MM-dd HH:mm:ss'), $_.Exception.Message) -Encoding UTF8
}
