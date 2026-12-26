<#
.SYNOPSIS
    Sends one message to an agent chat (the other party of an agent-mailbox channel) by the fastest route that is safe:
    the two-way mailbox, then the UI sender, then
    the UI sender's conservative path.

.DESCRIPTION
    Tier 1, Mailbox: if the agent chat is listening on this window's channel (Receive-AgentMail.ps1 of the agent-mailbox
    skill is running and its heartbeat is fresh), the message is posted as a file and the listener claims it in about 0.2 s. Nothing is typed,
    no window is touched and the person at the keyboard is not disturbed. The message must be claimed within the
    ack timeout; otherwise it is withdrawn so it cannot arrive later as a duplicate.
    Tier 2, Ui: Send-CopilotPrompt.ps1 (all its guards: quiet wait, draft refusal, banners, own-host, exact read-back).
    Tier 3, Conservative: Send-CopilotPrompt.ps1 -Conservative (the older click-and-paste steps), tried only when tier 2
    failed in its input mechanics (read-back mismatch, paste or Send click failing, foreground not taken). A refusal
    that is a decision, not a mechanical failure (a draft in the input, the person is typing, off-screen input, a
    banner, own-host window, another agent holding the keyboard) is returned as it is: a second try would not help.
    When the chat is known to be listening but the mailbox could not deliver, the UI tiers use -Steer, because a
    listening chat is busy and a plain send would type into a busy chat.
    -Bootstrap sends the first message through the UI tiers and adds the one-line instructions that tell the worker to
    listen on the mailbox after each task (the mailbox cannot wake an idle chat).

.PARAMETER Hwnd
    Target window handle (hex). Optional when -TitleContains is given.

.PARAMETER TitleContains
    Resolve the target window by title substring. Used for the UI tiers; the channel name needs a handle or -Channel.

.PARAMETER Text
    The message. The mailbox accepts up to 8000 characters with line breaks; the UI tiers need a single line.

.PARAMETER Channel
    Mailbox channel. Default: derived from the window handle (w + hex digits).

.PARAMETER Mode
    Auto (default): mailbox, then Ui, then Conservative. Mailbox: only the mailbox. Ui: only the UI sender.
    Conservative: only the conservative UI sender.

.PARAMETER Bootstrap
    Send -Text as the worker's task by the UI tiers, with instructions to listen on the mailbox afterwards.

.PARAMETER StopListening
    Tell the listening worker to stop listening (a STOP message; no -Text needed).

.PARAMETER AckTimeoutSeconds
    How long to wait for the listener to claim a mailbox message (default 5).

.PARAMETER ReListenWaitSeconds
    A worker that has just taken a message is busy with it and listens again within seconds. When the last listener
    ended with a message or a timeout less than 20 s ago, wait up to this long (default 8) for a new one before using
    the UI. 0 turns the wait off.

.PARAMETER NewSession, Steer, OverwriteInput, AllowOwnHost, IgnoreBanners, IgnoreUserActivity, SpeakRequest
    Passed to Send-CopilotPrompt.ps1 for the UI tiers.

.PARAMETER QuietSeconds, MaxWaitSeconds
    Passed to Send-CopilotPrompt.ps1 for the UI tiers.

.PARAMETER WaitReply
    After a message is taken by mailbox, wait for the agent's next result, question or blocker message (or its answer to your own question) and return it:
    Reply (its text), ReplyKind (result, question, blocker or answer), ReplyId (answer a question with -Kind answer -ReplyTo <id>),
    ReplyFound, ReplyWaitMs and ReplyUpdates (the other messages that arrived with or before it; older ones are marked earlier). It reads the mailbox, not the chat, so it
    needs only the channel. The reply text is never written to the log. Only for mailbox sends: read a UI send's answer with
    Read-CopilotReply.ps1 as before.

.PARAMETER ReplyTimeoutSeconds
    How long -WaitReply waits for a result, question, blocker or answer (default 120).

