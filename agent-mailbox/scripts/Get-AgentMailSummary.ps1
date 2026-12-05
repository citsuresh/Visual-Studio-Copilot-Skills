<#
.SYNOPSIS
    Read-only timeline of what was sent and received on agent-mailbox channels, without any message text.

.DESCRIPTION
    Gives the person an idea of what is going on between two agents: one line per event (who sent which kind of message to whom,
    its id, its length, which message it replies to, when the other side took it, when a receiver started or stopped listening),
    then a NOW line per channel (open task, overdue, messages waiting, who is listening). Built only from the channel's event log,
    which holds ids and lengths and never the text, so it cannot show what a message said. Messages that ask a question or report
    a blocker are marked. With -Watch the view stays open and redraws when something changes (Ctrl+C or -MaxSeconds ends it).
    Reads only; it writes nothing. See ..\references\protocol.md.

.PARAMETER Channel
    Only this channel (default: all).
.PARAMETER Last
    Show the last N events per channel (default 40).
.PARAMETER Watch
    Keep running and redraw when the log or the status changes.
.PARAMETER IntervalSeconds
    Seconds between checks in -Watch mode (default 3).
.PARAMETER MaxSeconds
    Stop -Watch after this many seconds (default 0: run until Ctrl+C).
.PARAMETER ExpectEverySeconds
    Silence limit for the Overdue flag (default 120).
.PARAMETER AsJson
    Print the events and the status as JSON (snapshot only).

.EXAMPLE
    .\Get-AgentMailSummary.ps1 -Channel job1 -Watch

Read-only.
#>
[CmdletBinding()]
param(
    [string]$Channel = '',
    [int]$Last = 40,
    [switch]$Watch,
    [int]$IntervalSeconds = 3,
    [int]$MaxSeconds = 0,
    [int]$ExpectEverySeconds = 120,
    [switch]$AsJson
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'AgentMail.ps1')

