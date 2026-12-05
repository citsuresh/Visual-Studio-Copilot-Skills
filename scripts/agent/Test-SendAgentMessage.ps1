<#
.SYNOPSIS
Offline checks of the tiered message router (mailbox, UI sender, conservative UI sender); no chat, UI or mailbox files.
.DESCRIPTION
Extracts the router's functions through its AST and mocks the mailbox and the UI sender. Nothing is sent anywhere.
#>
[CmdletBinding()]
param([string]$RouterPath)
$ErrorActionPreference = 'Stop'
if (-not $RouterPath) { $RouterPath = Join-Path $PSScriptRoot '..\..\agent-orchestrator\scripts\Send-AgentMessage.ps1' }
Set-StrictMode -Version 2
$ast = [Management.Automation.Language.Parser]::ParseFile((Resolve-Path $RouterPath).Path, [ref]$null, [ref]$null)
$script:assertions = 0
function Assert-True([bool]$Condition, [string]$Message) { $script:assertions++; if (-not $Condition) { throw $Message } }
foreach ($name in @('Test-MechanicalUiFailure', 'New-BootstrapText', 'Get-WorkerPendingError', 'Wait-AgentReply', 'Wait-WorkerListeningAgain', 'Invoke-AgentMessage')) {
    $fn = $ast.Find({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq $name }, $true)
    if (-not $fn) { throw "Missing function: $name" }
    . ([scriptblock]::Create($fn.Extent.Text))
}
# The real link wrappers, under other names, so they can be tested against the real agent-mailbox library while the router tests mock them.
$script:MailDir = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..\agent-mailbox\scripts'))
foreach ($pair in @(@('Get-AgentLinkState', 'Real-AgentLinkState'), @('Send-AgentLinkMessage', 'Real-AgentLinkMessage'), @('Get-AgentLinkChannelName', 'Real-AgentLinkChannelName'))) {
    $fn = $ast.Find({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq $pair[0] }, $true)
    if (-not $fn) { throw "Missing function: $($pair[0])" }
    . ([scriptblock]::Create(($fn.Extent.Text -replace ('function ' + $pair[0]), ('function ' + $pair[1]))))
}
function Reset-Scenario {
    $script:Hwnd = '0x240CCA'; $script:TitleContains = $null; $script:Text = 'hello'; $script:Mode = 'Auto'
    $script:Bootstrap = $false; $script:StopListening = $false; $script:AckTimeoutSeconds = 5
    $script:NewSession = $false; $script:Steer = $false; $script:OverwriteInput = $false; $script:AllowOwnHost = $false
    $script:IgnoreBanners = $false; $script:IgnoreUserActivity = $false; $script:SpeakRequest = $false
    $script:QuietSeconds = 3; $script:MaxWaitSeconds = 120; $script:ChannelName = 'w240cca'; $script:ReListenWaitSeconds = 8
    $script:state = [pscustomobject]@{ Registered = $false; Live = $false; Reason = 'NoListener'; ListenerPid = 0; BeatAgeMs = $null; LastExitReason = $null; LastExitAgeMs = $null }
    $script:post = [pscustomobject]@{ Delivered = $true; Id = 'abc123abc123'; AckMs = 250; Reason = 'Delivered' }
    $script:uiResults = New-Object 'System.Collections.Generic.Queue[object]'
    $script:calls = New-Object 'System.Collections.Generic.List[string]'
    $script:uiArgs = New-Object 'System.Collections.Generic.List[hashtable]'
    $script:postKinds = New-Object 'System.Collections.Generic.List[string]'
    $script:pending = $null; $script:pendingProbes = 0
    $script:Kind = 'instruction'; $script:ReplyTo = ''; $script:postArgs = New-Object 'System.Collections.Generic.List[hashtable]'
}
function Get-AgentLinkState { param($Channel) $script:calls.Add('state'); return $script:state }
function Send-AgentLinkMessage { param($Channel, $Text, $Kind = 'instruction', $ReplyTo = '', $AckTimeoutMs) $script:calls.Add('post'); $script:postKinds.Add($Kind); $script:postArgs.Add(@{ Kind = $Kind; ReplyTo = $ReplyTo; Text = $Text }); return $script:post }
function Get-WorkerPendingPrompt { param([string]$Handle) $script:pendingProbes++; return $script:pending }
function Invoke-UiSender { param([hashtable]$Arguments) $script:calls.Add('ui'); $script:uiArgs.Add($Arguments.Clone()); return $script:uiResults.Dequeue() }
function New-Ui([bool]$Sent, [string]$Err = $null, [string]$InputValue = $null) { [pscustomobject]@{ Sent = $Sent; Attempts = 1; InputText = $InputValue; Error = $Err } }