.PARAMETER WaitListening
    With -Bootstrap: wait up to this many seconds for the worker to start listening. If it does not, and a card or
    permission prompt is waiting (the first listen command may ask for an Allow), the result says WorkerPending.
    Result fields Listening and ListeningNote. 0 (default) does not wait.

.PARAMETER Status
    List every mailbox channel: whether a listener is live, why the last one ended and how many messages wait, with a
    Display line. Nothing is sent. Use it to find an agent that was never stopped. With -Channel or -Hwnd it shows that
    channel only.

.PARAMETER NoLog
    Do not write the route entry (tier, timing, tiers tried; never text) into the channel's log for this send.

.PARAMETER Kind
    The mailbox message kind for a normal send: instruction (default), question, answer or status. A stop goes by -StopListening.
    Only the mailbox carries a kind; the UI tiers send the text as a prompt.

.PARAMETER ReplyTo
    The id of the message this answers. Required for -Kind answer (the id from ReplyId of -WaitReply).

.PARAMETER AsJson
    Return JSON.

.OUTPUTS
    Sent, Tier (Mailbox, Ui, Conservative or None), Channel, MessageId (mailbox), Attempts (one line per tier tried),
    ElapsedMs, Error, plus Preview (the first 120 characters of the message, on one line) and Display (one line for the
    orchestrator to show the person: direction, route, time and preview). No reply text is returned.

.EXAMPLE
    .\Send-AgentMessage.ps1 -Hwnd 0x240CCA -Text 'Now run the build and report errors.'
#>
[CmdletBinding()]
param(
    [string]$Hwnd,

    [string]$Text,

    [string]$TitleContains,

    [string]$Channel,

    [ValidateSet('Auto', 'Mailbox', 'Ui', 'Conservative')]
    [string]$Mode = 'Auto',

    [switch]$Bootstrap,

    [switch]$StopListening,

    [ValidateRange(1, 60)]
    [int]$AckTimeoutSeconds = 5,

    [ValidateRange(0, 60)]
    [int]$ReListenWaitSeconds = 8,

    [switch]$NewSession,

    [switch]$Steer,

    [switch]$OverwriteInput,

    [switch]$AllowOwnHost,

    [switch]$IgnoreBanners,

    [switch]$IgnoreUserActivity,

    [switch]$SpeakRequest,

    [ValidateRange(0, 600)]
    [int]$QuietSeconds = 3,

    [ValidateRange(0, 3600)]
    [int]$MaxWaitSeconds = 120,

    [switch]$WaitReply,

    [ValidateRange(5, 600)]
    [int]$ReplyTimeoutSeconds = 120,

    [ValidateRange(0, 600)]
    [int]$WaitListening = 0,

    [switch]$Status,

    [switch]$NoLog,

    [switch]$AsJson,

    [ValidateSet('instruction', 'question', 'answer', 'status')]
    [string]$Kind = 'instruction',

    [string]$ReplyTo = ''
)
if ($Hwnd -match '^\d+$') { $Hwnd = '0x{0:X}' -f [int64]$Hwnd }  # a bare number is decimal; hex needs 0x
$ErrorActionPreference = 'Stop'
$clock = [Diagnostics.Stopwatch]::StartNew()
# The two-way mailbox is the agent-mailbox skill, installed beside this one (<skills>\agent-mailbox\scripts).
$script:MailDir = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..\agent-mailbox\scripts'))
if (-not (Test-Path -LiteralPath (Join-Path $script:MailDir 'AgentMail.ps1'))) { throw "agent-mailbox is not installed next to agent-orchestrator (expected $script:MailDir). Install it with Install-Skills.ps1." }
. (Join-Path $script:MailDir 'AgentMail.ps1')
$script:ScriptDir = $PSScriptRoot
$senderPath = Join-Path $script:ScriptDir 'Send-CopilotPrompt.ps1'

# Failures of the input mechanics, where the older steps may still work. Anything else is a decision (a refusal) or
# a problem the same steps would meet again.
function Test-MechanicalUiFailure {
    param([string]$ErrorText)
    if ([string]::IsNullOrEmpty($ErrorText)) { return $false }
    return [bool]($ErrorText -match 'input never matched the prompt|read-back-mismatch|Send click failed|paste did not verify|Could not bring the target window to the foreground|verify-mismatch|verify-unstable|clipboard-unavailable')
}