function Read-SummaryLog([string]$ChannelName) {
    $path = (Get-AgentMailChannelPaths -Channel $ChannelName).Log
    $events = New-Object 'System.Collections.Generic.List[object]'
    foreach ($file in @("$path.1", $path)) {
        if (-not [System.IO.File]::Exists($file)) { continue }
        $text = ''
        try {
            $stream = New-Object System.IO.FileStream($file, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
            try { $reader = New-Object System.IO.StreamReader($stream, (New-Object System.Text.UTF8Encoding($false))); $text = $reader.ReadToEnd() } finally { $stream.Dispose() }
        } catch { continue }
        foreach ($line in ($text -split "`r?`n")) {
            if (-not $line.Trim()) { continue }
            try { $events.Add(($line | ConvertFrom-Json)) } catch { }
        }
    }
    return $events.ToArray()
}

# One readable line for an event, or $null when the event is not worth a line.
function Format-SummaryEvent($e) {
    $time = try { ([datetime]$e.ts).ToString('HH:mm:ss') } catch { '--:--:--' }
    $reply = if ($e.replyTo) { "  reply to $($e.replyTo)" } else { '' }
    $mark = if ($e.kind -ceq 'question') { '   <-- asks a question' } elseif ($e.kind -ceq 'blocker') { '   <-- BLOCKED, needs a decision' } else { '' }
    switch ([string]$e.event) {
        'send' {
            $reason = [string]$e.reason
            $how = if ($reason -ceq 'Delivered') { 'taken by receiver' } elseif ($reason -ceq 'NotClaimedYet') { 'waiting, not taken yet' } elseif ($reason -ceq 'NotClaimed') { 'WITHDRAWN, not taken in time' } elseif ($reason -ceq 'Queued') { 'queued' } else { "refused: $reason" }
            return ('{0}  {1} -> {2}  {3}  id {4}  {5} chars{6}  ({7}){8}' -f $time, $e.from, $e.to, $e.kind, $e.id, $e.PSObject.Properties['length'].Value, $reply, $how, $mark)
        }
        'route' {
            $how = if ($e.sent) { 'sent' } else { 'NOT SENT' }
            $what = @(); if ($e.bootstrap) { $what += 'bootstrap' }; if ($e.stop) { $what += 'stop' }
            $extra = if ($what.Count -gt 0) { " ($($what -join ', '))" } else { '' }
            $tried = @($e.attempts | Where-Object { $_ }); $tried = if ($tried.Count -gt 0) { '  [' + ($tried -join ' | ') + ']' } else { '' }
            $why = if ($e.error) { '  - ' + $e.error } else { '' }
            return ('{0}  router: {1} via {2} in {3} ms{4}{5}{6}' -f $time, $how, $e.tier, $e.ms, $extra, $tried, $why)
        }
        'claim' { return ('{0}  {1} received {2} id {3} from {4}' -f $time, $e.to, $e.kind, $e.id, $e.from) }
        'receive-start' { return ('{0}  {1} started listening for {2} (up to {3} s)' -f $time, $e.as, $e.peer, $e.waitSeconds) }
        'receive-end' { if ([string]$e.reason -cne 'message') { return ('{0}  {1} stopped listening: {2}' -f $time, $e.as, $e.reason) } else { return $null } }
        default { return $null }
    }
}

function Get-SummaryNow($Row) {
    $task = if ($Row.OpenTask) { if ($Row.Overdue) { "task open, OVERDUE (silent $([int]($Row.SilenceMs / 1000)) s)" } else { "task open (last sign $([int]($Row.SilenceMs / 1000)) s ago)" } } else { 'no open task' }
    $parts = @()
    foreach ($d in $Row.Directions) { $parts += ("{0} listens for {1}: {2}, {3} waiting" -f $d.To, $d.From, $(if ($d.ListenerLive) { 'yes' } else { 'no' }), $d.MessagesWaiting) }
    return "NOW: $task; $($parts -join '; ')"
}

function Get-SummaryView {
    $rows = @(Get-AgentMailStatus -Channel $Channel -ExpectEverySeconds $ExpectEverySeconds)
    $view = @()
    foreach ($row in $rows) {
        $lines = @()
        foreach ($e in @(Read-SummaryLog $row.Channel)) { $l = Format-SummaryEvent $e; if ($null -ne $l) { $lines += $l } }
        if ($lines.Count -gt $Last) { $lines = @($lines | Select-Object -Last $Last) }
        $view += [pscustomobject]@{ Channel = $row.Channel; Parties = @($row.Parties); Lines = @($lines); Now = (Get-SummaryNow $row); Status = $row }
    }
    return $view
}

function Write-SummaryView($View) {
    if (@($View).Count -eq 0) { Write-Output 'MAIL SUMMARY: no channels.'; return }
    foreach ($v in $View) {
        Write-Output "CHANNEL $($v.Channel) ($($v.Parties -join ' <-> '))"
        if (@($v.Lines).Count -eq 0) { Write-Output '  (no events logged)' }
        foreach ($l in $v.Lines) { Write-Output "  $l" }
        Write-Output "  $($v.Now)"
    }
    Write-Output 'Message text is never logged, so this shows what happened, not what was said.'
}

if ($AsJson) {
    $view = @(Get-SummaryView)
    ConvertTo-Json -InputObject @($view | ForEach-Object { [pscustomobject]@{ Channel = $_.Channel; Parties = $_.Parties; Events = $_.Lines; Now = $_.Now } }) -Compress -Depth 5
    exit 0
}
if (-not $Watch) { Write-SummaryView @(Get-SummaryView); exit 0 }

$clock = [Diagnostics.Stopwatch]::StartNew()
$lastShown = $null
while ($true) {
    $view = @(Get-SummaryView)
    $signature = (ConvertTo-Json -InputObject @($view | ForEach-Object { [pscustomobject]@{ c = $_.Channel; l = $_.Lines; n = ($_.Now -replace '\d+ s', 'N s') } }) -Compress -Depth 5)
    if ($signature -cne $lastShown) {
        $lastShown = $signature
        try { Clear-Host } catch { }
        Write-Output "Watching agent-mailbox (every $IntervalSeconds s, Ctrl+C to stop) - $((Get-Date).ToString('HH:mm:ss'))"
        Write-SummaryView $view
    }
    if ($MaxSeconds -gt 0 -and $clock.Elapsed.TotalSeconds -ge $MaxSeconds) { break }
    Start-Sleep -Seconds ([Math]::Max(1, $IntervalSeconds))
}
exit 0
