# Offline test of the live-chat "x on a waiting card" cancel: Wait-UserTurn.ps1 must skip cancelled sentences (and still mark them handled).
# Writes only a throw-away folder under the temp folder, deleted afterwards. Usage: powershell -NoProfile -File .\scripts\agent\Test-LiveChatCancel.ps1 [-Scripts <live-chat\scripts folder>]
param([string]$Scripts = (Join-Path $PSScriptRoot '..\..\live-chat\scripts'))
$ErrorActionPreference = 'Stop'
$wait = Join-Path $Scripts 'Wait-UserTurn.ps1'
$folder = Join-Path ([IO.Path]::GetTempPath()) ('lc-cancel-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $folder | Out-Null
$failures = 0
function Check([string]$name, [bool]$ok) { if ($ok) { Write-Host "PASS  $name" } else { Write-Host "FAIL  $name"; $script:failures++ } }
function Add-Turn([string]$utc, [string]$text) { Add-Content -Path (Join-Path $folder 'user_turns.jsonl') -Value (@{ utc = $utc; text = $text } | ConvertTo-Json -Compress) }
try {
    [IO.File]::WriteAllText((Join-Path $folder 'user_turns.jsonl'), '')
    [IO.File]::WriteAllText((Join-Path $folder 'handled.txt'), '2026-01-01T00:00:00.000Z')
    Add-Turn '2026-01-01T00:00:01.000Z' 'first'
    Add-Turn '2026-01-01T00:00:02.000Z' 'second cancelled'
    Add-Turn '2026-01-01T00:00:03.000Z' 'third'
    [IO.File]::WriteAllText((Join-Path $folder 'cancelled.txt'), "2026-01-01T00:00:02.000Z`n")
    $out = @(& $wait -NoWait -Folder $folder)
    Check 'cancelled sentence is not printed' (($out -join '|') -eq 'first|third')
    Check 'marker moved past the last sentence' (([IO.File]::ReadAllText((Join-Path $folder 'handled.txt')).Trim()) -eq '2026-01-01T00:00:03.000Z')

    Add-Turn '2026-01-01T00:00:04.000Z' 'fourth cancelled'
    Add-Content -Path (Join-Path $folder 'cancelled.txt') -Value '2026-01-01T00:00:04.000Z'
    $out = @(& $wait -NoWait -Folder $folder)
    Check 'only cancelled sentences print nothing' ($out.Count -eq 0)
    Check 'cancelled sentence is still marked handled' (([IO.File]::ReadAllText((Join-Path $folder 'handled.txt')).Trim()) -eq '2026-01-01T00:00:04.000Z')

    Add-Turn '2026-01-01T00:00:05.000Z' 'fifth'
    $out = @(& $wait -NoWait -Folder $folder)
    Check 'a later sentence still arrives' (($out -join '|') -eq 'fifth')

    Add-Turn '2026-01-01T00:00:06.000Z' 'sixth cancelled'
    Add-Content -Path (Join-Path $folder 'cancelled.txt') -Value '2026-01-01T00:00:06.000Z'
    $start = Get-Date
    $out = @(& $wait -TimeoutSeconds 2 -Folder $folder)
    Check 'waiting mode keeps waiting after a cancelled sentence' ($out.Count -eq 0 -and ((Get-Date) - $start).TotalSeconds -ge 1.5)
} finally {
    Remove-Item -LiteralPath $folder -Recurse -Force -ErrorAction SilentlyContinue
}
if ($failures -gt 0) { Write-Host "$failures FAILED"; exit 1 }
Write-Host 'ALL PASS'