function Invoke-UiSender {
    param([hashtable]$Arguments)
    try {
        $r = & $senderPath @Arguments 6>$null
        if ($null -eq $r) { return [pscustomobject]@{ Sent = $false; Attempts = 0; InputText = $null; Error = 'The sender returned nothing.' } }
        return $r
    }
    catch { return [pscustomobject]@{ Sent = $false; Attempts = 0; InputText = $null; Error = "SenderFailed: $($_.Exception.Message)" } }
}

# The worker may be unable to listen or answer because a card or permission prompt waits for the person. Same recognition as
# Watch-CopilotChatV2.ps1: "Allow this time", "Submit"/"Next question", or an enabled, on-screen "Allow" beside an enabled
# "Deny" of the same parent. Read-only UI Automation; $null when none is found or the window cannot be read.
function Get-WorkerPendingPrompt {
    param([string]$Handle)
    if (-not $Handle) { return $null }
    try {
        Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
        $A = [System.Windows.Automation.AutomationElement]
        $window = $A::FromHandle([IntPtr][Convert]::ToInt64($Handle, 16))
        $names = 'Allow this time', 'Submit', 'Next question', 'Allow'
        $conditions = [System.Windows.Automation.Condition[]]@($names | ForEach-Object { New-Object System.Windows.Automation.PropertyCondition($A::NameProperty, $_) })
        $any = New-Object System.Windows.Automation.OrCondition($conditions)
        foreach ($e in @($window.FindAll([System.Windows.Automation.TreeScope]::Descendants, $any))) {
            $info = $e.Current
            if ($info.IsOffscreen -or -not $info.IsEnabled) { continue }
            if ($info.Name -eq 'Allow this time') { return 'PermissionPrompt' }
            if ($info.Name -in 'Submit', 'Next question') { return 'ChoiceCard' }
            $parent = [System.Windows.Automation.TreeWalker]::ControlViewWalker.GetParent($e)
            if ($parent) {
                $deny = $parent.FindFirst([System.Windows.Automation.TreeScope]::Children, (New-Object System.Windows.Automation.PropertyCondition($A::NameProperty, 'Deny')))
                if ($deny -and $deny.Current.IsEnabled -and -not $deny.Current.IsOffscreen) { return 'PermissionPrompt' }
            }
        }
    }
    catch { }
    return $null
}

# The channel name for a window: w plus the handle in lower-case hex (a valid agent-mailbox name).
function Get-AgentLinkChannelName {
    param([Parameter(Mandatory)][string]$Hwnd)
    return ('w{0:x}' -f [Convert]::ToInt64($Hwnd, 16))
}

# Is the agent listening for the orchestrator on this channel? Read only: nothing is created.
function Get-AgentLinkState {
    param([Parameter(Mandatory)][string]$Channel)
    $paths = Get-AgentMailDirectionPaths -Channel $Channel -From orchestrator -To agent
    $s = Get-AgentMailListenerState -Paths $paths
    $started = 0
    $info = Read-AgentMailJson -Path $paths.Listener
    if ($info -and $info.PSObject.Properties['startedMs']) { $started = [int64]$info.startedMs }
    return [pscustomobject]@{ Registered = $s.Registered; Live = $s.Live; Reason = $s.Reason; ListenerPid = $s.ListenerPid; BeatAgeMs = $s.BeatAgeMs; ListenerStartedMs = $started; LastExitReason = $s.LastExitReason; LastExitAgeMs = $s.LastExitAgeMs; TimeoutsInARow = $s.TimeoutsInARow }
}

