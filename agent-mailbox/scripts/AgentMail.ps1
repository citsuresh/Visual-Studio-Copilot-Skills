<#
.SYNOPSIS
    Library for agent-mailbox, a two-way file mailbox between two agents (dot-source it; it runs nothing). See ..\references\protocol.md.

.DESCRIPTION
    A channel joins exactly two parties. Each direction has its own folder (<from>-to-<to>) with inbox, claimed and acks.
    Messages are JSON files with an id, a kind, an optional replyTo and at most 8000 characters of text. The mailbox never
    wakes an idle chat, never types and never clicks.

    Root: <temp>\AgentMail (AGENTMAIL_ROOT overrides it; tests must set it). The folder is private to the current user.
    Log: events.jsonl in the channel folder. It holds message lengths and ids, NEVER message text or a hash of it.
#>

$script:MailKinds = @('instruction', 'question', 'answer', 'status', 'blocker', 'result', 'heartbeat', 'stop')
$script:MailMaxChars = 8000
$script:MailMaxInbox = 20
$script:MailMaxAgeSeconds = 600
$script:MailBeatMaxAgeMs = 3000
$script:MailChannelIdleHours = 24
$script:MailLogMaxBytes = 524288
$script:MailLogKeepDays = 30
$script:MailCleanupDone = $false

