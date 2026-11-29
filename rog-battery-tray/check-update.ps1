# 后台静默检查更新：读取版本清单，写入 update-check.json 供托盘程序读取
$ErrorActionPreference = 'Continue'
try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 } catch { }
$root = $PSScriptRoot
$raw  = 'https://raw.githubusercontent.com/lckinger/ROG-Battery-Tray/main/version.json'
$urls = @( ('https://gh-proxy.com/' + $raw), $raw )
$out  = Join-Path $root 'update-check.json'
$tmp  = Join-Path $root 'update-check.tmp'

$r = $null
$err = ''
foreach ($u in $urls) {
    try { $r = Invoke-RestMethod -Uri $u -TimeoutSec 15; break } catch { $r = $null; $err = $_.Exception.Message }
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
        error = ('无法连接更新服务器' + $(if ($err) { '：' + $err } else { '' }) )
    }
}

try {
    ($o | ConvertTo-Json -Depth 6 -Compress) | Set-Content -LiteralPath $tmp -Encoding UTF8
    Move-Item -LiteralPath $tmp -Destination $out -Force
} catch { }