# One message from the orchestrator to the agent. An unclaimed message is withdrawn so it cannot arrive later as a duplicate.
function Send-AgentLinkMessage {
    param([Parameter(Mandatory)][string]$Channel, [AllowEmptyString()][string]$Text = '', [string]$Kind = 'instruction', [string]$ReplyTo = '', [int]$AckTimeoutMs = 5000)
    $r = Send-AgentMail -Channel $Channel -From orchestrator -To agent -Kind $Kind -Text $Text -ReplyTo $ReplyTo -WaitAckMs $AckTimeoutMs -WithdrawIfUnclaimed
    return [pscustomobject]@{ Delivered = [bool]($r.Delivered -eq $true); Id = $r.Id; AckMs = $r.AckMs; Reason = $r.Reason }
}

# True when a listener that started after $SinceMs is live (the agent took the message, worked and listens again).
function Wait-WorkerListeningAgain {
    param([int64]$SinceMs, [int]$TimeoutSeconds)
    $wait = [Diagnostics.Stopwatch]::StartNew()
    while ($wait.Elapsed.TotalSeconds -lt $TimeoutSeconds) {
        $s = Get-AgentLinkState -Channel $script:ChannelName
        if ($s.Live -and $s.ListenerStartedMs -gt $SinceMs) { return $true }
        Start-Sleep -Milliseconds 300
    }
    return $false
}

# The agent's next result, question, blocker or answer (an answer to a question of ours) for the message just sent. Nothing is
# dropped unseen: a message created before the send ($SinceMs), a result or answer that replies to a different message than
# $InstructionId, a status, and any further message of the same batch come back in Others as "kind: text" ("earlier kind: text"
# for the first two); heartbeats are dropped. Every claim is logged (ids and lengths) so the timeline shows it. Refused while
# another receiver is listening for the orchestrator on this channel (one receiver per direction). Found is false at the deadline.
function Wait-AgentReply {
    param([Parameter(Mandatory)][string]$ChannelName, [int64]$SinceMs, [int]$TimeoutSeconds, [string]$InstructionId = '')
    $paths = Initialize-AgentMailDirection -Channel $ChannelName -From agent -To orchestrator
    if ((Get-AgentMailListenerState -Paths $paths).Live) { throw 'A receiver is already listening for the orchestrator on this channel; stop it or read its output instead of using -WaitReply.' }
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $others = New-Object 'System.Collections.Generic.List[string]'
    while ($clock.Elapsed.TotalSeconds -lt $TimeoutSeconds) {
        $final = $null
        foreach ($m in @(Receive-AgentMailNow -Paths $paths)) {
            $k = [string]$m.kind
            Write-AgentMailLog -Channel $ChannelName -Entry ([ordered]@{ event = 'claim'; from = [string]$m.from; to = [string]$m.to; kind = $k; id = [string]$m.id; replyTo = [string]$m.replyTo; length = ([string]$m.text).Length })
            if ($k -ceq 'heartbeat') { continue }
            $before = ([int64]$m.createdMs -lt $SinceMs)
            $elsewhere = ($InstructionId -and $k -cin 'result', 'answer' -and [string]$m.replyTo -and [string]$m.replyTo -cne $InstructionId)
            if ($before -or $elsewhere) { $others.Add("earlier ${k}: $([string]$m.text)"); continue }
            if ($null -eq $final -and $k -cin 'result', 'question', 'blocker', 'answer') { $final = $m }
            else { $others.Add("${k}: $([string]$m.text)") }
        }
        if ($final) { return [pscustomobject]@{ Found = $true; Kind = [string]$final.kind; Id = [string]$final.id; Text = [string]$final.text; Others = @($others.ToArray()) } }
        Start-Sleep -Milliseconds 400
    }
    return [pscustomobject]@{ Found = $false; Kind = $null; Id = $null; Text = $null; Others = @($others.ToArray()) }
}

function Get-WorkerPendingError {
    param([string]$Kind)
    return "WorkerPending: the agent chat is waiting for a person to answer a $Kind, so it cannot take the message. Nothing was sent. Answer it (Select-ChoicePromptOption.ps1, Step 4), then send again."
}