# ---- which failures are worth the older steps ----
foreach ($mechanical in @('Not sent; input never matched the prompt. Last error: read-back-mismatch: x', 'Send click failed: element-not-found ', 'Could not bring the target window to the foreground, even after a second try.', 'verify-unstable: changed')) {
    Assert-True (Test-MechanicalUiFailure -ErrorText $mechanical) "Mechanical failure not recognised: $mechanical"
}
foreach ($decision in @($null, '', 'InputNotEmpty: the chat input holds a draft.', 'UserActive: the keyboard stayed in use', 'DoNotDisturb (PresentationMode): x', 'InputOffScreen: the chat input centre', 'Chat shows HarnessWorkspaceMismatchBanner: x', 'OwnHostWindow: window 0x1 belongs to process 4', 'UiBusy: other agents kept the keyboard', 'SessionNotPresent: locked', 'Window 0x1 is on another virtual desktop', 'SteerRequiresBusy: no', 'ChatBusy: the chat is working (it shows Stop or Steer instead of Send), so nothing was typed.', 'SenderFailed: boom')) {
    Assert-True (-not (Test-MechanicalUiFailure -ErrorText $decision)) "A refusal or decision must not be retried with the older steps: $decision"
}

# ---- tier 1: a live listener takes the message ----
Reset-Scenario; $state = $script:state; $script:state = [pscustomobject]@{ Registered = $true; Live = $true; Reason = 'Listening'; ListenerPid = 4; BeatAgeMs = 100; LastExitReason = $null; LastExitAgeMs = $null }
$r = Invoke-AgentMessage -MessageText 'go'
Assert-True ($r.Sent -and $r.Tier -eq 'Mailbox' -and $r.MessageId -eq 'abc123abc123' -and $script:calls -notcontains 'ui') 'A delivered mailbox message must be the whole send: no UI call.'

# ---- mailbox did not take it: UI tier, steer because the chat was listening ----
Reset-Scenario; $script:state = [pscustomobject]@{ Registered = $true; Live = $true; Reason = 'Listening'; ListenerPid = 4; BeatAgeMs = 100; LastExitReason = $null; LastExitAgeMs = $null }
$script:post = [pscustomobject]@{ Delivered = $false; Id = 'x'; AckMs = $null; Reason = 'NotClaimed: withdrawn' }
$script:uiResults.Enqueue((New-Ui $true))
$r = Invoke-AgentMessage -MessageText 'go'
Assert-True ($r.Sent -and $r.Tier -eq 'Ui' -and $script:uiArgs.Count -eq 1 -and $script:uiArgs[0].Steer -eq $true -and -not $script:uiArgs[0].ContainsKey('Conservative')) 'After an unclaimed mailbox message the UI sender must run with -Steer (a listening chat is busy).'
Assert-True (($r.Attempts -join '|') -match 'Mailbox: NotClaimed' -and ($r.Attempts -join '|') -match 'Ui: sent') 'The result must list each tier tried.'

# ---- stale registration, chat idle again: steer refused, plain send follows ----
Reset-Scenario; $script:state = [pscustomobject]@{ Registered = $true; Live = $false; Reason = 'HeartbeatStale'; ListenerPid = 4; BeatAgeMs = 9000; LastExitReason = $null; LastExitAgeMs = $null }
$script:uiResults.Enqueue((New-Ui $false 'SteerRequiresBusy: the visible input area does not confirm a busy chat; nothing was typed or clicked.'))
$script:uiResults.Enqueue((New-Ui $true))
$r = Invoke-AgentMessage -MessageText 'go'
Assert-True ($r.Sent -and $r.Tier -eq 'Ui' -and $script:uiArgs.Count -eq 2 -and $script:uiArgs[0].Steer -eq $true -and -not $script:uiArgs[1].ContainsKey('Steer')) 'A stale listener whose chat is idle again must fall back to a plain send after the steer is refused.'
Assert-True ($script:calls -notcontains 'post') 'A stale listener must never be posted to.'

# ---- never listened: plain UI send ----
Reset-Scenario; $script:uiResults.Enqueue((New-Ui $true))
$r = Invoke-AgentMessage -MessageText 'go'
Assert-True ($r.Sent -and $r.Tier -eq 'Ui' -and -not $script:uiArgs[0].ContainsKey('Steer') -and $script:uiArgs[0].Quiet -eq $true -and $script:uiArgs[0].Hwnd -eq '0x240CCA') 'With no mailbox history the first tier is a plain, quiet UI send to the window.'

