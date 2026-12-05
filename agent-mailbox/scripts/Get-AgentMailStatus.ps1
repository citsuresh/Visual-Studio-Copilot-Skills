<#
.SYNOPSIS
    Read-only status of agent-mailbox channels: both directions, messages waiting, listeners, last message, and an Overdue flag.

.DESCRIPTION
    Use it to find a forgotten channel, or to decide whether a worker's report is overdue before reading its chat.
    Overdue is true when a task is open (an instruction without its result) and nothing at all has come from the worker for more
    than -ExpectEverySeconds. Reads only; it never prints message text. See ..\references\protocol.md.

.PARAMETER Channel
    Only this channel (default: all).
.PARAMETER ExpectEverySeconds
    Silence limit for the Overdue flag (default 120, two heartbeat intervals).
.PARAMETER AsJson
    Print the rows as JSON.

.EXAMPLE
    .\Get-AgentMailStatus.ps1 -Channel job1

Read-only.
#>
[CmdletBinding()]
param(
    [string]$Channel = '',
    [int]$ExpectEverySeconds = 120,
    [switch]$AsJson
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'AgentMail.ps1')

$rows = @(Get-AgentMailStatus -Channel $Channel -ExpectEverySeconds $ExpectEverySeconds)
if ($AsJson) { ConvertTo-Json -InputObject @($rows) -Compress -Depth 6; exit 0 }
if ($rows.Count -eq 0) { Write-Output 'MAIL STATUS: no channels.'; exit 0 }
foreach ($row in $rows) {
    $task = if ($row.OpenTask) { if ($row.Overdue) { "task open, OVERDUE (silent $([int]($row.SilenceMs / 1000)) s)" } else { "task open (last sign $([int]($row.SilenceMs / 1000)) s ago)" } } else { 'no open task' }
    Write-Output "CHANNEL $($row.Channel) ($($row.Parties -join ' <-> ')): $task"
    foreach ($d in $row.Directions) {
        $last = if ($null -ne $d.LastMessageAgeMs) { "last $($d.LastMessageKind) $([int]($d.LastMessageAgeMs / 1000)) s ago" } else { 'nothing sent' }
        $exit = if ($d.LastExitReason) { "last listener ended: $($d.LastExitReason)" } else { 'no listener yet' }
        Write-Output "  $($d.From) -> $($d.To): $($d.MessagesWaiting) waiting; receiver $(if ($d.ListenerLive) { 'LISTENING' } else { "not listening ($($d.ListenerReason))" }); $exit; $last"
    }
}
exit 0