# The task plus the agent-mailbox bootstrap lines, as one line (the UI sender needs a single line).
function New-BootstrapText {
    param([string]$Task, [string]$ChannelName)
    $boot = & (Join-Path $script:MailDir 'Get-AgentMailBootstrap.ps1') -Channel $ChannelName -As agent -Peer orchestrator
    $line = ((@($boot) -join ' ') -replace '\s+', ' ').Trim()
    return "$Task $line"
}

function Invoke-AgentMessage {
    param([string]$MessageText)
    $attempts = New-Object 'System.Collections.Generic.List[string]'
    $out = [pscustomobject]@{ Sent = $false; Tier = 'None'; Channel = $script:ChannelName; MessageId = $null; Attempts = $null; ElapsedMs = 0; Error = $null }
    $registered = $false

    if (($Mode -in 'Auto', 'Mailbox') -and -not $NewSession -and -not $Bootstrap) {
        try {
            $state = Get-AgentLinkState -Channel $script:ChannelName
            # A worker that has just taken a message is busy with it and listens again within seconds: wait for that
            # instead of typing into its chat. One that stopped, timed out long ago or never listened is not waited for.
            # An agent that stopped itself after two timeouts in a row is idle, not busy: no wait, no steer.
            $selfStopped = [bool]($state.LastExitReason -ceq 'timeout' -and $state.PSObject.Properties['TimeoutsInARow'] -and [int]$state.TimeoutsInARow -ge 2)
            if (-not $state.Live -and -not $selfStopped -and $ReListenWaitSeconds -gt 0 -and $state.LastExitReason -in 'message', 'timeout' -and $null -ne $state.LastExitAgeMs -and $state.LastExitAgeMs -lt 20000) {
                $wait = [Diagnostics.Stopwatch]::StartNew()
                while (-not $state.Live -and $wait.Elapsed.TotalSeconds -lt $ReListenWaitSeconds) { Start-Sleep -Milliseconds 100; $state = Get-AgentLinkState -Channel $script:ChannelName }
                $attempts.Add("Mailbox: waited $([int]$wait.ElapsedMilliseconds) ms for the worker to listen again ($(if ($state.Live) { 'it did' } else { 'it did not' }))")
            }
            # A chat that is listening, or has taken a message and not listened since, is busy: the UI tiers must steer it.
            $registered = [bool]($state.Registered -or (-not $selfStopped -and $state.LastExitReason -in 'message', 'timeout' -and $null -ne $state.LastExitAgeMs -and $state.LastExitAgeMs -lt 600000))
            if ($state.Live) {
                $posted = if ($StopListening) { Send-AgentLinkMessage -Channel $script:ChannelName -Text '' -Kind stop -AckTimeoutMs ($AckTimeoutSeconds * 1000) }
                          else { Send-AgentLinkMessage -Channel $script:ChannelName -Text $MessageText -Kind $Kind -ReplyTo $ReplyTo -AckTimeoutMs ($AckTimeoutSeconds * 1000) }
                $attempts.Add("Mailbox: $($posted.Reason)")
                if ($posted.Delivered) { $out.Sent = $true; $out.Tier = 'Mailbox'; $out.MessageId = $posted.Id; return $out }
                # A live listener that does not take a message is usually stuck on an approval card.
                $pendingKind = Get-WorkerPendingPrompt -Handle $Hwnd
                if ($pendingKind) { $out.Error = Get-WorkerPendingError -Kind $pendingKind; $attempts.Add("Mailbox: the agent is waiting on a $pendingKind"); $out.Attempts = @($attempts); return $out }
            }
            else { $attempts.Add("Mailbox: not used ($($state.Reason))") }
        }
        catch { $attempts.Add("Mailbox: error ($($_.Exception.Message))") }
        if ($Mode -eq 'Mailbox') { $out.Error = "Mailbox mode: not delivered. $($attempts[-1])"; $out.Attempts = @($attempts); return $out }
    }
    elseif ($Mode -eq 'Mailbox') { $out.Error = 'Mailbox mode cannot be used with -NewSession or -Bootstrap.'; return $out }
    if ($StopListening) { $out.Error = 'StopListening: no live listener on this channel, so nothing was sent.'; $out.Attempts = @($attempts); return $out }

    if (-not $Hwnd -and -not $TitleContains) { $out.Error = 'NoWindow: no -Hwnd or -TitleContains was given, so the UI tiers cannot run (nothing was typed).'; $out.Attempts = @($attempts); return $out }

    # The UI tiers.
    $uiArgs = @{ Text = $MessageText; Quiet = $true; QuietSeconds = $QuietSeconds; MaxWaitSeconds = $MaxWaitSeconds }
    if ($Hwnd) { $uiArgs.Hwnd = $Hwnd } else { $uiArgs.TitleContains = $TitleContains }
    foreach ($name in 'NewSession', 'AllowOwnHost', 'IgnoreBanners', 'IgnoreUserActivity', 'SpeakRequest', 'OverwriteInput') { if ((Get-Variable -Name $name -ValueOnly)) { $uiArgs[$name] = $true } }
    # A chat that was listening is busy (its listen command is running), so a plain send would type into a busy chat.
    if ($Steer -or ($registered -and -not $NewSession)) { $uiArgs.Steer = $true }

    foreach ($tier in @('Ui', 'Conservative')) {
        if ($Mode -eq 'Ui' -and $tier -ne 'Ui') { break }
        if ($Mode -eq 'Conservative' -and $tier -ne 'Conservative') { continue }
        $args2 = $uiArgs.Clone()
        if ($tier -eq 'Conservative') { $args2.Conservative = $true }
        $r = Invoke-UiSender -Arguments $args2
        if ($args2.ContainsKey('Steer') -and -not $Steer -and $r.Error -match '^SteerRequiresBusy') {
            # The listener had ended, so the chat is idle again: a plain send is right.
            $attempts.Add("$tier (steer): chat not busy; trying a plain send")
            $args2.Remove('Steer'); $r = Invoke-UiSender -Arguments $args2
        }
        if ($r.Sent) { $attempts.Add("${tier}: sent"); $out.Sent = $true; $out.Tier = $tier; $out.Attempts = @($attempts); return $out }
        $reason = if ($r.Error) { ([string]$r.Error -replace '\s+', ' ') } else { 'not sent' }
        if ($reason.Length -gt 160) { $reason = $reason.Substring(0, 160) + '...' }
        $attempts.Add("${tier}: $reason")
        $out.Error = [string]$r.Error
        if ($r.Error -match '^ChatBusy') {
            $pendingKind = Get-WorkerPendingPrompt -Handle $Hwnd
            if ($pendingKind) { $out.Error = Get-WorkerPendingError -Kind $pendingKind; $attempts.Add("${tier}: the agent is waiting on a $pendingKind") }
        }
        $mechanical = Test-MechanicalUiFailure -ErrorText ([string]$r.Error)
        if ($tier -eq 'Ui' -and $mechanical -and $Mode -eq 'Auto') {
            # A Send click that failed leaves our own prompt in the input; the second try may replace exactly that.
            if ($r.InputText -is [string] -and $r.InputText -ceq $MessageText) { $uiArgs.OverwriteInput = $true }
            continue
        }
        break
    }
    $out.Attempts = @($attempts)
    return $out
}

