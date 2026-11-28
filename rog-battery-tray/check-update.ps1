# 后台静默检查更新：读取版本清单，写入 update-check.json 供托盘程序读取
$ErrorActionPreference = 'Continue'
$root = $PSScriptRoot
$raw  = 'https://raw.githubusercontent.com/lckinger/ROG-Battery-Tray/main/version.json'
$urls = @('https://gh-proxy.com/' + $raw, $raw)
$out  = Join-Path $root 'update-check.json'
$tmp  = Join-Path $root 'update-check.tmp'

$r = $null
foreach ($u in $urls) {
    try { $r = Invoke-RestMethod -Uri $u -TimeoutSec 12 -UseBasicParsing; break } catch { $r = $null }
}

if ($r -and $r.version) {
    $o = @{
        ok      = $true
        ts      = (Get-Date).ToString('o')
        version = [string]$r.version
        date    = [string]$r.date
        notes   = [string]$r.notes
        files   = @($r.files)
    }
}
else {
    $o = @{
        ok    = $false
        ts    = (Get-Date).ToString('o')
        error = '无法连接更新服务器'
    }
}

try {
    ($o | ConvertTo-Json -Depth 6 -Compress) | Set-Content -LiteralPath $tmp -Encoding UTF8
    Move-Item -LiteralPath $tmp -Destination $out -Force
} catch { }
