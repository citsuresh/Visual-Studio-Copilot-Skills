param(
    [Parameter(Mandatory)][string]$Text,
    [switch]$Progress,
    [string]$Folder = '',
    [switch]$TerminalNotice,
    [switch]$Auto  # spoken by the scripts themselves (the acknowledger), so it is not a sign of the agent
)
$ErrorActionPreference = 'Stop'
$fromAgent = -not $Auto -and -not $TerminalNotice
function Set-AgentSeen { if ($fromAgent) { [IO.File]::WriteAllText((Join-Path $Folder 'agent-seen.txt'), [DateTime]::UtcNow.ToString('o')) } }
. (Join-Path $PSScriptRoot 'LiveChatSession.ps1')
if (-not $Folder) {
    $pointerFile = Join-Path $env:USERPROFILE '.copilot\live-chat\active.json'
    if (-not (Test-Path -LiteralPath $pointerFile)) { throw 'LIVE CHAT NOT ACTIVE: no active session is recorded. Start live chat explicitly.' }
    $pointer = Get-Content -LiteralPath $pointerFile -Raw | ConvertFrom-Json
    $Folder = $pointer.dataFolder
}
function Assert-LiveChatTerminalNotice {
    param([string]$Folder)
    if (-not $Folder -or -not (Test-Path -LiteralPath $Folder -PathType Container)) { throw 'LIVE CHAT NOT ACTIVE: no recorded conversation folder.' }
    if ((Test-Path -LiteralPath (Join-Path $Folder 'closed.flag')) -or (Test-Path -LiteralPath (Join-Path $Folder 'stop.flag'))) { throw 'LIVE CHAT STOPPED: the session was closed before its notice could be spoken.' }
    $status = Get-Content -LiteralPath (Join-Path $Folder 'status.json') -Raw -ErrorAction Stop | ConvertFrom-Json
    if ($status.state -in @('idle-timeout', 'duration-limit', 'worker-failed', 'listener-failed', 'setup-problem')) { return }
    if ($status.state -in @('starting', 'loading-model', 'listening', 'no-audio')) {
        try { $age = ([DateTime]::UtcNow - [DateTime]::Parse([string]$status.updatedUtc).ToUniversalTime()).TotalSeconds }
        catch { throw 'LIVE CHAT ERROR: listener status has an invalid update time; no notice was spoken.' }
        if ($age -gt 10) { return }
    }
    throw 'LIVE CHAT ERROR: the listener is no longer in a terminal failure state; no notice was spoken.'
}
if ($TerminalNotice) { Assert-LiveChatTerminalNotice -Folder $Folder } else { Assert-LiveChatOpen -Folder $Folder }
$lock = New-Object Threading.Mutex($false, 'Global\LiveChatSpeech')
$locked = $false
$speaker = $null
$interrupted = $false
$closed = $false
$attemptId = [guid]::NewGuid().ToString('N')
$quoted = $Text.Replace("'", "''")
$stdoutFile = Join-Path $Folder ("speaker-{0}.stdout.tmp" -f $attemptId)
$stderrFile = Join-Path $Folder ("speaker-{0}.stderr.tmp" -f $attemptId)
$childErrorFile = Join-Path $Folder ("speech-error-{0}.tmp" -f $attemptId)
$childErrorPath = $childErrorFile.Replace("'", "''")
$stdoutPath = $stdoutFile.Replace("'", "''")
$stderrPath = $stderrFile.Replace("'", "''")
function ConvertTo-SpeechDiagnostic {
    param([string]$Value, [string]$ReplyText, [string]$QuotedReply)
    if ($null -eq $Value) { return '' }
    foreach ($candidate in @($ReplyText, $QuotedReply)) {
        if (-not [string]::IsNullOrEmpty($candidate)) { $Value = $Value.Replace($candidate, '[reply text redacted]') }
    }
    $Value = [regex]::Replace($Value, '(?m)^.*\[Talk\]::Say\(.*$', '[speech invocation redacted]')
    if ($Value.Length -gt 4000) { $Value = $Value.Substring(0, 4000) + ' [truncated]' }
    return $Value.Trim()
}
function Read-SpeechCapture {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return '' }
    $reader = New-Object System.IO.StreamReader($Path, [Text.Encoding]::UTF8, $true)
    try {
        $buffer = New-Object 'char[]' 4096
        $builder = New-Object System.Text.StringBuilder
        while ($builder.Length -lt 4000) {
            $count = [Math]::Min($buffer.Length, 4000 - $builder.Length)
            $read = $reader.Read($buffer, 0, $count)
            if ($read -le 0) { break }
            [void]$builder.Append($buffer, 0, $read)
        }
        if ($reader.Peek() -ge 0) { return 'Captured text omitted: exceeds the diagnostic limit.' }
        return $builder.ToString()
    } finally { $reader.Dispose() }
}
function Get-SafeChildOutput {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return '' }
    $capture = Read-SpeechCapture -Path $Path
    $length = (Get-Item -LiteralPath $Path).Length
    if (-not $capture.StartsWith('#< CLIXML')) { return "Captured child output omitted ($length bytes)." }
    $xmlText = $capture -replace '^#< CLIXML\r?\n', ''
    try { [xml]$document = $xmlText } catch { return "Captured CLIXML omitted ($length bytes)." }
    $messages = @()
    foreach ($node in $document.SelectNodes("//*[local-name()='S' and @S='Error']")) {
        $line = $node.InnerText.Trim()
        if ($line -match '^(Missing .*|Unexpected token .*|The string is missing .*|The Try statement is missing .*|FullyQualifiedErrorId\s*:.*|CategoryInfo\s*:.*)$') {
            $line = [regex]::Replace($line, "^Unexpected token '.*?' in", "Unexpected token '[token redacted]' in")
            $messages += $line
        }
    }
    if ($messages.Count -gt 0) { return ($messages -join '; ') }
    return "Captured child error details omitted ($length bytes)."
}
function Write-SpeechFailure {
    param([string]$Phase, [string]$Message, [string]$ExceptionType, [object]$ProcessId, [object]$ExitCode)
    $childError = Read-SpeechCapture -Path $childErrorFile
    $stdout = Get-SafeChildOutput -Path $stdoutFile
    $stderr = Get-SafeChildOutput -Path $stderrFile
    $record = [ordered]@{
        utc = [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ss.fffZ')
        attempt = $attemptId
        phase = $Phase
        speakerPid = $ProcessId
        exitCode = $ExitCode
        exceptionType = $ExceptionType
        message = (ConvertTo-SpeechDiagnostic -Value $Message -ReplyText $Text -QuotedReply $quoted)
        childError = (ConvertTo-SpeechDiagnostic -Value $childError -ReplyText $Text -QuotedReply $quoted)
        stdout = (ConvertTo-SpeechDiagnostic -Value $stdout -ReplyText $Text -QuotedReply $quoted)
        stderr = (ConvertTo-SpeechDiagnostic -Value $stderr -ReplyText $Text -QuotedReply $quoted)
    }
    [IO.File]::AppendAllText((Join-Path $Folder 'speech-error.log'), ($record | ConvertTo-Json -Compress) + "`n", (New-Object Text.UTF8Encoding($false)))
}
try {
    if ($TerminalNotice) {
        while (-not $locked) {
            try { $locked = $lock.WaitOne(1000) } catch [Threading.AbandonedMutexException] { $locked = $true }
            if (-not $locked) { Assert-LiveChatTerminalNotice -Folder $Folder }
        }
    } else {
        try { $locked = $lock.WaitOne(15000) } catch [Threading.AbandonedMutexException] { $locked = $true }
        if (-not $locked) { throw 'Live-chat speech is busy; no card or speech was created.' }
    }
    $lifecycle = Enter-LiveChatLifecycle
    try {
        # Recheck after waiting: closure or listener recovery can happen while another reply owns the speech lock.
        if ($TerminalNotice) { Assert-LiveChatTerminalNotice -Folder $Folder } else { Assert-LiveChatOpen -Folder $Folder }
        $entry = [ordered]@{ utc = [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ss.fffZ'); text = $Text }
        if ($Progress) { $entry.progress = $true }
        if ($Auto) { $entry.auto = $true }
        Set-AgentSeen
        [IO.File]::AppendAllText((Join-Path $Folder 'assistant_turns.jsonl'), ($entry | ConvertTo-Json -Compress) + "`n", (New-Object Text.UTF8Encoding($false)))
        if (Test-Path -LiteralPath (Join-Path $Folder 'voice-muted.flag')) { Write-Output 'Voice muted: shown in the pill only.'; return }
        if (-not ('ProcessMute' -as [type])) { Add-Type -TypeDefinition (Get-Content (Join-Path $PSScriptRoot 'ProcessMute.cs') -Raw) }
        $talkSource = (Join-Path $PSScriptRoot 'Talk.cs').Replace("'", "''")
        $speakingFile = (Join-Path $Folder 'speaking.json').Replace("'", "''")
        $closedFile = (Join-Path $Folder 'closed.flag').Replace("'", "''")
        $stopFile = (Join-Path $Folder 'stop.flag').Replace("'", "''")
        # Windows remembers an app's mute after the process exits, which would also silence other PowerShell speech.
        $muteFlag = (Join-Path $Folder 'voice-muted.flag').Replace("'", "''")
        $muteSource = (Join-Path $PSScriptRoot 'ProcessMute.cs').Replace("'", "''")
        $unmuteOnExit = "if (Test-Path -LiteralPath '$muteFlag') { try { Add-Type -TypeDefinition (Get-Content -Raw '$muteSource'); [void][ProcessMute]::SetMute(`$PID, `$false) } catch { } }"
        $command = "& { `$ErrorActionPreference = 'Stop'; try { if ((Test-Path -LiteralPath '$closedFile') -or (Test-Path -LiteralPath '$stopFile')) { exit 3 }; Add-Type -ReferencedAssemblies System.Speech -TypeDefinition (Get-Content -Raw '$talkSource'); if ((Test-Path -LiteralPath '$closedFile') -or (Test-Path -LiteralPath '$stopFile')) { exit 3 }; [Talk]::Say('$quoted', '$speakingFile'); $unmuteOnExit } catch { [IO.File]::WriteAllText('$childErrorPath', `$_.Exception.Message); exit 5 } } 1> '$stdoutPath' 2> '$stderrPath'"
        $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($command))
        try {
            # Child-owned capture avoids parent asynchronous pipe readers during forced shutdown.
            $speaker = Start-Process -FilePath (Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe') -ArgumentList @('-NoProfile', '-NonInteractive', '-EncodedCommand', $encoded) -WindowStyle Hidden -PassThru
        } catch {
            $failure = $_
            Write-SpeechFailure -Phase 'launch' -Message $failure.Exception.Message -ExceptionType $failure.Exception.GetType().FullName -ProcessId $null -ExitCode $null
            throw $failure
        }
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
            if ($wasMuted) { [void][ProcessMute]::SetMute($speaker.Id, $false) }
            $speaker.Kill()
            $closed = $true
            break
        }
        $volume = Read-Volume
        $starting = ((Get-Date) - $speechStart).TotalSeconds -lt 5
        $reapply = $volume -ne $appliedVolume -or ($starting -and ((Get-Date) - $lastApply).TotalMilliseconds -gt 400)
        if ($reapply) {
            [void][ProcessMute]::SetVolume($speaker.Id, [single]($volume / 100.0))
            $appliedVolume = $volume
            $lastApply = Get-Date
        }
        $muted = Test-Path -LiteralPath (Join-Path $Folder 'voice-muted.flag')
        if ($reapply -or $muted -or $wasMuted) { [void][ProcessMute]::SetMute($speaker.Id, $muted); $wasMuted = $muted }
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
            if ($wasMuted) { [void][ProcessMute]::SetMute($speaker.Id, $false) }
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
        elseif ($speaker.ExitCode -ne 0) {
            Write-SpeechFailure -Phase 'child-exit' -Message 'Speaker child exited with a nonzero status.' -ExceptionType '' -ProcessId $speaker.Id -ExitCode $speaker.ExitCode
            throw "Live-chat speech failed (exit $($speaker.ExitCode)); see speech-error.log in the conversation folder."
        }
    }
} finally {
    try {
        if ($speaker) {
            try {
                if (-not $speaker.HasExited) { $speaker.Kill() }
                if (-not $speaker.WaitForExit(5000)) { throw 'The owned speaker did not stop within five seconds; ownership records were preserved.' }
            } finally { $speaker.Dispose() }
            foreach ($name in @('speaker.pid','speaker-process.json')) { $path = Join-Path $Folder $name; if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path } }
            Set-AgentSeen
        }
        foreach ($path in @($stdoutFile, $stderrFile, $childErrorFile)) {
            if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path }
        }
    } finally {
        try { if ($locked) { $lock.ReleaseMutex() } }
        finally { $lock.Dispose() }
    }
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
