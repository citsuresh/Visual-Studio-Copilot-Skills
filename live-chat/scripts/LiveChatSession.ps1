# Shared live-chat lifecycle and process ownership; no microphone or speech is started here.
function Enter-LiveChatLifecycle {
    $mutex = New-Object Threading.Mutex($false, 'Global\LiveChatLifecycle')
    try { $locked = $mutex.WaitOne(10000) } catch [Threading.AbandonedMutexException] { $locked = $true }
    if (-not $locked) { $mutex.Dispose(); throw 'Live-chat lifecycle is busy; no action was taken.' }
    return $mutex
}

function Write-LiveChatProcessRecord {
    param([string]$Folder, [string]$Role, $Process)
    $record = @{ pid = $Process.Id; createdFileTime = $Process.StartTime.ToUniversalTime().ToFileTimeUtc().ToString(); folder = [IO.Path]::GetFullPath($Folder); role = $Role; sessionId = $Process.SessionId }
    $path = Join-Path $Folder "$Role-process.json"
    [IO.File]::WriteAllText($path, ($record | ConvertTo-Json -Compress), (New-Object Text.UTF8Encoding($false)))
}

function Get-LiveChatOwnedProcess {
    param([string]$Folder, [string]$Role)
    $path = Join-Path $Folder "$Role-process.json"
    if (-not (Test-Path -LiteralPath $path)) { return $null }
    $record = Get-Content -LiteralPath $path -Raw -ErrorAction Stop | ConvertFrom-Json
    if ($record.role -ne $Role -or $record.folder -ne [IO.Path]::GetFullPath($Folder) -or -not $record.createdFileTime -or [int]$record.pid -le 0) {
        throw "Invalid $Role ownership record; no process was terminated."
    }
    try { $process = [Diagnostics.Process]::GetProcessById([int]$record.pid) } catch [ArgumentException] { return $null }
    try {
        # Pin the native handle before comparing creation time; Kill uses this same process object.
        $null = $process.Handle
        if ($process.HasExited) { $process.Dispose(); return $null }
        # A different start time means the recorded process has exited and its PID now belongs to something else.
        if ($process.StartTime.ToUniversalTime().ToFileTimeUtc().ToString() -ne [string]$record.createdFileTime) { $process.Dispose(); return $null }
        if ($process.SessionId -ne [Diagnostics.Process]::GetCurrentProcess().SessionId) {
            throw "The $Role process belongs to another Windows session; no process was terminated."
        }
        return $process
    } catch {
        $process.Dispose()
        throw
    }
}

function Stop-LiveChatOwnedProcess {
    param([string]$Folder, [string]$Role)
    $process = Get-LiveChatOwnedProcess -Folder $Folder -Role $Role
    if (-not $process) { return }
    try {
        if ($process.Id -eq $PID) { throw "Refusing to terminate the shutdown command as $Role." }
        if (-not $process.HasExited) { $process.Kill() }
        if (-not $process.WaitForExit(5000)) { throw "The owned $Role process did not stop within five seconds." }
    } finally { $process.Dispose() }
}

function Assert-LiveChatOpen {
    param([string]$Folder)
    if (-not $Folder -or -not (Test-Path -LiteralPath $Folder -PathType Container)) { throw 'LIVE CHAT NOT ACTIVE: no recorded conversation folder. Start live chat explicitly.' }
    if ((Test-Path -LiteralPath (Join-Path $Folder 'closed.flag')) -or (Test-Path -LiteralPath (Join-Path $Folder 'stop.flag'))) {
        throw 'LIVE CHAT STOPPED: the session was closed. No card or speech was created.'
    }
    $status = Get-Content -LiteralPath (Join-Path $Folder 'status.json') -Raw -ErrorAction Stop | ConvertFrom-Json
    if ($status.state -notin @('listening','loading-model','no-audio')) { throw "LIVE CHAT NOT ACTIVE: listener state is $($status.state). No card or speech was created." }
    foreach ($role in @('pill','listener')) {
        $process = Get-LiveChatOwnedProcess -Folder $Folder -Role $role
        if (-not $process) { throw "LIVE CHAT NOT ACTIVE: the owned $role is not running. Start live chat explicitly." }
        try {
            if ($role -eq 'listener' -and $process.Id -ne [int]$status.pid) { throw 'LIVE CHAT NOT ACTIVE: listener ownership does not match status.' }
        } finally { $process.Dispose() }
    }
}