# ---- tier 3: only for mechanical failures ----
Reset-Scenario; $script:uiResults.Enqueue((New-Ui $false 'Not sent; input never matched the prompt. Last error: read-back-mismatch: x' 'garbled')); $script:uiResults.Enqueue((New-Ui $true))
$r = Invoke-AgentMessage -MessageText 'go'
Assert-True ($r.Sent -and $r.Tier -eq 'Conservative' -and $script:uiArgs.Count -eq 2 -and $script:uiArgs[1].Conservative -eq $true -and -not $script:uiArgs[1].ContainsKey('OverwriteInput')) 'A mechanical failure must retry once with -Conservative, without overwriting text that is not ours.'
Reset-Scenario; $script:uiResults.Enqueue((New-Ui $false 'Send click failed: element-not-found ' 'go')); $script:uiResults.Enqueue((New-Ui $true))
$r = Invoke-AgentMessage -MessageText 'go'
Assert-True ($r.Sent -and $r.Tier -eq 'Conservative' -and $script:uiArgs[1].OverwriteInput -eq $true) 'After a failed Send click that left exactly our own prompt, the second try may replace it.'
Reset-Scenario; $script:uiResults.Enqueue((New-Ui $false 'InputNotEmpty: the chat input holds a draft. DraftLength=3'))
$r = Invoke-AgentMessage -MessageText 'go'
Assert-True (-not $r.Sent -and $r.Tier -eq 'None' -and $script:uiArgs.Count -eq 1 -and $r.Error -match '^InputNotEmpty') 'A draft refusal must be returned as it is; the older steps would meet the same draft.'
Reset-Scenario; $script:uiResults.Enqueue((New-Ui $false 'UserActive: the keyboard or mouse stayed in use for 120 s.'))
$r = Invoke-AgentMessage -MessageText 'go'
Assert-True (-not $r.Sent -and $script:uiArgs.Count -eq 1) 'A person at the keyboard must not trigger a second UI attempt.'
Reset-Scenario; $script:uiResults.Enqueue((New-Ui $false 'Send click failed: x')); $script:uiResults.Enqueue((New-Ui $false 'Not sent; input never matched the prompt.'))
$r = Invoke-AgentMessage -MessageText 'go'
Assert-True (-not $r.Sent -and $r.Tier -eq 'None' -and $script:uiArgs.Count -eq 2 -and $r.Error -match 'never matched' -and @($r.Attempts).Count -eq 3 -and (@($r.Attempts)[0] -match '^Mailbox: not used')) 'When both UI tiers fail the result must say so with each reason and stop.'

# ---- modes and switches ----
Reset-Scenario; $script:Mode = 'Mailbox'
$r = Invoke-AgentMessage -MessageText 'go'
Assert-True (-not $r.Sent -and $script:uiArgs.Count -eq 0 -and $r.Error -match '^Mailbox mode: not delivered') 'Mailbox mode must never fall back to the UI.'
Reset-Scenario; $script:Mode = 'Ui'; $script:uiResults.Enqueue((New-Ui $false 'Send click failed: x'))
$r = Invoke-AgentMessage -MessageText 'go'
Assert-True (-not $r.Sent -and $script:calls -notcontains 'state' -and $script:calls -notcontains 'post' -and $script:uiArgs.Count -eq 1) 'Ui mode must not consult the mailbox and must not try the conservative tier.'
Reset-Scenario; $script:Mode = 'Conservative'; $script:uiResults.Enqueue((New-Ui $true))
$r = Invoke-AgentMessage -MessageText 'go'
Assert-True ($r.Sent -and $r.Tier -eq 'Conservative' -and $script:uiArgs.Count -eq 1 -and $script:uiArgs[0].Conservative -eq $true -and $script:calls -notcontains 'post') 'Conservative mode must go straight to the conservative sender.'
Reset-Scenario; $script:NewSession = $true; $script:state = [pscustomobject]@{ Registered = $true; Live = $true; Reason = 'Listening'; ListenerPid = 4; BeatAgeMs = 1; LastExitReason = $null; LastExitAgeMs = $null }; $script:uiResults.Enqueue((New-Ui $true))
$r = Invoke-AgentMessage -MessageText 'go'
Assert-True ($r.Sent -and $r.Tier -eq 'Ui' -and $script:calls -notcontains 'post' -and $script:uiArgs[0].NewSession -eq $true -and -not $script:uiArgs[0].ContainsKey('Steer')) 'A new session can only be made through the UI, and is never a steer.'
Reset-Scenario; $script:Bootstrap = $true; $script:uiResults.Enqueue((New-Ui $true))
$r = Invoke-AgentMessage -MessageText 'go'
Assert-True ($r.Sent -and $script:calls -notcontains 'post') 'Bootstrap goes through the UI tiers: an idle chat cannot be woken by a mailbox.'
Reset-Scenario; $script:Steer = $true; $script:uiResults.Enqueue((New-Ui $true))
$r = Invoke-AgentMessage -MessageText 'go'
Assert-True ($script:uiArgs[0].Steer -eq $true) 'An explicit -Steer must reach the UI sender.'
Reset-Scenario; $script:AllowOwnHost = $true; $script:IgnoreUserActivity = $true; $script:Hwnd = $null; $script:TitleContains = 'My window'; $script:uiResults.Enqueue((New-Ui $true))
$r = Invoke-AgentMessage -MessageText 'go'
Assert-True ($script:uiArgs[0].AllowOwnHost -eq $true -and $script:uiArgs[0].IgnoreUserActivity -eq $true -and $script:uiArgs[0].TitleContains -eq 'My window' -and -not $script:uiArgs[0].ContainsKey('Hwnd') -and -not $script:uiArgs[0].ContainsKey('IgnoreBanners')) 'Pass-through switches and the title lookup must reach the UI sender, and only those that were given.'

# ---- no window: the UI tiers cannot run, and say so ----
Reset-Scenario; $script:Hwnd = $null; $script:TitleContains = $null
$r = Invoke-AgentMessage -MessageText 'go'
Assert-True (-not $r.Sent -and $r.Error -match '^NoWindow' -and $script:uiArgs.Count -eq 0) 'With a channel but no window the UI tiers must be refused clearly, with nothing typed.'

