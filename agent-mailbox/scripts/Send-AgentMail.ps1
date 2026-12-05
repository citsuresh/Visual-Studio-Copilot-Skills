<#
.SYNOPSIS
    Sends one message to the other party of an agent-mailbox channel.

.DESCRIPTION
    Writes a message file into the direction <From>-to-<To> of the channel. By default the message stays queued until the other
    side claims it or it expires (10 minutes). Delivery means only that the other side took it (a receipt ack), not that it acted.
    Kinds: instruction, question, answer (needs -ReplyTo), status, blocker, result, heartbeat, stop.
    Prints one line (or JSON with -AsJson). Exit 0 when the message was sent, 2 when it was refused or withdrawn.
    Never prints or logs the message text. See ..\references\protocol.md.

.PARAMETER Channel
    Channel name (lower-case letters, digits, -).
.PARAMETER From
    Your party name.
.PARAMETER To
    The other party's name.
.PARAMETER Kind
    instruction, question, answer, status, blocker, result, heartbeat or stop.
.PARAMETER Text
    The message text, at most 8000 characters (may be empty for stop and heartbeat).
.PARAMETER ReplyTo
    The id of the message this answers. Required for an answer; use the instruction id for its result.
.PARAMETER WaitAck
    Seconds to wait for the receipt ack (default 0: do not wait).
.PARAMETER WithdrawIfUnclaimed
    With -WaitAck: delete the message when no ack arrived in time (only when you will use another route instead).
.PARAMETER AsJson
    Print the result object as JSON.

.EXAMPLE
    .\Send-AgentMail.ps1 -Channel job1 -From master -To worker -Kind instruction -Text 'Run phase 1, report status.' -WaitAck 10

Modifies: writes message and bookkeeping files under <temp>\AgentMail\<channel> only.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Channel,
    [Parameter(Mandatory)][string]$From,
    [Parameter(Mandatory)][string]$To,
    [Parameter(Mandatory)][string]$Kind,
    [AllowEmptyString()][string]$Text = '',
    [string]$ReplyTo = '',
    [int]$WaitAck = 0,
    [switch]$WithdrawIfUnclaimed,
    [switch]$AsJson
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'AgentMail.ps1')

$result = Send-AgentMail -Channel $Channel -From $From -To $To -Kind $Kind -Text $Text -ReplyTo $ReplyTo -WaitAckMs ($WaitAck * 1000) -WithdrawIfUnclaimed:$WithdrawIfUnclaimed
if ($AsJson) { $result | ConvertTo-Json -Compress }
elseif ($result.Sent) {
    $delivery = if ($null -eq $result.Delivered) { 'not waited for' } elseif ($result.Delivered) { "delivered in $($result.AckMs) ms" } else { 'not claimed yet' }
    Write-Output "MAIL SENT: id=$($result.Id) kind=$Kind $From->$To ($delivery). A delivery ack is receipt only, not proof the other side acted."
}
else { Write-Output "MAIL NOT SENT: $($result.Reason)" }
if ($result.Sent) { exit 0 } else { exit 2 }