function Get-MailNowMs { return [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds() }

function Get-AgentMailRoot {
    if ($env:AGENTMAIL_ROOT) { return $env:AGENTMAIL_ROOT }
    # Under the temp folder, not %LOCALAPPDATA%: an agent chat's terminal does not see new folders there.
    return (Join-Path ([System.IO.Path]::GetTempPath()) 'AgentMail')
}

# The name shown to the person: the party name with a capital first letter (orchestrator -> Orchestrator).
function Get-AgentMailLabel([string]$Name) {
    if (-not $Name) { return $Name }
    return $Name.Substring(0, 1).ToUpperInvariant() + $Name.Substring(1)
}

function Test-AgentMailName {
    param([string]$Name)
    return [bool]($Name -cmatch '^[a-z0-9][a-z0-9-]{0,30}\z')
}

function Assert-AgentMailName {
    param([string]$Name, [string]$What)
    if (-not (Test-AgentMailName $Name)) { throw "Invalid $What '$Name': use lower-case letters, digits and - (at most 31 characters, not starting with -)." }
}

function Get-AgentMailChannelPaths {
    param([Parameter(Mandatory)][string]$Channel)
    Assert-AgentMailName $Channel 'channel name'
    $dir = Join-Path (Get-AgentMailRoot) $Channel
    return [pscustomobject]@{ Channel = $Channel; Dir = $dir; Meta = (Join-Path $dir 'channel.json'); Task = (Join-Path $dir 'task.json'); Log = (Join-Path $dir 'events.jsonl') }
}

function Get-AgentMailDirectionPaths {
    param([Parameter(Mandatory)][string]$Channel, [Parameter(Mandatory)][string]$From, [Parameter(Mandatory)][string]$To)
    Assert-AgentMailName $From 'party name'; Assert-AgentMailName $To 'party name'
    $channelPaths = Get-AgentMailChannelPaths -Channel $Channel
    $dir = Join-Path $channelPaths.Dir "$From-to-$To"
    return [pscustomobject]@{
        Channel = $Channel; From = $From; To = $To; Dir = $dir
        Inbox = (Join-Path $dir 'inbox'); Claimed = (Join-Path $dir 'claimed'); Acks = (Join-Path $dir 'acks')
        Listener = (Join-Path $dir 'listener.json'); Exit = (Join-Path $dir 'exit.json'); Last = (Join-Path $dir 'last.json')
    }
}

# ---- small helpers ----
function Read-AgentMailJson {
    param([string]$Path)
    for ($try = 0; $try -lt 4; $try++) {
        try {
            if (-not (Test-Path -LiteralPath $Path)) { return $null }
            return ([System.IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8) | ConvertFrom-Json)
        }
        catch { Start-Sleep -Milliseconds 40 }
    }
    return $null
}

function Write-AgentMailJson {
    param([string]$Path, $Value)
    $json = $Value | ConvertTo-Json -Compress -Depth 4
    [System.IO.File]::WriteAllText($Path, $json, (New-Object System.Text.UTF8Encoding($false)))
}

# Only the current user (and the system) may read or change the folder.
function Set-AgentMailPrivateAcl {
    param([Parameter(Mandatory)][string]$Path)
    $acl = New-Object System.Security.AccessControl.DirectorySecurity
    $acl.SetAccessRuleProtection($true, $false)
    $inherit = [System.Security.AccessControl.InheritanceFlags]'ContainerInherit, ObjectInherit'
    $none = [System.Security.AccessControl.PropagationFlags]::None
    $allow = [System.Security.AccessControl.AccessControlType]::Allow
    $full = [System.Security.AccessControl.FileSystemRights]::FullControl
    $me = [System.Security.Principal.WindowsIdentity]::GetCurrent().User
    $system = New-Object System.Security.Principal.SecurityIdentifier([System.Security.Principal.WellKnownSidType]::LocalSystemSid, $null)
    foreach ($sid in @($me, $system)) { $acl.AddAccessRule((New-Object System.Security.AccessControl.FileSystemAccessRule($sid, $full, $inherit, $none, $allow))) }
    [System.IO.Directory]::SetAccessControl($Path, $acl)
}

# True when the folder's access list is protected (no inheritance) and names only the current user and the system.
function Test-AgentMailPrivateAcl {
    param([Parameter(Mandatory)][string]$Path)
    try {
        $acl = [System.IO.Directory]::GetAccessControl($Path)
        if (-not $acl.AreAccessRulesProtected) { return $false }
        $me = [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value
        $allowed = @($me, 'S-1-5-18')
        foreach ($rule in $acl.GetAccessRules($true, $true, [System.Security.Principal.SecurityIdentifier])) {
            if ($allowed -cnotcontains $rule.IdentityReference.Value) { return $false }
        }
        return $true
    }
    catch { return $false }
}

# ---- log (never throws, never holds message text) ----
function Write-AgentMailLog {
    param([Parameter(Mandatory)][string]$Channel, [Parameter(Mandatory)][System.Collections.IDictionary]$Entry)
    try {
        $path = (Get-AgentMailChannelPaths -Channel $Channel).Log
        $folder = [System.IO.Path]::GetDirectoryName($path)
        if (-not (Test-Path -LiteralPath $folder)) { return }
        if ((Test-Path -LiteralPath $path) -and (([System.IO.FileInfo]$path).Length -gt $script:MailLogMaxBytes)) {
            $old = "$path.1"
            if (Test-Path -LiteralPath $old) { [System.IO.File]::Delete($old) }
            [System.IO.File]::Move($path, $old)
        }
        $old = "$path.1"
        if ((Test-Path -LiteralPath $old) -and ([System.IO.File]::GetLastWriteTime($old) -lt (Get-Date).AddDays(-$script:MailLogKeepDays))) { [System.IO.File]::Delete($old) }
        $line = ([ordered]@{ ts = (Get-Date).ToString('yyyy-MM-ddTHH:mm:ss.fff'); pid = $PID; channel = $Channel } + $Entry) | ConvertTo-Json -Compress -Depth 4
        $bytes = (New-Object System.Text.UTF8Encoding($false)).GetBytes($line + "`r`n")
        $stream = New-Object System.IO.FileStream($path, [System.IO.FileMode]::Append, [System.IO.FileAccess]::Write, [System.IO.FileShare]::ReadWrite)
        try { $stream.Write($bytes, 0, $bytes.Length) } finally { $stream.Dispose() }
    }
    catch { }
}

# At most once per process: channel folders with no activity for 24 hours are deleted.
function Remove-IdleAgentMailChannels {
    if ($script:MailCleanupDone) { return }
    $script:MailCleanupDone = $true
    try {
        $root = Get-AgentMailRoot
        if (-not (Test-Path -LiteralPath $root)) { return }
        $cutoff = (Get-Date).AddHours(-$script:MailChannelIdleHours)
        foreach ($channelDir in [System.IO.Directory]::GetDirectories($root)) {
            try {
                $newest = [System.IO.Directory]::GetFiles($channelDir, '*', 'AllDirectories') | ForEach-Object { [System.IO.File]::GetLastWriteTime($_) } | Sort-Object -Descending | Select-Object -First 1
                $stamp = if ($newest) { $newest } else { [System.IO.Directory]::GetLastWriteTime($channelDir) }
                if ($stamp -lt $cutoff) { [System.IO.Directory]::Delete($channelDir, $true) }
            } catch { }
        }
    } catch { }
}

# ---- channel and direction setup ----
# The first call records both party names; a name that is not one of the two is refused.
function Initialize-AgentMailChannel {
    param([Parameter(Mandatory)][string]$Channel, [Parameter(Mandatory)][string]$From, [Parameter(Mandatory)][string]$To)
    Assert-AgentMailName $From 'party name'; Assert-AgentMailName $To 'party name'
    if ($From -ceq $To) { throw "PartyNotInChannel: '$From' and '$To' are the same party; a channel joins two different parties." }
    $paths = Get-AgentMailChannelPaths -Channel $Channel
    $root = Get-AgentMailRoot
    if (-not (Test-Path -LiteralPath $root)) { [void](New-Item -ItemType Directory -Path $root -Force); try { Set-AgentMailPrivateAcl -Path $root } catch { } }
    Remove-IdleAgentMailChannels
    if (-not (Test-Path -LiteralPath $paths.Dir)) { [void](New-Item -ItemType Directory -Path $paths.Dir -Force) }
    # Checked on every use, not only when the folder is new: a folder that already exists (made by another account, or with an
    # inherited access list) is made private if it is ours, and refused if it cannot be made private.
    if (-not (Test-AgentMailPrivateAcl -Path $paths.Dir)) {
        try { Set-AgentMailPrivateAcl -Path $paths.Dir } catch { }
        if (-not (Test-AgentMailPrivateAcl -Path $paths.Dir)) { throw "NotPrivate: the folder '$($paths.Dir)' is not private to this account and cannot be made private. Choose another channel name or root (AGENTMAIL_ROOT)." }
    }
    $meta = Read-AgentMailJson -Path $paths.Meta
    if ($null -eq $meta) {
        Write-AgentMailJson -Path $paths.Meta -Value ([ordered]@{ parties = @($From, $To); createdMs = (Get-MailNowMs) })
    }
    else {
        $parties = @($meta.parties | ForEach-Object { [string]$_ })
        if (($parties -cnotcontains $From) -or ($parties -cnotcontains $To)) {
            throw "PartyNotInChannel: channel '$Channel' joins '$($parties -join ''' and ''')'; '$From' to '$To' is not allowed."
        }
    }
    return $paths
}

function Initialize-AgentMailDirection {
    param([Parameter(Mandatory)][string]$Channel, [Parameter(Mandatory)][string]$From, [Parameter(Mandatory)][string]$To)
    [void](Initialize-AgentMailChannel -Channel $Channel -From $From -To $To)
    $paths = Get-AgentMailDirectionPaths -Channel $Channel -From $From -To $To
    foreach ($sub in @($paths.Dir, $paths.Inbox, $paths.Claimed, $paths.Acks)) { if (-not (Test-Path -LiteralPath $sub)) { [void](New-Item -ItemType Directory -Path $sub -Force) } }
    return $paths
}

# Deletes messages, claimed leftovers and acks that nobody collected within the retention time.
function Remove-ExpiredAgentMailFiles {
    param([Parameter(Mandatory)]$Paths, [int]$MaxAgeSeconds = $script:MailMaxAgeSeconds)
    $cutoff = (Get-Date).AddSeconds(-$MaxAgeSeconds)
    foreach ($folder in @($Paths.Inbox, $Paths.Claimed, $Paths.Acks)) {
        if (-not (Test-Path -LiteralPath $folder)) { continue }
        foreach ($file in [System.IO.Directory]::GetFiles($folder)) {
            try { if ([System.IO.File]::GetLastWriteTime($file) -lt $cutoff) { [System.IO.File]::Delete($file) } } catch { }
        }
    }
}

# ---- listener state (written by the RECEIVER of a direction) ----
# Live only when the heartbeat is under 3 s old AND the recorded process exists with the recorded start time.
function Get-AgentMailListenerState {
    param([Parameter(Mandatory)]$Paths)
    $state = [pscustomobject]@{ Registered = $false; Live = $false; Reason = 'NoListener'; ListenerPid = 0; BeatAgeMs = $null; LastExitReason = $null; LastExitAgeMs = $null; TimeoutsInARow = 0 }
    $exit = Read-AgentMailJson -Path $Paths.Exit
    if ($exit) {
        $state.LastExitReason = [string]$exit.reason; $state.LastExitAgeMs = (Get-MailNowMs) - [int64]$exit.atMs
        if ($exit.PSObject.Properties['timeoutsInARow']) { $state.TimeoutsInARow = [int]$exit.timeoutsInARow }
    }
    $info = Read-AgentMailJson -Path $Paths.Listener
    if ($null -eq $info) { return $state }
    $state.Registered = $true
    $state.ListenerPid = [int]$info.pid
    $age = (Get-MailNowMs) - [int64]$info.lastBeatMs
    $state.BeatAgeMs = $age
    if ($age -gt $script:MailBeatMaxAgeMs) { $state.Reason = 'HeartbeatStale'; return $state }
    try {
        $proc = Get-Process -Id ([int]$info.pid) -ErrorAction Stop
        $started = ([DateTimeOffset]$proc.StartTime.ToUniversalTime()).ToUnixTimeMilliseconds()
        if ([Math]::Abs($started - [int64]$info.procStartMs) -gt 2000) { $state.Reason = 'ProcessReplaced'; return $state }
    }
    catch { $state.Reason = 'ProcessGone'; return $state }
    $state.Live = $true
    $state.Reason = 'Listening'
    return $state
}

function Set-AgentMailExit {
    param([Parameter(Mandatory)]$Paths, [Parameter(Mandatory)][string]$Reason, [int]$TimeoutsInARow = 0)
    try { Write-AgentMailJson -Path $Paths.Exit -Value ([ordered]@{ reason = $Reason; atMs = (Get-MailNowMs); timeoutsInARow = $TimeoutsInARow }) } catch { }
}

# ---- sending ----
# Writes one message into the direction <From>-to-<To>. By default it stays queued until claimed or expired.
# -WaitAckMs waits for the receipt ack (Delivered true/false); -WithdrawIfUnclaimed deletes an unclaimed message after that wait.
function Send-AgentMail {
    param(
        [Parameter(Mandatory)][string]$Channel,
        [Parameter(Mandatory)][string]$From,
        [Parameter(Mandatory)][string]$To,
        [Parameter(Mandatory)][string]$Kind,
        [AllowEmptyString()][string]$Text = '',
        [string]$ReplyTo = '',
        [int]$WaitAckMs = 0,
        [switch]$WithdrawIfUnclaimed
    )
    $result = [pscustomobject]@{ Sent = $false; Id = $null; Delivered = $null; AckMs = $null; Reason = $null }
    if ($script:MailKinds -cnotcontains $Kind) { $result.Reason = "BadKind: '$Kind' is not one of $($script:MailKinds -join ', ')."; return $result }
    if ($Text.Length -gt $script:MailMaxChars) { $result.Reason = "TooLong: the message is $($Text.Length) characters; the limit is $script:MailMaxChars."; return $result }
    if ([string]::IsNullOrEmpty($Text) -and $Kind -notin @('stop', 'heartbeat')) { $result.Reason = "Empty: a '$Kind' message needs text."; return $result }
    if ($Kind -ceq 'answer' -and [string]::IsNullOrEmpty($ReplyTo)) { $result.Reason = 'NeedsReplyTo: an answer must name the question it answers (-ReplyTo).'; return $result }
    try { $paths = Initialize-AgentMailDirection -Channel $Channel -From $From -To $To }
    catch { $result.Reason = $_.Exception.Message; return $result }
    Remove-ExpiredAgentMailFiles -Paths $paths
    if ($Kind -cne 'stop' -and @([System.IO.Directory]::GetFiles($paths.Inbox, '*.msg')).Count -ge $script:MailMaxInbox) { $result.Reason = 'InboxFull'; return $result }
    $id = [guid]::NewGuid().ToString('N').Substring(0, 12)
    $now = Get-MailNowMs
    $name = '{0:D15}-{1}' -f $now, $id
    $final = Join-Path $paths.Inbox "$name.msg"
    $temp = Join-Path $paths.Inbox "$name.tmp"
    $started = [Diagnostics.Stopwatch]::StartNew()
    Write-AgentMailJson -Path $temp -Value ([ordered]@{ id = $id; replyTo = $ReplyTo; kind = $Kind; from = $From; to = $To; createdMs = $now; text = $Text })
    [System.IO.File]::Move($temp, $final)
    $result.Sent = $true; $result.Id = $id; $result.Reason = 'Queued'
    $channelPaths = Get-AgentMailChannelPaths -Channel $Channel
    $prevLast = Read-AgentMailJson -Path $paths.Last
    $prevTask = Read-AgentMailJson -Path $channelPaths.Task
    Write-AgentMailJson -Path $paths.Last -Value ([ordered]@{ id = $id; kind = $Kind; createdMs = $now })
    # Open-task tracking, for the overdue flag: an instruction opens a task, its result (or a stop) closes it.
    try {
        if ($Kind -ceq 'instruction') { Write-AgentMailJson -Path $channelPaths.Task -Value ([ordered]@{ instructionId = $id; from = $From; to = $To; sentMs = $now }) }
        elseif ($Kind -ceq 'stop') { if (Test-Path -LiteralPath $channelPaths.Task) { [System.IO.File]::Delete($channelPaths.Task) } }
        elseif ($Kind -ceq 'result' -and $ReplyTo) {
            $task = Read-AgentMailJson -Path $channelPaths.Task
            if ($task -and [string]$task.instructionId -ceq $ReplyTo) { [System.IO.File]::Delete($channelPaths.Task) }
        }
    } catch { }
    if ($WaitAckMs -gt 0) {
        $ackFile = Join-Path $paths.Acks "$id.json"
        while ($started.ElapsedMilliseconds -lt $WaitAckMs -and -not (Test-Path -LiteralPath $ackFile)) { Start-Sleep -Milliseconds 25 }
        if (Test-Path -LiteralPath $ackFile) {
            $result.Delivered = $true; $result.AckMs = [int]$started.ElapsedMilliseconds; $result.Reason = 'Delivered'
            try { [System.IO.File]::Delete($ackFile) } catch { }
        }
        else {
            $result.Delivered = $false
            $withdrawn = $false
            if ($WithdrawIfUnclaimed) {
                # An atomic move out of the inbox: it succeeds only while the file is still there, so a receiver that claimed it
                # first makes the move fail and the message counts as taken (a delete of a missing file would not fail).
                $held = Join-Path $paths.Claimed "$name.withdrawn"
                try { [System.IO.File]::Move($final, $held); $withdrawn = $true } catch { }
                if ($withdrawn) { try { [System.IO.File]::Delete($held) } catch { } }
            }
            if ($withdrawn) {
                $result.Sent = $false; $result.Reason = 'NotClaimed: the receiver did not take the message in time; it was withdrawn.'
                # A withdrawn message never existed for the receiver: put back what it changed.
                try {
                    if ($prevLast) { Write-AgentMailJson -Path $paths.Last -Value $prevLast } elseif (Test-Path -LiteralPath $paths.Last) { [System.IO.File]::Delete($paths.Last) }
                    if ($prevTask) { Write-AgentMailJson -Path $channelPaths.Task -Value $prevTask } elseif (Test-Path -LiteralPath $channelPaths.Task) { [System.IO.File]::Delete($channelPaths.Task) }
                } catch { }
            }
            else { $result.Reason = 'NotClaimedYet: the message is queued; no receipt ack yet.' }
        }
    }
    Write-AgentMailLog -Channel $Channel -Entry ([ordered]@{ event = 'send'; from = $From; to = $To; kind = $Kind; id = $id; replyTo = $ReplyTo; length = $Text.Length; delivered = $result.Delivered; reason = ($result.Reason -split ':')[0] })
    return $result
}

# ---- receiving ----
# Claims every waiting message (oldest first, at most $Max), writes an ack for each and returns them.
function Receive-AgentMailNow {
    param([Parameter(Mandatory)]$Paths, [int]$Max = 20)
    $messages = New-Object 'System.Collections.Generic.List[object]'
    $files = @([System.IO.Directory]::GetFiles($Paths.Inbox, '*.msg') | Sort-Object)
    foreach ($file in $files) {
        if ($messages.Count -ge $Max) { break }
        $claimed = Join-Path $Paths.Claimed ([System.IO.Path]::GetFileName($file))
        try { [System.IO.File]::Move($file, $claimed) } catch { continue }
        $message = Read-AgentMailJson -Path $claimed
        try { [System.IO.File]::Delete($claimed) } catch { }
        if ($null -eq $message) { continue }
        try { Write-AgentMailJson -Path (Join-Path $Paths.Acks "$($message.id).json") -Value ([ordered]@{ id = [string]$message.id; claimedMs = (Get-MailNowMs) }) } catch { }
        $messages.Add($message)
        if ([string]$message.kind -ceq 'stop') { break }
    }
    return @($messages.ToArray())
}

# Listens in the direction <Peer>-to-<As> until a message arrives, a stop arrives or the deadline passes.
# Returns Messages and ExitReason (message, stop or timeout); ShouldStop is true after two timeouts in a row.
function Receive-AgentMail {
    param(
        [Parameter(Mandatory)][string]$Channel,
        [Parameter(Mandatory)][string]$As,
        [Parameter(Mandatory)][string]$Peer,
        [int]$WaitSeconds = 120,
        [int]$Max = 20,
        [int]$PollMilliseconds = 500
    )
    $paths = Initialize-AgentMailDirection -Channel $Channel -From $Peer -To $As
    Remove-ExpiredAgentMailFiles -Paths $paths
    $prior = Get-AgentMailListenerState -Paths $paths
    if ($prior.Live -and $prior.ListenerPid -ne $PID) {
        return [pscustomobject]@{ Messages = @(); ExitReason = 'refused'; ShouldStop = $false; TimeoutsInARow = 0; WaitedMs = 0; Reason = "ListenerAlreadyActive: process $($prior.ListenerPid) is already listening on this direction." }
    }
    $priorTimeouts = 0
    if ($prior.LastExitReason -ceq 'timeout' -and $null -ne $prior.LastExitAgeMs -and $prior.LastExitAgeMs -lt (($WaitSeconds + 120) * 1000)) { $priorTimeouts = $prior.TimeoutsInARow }
    $me = Get-Process -Id $PID
    $procStartMs = ([DateTimeOffset]$me.StartTime.ToUniversalTime()).ToUnixTimeMilliseconds()
    $startedMs = Get-MailNowMs
    $writeBeat = { Write-AgentMailJson -Path $paths.Listener -Value ([ordered]@{ pid = $PID; procStartMs = $procStartMs; startedMs = $startedMs; lastBeatMs = (Get-MailNowMs) }) }
    $result = [pscustomobject]@{ Messages = @(); ExitReason = $null; ShouldStop = $false; TimeoutsInARow = 0; WaitedMs = 0; Reason = '' }
    $clock = [Diagnostics.Stopwatch]::StartNew()
    Write-AgentMailLog -Channel $Channel -Entry ([ordered]@{ event = 'receive-start'; as = $As; peer = $Peer; waitSeconds = $WaitSeconds })
    $lastBeat = -1000
    try {
        while ($true) {
            if (($clock.ElapsedMilliseconds - $lastBeat) -ge 1000) { & $writeBeat; $lastBeat = $clock.ElapsedMilliseconds }
            $got = @(Receive-AgentMailNow -Paths $paths -Max $Max)
            if ($got.Count -gt 0) {
                $result.Messages = $got
                $result.ExitReason = if ([string]$got[-1].kind -ceq 'stop') { 'stop' } else { 'message' }
                break
            }
            if ($clock.Elapsed.TotalSeconds -ge $WaitSeconds) { $result.ExitReason = 'timeout'; break }
            Start-Sleep -Milliseconds $PollMilliseconds
        }
    }
    finally {
        $result.WaitedMs = [int]$clock.ElapsedMilliseconds
        try {
            $mine = Read-AgentMailJson -Path $paths.Listener
            if ($mine -and [int]$mine.pid -eq $PID) { [System.IO.File]::Delete($paths.Listener) }
        } catch { }
    }
    if ($result.ExitReason -ceq 'timeout') { $result.TimeoutsInARow = $priorTimeouts + 1; $result.ShouldStop = ($result.TimeoutsInARow -ge 2) }
    Set-AgentMailExit -Paths $paths -Reason $result.ExitReason -TimeoutsInARow $result.TimeoutsInARow
    foreach ($m in $result.Messages) {
        Write-AgentMailLog -Channel $Channel -Entry ([ordered]@{ event = 'claim'; from = [string]$m.from; to = [string]$m.to; kind = [string]$m.kind; id = [string]$m.id; replyTo = [string]$m.replyTo; length = ([string]$m.text).Length })
    }
    Write-AgentMailLog -Channel $Channel -Entry ([ordered]@{ event = 'receive-end'; as = $As; peer = $Peer; reason = $result.ExitReason; count = @($result.Messages).Count; waitedMs = $result.WaitedMs })
    return $result
}

# ---- status ----
# One row per channel: both directions, messages waiting, listener, last message, and the Overdue flag.
# Overdue: a task is open (an instruction without its result) and nothing at all has come from the agent (the party that
# received the instruction) for more than $ExpectEverySeconds since the instruction or since its last message.
function Get-AgentMailStatus {
    param([string]$Channel = '', [int]$ExpectEverySeconds = 120)
    $root = Get-AgentMailRoot
    $rows = New-Object 'System.Collections.Generic.List[object]'
    if (-not (Test-Path -LiteralPath $root)) { return @() }
    $now = Get-MailNowMs
    foreach ($folder in [System.IO.Directory]::GetDirectories($root)) {
        $name = [System.IO.Path]::GetFileName($folder)
        if (-not (Test-AgentMailName $name)) { continue }
        if ($Channel -and $name -cne $Channel) { continue }
        $channelPaths = Get-AgentMailChannelPaths -Channel $name
        $meta = Read-AgentMailJson -Path $channelPaths.Meta
        if ($null -eq $meta) { continue }
        $parties = @($meta.parties | ForEach-Object { [string]$_ })
        if ($parties.Count -ne 2) { continue }
        $directions = New-Object 'System.Collections.Generic.List[object]'
        foreach ($pair in @(@($parties[0], $parties[1]), @($parties[1], $parties[0]))) {
            $paths = Get-AgentMailDirectionPaths -Channel $name -From $pair[0] -To $pair[1]
            $waiting = @(); if (Test-Path -LiteralPath $paths.Inbox) { $waiting = @([System.IO.Directory]::GetFiles($paths.Inbox, '*.msg') | Sort-Object) }
            $oldestAgeMs = $null
            if ($waiting.Count -gt 0) { $oldestAgeMs = $now - [int64]([System.IO.Path]::GetFileName($waiting[0]).Substring(0, 15)) }
            $last = Read-AgentMailJson -Path $paths.Last
            $state = Get-AgentMailListenerState -Paths $paths
            $directions.Add([pscustomobject]@{
                From = $pair[0]; To = $pair[1]; MessagesWaiting = $waiting.Count; OldestWaitingAgeMs = $oldestAgeMs
                ListenerLive = $state.Live; ListenerReason = $state.Reason; LastExitReason = $state.LastExitReason; LastExitAgeMs = $state.LastExitAgeMs
                LastMessageKind = $(if ($last) { [string]$last.kind } else { $null }); LastMessageAgeMs = $(if ($last) { $now - [int64]$last.createdMs } else { $null })
            })
        }
        $task = Read-AgentMailJson -Path $channelPaths.Task
        $overdue = $false; $silenceMs = $null
        if ($task) {
            $agent = [string]$task.to
            $fromAgent = @($directions | Where-Object { $_.From -ceq $agent })[0]
            $since = $now - [int64]$task.sentMs
            if ($fromAgent -and $null -ne $fromAgent.LastMessageAgeMs) { $since = [Math]::Min($since, [int64]$fromAgent.LastMessageAgeMs) }
            $silenceMs = $since
            $overdue = ($since -gt ($ExpectEverySeconds * 1000))
        }
        $rows.Add([pscustomobject]@{ Channel = $name; Parties = $parties; OpenTask = [bool]$task; Overdue = $overdue; SilenceMs = $silenceMs; Directions = @($directions.ToArray()) })
    }
    return @($rows.ToArray())
}