if ($Status) {
    $only = if ($Channel) { $Channel } elseif ($Hwnd) { Get-AgentLinkChannelName -Hwnd $Hwnd } else { '' }
    $rows = @(Get-AgentMailStatus -Channel $only | Where-Object { $_.Parties -ccontains 'orchestrator' -and $_.Parties -ccontains 'agent' })
    $live = 0
    $lines = @(foreach ($row in $rows) {
        $toAgent = @($row.Directions | Where-Object { $_.From -ceq 'orchestrator' })[0]
        $fromAgent = @($row.Directions | Where-Object { $_.From -ceq 'agent' })[0]
        if ($toAgent -and $toAgent.ListenerLive) { $live++ }
        $part = "$($row.Channel): agent " + $(if ($toAgent -and $toAgent.ListenerLive) { 'LISTENING' } else { 'not listening' }) + " ($(if ($toAgent) { $toAgent.ListenerReason } else { 'no direction' })"
        if ($toAgent -and $toAgent.LastExitReason) { $part += ", last ended: $($toAgent.LastExitReason) $([int]($toAgent.LastExitAgeMs / 1000)) s ago" }
        $part += ')'
        if ($row.OpenTask) { $part += $(if ($row.Overdue) { ", task OPEN and OVERDUE (silent $([int]($row.SilenceMs / 1000)) s)" } else { ", task open (last sign $([int]($row.SilenceMs / 1000)) s ago)" }) }
        if ($toAgent -and $toAgent.MessagesWaiting) { $part += ", $($toAgent.MessagesWaiting) message(s) waiting for the agent" }
        if ($fromAgent -and $fromAgent.MessagesWaiting) { $part += ", $($fromAgent.MessagesWaiting) message(s) waiting for the orchestrator" }
        $part })
    $report = [pscustomobject]@{ Channels = $rows; Live = $live; Display = "Mailbox status: $($rows.Count) channel(s), $live listening." + $(if ($lines) { ' ' + ($lines -join '; ') } else { '' }) }
    if ($AsJson) { $report | ConvertTo-Json -Depth 6 } else { $report }
    return
}
if (-not $Hwnd -and -not $TitleContains -and -not $Channel) { throw 'Pass -Hwnd, -TitleContains or -Channel.' }
if (-not $Channel) {
    if (-not $Hwnd) { throw 'The channel name is derived from -Hwnd; pass -Hwnd or -Channel.' }
    $Channel = Get-AgentLinkChannelName -Hwnd $Hwnd
}
$script:ChannelName = $Channel
if (-not (Test-AgentMailName $Channel)) { throw "Invalid channel name '$Channel': use lower-case letters, digits and - (at most 31 characters, not starting with -)." }
if (-not $StopListening -and [string]::IsNullOrWhiteSpace($Text)) { throw 'Pass -Text.' }
if ($Kind -ceq 'answer' -and -not $ReplyTo) { throw '-Kind answer needs -ReplyTo (the id of the question it answers).' }

