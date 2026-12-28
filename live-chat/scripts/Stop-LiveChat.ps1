param(
    [string]$Owner = '',
    [string]$Data = '',
    [switch]$KeepPill  # the pill calls this helper while closing itself
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'LiveChatSession.ps1')
if (-not $Owner) { $Owner = (& git rev-parse --show-toplevel 2>$null); if (-not $Owner) { $Owner = (Get-Location).Path } }
$Owner = [IO.Path]::GetFullPath("$Owner".Trim())
$pointerFile = Join-Path $env:USERPROFILE '.copilot\live-chat\active.json'
$active = if (Test-Path -LiteralPath $pointerFile) { Get-Content -LiteralPath $pointerFile -Raw | ConvertFrom-Json } else { $null }
# Do not use $data as a local: PowerShell would overwrite the public $Data parameter.
$folder = $Data
function Test-LiveChatPending([string]$Path) {  # an unfinished session or a live process that this folder owns
    $open = @{}
    foreach ($line in Get-Content -LiteralPath (Join-Path $Path 'sessions.jsonl') -ErrorAction SilentlyContinue) {
        try { $entry = $line | ConvertFrom-Json } catch { continue }
        if ($entry.event -eq 'started') { $open[$entry.id] = $true }
        elseif ($entry.event -eq 'ended') { $open.Remove($entry.id) }
    }
    if ($open.Count) { return $true }
    foreach ($role in @('speaker','worker','listener','acknowledger','pill')) {
        try { $process = Get-LiveChatOwnedProcess -Folder $Path -Role $role } catch { continue }  # a reused PID or foreign record is not this folder's process
        if ($process) { $process.Dispose(); return $true }
    }
    return $false
}
if (-not $folder -and $active -and $active.owner -and [IO.Path]::GetFullPath($active.owner) -eq $Owner) { $folder = $active.dataFolder }
if (-not $folder) {
    $root = Join-Path $Owner '.live-chat'
    $candidates = @(Get-ChildItem -LiteralPath $root -Directory -ErrorAction SilentlyContinue | Where-Object { Test-Path -LiteralPath (Join-Path $_.FullName 'sessions.jsonl') })
    if ($candidates.Count -eq 1) { $folder = $candidates[0].FullName }
    elseif (Test-Path -LiteralPath (Join-Path $root 'sessions.jsonl')) { $folder = $root }
    elseif ($candidates.Count -gt 1) {
        # Closing the window removes the pointer, so finished conversations must not block a later stop.
        $pending = @(Get-ChildItem -LiteralPath $root -Directory | Where-Object { Test-LiveChatPending $_.FullName })
        if ($pending.Count -gt 1) { throw 'More than one conversation folder has an open session or owned process. Specify -Data; no process was terminated.' }
        if (-not $pending.Count) { Write-Output 'LIVE CHAT STOPPED: no session is open and no owned process is running.'; return }
        $folder = $pending[0].FullName
    }
    else { Write-Output 'LIVE CHAT STOPPED: no recorded session or owned processes.'; return }
}
$folder = [IO.Path]::GetFullPath($folder)
if (-not (Test-Path -LiteralPath $folder -PathType Container)) { Write-Output 'LIVE CHAT STOPPED: recorded folder is already absent.'; return }
[IO.File]::WriteAllText((Join-Path $folder 'closed.flag'), 'closed')
[IO.File]::WriteAllText((Join-Path $folder 'stop.flag'), 'stop')
$mutex = Enter-LiveChatLifecycle
try {
    $failures = New-Object System.Collections.Generic.List[string]
    $roles = @('speaker','worker','listener','acknowledger')
    if (-not $KeepPill) { $roles += 'pill' }
    foreach ($role in $roles) {
        try { Stop-LiveChatOwnedProcess -Folder $folder -Role $role }
        catch { $failures.Add("$role`: $($_.Exception.Message)"); Write-Warning $failures[$failures.Count - 1] }
    }
    $now = [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ss.fffZ')
    $statusPath = Join-Path $folder 'status.json'
    $detail = if ($failures.Count) { 'Shutdown incomplete: ' + ($failures -join '; ') } else { 'The live conversation was closed.' }
    [IO.File]::WriteAllText($statusPath, (@{ state = 'stopped'; detail = $detail; updatedUtc = $now } | ConvertTo-Json), (New-Object Text.UTF8Encoding($false)))
    $sessionsFile = Join-Path $folder 'sessions.jsonl'
    $open = @{}
    if (Test-Path -LiteralPath $sessionsFile) {
        foreach ($line in Get-Content -LiteralPath $sessionsFile) {
            if (-not $line.Trim()) { continue }
            $entry = $line | ConvertFrom-Json
            if ($entry.event -eq 'started') { $open[$entry.id] = $entry }
            elseif ($entry.event -eq 'ended') { $open.Remove($entry.id) }
        }
    }
    foreach ($session in @($open.Values | Sort-Object utc)) {
        $counts = @{}
        foreach ($name in @('user_turns','assistant_turns')) {
            $path = Join-Path $folder "$name.jsonl"
            $counts[$name] = if (Test-Path -LiteralPath $path) { @(Get-Content -LiteralPath $path | Where-Object { $_.Trim() } | ForEach-Object { $_ | ConvertFrom-Json } | Where-Object { $_.utc -ge $session.utc -and $_.utc -le $now }).Count } else { 0 }
        }
        $end = @{ event = 'ended'; id = $session.id; utc = $now; userSentences = $counts.user_turns; agentCards = $counts.assistant_turns; detail = $detail }
        [IO.File]::AppendAllText($sessionsFile, ($end | ConvertTo-Json -Compress) + "`n", (New-Object Text.UTF8Encoding($false)))
        Write-Output "LIVE CHAT ENDED id=$($session.id) from $($session.utc) to $now repo=$($session.owner) chat=$($session.chat) ($($counts.user_turns) spoken sentences, $($counts.assistant_turns) agent cards; files in $folder)"
    }
    if (-not $open.Count) { Write-Output 'LIVE CHAT STOPPED: session was already ended or no start marker exists.' }
    if (-not $failures.Count -and (Test-Path -LiteralPath $pointerFile)) {
        $current = Get-Content -LiteralPath $pointerFile -Raw | ConvertFrom-Json
        if ($current.dataFolder -and [IO.Path]::GetFullPath($current.dataFolder) -eq $folder) { Remove-Item -LiteralPath $pointerFile }
    }
    if ($failures.Count) { throw $detail }
} finally { $mutex.ReleaseMutex(); $mutex.Dispose() }