# ---- stop ----
Reset-Scenario; $script:StopListening = $true; $script:state = [pscustomobject]@{ Registered = $true; Live = $true; Reason = 'Listening'; ListenerPid = 4; BeatAgeMs = 1; LastExitReason = $null; LastExitAgeMs = $null }
$r = Invoke-AgentMessage -MessageText $null
Assert-True ($r.Sent -and $r.Tier -eq 'Mailbox' -and $script:postKinds[0] -eq 'stop') 'StopListening must post a stop message.'
Reset-Scenario; $script:StopListening = $true
$r = Invoke-AgentMessage -MessageText $null
Assert-True (-not $r.Sent -and $script:uiArgs.Count -eq 0 -and $r.Error -match '^StopListening') 'StopListening with no live listener must send nothing, not type "stop" into a chat.'

# ---- the message kind and reply id reach the mailbox; a stop is always a stop ----
Reset-Scenario; $script:state = [pscustomobject]@{ Registered = $true; Live = $true; Reason = 'Listening'; ListenerPid = 4; BeatAgeMs = 1; LastExitReason = $null; LastExitAgeMs = $null }
$r = Invoke-AgentMessage -MessageText 'go'
Assert-True ($r.Sent -and $script:postArgs[0].Kind -eq 'instruction' -and $script:postArgs[0].Text -eq 'go') 'A normal send is an instruction.'
Reset-Scenario; $script:Kind = 'answer'; $script:ReplyTo = 'q123'; $script:state = [pscustomobject]@{ Registered = $true; Live = $true; Reason = 'Listening'; ListenerPid = 4; BeatAgeMs = 1; LastExitReason = $null; LastExitAgeMs = $null }
$r = Invoke-AgentMessage -MessageText 'blue'
Assert-True ($r.Sent -and $script:postArgs[0].Kind -eq 'answer' -and $script:postArgs[0].ReplyTo -eq 'q123') 'An answer must carry its kind and the id of the question.'
Reset-Scenario; $script:Kind = 'question'; $script:StopListening = $true; $script:state = [pscustomobject]@{ Registered = $true; Live = $true; Reason = 'Listening'; ListenerPid = 4; BeatAgeMs = 1; LastExitReason = $null; LastExitAgeMs = $null }
$r = Invoke-AgentMessage -MessageText $null
Assert-True ($r.Sent -and $script:postArgs[0].Kind -eq 'stop' -and $script:postArgs[0].Text -eq '') 'A stop is sent as kind stop with no text, whatever -Kind says.'

