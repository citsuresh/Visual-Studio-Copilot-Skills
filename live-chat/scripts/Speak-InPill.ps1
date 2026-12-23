param(
    [Parameter(Mandatory)][string]$Text,
    [switch]$Progress,
    [string]$Folder = ''
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'LiveChatSession.ps1')
if (-not $Folder) {
    $pointerFile = Join-Path $env:USERPROFILE '.copilot\live-chat\active.json'
    if (-not (Test-Path -LiteralPath $pointerFile)) { throw 'LIVE CHAT NOT ACTIVE: no active session is recorded. Start live chat explicitly.' }
    $pointer = Get-Content -LiteralPath $pointerFile -Raw | ConvertFrom-Json
    $Folder = $pointer.dataFolder
}
Assert-LiveChatOpen -Folder $Folder
$lock = New-Object Threading.Mutex($false, 'Global\LiveChatSpeech')
$locked = $false
$speaker = $null
$interrupted = $false
$closed = $false
try {
    try { $locked = $lock.WaitOne(15000) } catch [Threading.AbandonedMutexException] { $locked = $true }
    if (-not $locked) { throw 'Live-chat speech is busy; no card or speech was created.' }
    $lifecycle = Enter-LiveChatLifecycle
    try {
        # Recheck after waiting: closure can happen while another reply owns the speech lock.
        Assert-LiveChatOpen -Folder $Folder
        $entry = [ordered]@{ utc = [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ss.fffZ'); text = $Text }
        if ($Progress) { $entry.progress = $true }
        [IO.File]::AppendAllText((Join-Path $Folder 'assistant_turns.jsonl'), ($entry | ConvertTo-Json -Compress) + "`n", (New-Object Text.UTF8Encoding($false)))
        if (Test-Path -LiteralPath (Join-Path $Folder 'voice-muted.flag')) { Write-Output 'Voice muted: shown in the pill only.'; return }
        if (-not ('ProcessMute' -as [type])) { Add-Type -TypeDefinition (Get-Content (Join-Path $PSScriptRoot 'ProcessMute.cs') -Raw) }
        $talkSource = (Join-Path $PSScriptRoot 'Talk.cs').Replace("'", "''")
        $speakingFile = (Join-Path $Folder 'speaking.json').Replace("'", "''")
        $closedFile = (Join-Path $Folder 'closed.flag').Replace("'", "''")
        $stopFile = (Join-Path $Folder 'stop.flag').Replace("'", "''")
        $errorFile = (Join-Path $Folder 'speech-error.log').Replace("'", "''")
        $quoted = $Text.Replace("'", "''")
        $command = "try { if ((Test-Path -LiteralPath '$closedFile') -or (Test-Path -LiteralPath '$stopFile')) { exit 3 }; Add-Type -ReferencedAssemblies System.Speech -TypeDefinition (Get-Content -Raw '$talkSource'); if ((Test-Path -LiteralPath '$closedFile') -or (Test-Path -LiteralPath '$stopFile')) { exit 3 }; [Talk]::Say('$quoted', '$speakingFile') } catch { [IO.File]::WriteAllText('$errorFile', `$_.Exception.Message); exit 5 }"
        $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($command))
        $speaker = Start-Process -FilePath (Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe') -ArgumentList @('-NoProfile', '-NonInteractive', '-EncodedCommand', $encoded) -WindowStyle Hidden -PassThru
        $null = $speaker.Handle
        Write-LiveChatProcessRecord -Folder $Folder -Role 'speaker' -Process $speaker
        [IO.File]::WriteAllText((Join-Path $Folder 'speaker.pid'), [string]$speaker.Id)
    } finally { $lifecycle.ReleaseMutex(); $lifecycle.Dispose() }
    $livePath = Join-Path $Folder 'live.txt'
    function Read-Live { if (Test-Path -LiteralPath $livePath) { return ([IO.File]::ReadAllText($livePath)).Trim() }; return '' }
    function Get-Words([string]$s) { @(($s.ToLower() -replace "[^a-z0-9' ]", ' ') -split '\s+' | Where-Object { $_ }) }
    $baseline = Read-Live
    $speechStart = Get-Date
    $ownWords = New-Object 'System.Collections.Generic.HashSet[string]'
    foreach ($word in (Get-Words $Text)) { [void]$ownWords.Add($word) }
    $hits = 0
    $wasMuted = $false
    $volumeFile = Join-Path $Folder 'voice-volume.txt'
    function Read-Volume { if (Test-Path -LiteralPath $volumeFile) { return [math]::Min(100, [math]::Max(0, [int]([IO.File]::ReadAllText($volumeFile).Trim()))) }; return 100 }
    $appliedVolume = -1
    $lastApply = [DateTime]::MinValue
    while (-not $speaker.HasExited) {
        if ((Test-Path -LiteralPath (Join-Path $Folder 'closed.flag')) -or (Test-Path -LiteralPath (Join-Path $Folder 'stop.flag'))) {
            $speaker.Kill()
            $closed = $true
            break
        }
        $volume = Read-Volume
        $starting = ((Get-Date) - $speechStart).TotalSeconds -lt 5
        if ($volume -ne $appliedVolume -or ($starting -and ((Get-Date) - $lastApply).TotalMilliseconds -gt 400)) {
            [void][ProcessMute]::SetVolume($speaker.Id, [single]($volume / 100.0))
            $appliedVolume = $volume
            $lastApply = Get-Date
        }
        $muted = Test-Path -LiteralPath (Join-Path $Folder 'voice-muted.flag')
        if ($muted -or $wasMuted) { [void][ProcessMute]::SetMute($speaker.Id, $muted); $wasMuted = $muted }
        $live = Read-Live
        $real = $false
        if ($live -and $live -ne $baseline -and ((Get-Date) - $speechStart).TotalSeconds -gt 1.0) {
            $words = Get-Words $live
            $foreign = @($words | Where-Object { -not $ownWords.Contains($_) }).Count
            $real = $words.Count -ge 3 -and $foreign -ge 2
        }
        $hits = if ($real) { $hits + 1 } else { 0 }
        if ($hits -ge 3) {
            [IO.File]::AppendAllText((Join-Path $Folder 'bargein.log'), ("{0} interrupted by: {1}`n" -f [DateTime]::UtcNow.ToString('HH:mm:ss'), $live))
            $speaker.Kill()
            $interrupted = $true
            break
        }
        if (-not $live) { $baseline = $live }
        Start-Sleep -Milliseconds 80
    }
    $closed = $closed -or (Test-Path -LiteralPath (Join-Path $Folder 'closed.flag')) -or (Test-Path -LiteralPath (Join-Path $Folder 'stop.flag'))
    if (-not $interrupted -and -not $closed) {
        $speaker.WaitForExit()
        if ($speaker.ExitCode -eq 3) { $closed = $true }
        elseif ($speaker.ExitCode -ne 0) { throw "Live-chat speech failed (exit $($speaker.ExitCode)); see speech-error.log in the conversation folder." }
    }
} finally {
    if ($speaker) {
        try { if (-not $speaker.HasExited) { $speaker.Kill(); $speaker.WaitForExit() } }
        finally { $speaker.Dispose() }
        foreach ($name in @('speaker.pid','speaker-process.json')) { $path = Join-Path $Folder $name; if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path } }
    }
    if ($locked) { $lock.ReleaseMutex() }
    $lock.Dispose()
}
if ($closed) { throw 'LIVE CHAT STOPPED: speech ended because the session was closed.' }
if ($interrupted) {
    Write-Output 'Interrupted by the user.'
    $path = Join-Path $Folder 'speaking.json'
    if (Test-Path -LiteralPath $path) {
        $spoken = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
        if ($spoken.text -eq $Text -and $spoken.pos -lt $Text.Length) { Write-Output ('Unspoken: ' + $Text.Substring([int]$spoken.pos)) }
    }
}
