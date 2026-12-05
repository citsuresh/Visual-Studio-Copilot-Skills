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
.PARAMETER TextFile
    Read the message text from this UTF-8 file instead of -Text (not both). Keeps the text off the command line, so double quotes
    and characters outside the console code page arrive exactly. One trailing line break is removed. The file is the caller's: this
    script never deletes it, so delete it yourself after sending, and do not put it where other users can read it.
.PARAMETER ReplyTo
    The id of the message this answers. Required for an answer; use the instruction id for its result (a result closes the open
    task only when it carries that id).
.PARAMETER WaitAck
    Seconds to wait for the receipt ack (default 0: do not wait).
.PARAMETER WithdrawIfUnclaimed
    With -WaitAck: delete the message when no ack arrived in time (only when you will use another route instead).
.PARAMETER AsJson
    Print the result object as JSON.

.EXAMPLE
    .\Send-AgentMail.ps1 -Channel job1 -From orchestrator -To agent -Kind instruction -Text 'Run phase 1, report status.' -WaitAck 10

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
    [switch]$AsJson,
    [string]$TextFile = ''
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'AgentMail.ps1')

$result = $null
if ($TextFile) {
    if ($PSBoundParameters.ContainsKey('Text')) { $result = [pscustomobject]@{ Sent = $false; Reason = 'TextAndTextFile: give -Text or -TextFile, not both.' } }
    else {
        $full = $PSCmdlet.GetUnresolvedProviderPathFromPSPath($TextFile)
        if (-not [System.IO.File]::Exists($full)) { $result = [pscustomobject]@{ Sent = $false; Reason = 'TextFileMissing: the -TextFile path is not a file.' } }
        elseif (([System.IO.FileInfo]$full).Length -gt 64000) { $result = [pscustomobject]@{ Sent = $false; Reason = 'TooLong: the -TextFile is larger than any message can be (8000 characters).' } }
        else { $Text = [System.IO.File]::ReadAllText($full, (New-Object System.Text.UTF8Encoding($false))) -replace '\r?\n\z', '' }
    }
}
if (-not $result) { $result = Send-AgentMail -Channel $Channel -From $From -To $To -Kind $Kind -Text $Text -ReplyTo $ReplyTo -WaitAckMs ($WaitAck * 1000) -WithdrawIfUnclaimed:$WithdrawIfUnclaimed }
if ($AsJson) { $result | ConvertTo-Json -Compress }
elseif ($result.Sent) {
    $delivery = if ($null -eq $result.Delivered) { 'not waited for' } elseif ($result.Delivered) { "delivered in $($result.AckMs) ms" } else { 'not claimed yet' }
    Write-Output "MAIL SENT: id=$($result.Id) kind=$Kind $From->$To ($delivery). A delivery ack is receipt only, not proof the other side acted. In your chat write: To $(Get-AgentMailLabel $To): <the text>"
}
else { Write-Output "MAIL NOT SENT: $($result.Reason)" }
if ($result.Sent) { exit 0 } else { exit 2 }