# ---- a worker that just took a message listens again within seconds: wait for it instead of typing ----
function New-StateObject([bool]$Live, [string]$ExitReason, $ExitAgeMs) { [pscustomobject]@{ Registered = $Live; Live = $Live; Reason = $(if ($Live) { 'Listening' } else { 'NoListener' }); ListenerPid = 4; BeatAgeMs = 1; LastExitReason = $ExitReason; LastExitAgeMs = $ExitAgeMs } }
Reset-Scenario; $script:stateQueue = New-Object 'System.Collections.Generic.Queue[object]'
foreach ($s in @((New-StateObject $false 'message' 3000), (New-StateObject $false 'message' 3200), (New-StateObject $true $null $null))) { $script:stateQueue.Enqueue($s) }
function Get-AgentLinkState { param($Channel) $script:calls.Add('state'); if ($script:stateQueue.Count -gt 1) { return $script:stateQueue.Dequeue() } else { return $script:stateQueue.Peek() } }
$r = Invoke-AgentMessage -MessageText 'go'
Assert-True ($r.Sent -and $r.Tier -eq 'Mailbox' -and ($r.Attempts -join '|') -eq '' -or ($r.Sent -and $r.Tier -eq 'Mailbox' -and $script:uiArgs.Count -eq 0)) 'A worker that has just taken a message must be waited for, then given the message by mailbox, with no UI send.'
Reset-Scenario; $script:stateQueue = New-Object 'System.Collections.Generic.Queue[object]'; $script:stateQueue.Enqueue((New-StateObject $false 'message' 3000)); $script:ReListenWaitSeconds = 1
$script:uiResults.Enqueue((New-Ui $true))
$r = Invoke-AgentMessage -MessageText 'go'
Assert-True ($r.Sent -and $r.Tier -eq 'Ui' -and $script:uiArgs[0].Steer -eq $true -and ($r.Attempts -join '|') -match 'it did not') 'A worker that does not listen again in time is steered by the UI (it is busy), not sent a plain message.'
foreach ($case in @(@{ Reason = 'stop'; Age = 3000; Label = 'told to stop' }, @{ Reason = 'message'; Age = 60000; Label = 'last listened a minute ago' }, @{ Reason = $null; Age = $null; Label = 'never listened' })) {
    Reset-Scenario; $script:stateQueue = New-Object 'System.Collections.Generic.Queue[object]'; $script:stateQueue.Enqueue((New-StateObject $false $case.Reason $case.Age)); $script:uiResults.Enqueue((New-Ui $true))
    $r = Invoke-AgentMessage -MessageText 'go'
    Assert-True ($r.Sent -and $r.Tier -eq 'Ui' -and ($r.Attempts -join '|') -notmatch 'waited') "A worker $($case.Label) must not be waited for."
}
Reset-Scenario; $script:stateQueue = New-Object 'System.Collections.Generic.Queue[object]'; $script:stateQueue.Enqueue((New-StateObject $false 'stop' 3000)); $script:uiResults.Enqueue((New-Ui $true))
$r = Invoke-AgentMessage -MessageText 'go'
Assert-True (-not $script:uiArgs[0].ContainsKey('Steer')) 'A worker that was told to stop is idle: a plain send, not a steer.'
Reset-Scenario; $script:ReListenWaitSeconds = 0; $script:stateQueue = New-Object 'System.Collections.Generic.Queue[object]'; $script:stateQueue.Enqueue((New-StateObject $false 'timeout' 2000)); $script:uiResults.Enqueue((New-Ui $true))
$r = Invoke-AgentMessage -MessageText 'go'
Assert-True ($r.Sent -and ($r.Attempts -join '|') -notmatch 'waited' -and $script:uiArgs[0].Steer -eq $true) 'With the wait turned off the UI sender runs at once, steering a chat that was listening.'
Reset-Scenario; $script:stateQueue = New-Object 'System.Collections.Generic.Queue[object]'; $selfStop = New-StateObject $false 'timeout' 3000; $selfStop | Add-Member -NotePropertyName TimeoutsInARow -NotePropertyValue 2; $script:stateQueue.Enqueue($selfStop); $script:uiResults.Enqueue((New-Ui $true))
$r = Invoke-AgentMessage -MessageText 'go'
Assert-True ($r.Sent -and ($r.Attempts -join '|') -notmatch 'waited' -and -not $script:uiArgs[0].ContainsKey('Steer')) 'An agent that stopped itself after two timeouts is idle: no wait and a plain UI send, not a steer.'
# ---- a worker waiting on an approval card is reported as such, not retried through the UI ----
function Get-AgentLinkState { param($Channel) $script:calls.Add('state'); return $script:state }   # the plain mock again (the block above used a queue)
Reset-Scenario; $script:state = [pscustomobject]@{ Registered = $true; Live = $true; Reason = 'Listening'; ListenerPid = 4; BeatAgeMs = 100; LastExitReason = $null; LastExitAgeMs = $null }
$script:post = [pscustomobject]@{ Delivered = $false; Id = 'x'; AckMs = $null; Reason = 'NotClaimed: withdrawn' }; $script:pending = 'PermissionPrompt'
$r = Invoke-AgentMessage -MessageText 'go'
Assert-True (-not $r.Sent -and $r.Error -match '^WorkerPending: .*PermissionPrompt.*Nothing was sent' -and $script:uiArgs.Count -eq 0) 'A live listener that does not take a message while a permission prompt waits must be reported as WorkerPending, with no UI send.'
Reset-Scenario; $script:state = [pscustomobject]@{ Registered = $true; Live = $true; Reason = 'Listening'; ListenerPid = 4; BeatAgeMs = 100; LastExitReason = $null; LastExitAgeMs = $null }
$script:post = [pscustomobject]@{ Delivered = $false; Id = 'x'; AckMs = $null; Reason = 'NotClaimed: withdrawn' }; $script:uiResults.Enqueue((New-Ui $true))
$r = Invoke-AgentMessage -MessageText 'go'
Assert-True ($r.Sent -and $r.Tier -eq 'Ui' -and $script:pendingProbes -eq 1) 'With no pending card an unclaimed message must still fall back to the UI.'
Reset-Scenario; $script:uiResults.Enqueue((New-Ui $false 'ChatBusy: the chat is working (it shows Stop or Steer instead of Send), so nothing was typed. Wait until it is idle, or pass -Steer to redirect it.')); $script:pending = 'ChoiceCard'
$r = Invoke-AgentMessage -MessageText 'go'
Assert-True (-not $r.Sent -and $r.Error -match '^WorkerPending: .*ChoiceCard' -and $script:uiArgs.Count -eq 1) 'A busy refusal while a question card waits must say the worker is waiting for an answer, without a second try.'
Reset-Scenario; $script:uiResults.Enqueue((New-Ui $false 'ChatBusy: the chat is working (it shows Stop or Steer instead of Send), so nothing was typed. Wait until it is idle, or pass -Steer to redirect it.'))
$r = Invoke-AgentMessage -MessageText 'go'
Assert-True (-not $r.Sent -and $r.Error -match '^ChatBusy' -and $script:uiArgs.Count -eq 1) 'A busy refusal with no pending card must stay a plain ChatBusy.'
Reset-Scenario; $script:Hwnd = $null; $script:TitleContains = 'My window'; $script:pending = 'PermissionPrompt'; $script:uiResults.Enqueue((New-Ui $false 'ChatBusy: the chat is working, so nothing was typed.'))
$r = Invoke-AgentMessage -MessageText 'go'
Assert-True ($r.Error -match '^WorkerPending' -or $r.Error -match '^ChatBusy') 'Without a window handle the probe is skipped by the real function; the router still reports the UI result.'
Assert-True ((Get-WorkerPendingError -Kind 'PermissionPrompt') -match 'Select-ChoicePromptOption') 'The pending message must say how to answer.'
$script:ChannelName = 'w240cca'
$script:waitStates = New-Object 'System.Collections.Generic.Queue[object]'
function New-WaitState([bool]$Live, [int64]$Started) { [pscustomobject]@{ Live = $Live; ListenerStartedMs = $Started } }
function Get-AgentLinkState { param($Channel) if ($script:waitStates.Count -gt 1) { return $script:waitStates.Dequeue() } else { return $script:waitStates.Peek() } }
foreach ($s in @((New-WaitState $true 1000), (New-WaitState $false 1000), (New-WaitState $true 5000))) { $script:waitStates.Enqueue($s) }
Assert-True (Wait-WorkerListeningAgain -SinceMs 3000 -TimeoutSeconds 5) 'A listener that started after the message was posted means the worker listens again.'
$script:waitStates.Clear(); foreach ($s in @((New-WaitState $true 1000))) { $script:waitStates.Enqueue($s) }
Assert-True (-not (Wait-WorkerListeningAgain -SinceMs 3000 -TimeoutSeconds 1)) 'The listener that was already running when the message was posted must not count as listening again.'
$script:waitStates.Clear(); $script:waitStates.Enqueue((New-WaitState $false 0))
Assert-True (-not (Wait-WorkerListeningAgain -SinceMs 3000 -TimeoutSeconds 1)) 'No listener means not listening again.'
# ---- an exception in the mailbox layer is a tier failure, not the end ----
Reset-Scenario
function Get-AgentLinkState { param($Channel) throw 'disk error' }
$script:uiResults.Enqueue((New-Ui $true))
$r = Invoke-AgentMessage -MessageText 'go'
Assert-True ($r.Sent -and $r.Tier -eq 'Ui' -and ($r.Attempts -join '|') -match 'Mailbox: error \(disk error\)') 'A failing mailbox layer must fall back to the UI sender.'

