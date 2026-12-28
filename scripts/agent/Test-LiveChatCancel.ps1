# Offline tests for waiting-card cancellation and terminal listener status results.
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
    Check 'the wait records when the agent was last seen' (Test-Path (Join-Path $folder 'agent-seen.txt'))
    $pickupPath = Join-Path $folder 'picked-up.jsonl'
    $pickups = @(Get-Content $pickupPath | ForEach-Object { $_ | ConvertFrom-Json })
    Check 'only delivered turns enter pickup order with stable IDs' ($pickups.Count -eq 2 -and $pickups[0].turnId -eq '2026-01-01T00:00:01.000Z#1' -and $pickups[1].turnId -eq '2026-01-01T00:00:03.000Z#1' -and $pickups[0].order -eq 1 -and $pickups[1].order -eq 2)

    $statusPath = Join-Path $folder 'status.json'
    [IO.File]::WriteAllText($statusPath, (@{state='idle-timeout';detail='Stopped after idle timeout.';updatedUtc=[DateTime]::UtcNow.ToString('o')} | ConvertTo-Json))
    $out = @(& $wait -NoWait -Folder $folder)
    Check 'idle timeout returns an explicit stopped result' (($out -join '') -like 'LIVE CHAT STOPPED: Stopped after idle timeout.*')
    [IO.File]::WriteAllText($statusPath, (@{state='worker-failed';detail='Worker exited unexpectedly.';updatedUtc=[DateTime]::UtcNow.ToString('o')} | ConvertTo-Json))
    $out = @(& $wait -NoWait -Folder $folder)
    Check 'worker failure returns an explicit error result' (($out -join '') -eq 'LIVE CHAT ERROR: Worker exited unexpectedly.')
    [IO.File]::WriteAllText($statusPath, (@{state='no-audio';updatedUtc=[DateTime]::UtcNow.ToString('o')} | ConvertTo-Json))
    $out = @(& $wait -NoWait -Folder $folder)
    Check 'fresh no-audio state remains recoverable' ($out.Count -eq 0)
    [IO.File]::WriteAllText($statusPath, (@{state='listening';updatedUtc=[DateTime]::UtcNow.AddSeconds(-11).ToString('o')} | ConvertTo-Json))
    $out = @(& $wait -NoWait -Folder $folder)
    Check 'stale listener heartbeat returns an explicit error' (($out -join '') -like 'LIVE CHAT ERROR: the listener stopped responding*')
    Remove-Item -LiteralPath $statusPath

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

    $retryUtc = '2026-01-02T00:00:01.000Z'
    [IO.File]::WriteAllText((Join-Path $folder 'user_turns.jsonl'), '')
    [IO.File]::WriteAllText((Join-Path $folder 'handled.txt'), '2026-01-02T00:00:00.000Z')
    Add-Turn $retryUtc 'retry after ledger append'
    $prior = [ordered]@{ turnId = $retryUtc + '#1'; turnUtc = $retryUtc; pickedUpUtc = '2026-01-02T00:00:02.000Z'; order = 7 }
    [IO.File]::WriteAllText($pickupPath, ($prior | ConvertTo-Json -Compress) + "`n")
    $out = @(& $wait -NoWait -Folder $folder)
    $pickups = @(Get-Content $pickupPath | ForEach-Object { $_ | ConvertFrom-Json })
    Check 'retry after append-before-marker reuses the existing event' ($out.Count -eq 1 -and $out[0] -eq 'retry after ledger append' -and $pickups.Count -eq 1 -and $pickups[0].turnId -eq $prior.turnId -and $pickups[0].order -eq 7 -and $pickups[0].pickedUpUtc -eq $prior.pickedUpUtc)
    Check 'retry advances the handled marker only after ledger reconciliation' (([IO.File]::ReadAllText((Join-Path $folder 'handled.txt')).Trim()) -eq $retryUtc)
    $out = @(& $wait -NoWait -Folder $folder)
    $pickups = @(Get-Content $pickupPath | ForEach-Object { $_ | ConvertFrom-Json })
    Check 'a completed retry is idempotent' ($out.Count -eq 0 -and $pickups.Count -eq 1)

    $duplicateUtc = '2026-01-02T00:00:03.000Z'
    Add-Turn $duplicateUtc 'duplicate one'
    Add-Turn $duplicateUtc 'duplicate two'
    $out = @(& $wait -NoWait -Folder $folder)
    $pickups = @(Get-Content $pickupPath | ForEach-Object { $_ | ConvertFrom-Json })
    Check 'duplicate UTC values receive stable distinct per-turn IDs' ($out.Count -eq 2 -and $pickups.Count -eq 3 -and $pickups[1].turnId -eq ($duplicateUtc + '#1') -and $pickups[2].turnId -eq ($duplicateUtc + '#2'))

    $failedUtc = '2026-01-03T00:00:01.000Z'
    [IO.File]::WriteAllText((Join-Path $folder 'user_turns.jsonl'), '')
    [IO.File]::WriteAllText((Join-Path $folder 'handled.txt'), '2026-01-03T00:00:00.000Z')
    [IO.File]::WriteAllText((Join-Path $folder 'acked.txt'), '2026-01-03T00:00:00.000Z')
    Add-Turn $failedUtc 'ledger write failure'
    [IO.File]::WriteAllText($pickupPath, ($prior | ConvertTo-Json -Compress) + "`n")
    [IO.File]::SetAttributes($pickupPath, [IO.FileAttributes]::ReadOnly)
    $failureText = ''
    $out = @()
    try { $out = @(& $wait -NoWait -Folder $folder -ErrorAction Stop) } catch { $failureText = $_.Exception.Message }
    finally { [IO.File]::SetAttributes($pickupPath, [IO.FileAttributes]::Normal) }
    Check 'pickup-ledger write failure is surfaced explicitly' ($failureText -like '*Failed to append pickup order*')
    Check 'pickup-ledger write failure leaves handled marker unchanged' (([IO.File]::ReadAllText((Join-Path $folder 'handled.txt')).Trim()) -eq '2026-01-03T00:00:00.000Z')
    Check 'pickup-ledger write failure leaves ack marker unchanged' (([IO.File]::ReadAllText((Join-Path $folder 'acked.txt')).Trim()) -eq '2026-01-03T00:00:00.000Z')
    Check 'failed pickup is not delivered or partially recorded' ($out.Count -eq 0 -and @(Get-Content $pickupPath | ForEach-Object { $_ | ConvertFrom-Json }).Count -eq 1)
} finally {
    Remove-Item -LiteralPath $folder -Recurse -Force -ErrorAction SilentlyContinue
}
if ($failures -gt 0) { Write-Host "$failures FAILED"; exit 1 }
Write-Host 'ALL PASS'