$sendText = $Text
if ($Bootstrap) {
    if ($Text -match "[`r`n]") { throw '-Bootstrap needs a single-line task.' }
    $sendText = New-BootstrapText -Task $Text -ChannelName $Channel
    [void](Initialize-AgentMailDirection -Channel $Channel -From orchestrator -To agent)
    [void](Initialize-AgentMailDirection -Channel $Channel -From agent -To orchestrator)
}
$postedMs = Get-MailNowMs
$result = Invoke-AgentMessage -MessageText $sendText
$result.ElapsedMs = [int]$clock.ElapsedMilliseconds
if ($WaitReply -and $result.Sent -and -not $StopListening -and $result.Tier -ne 'Mailbox' -and -not $Bootstrap) {
    # A message typed into the chat without the mailbox instructions gets no mailbox reply; say so.
    Add-Member -InputObject $result -NotePropertyName ReplyFound -NotePropertyValue $false
    Add-Member -InputObject $result -NotePropertyName ReplyNote -NotePropertyValue "Not waited: the message went by $($result.Tier), not the mailbox. Read the chat, or check -Status."
}
elseif ($WaitReply -and $result.Sent -and -not $StopListening) {
    $replyClock = [Diagnostics.Stopwatch]::StartNew()
    $note = $null; $reply = $null
    try { $reply = Wait-AgentReply -ChannelName $Channel -SinceMs $postedMs -TimeoutSeconds $ReplyTimeoutSeconds -InstructionId $(if ($Kind -ceq 'instruction') { [string]$result.MessageId } else { '' }) }
    catch { $note = "The agent's reply could not be read: $($_.Exception.Message)" }
    $found = [bool]($reply -and $reply.Found)
    if (-not $found -and -not $note) {
        $pendingKind = Get-WorkerPendingPrompt -Handle $Hwnd
        $note = if ($pendingKind) { (Get-WorkerPendingError -Kind $pendingKind) } else { "No result, question, blocker or answer from the agent within $ReplyTimeoutSeconds s (it may still be working; Get-AgentMailSummary.ps1 shows its progress)." }
    }
    Add-Member -InputObject $result -NotePropertyName Reply -NotePropertyValue $(if ($found) { $reply.Text } else { $null })
    Add-Member -InputObject $result -NotePropertyName ReplyFound -NotePropertyValue $found
    Add-Member -InputObject $result -NotePropertyName ReplyKind -NotePropertyValue $(if ($found) { $reply.Kind } else { $null })
    Add-Member -InputObject $result -NotePropertyName ReplyId -NotePropertyValue $(if ($found) { $reply.Id } else { $null })
    Add-Member -InputObject $result -NotePropertyName ReplyUpdates -NotePropertyValue @($(if ($reply) { $reply.Others } else { @() }))
    Add-Member -InputObject $result -NotePropertyName ReplyWaitMs -NotePropertyValue ([int]$replyClock.ElapsedMilliseconds)
    if ($note) { Add-Member -InputObject $result -NotePropertyName ReplyNote -NotePropertyValue $note }
}
if ($Bootstrap -and $result.Sent -and $WaitListening -gt 0) {
    $listenClock = [Diagnostics.Stopwatch]::StartNew()
    $listening = Wait-WorkerListeningAgain -SinceMs $postedMs -TimeoutSeconds $WaitListening
    $note = $null
    if (-not $listening) {
        $pendingKind = Get-WorkerPendingPrompt -Handle $Hwnd
        $note = if ($pendingKind) { (Get-WorkerPendingError -Kind $pendingKind) } else { "The agent was not listening after $WaitListening s (it may still be on its task)." }
    }
    Add-Member -InputObject $result -NotePropertyName Listening -NotePropertyValue ([bool]$listening)
    if ($note) { Add-Member -InputObject $result -NotePropertyName ListeningNote -NotePropertyValue $note }
}
# Something the orchestrator can show the person, so the exchange is not invisible (message preview only, no reply text).
$shown = if ($StopListening) { '(stop listening)' } else { ([string]$Text -replace '\s+', ' ').Trim() }
if ($shown.Length -gt 120) { $shown = $shown.Substring(0, 120) + '...' }
Add-Member -InputObject $result -NotePropertyName Preview -NotePropertyValue $shown
$route = if ($result.Sent) { "via $($result.Tier) in $($result.ElapsedMs) ms" } else { "NOT SENT ($(([string]$result.Error -replace '\s+', ' ').Trim()))" }
Add-Member -InputObject $result -NotePropertyName Display -NotePropertyValue "To Agent ($route): $shown"
if (-not $NoLog) {
    # One route entry in the channel's own log (shown by Get-AgentMailSummary.ps1): tier, timing, tiers tried, lengths. Never text.
    $why = ([string]$result.Error -replace '\s+', ' ').Trim(); if ($why.Length -gt 300) { $why = $why.Substring(0, 300) + '...' }
    try { [void](Initialize-AgentMailChannel -Channel $Channel -From orchestrator -To agent) } catch { }   # the log needs the folder
    $entry = [ordered]@{ event = 'route'; mode = $Mode; bootstrap = [bool]$Bootstrap; stop = [bool]$StopListening; sent = [bool]$result.Sent; tier = $result.Tier; ms = $result.ElapsedMs; messageId = $result.MessageId; length = ([string]$Text).Length; attempts = @($result.Attempts); error = $why }
    if ($result.PSObject.Properties['ReplyFound']) { $entry.replyFound = [bool]$result.ReplyFound; $entry.replyKind = $result.ReplyKind; $entry.replyLength = $(if ($result.Reply) { ([string]$result.Reply).Length } else { 0 }); $entry.replyWaitMs = $result.ReplyWaitMs }
    Write-AgentMailLog -Channel $Channel -Entry $entry
}
if ($AsJson) { $result | ConvertTo-Json -Depth 3 } else { $result }