# ---- bootstrap text (the real agent-mailbox bootstrap) ----
$text = New-BootstrapText -Task 'Fix the build.' -ChannelName 'w240cca'
Assert-True ($text -match '^Fix the build\. Mailbox mode' -and $text -match "channel 'w240cca'; you are 'agent', the other agent is 'orchestrator'" -and $text -match 'Receive-AgentMail\.ps1" -Channel w240cca -As agent -Peer orchestrator' -and $text -match 'Send-AgentMail\.ps1' -and $text -match "'From Orchestrator: <text>'" -and $text -match 'hardware' -and $text -notmatch "[`r`n]") 'The bootstrap must be one line carrying the task, the exact receive and send commands, the To/From rule and the approval rule.'
Assert-True ($text -notmatch 'Wait-AgentMailbox|MAILBOX MESSAGE|Replying to orchestrator') 'The old one-way mailbox text must be gone from the bootstrap.'

# ---- the real wrappers against the real library, in a throw-away root ----
Set-StrictMode -Off
$savedRoot = $env:AGENTMAIL_ROOT
$testRoot = Join-Path ([IO.Path]::GetTempPath()) ('sendmsg-test-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$env:AGENTMAIL_ROOT = $testRoot
try {
    . (Join-Path $script:MailDir 'AgentMail.ps1')
    Assert-True ((Real-AgentLinkChannelName -Hwnd '0x240CCA') -ceq 'w240cca' -and (Test-AgentMailName (Real-AgentLinkChannelName -Hwnd '0xFFFFFFFFFFFF'))) 'The channel name is w plus lower-case hex and must be a valid mailbox name.'
    $idle = Real-AgentLinkState -Channel 'lk1'
    Assert-True (-not $idle.Live -and -not $idle.Registered -and $idle.Reason -eq 'NoListener' -and $idle.ListenerStartedMs -eq 0 -and -not (Test-Path -LiteralPath $testRoot)) 'The state of an unused channel is not listening, and reading it must create nothing.'
    # a real receiver in another process, then the real send through the wrapper
    $recvOut = Join-Path $testRoot 'recv.txt'
    New-Item -ItemType Directory -Path $testRoot -Force | Out-Null
    $proc = Start-Process -FilePath powershell.exe -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', ('"' + (Join-Path $script:MailDir 'Receive-AgentMail.ps1') + '"'), '-Channel', 'lk1', '-As', 'agent', '-Peer', 'orchestrator', '-WaitSeconds', '15') -RedirectStandardOutput $recvOut -WindowStyle Hidden -PassThru
    $live = $false; $limit = [Diagnostics.Stopwatch]::StartNew()
    while (-not $live -and $limit.Elapsed.TotalSeconds -lt 20) { Start-Sleep -Milliseconds 300; $live = (Real-AgentLinkState -Channel 'lk1').Live }
    $st = Real-AgentLinkState -Channel 'lk1'
    Assert-True ($live -and $st.Registered -and $st.ListenerStartedMs -gt 0 -and $st.ListenerPid -eq $proc.Id) 'A running receiver must read as listening, with its start time and process id.'
    $posted = Real-AgentLinkMessage -Channel 'lk1' -Text 'hello agent' -Kind 'instruction' -AckTimeoutMs 8000
    Assert-True ($posted.Delivered -and $posted.Id -and $posted.Reason -eq 'Delivered') "The wrapper must deliver to a live receiver: $($posted.Reason)"
    [void]$proc.WaitForExit(20000)
    Assert-True ((Get-Content -LiteralPath $recvOut -Raw) -match 'kind=instruction from=orchestrator' -and (Get-Content -LiteralPath $recvOut -Raw) -match 'hello agent') 'The receiver must print the instruction exactly as sent.'
    $nobody = Real-AgentLinkMessage -Channel 'lk2' -Text 'anyone?' -Kind 'instruction' -AckTimeoutMs 1000
    Assert-True (-not $nobody.Delivered -and $nobody.Reason -match '^NotClaimed') 'With nobody listening the wrapper reports not delivered, and the message is withdrawn.'
    $none = Real-AgentLinkMessage -Channel 'lk2' -Text '' -Kind 'answer' -AckTimeoutMs 100
    Assert-True (-not $none.Delivered -and $none.Reason -match '^Empty|^NeedsReplyTo') 'An empty or id-less message is refused by the library and reported, not thrown.'
    # reading the agent's reply from the mailbox
    $now = Get-MailNowMs
    [void](Send-AgentMail -Channel 'lk3' -From agent -To orchestrator -Kind status -Text 'step 1')
    [void](Send-AgentMail -Channel 'lk3' -From agent -To orchestrator -Kind heartbeat -Text '')
    [void](Send-AgentMail -Channel 'lk3' -From agent -To orchestrator -Kind question -Text 'which colour?')
    $reply = Wait-AgentReply -ChannelName 'lk3' -SinceMs ($now - 1000) -TimeoutSeconds 5
    Assert-True ($reply.Found -and $reply.Kind -eq 'question' -and $reply.Text -ceq 'which colour?' -and $reply.Id -and @($reply.Others).Count -eq 1 -and @($reply.Others)[0] -ceq 'status: step 1') 'The reply is the question; the status before it comes back in Others and the heartbeat is dropped.'
    [void](Send-AgentMail -Channel 'lk3' -From agent -To orchestrator -Kind result -Text 'done blue' -ReplyTo 'abc')
    $reply = Wait-AgentReply -ChannelName 'lk3' -SinceMs ($now - 1000) -TimeoutSeconds 5
    Assert-True ($reply.Found -and $reply.Kind -eq 'result' -and $reply.Text -ceq 'done blue') 'A result ends the wait.'
    [void](Send-AgentMail -Channel 'lk3' -From agent -To orchestrator -Kind blocker -Text 'stuck')
    $reply = Wait-AgentReply -ChannelName 'lk3' -SinceMs ($now - 1000) -TimeoutSeconds 5
    Assert-True ($reply.Found -and $reply.Kind -eq 'blocker') 'A blocker ends the wait.'
    [void](Send-AgentMail -Channel 'lk3' -From agent -To orchestrator -Kind result -Text 'old')
    $future = Wait-AgentReply -ChannelName 'lk3' -SinceMs ((Get-MailNowMs) + 60000) -TimeoutSeconds 1
    Assert-True (-not $future.Found -and @($future.Others).Count -eq 1 -and @($future.Others)[0] -ceq 'earlier result: old') 'A message created before the send must not count as the reply, and must not be dropped unseen.'
    $mine = Real-AgentLinkMessage -Channel 'lk6' -Text 'task' -Kind 'instruction' -AckTimeoutMs 100
    $since = (Get-MailNowMs) - 1000
    [void](Send-AgentMail -Channel 'lk6' -From agent -To orchestrator -Kind result -Text 'for another task' -ReplyTo 'otherid1')
    [void](Send-AgentMail -Channel 'lk6' -From agent -To orchestrator -Kind result -Text 'for this task' -ReplyTo $mine.Id)
    $got = Wait-AgentReply -ChannelName 'lk6' -SinceMs $since -TimeoutSeconds 3 -InstructionId $mine.Id
    Assert-True ($got.Found -and $got.Text -ceq 'for this task' -and @($got.Others) -contains 'earlier result: for another task') 'A result that replies to a different message must not be taken as the reply, and must stay visible.'
    [void](Send-AgentMail -Channel 'lk6' -From agent -To orchestrator -Kind result -Text 'no reply id')
    $got = Wait-AgentReply -ChannelName 'lk6' -SinceMs $since -TimeoutSeconds 3 -InstructionId $mine.Id
    Assert-True ($got.Found -and $got.Text -ceq 'no reply id') 'A result without a reply id is accepted.'
    [void](Send-AgentMail -Channel 'lk6' -From agent -To orchestrator -Kind answer -Text 'blue' -ReplyTo 'q1')
    $got = Wait-AgentReply -ChannelName 'lk6' -SinceMs $since -TimeoutSeconds 3 -InstructionId 'q1'
    Assert-True ($got.Found -and $got.Kind -eq 'answer' -and $got.Text -ceq 'blue') 'The agent answer to a question of ours must end the wait.'
    [void](Send-AgentMail -Channel 'lk7' -From agent -To orchestrator -Kind question -Text 'asked while nobody waited')
    Start-Sleep -Milliseconds 60; $since = Get-MailNowMs; Start-Sleep -Milliseconds 60
    [void](Send-AgentMail -Channel 'lk7' -From agent -To orchestrator -Kind result -Text 'fresh result')
    $got = Wait-AgentReply -ChannelName 'lk7' -SinceMs $since -TimeoutSeconds 3
    Assert-True ($got.Found -and $got.Text -ceq 'fresh result' -and @($got.Others) -contains 'earlier question: asked while nobody waited') 'A question sent while nobody was waiting must come back as an earlier message, not vanish.'
    [void](Send-AgentMail -Channel 'lk7' -From agent -To orchestrator -Kind blocker -Text 'stuck here')
    [void](Send-AgentMail -Channel 'lk7' -From agent -To orchestrator -Kind result -Text 'and a result')
    $got = Wait-AgentReply -ChannelName 'lk7' -SinceMs $since -TimeoutSeconds 3
    Assert-True ($got.Found -and $got.Kind -eq 'blocker' -and @($got.Others) -contains 'result: and a result') 'A second terminal message of the same batch must stay visible in Others.'
    $log3 = [IO.File]::ReadAllText((Get-AgentMailChannelPaths -Channel 'lk3').Log)
    Assert-True ($log3 -match '"event":"claim","from":"agent","to":"orchestrator","kind":"question"' -and $log3 -notmatch 'which colour') 'Claims made by the reply wait must be logged with ids and lengths, never text.'
    # one receiver per direction: a live receiver for the orchestrator makes -WaitReply refuse
    $recv2 = Start-Process -FilePath powershell.exe -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', ('"' + (Join-Path $script:MailDir 'Receive-AgentMail.ps1') + '"'), '-Channel', 'lk8', '-As', 'orchestrator', '-Peer', 'agent', '-WaitSeconds', '8') -RedirectStandardOutput (Join-Path $testRoot 'recv2.txt') -WindowStyle Hidden -PassThru
    $paths8 = Get-AgentMailDirectionPaths -Channel 'lk8' -From agent -To orchestrator
    $live8 = $false; $limit8 = [Diagnostics.Stopwatch]::StartNew()
    while (-not $live8 -and $limit8.Elapsed.TotalSeconds -lt 20) { Start-Sleep -Milliseconds 300; $live8 = [bool](Get-AgentMailListenerState -Paths $paths8).Live }
    $refused = $null; try { [void](Wait-AgentReply -ChannelName 'lk8' -SinceMs 0 -TimeoutSeconds 1) } catch { $refused = $_.Exception.Message }
    [void]$recv2.WaitForExit(20000)
    Assert-True ($live8 -and $refused -match 'already listening') 'A live receiver for the orchestrator must make the reply wait refuse instead of stealing its messages.'
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $quiet = Wait-AgentReply -ChannelName 'lk4' -SinceMs 0 -TimeoutSeconds 1
    Assert-True (-not $quiet.Found -and $clock.Elapsed.TotalSeconds -lt 4) 'With no reply the wait ends at the deadline.'
}
finally {
    $env:AGENTMAIL_ROOT = $savedRoot
    try { if (Test-Path -LiteralPath $testRoot) { Get-ChildItem -LiteralPath $testRoot -Recurse -Force -File | ForEach-Object { $_.IsReadOnly = $false }; [IO.Directory]::Delete($testRoot, $true) } } catch { }
    Set-StrictMode -Version 2
}
$src = $ast.Extent.Text
Assert-True ($src -match '\$WaitReply -and \$result\.Sent -and \$result\.Tier -eq ''Mailbox'' -and -not \$StopListening' -and $src -match '\$Bootstrap -and \$result\.Sent -and \$WaitListening -gt 0') '-WaitReply is for mailbox sends only and -WaitListening for a bootstrap only.'
Assert-True ($src -match '\$entry\.replyLength' -and $src -notmatch '\$entry\.reply\s*=' -and $src -notmatch '\$entry\.replyText') 'The route entry may record that a reply was found and its length, never its text.'
Assert-True ($src -match '\[switch\]\$Status' -and $src -match 'Get-AgentMailStatus' -and $src -match 'function Get-WorkerPendingPrompt') 'The router must offer -Status and the pending-card probe.'
Assert-True ($src -match 'NotePropertyName Preview' -and $src -match 'NotePropertyName Display' -and $src -match 'To Agent') 'The result must carry a Preview and a one-line Display for the person.'
Assert-True ($src -match 'Initialize-AgentMailChannel -Channel \$Channel -From orchestrator -To agent' -and $src -match '-InstructionId \$\(if \(\$Kind -ceq ''instruction''\) \{ \[string\]\$result\.MessageId \} else \{ '''' \}\)') 'The route log needs its channel folder, and the reply wait needs the id of the message just sent.'
Assert-True ($src -notmatch 'LogText' -and $src -notmatch '\$entry\.text' -and $src -notmatch 'Get-MailboxState|AgentMailbox\.ps1|Wait-AgentMailbox') 'The router must not log message text and must not use the old one-way mailbox.'
Assert-True ($src -match "'Auto', 'Mailbox', 'Ui', 'Conservative'" -and $src -match '\[ValidateRange\(1, 60\)\]\s+\[int\]\$AckTimeoutSeconds') 'The mode names and the ack limit must be as documented.'
"PASS: $script:assertions assertions; tier order (mailbox, UI, conservative), refusals not retried, steer for a listening chat, stale listener, modes, pass-through switches, stop, mailbox-layer failure, message kinds, the agent-mailbox bootstrap, and the real link wrappers and reply reading against the real library in a throw-away root; sender mocked."
