<#
.SYNOPSIS
    Offline test of agent-mailbox (library and scripts): round trips in both directions, ordering, receipt acks, limits, stop,
    timeouts, listener liveness, the open-task and overdue flag, privacy (no text in the log, private folder), retention and
    idle-channel cleanup. Everything runs in a throw-away AGENTMAIL_ROOT under the temp folder; nothing real is touched.
#>
$ErrorActionPreference = 'Stop'
$skill = (Resolve-Path (Join-Path $PSScriptRoot '..\..\agent-mailbox\scripts')).Path
$base = Join-Path ([IO.Path]::GetTempPath()) ('agentmail-test-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
[void](New-Item -ItemType Directory -Path $base)
$savedRoot = $env:AGENTMAIL_ROOT
$env:AGENTMAIL_ROOT = Join-Path $base 'root'
. (Join-Path $skill 'AgentMail.ps1')
$script:assertions = 0
function Assert-True([bool]$Condition, [string]$Message) { $script:assertions++; if (-not $Condition) { throw $Message } }
$sendScript = Join-Path $skill 'Send-AgentMail.ps1'
$recvScript = Join-Path $skill 'Receive-AgentMail.ps1'
$statusScript = Join-Path $skill 'Get-AgentMailStatus.ps1'
$bootScript = Join-Path $skill 'Get-AgentMailBootstrap.ps1'

function Invoke-Script([string]$Path, [string[]]$ScriptArgs) {
    $saved = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    try { $out = (& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $Path @ScriptArgs 2>&1 | Out-String); $code = $LASTEXITCODE } finally { $ErrorActionPreference = $saved }
    return [pscustomobject]@{ Code = $code; Out = $out }
}
function Start-Receiver([string]$Channel, [string]$As, [string]$Peer, [int]$WaitSeconds, [string]$Tag) {
    $out = Join-Path $base "$Tag.out"
    $proc = Start-Process -FilePath powershell.exe -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$recvScript`"", '-Channel', $Channel, '-As', $As, '-Peer', $Peer, '-WaitSeconds', $WaitSeconds) -RedirectStandardOutput $out -WindowStyle Hidden -PassThru
    return [pscustomobject]@{ Process = $proc; OutFile = $out }
}
function Wait-Live([string]$Channel, [string]$From, [string]$To, [int]$Seconds = 20) {
    $paths = Get-AgentMailDirectionPaths -Channel $Channel -From $From -To $To
    $clock = [Diagnostics.Stopwatch]::StartNew()
    while ($clock.Elapsed.TotalSeconds -lt $Seconds) { if ((Get-AgentMailListenerState -Paths $paths).Live) { return $true }; Start-Sleep -Milliseconds 100 }
    return $false
}

try {
    # ---- names and parties ----
    Assert-True (Test-AgentMailName 'job-1') 'job-1 is a valid name.'
    Assert-True (-not (Test-AgentMailName 'Job')) 'Upper case is not a valid name.'
    Assert-True (-not (Test-AgentMailName '-x')) 'A leading dash is not valid.'
    Assert-True (-not (Test-AgentMailName ('a' * 32))) 'A 32-character name is too long.'
    Assert-True (-not (Test-AgentMailName "job1`n")) 'A name with a trailing newline must be refused.'
    Assert-True (-not (Test-AgentMailName '..')) 'A traversal name must be refused.'
    $r = Send-AgentMail -Channel c1 -From orchestrator -To agent -Kind instruction -Text 'hello'
    Assert-True ($r.Sent -and $r.Id -and $r.Reason -eq 'Queued') 'A first send must queue and record the parties.'
    $r = Send-AgentMail -Channel c1 -From orchestrator -To intruder -Kind instruction -Text 'x'
    Assert-True ((-not $r.Sent) -and $r.Reason -match 'PartyNotInChannel') "A third party must be refused: $($r.Reason)"
    $r = Send-AgentMail -Channel c1 -From orchestrator -To orchestrator -Kind instruction -Text 'x'
    Assert-True ((-not $r.Sent) -and $r.Reason -match 'PartyNotInChannel') 'Sending to oneself must be refused.'

    # ---- round trip, both directions, order, fields ----
    $first = Receive-AgentMail -Channel c1 -As agent -Peer orchestrator -WaitSeconds 5
    Assert-True ($first.ExitReason -eq 'message' -and @($first.Messages).Count -eq 1 -and $first.Messages[0].text -eq 'hello' -and $first.Messages[0].from -eq 'orchestrator' -and $first.Messages[0].kind -eq 'instruction') 'Master to agent must arrive intact.'
    $instructionId = [string]$first.Messages[0].id
    [void](Send-AgentMail -Channel c1 -From agent -To orchestrator -Kind status -Text 'started' -ReplyTo $instructionId)
    $back = Receive-AgentMail -Channel c1 -As orchestrator -Peer agent -WaitSeconds 5
    Assert-True ($back.ExitReason -eq 'message' -and $back.Messages[0].text -eq 'started' -and $back.Messages[0].replyTo -eq $instructionId -and $back.Messages[0].from -eq 'agent') 'Agent to orchestrator must arrive, with replyTo.'
    $multi = "line one`r`nline two with unicode " + [char]0x00E9 + " and 'quotes' and `"double`""
    [void](Send-AgentMail -Channel c1 -From orchestrator -To agent -Kind question -Text $multi)
    $got = Receive-AgentMail -Channel c1 -As agent -Peer orchestrator -WaitSeconds 5
    Assert-True ($got.Messages[0].text -ceq $multi) 'Multi-line text with unicode and quotes must round trip exactly.'
    foreach ($n in 1..3) { [void](Send-AgentMail -Channel c1 -From orchestrator -To agent -Kind instruction -Text "m$n"); Start-Sleep -Milliseconds 15 }
    $three = Receive-AgentMail -Channel c1 -As agent -Peer orchestrator -WaitSeconds 5
    Assert-True ((@($three.Messages | ForEach-Object { $_.text }) -join ',') -eq 'm1,m2,m3') 'Waiting messages must come oldest first, in one call.'

    # ---- limits and refusals ----
    Assert-True ((Send-AgentMail -Channel c1 -From orchestrator -To agent -Kind instruction -Text ('x' * 8001)).Reason -match '^TooLong') 'Over 8000 characters must be refused.'
    Assert-True ((Send-AgentMail -Channel c1 -From orchestrator -To agent -Kind instruction -Text ('x' * 8000)).Sent) 'Exactly 8000 characters must be accepted.'
    [void](Receive-AgentMail -Channel c1 -As agent -Peer orchestrator -WaitSeconds 5)
    Assert-True ((Send-AgentMail -Channel c1 -From orchestrator -To agent -Kind instruction -Text '').Reason -match '^Empty') 'An empty instruction must be refused.'
    Assert-True ((Send-AgentMail -Channel c1 -From orchestrator -To agent -Kind shout -Text 'x').Reason -match '^BadKind') 'An unknown kind must be refused.'
    Assert-True ((Send-AgentMail -Channel c1 -From agent -To orchestrator -Kind answer -Text 'x').Reason -match '^NeedsReplyTo') 'An answer without replyTo must be refused.'
    Assert-True ((Send-AgentMail -Channel c1 -From agent -To orchestrator -Kind heartbeat).Sent) 'A heartbeat may have no text.'
    [void](Receive-AgentMail -Channel c1 -As orchestrator -Peer agent -WaitSeconds 5)
    foreach ($n in 1..20) { [void](Send-AgentMail -Channel full -From a -To b -Kind status -Text "s$n") }
    Assert-True ((Send-AgentMail -Channel full -From a -To b -Kind status -Text 'one too many').Reason -match '^InboxFull') 'The 21st waiting message must be refused.'

    # ---- stop, and messages before a stop ----
    [void](Send-AgentMail -Channel c2 -From orchestrator -To agent -Kind instruction -Text 'before')
    [void](Send-AgentMail -Channel c2 -From orchestrator -To agent -Kind stop)
    $s = Receive-AgentMail -Channel c2 -As agent -Peer orchestrator -WaitSeconds 5
    Assert-True ($s.ExitReason -eq 'stop' -and @($s.Messages).Count -eq 2 -and $s.Messages[0].text -eq 'before') 'A stop must end the receive and arrive after earlier messages.'

    # ---- timeouts: two in a row stop the listener, a message resets the count ----
    $t1 = Receive-AgentMail -Channel c3 -As agent -Peer orchestrator -WaitSeconds 1
    Assert-True ($t1.ExitReason -eq 'timeout' -and $t1.TimeoutsInARow -eq 1 -and -not $t1.ShouldStop) 'The first timeout must not stop the listener.'
    $t2 = Receive-AgentMail -Channel c3 -As agent -Peer orchestrator -WaitSeconds 1
    Assert-True ($t2.TimeoutsInARow -eq 2 -and $t2.ShouldStop) 'The second timeout in a row must set ShouldStop.'
    [void](Send-AgentMail -Channel c3 -From orchestrator -To agent -Kind instruction -Text 'wake')
    [void](Receive-AgentMail -Channel c3 -As agent -Peer orchestrator -WaitSeconds 5)
    $t3 = Receive-AgentMail -Channel c3 -As agent -Peer orchestrator -WaitSeconds 1
    Assert-True ($t3.TimeoutsInARow -eq 1 -and -not $t3.ShouldStop) 'A message must reset the timeout count.'

    # ---- receipt ack, queued vs withdrawn, listener liveness (a real receiver process) ----
    [void](Send-AgentMail -Channel c4 -From orchestrator -To agent -Kind status -Text 'prime')
    [void](Receive-AgentMail -Channel c4 -As agent -Peer orchestrator -WaitSeconds 5)
    $r = Send-AgentMail -Channel c4 -From orchestrator -To agent -Kind instruction -Text 'nobody listens' -WaitAckMs 600
    Assert-True ($r.Sent -and $r.Delivered -eq $false -and $r.Reason -match '^NotClaimedYet') 'With no listener the message stays queued and is not delivered.'
    $w = Send-AgentMail -Channel c4 -From orchestrator -To agent -Kind instruction -Text 'withdraw me' -WaitAckMs 600 -WithdrawIfUnclaimed
    Assert-True ((-not $w.Sent) -and $w.Reason -match '^NotClaimed') 'An unclaimed message must be withdrawn when asked.'
    $dir4 = Get-AgentMailDirectionPaths -Channel c4 -From orchestrator -To agent
    Assert-True (@([IO.Directory]::GetFiles($dir4.Inbox, '*.msg')).Count -eq 1) 'Only the queued message (not the withdrawn one) must remain in the inbox.'
    $drained = Receive-AgentMail -Channel c4 -As agent -Peer orchestrator -WaitSeconds 5
    Assert-True (@($drained.Messages).Count -eq 1 -and $drained.Messages[0].text -eq 'nobody listens') 'A message queued while nobody listened must be waiting for the next receive.'
    $rx = Start-Receiver 'c4' 'agent' 'orchestrator' 20 'rx4'
    Assert-True (Wait-Live 'c4' 'orchestrator' 'agent') 'A running receiver must count as a live listener.'
    $d = Send-AgentMail -Channel c4 -From orchestrator -To agent -Kind instruction -Text 'listening now' -WaitAckMs 8000
    Assert-True ($d.Delivered -eq $true -and $d.AckMs -ge 0) "A message to a live listener must be acked: $($d.Reason)"
    [void]$rx.Process.WaitForExit(15000)
    $rxOut = Get-Content -LiteralPath $rx.OutFile -Raw
    Assert-True ($rxOut -match 'MAIL id=' -and $rxOut -match 'listening now' -and $rxOut -match 'END MAIL' -and $rxOut -match 'MAIL RECEIVED: 1') "The receiver script must print the message it was sent: $rxOut"
    Assert-True (-not (Get-AgentMailListenerState -Paths $dir4).Live) 'After the receiver ended the listener must not be live.'
    # a stale listener file of a dead process
    Write-AgentMailJson -Path $dir4.Listener -Value ([ordered]@{ pid = 999999; procStartMs = 1; startedMs = 1; lastBeatMs = (Get-MailNowMs) })
    Assert-True ((Get-AgentMailListenerState -Paths $dir4).Reason -eq 'ProcessGone') 'A fresh heartbeat of a process that does not exist must not be live.'
    Write-AgentMailJson -Path $dir4.Listener -Value ([ordered]@{ pid = $PID; procStartMs = 1; startedMs = 1; lastBeatMs = (Get-MailNowMs) })
    Assert-True ((Get-AgentMailListenerState -Paths $dir4).Reason -eq 'ProcessReplaced') 'A recycled process id must not be live.'
    Write-AgentMailJson -Path $dir4.Listener -Value ([ordered]@{ pid = $PID; procStartMs = 1; startedMs = 1; lastBeatMs = ((Get-MailNowMs) - 60000) })
    Assert-True ((Get-AgentMailListenerState -Paths $dir4).Reason -eq 'HeartbeatStale') 'An old heartbeat must not be live.'
    [IO.File]::Delete($dir4.Listener)

    # ---- open task and overdue ----
    $i = Send-AgentMail -Channel c5 -From orchestrator -To agent -Kind instruction -Text 'do it'
    $row = @(Get-AgentMailStatus -Channel c5)[0]
    Assert-True ($row.OpenTask -and -not $row.Overdue) 'An instruction must open a task that is not overdue at once.'
    Start-Sleep -Milliseconds 1500
    $row = @(Get-AgentMailStatus -Channel c5 -ExpectEverySeconds 1)[0]
    Assert-True ($row.OpenTask -and $row.Overdue) 'Silence beyond the limit with a task open must be overdue.'
    [void](Send-AgentMail -Channel c5 -From agent -To orchestrator -Kind heartbeat)
    $row = @(Get-AgentMailStatus -Channel c5 -ExpectEverySeconds 1)[0]
    Assert-True ($row.OpenTask -and -not $row.Overdue) 'A heartbeat from the agent must clear the overdue flag.'
    [void](Send-AgentMail -Channel c5 -From agent -To orchestrator -Kind result -Text 'done' -ReplyTo 'not-the-instruction')
    Assert-True (@(Get-AgentMailStatus -Channel c5)[0].OpenTask) 'A result for another id must not close the task.'
    [void](Send-AgentMail -Channel c5 -From agent -To orchestrator -Kind result -Text 'done' -ReplyTo $i.Id)
    Assert-True (-not @(Get-AgentMailStatus -Channel c5)[0].OpenTask) 'The result for the instruction must close the task.'
    [void](Send-AgentMail -Channel c5 -From orchestrator -To agent -Kind instruction -Text 'again')
    [void](Send-AgentMail -Channel c5 -From orchestrator -To agent -Kind stop)
    Assert-True (-not @(Get-AgentMailStatus -Channel c5)[0].OpenTask) 'A stop must close the open task.'
    $dirRow = @(Get-AgentMailStatus -Channel c5)[0].Directions | Where-Object { $_.From -eq 'orchestrator' }
    Assert-True ($dirRow.MessagesWaiting -ge 1 -and $null -ne $dirRow.OldestWaitingAgeMs) 'Status must show waiting messages and the oldest age.'

    # ---- privacy: no text in the log, private folder ----
    $secret = 'SECRET-MARKER-' + [guid]::NewGuid().ToString('N')
    [void](Send-AgentMail -Channel c6 -From orchestrator -To agent -Kind instruction -Text $secret)
    [void](Receive-AgentMail -Channel c6 -As agent -Peer orchestrator -WaitSeconds 5)
    $logText = [IO.File]::ReadAllText((Get-AgentMailChannelPaths -Channel c6).Log)
    Assert-True (($logText -match '"event":"send"') -and ($logText -match '"event":"claim"') -and ($logText -match '"length"') -and ($logText -notmatch '"hash"')) 'The log must record send and claim with ids and lengths and no hash.'
    Assert-True ($logText -notmatch 'SECRET-MARKER') 'The log must never contain message text.'
    $everything = (Get-ChildItem -LiteralPath $env:AGENTMAIL_ROOT -Recurse -File | Where-Object { $_.FullName -like '*\c6\*' } | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join ''
    Assert-True ($everything -notmatch 'SECRET-MARKER') 'After delivery no file of the channel may still hold the message text.'
    $acl = [IO.Directory]::GetAccessControl((Get-AgentMailChannelPaths -Channel c6).Dir)
    $names = @($acl.GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier]) | ForEach-Object { $_.IdentityReference.Value })
    $mySid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    Assert-True ($acl.AreAccessRulesProtected -and ((@($names | Sort-Object -Unique) -join ',') -eq ((@($mySid, 'S-1-5-18') | Sort-Object -Unique) -join ','))) "The channel folder must be private: inheritance off and only this user and the system: $($names -join ',')"
    Assert-True (Test-AgentMailPrivateAcl -Path (Get-AgentMailChannelPaths -Channel c6).Dir) 'Test-AgentMailPrivateAcl must accept a private folder.'

    # ---- retention ----
    $dirOld = Initialize-AgentMailDirection -Channel c7 -From a -To b
    $oldFile = Join-Path $dirOld.Inbox '000000000000001-old.msg'
    [IO.File]::WriteAllText($oldFile, '{}'); [IO.File]::SetLastWriteTime($oldFile, (Get-Date).AddMinutes(-11))
    [void](Send-AgentMail -Channel c7 -From a -To b -Kind status -Text 'fresh')
    Assert-True (-not (Test-Path -LiteralPath $oldFile)) 'A message older than 10 minutes must be deleted.'

    # ---- scripts: output format, exit codes, JSON ----
    $s1 = Invoke-Script $sendScript @('-Channel', 'c8', '-From', 'orchestrator', '-To', 'agent', '-Kind', 'instruction', '-Text', 'via script')
    Assert-True ($s1.Code -eq 0 -and $s1.Out -match 'MAIL SENT: id=' -and $s1.Out -match 'receipt only') "Send script output: $($s1.Out)"
    $s2 = Invoke-Script $sendScript @('-Channel', 'c8', '-From', 'orchestrator', '-To', 'agent', '-Kind', 'answer', '-Text', 'x')
    Assert-True ($s2.Code -eq 2 -and $s2.Out -match 'MAIL NOT SENT: NeedsReplyTo') "A refused send must exit 2: $($s2.Out)"
    $s3 = Invoke-Script $sendScript @('-Channel', 'c8', '-From', 'orchestrator', '-To', 'agent', '-Kind', 'stop', '-AsJson')
    Assert-True ($s3.Code -eq 0 -and (($s3.Out.Trim() | ConvertFrom-Json).Sent -eq $true)) "Send -AsJson must print JSON: $($s3.Out)"
    $r1 = Invoke-Script $recvScript @('-Channel', 'c8', '-As', 'agent', '-Peer', 'orchestrator', '-WaitSeconds', '5')
    Assert-True ($r1.Out -match 'MAIL id=\w+ kind=instruction from=orchestrator' -and $r1.Out -match 'via script' -and $r1.Out -match 'MAIL STOP: orchestrator ended') "Receive script output: $($r1.Out)"
    $r2 = Invoke-Script $recvScript @('-Channel', 'c8', '-As', 'agent', '-Peer', 'orchestrator', '-WaitSeconds', '1')
    Assert-True ($r2.Out -match 'MAIL TIMEOUT: no message in 1 s') "Receive timeout output: $($r2.Out)"
    $r3 = Invoke-Script $recvScript @('-Channel', 'c8', '-As', 'agent', '-Peer', 'orchestrator', '-WaitSeconds', '1')
    Assert-True ($r3.Out -match 'MAIL STOP-LISTENING' -and $r3.Out -match 'tell your person') "Two timeouts in a row must say to stop and tell the person: $($r3.Out)"
    $st = Invoke-Script $statusScript @('-Channel', 'c5')
    Assert-True ($st.Code -eq 0 -and $st.Out -match 'CHANNEL c5' -and $st.Out -match 'orchestrator -> agent') "Status script output: $($st.Out)"
    $stj = Invoke-Script $statusScript @('-AsJson')
    $parsed = $stj.Out.Trim() | ConvertFrom-Json
    $channelCount = 0; foreach ($row in $parsed) { $channelCount++ }   # ConvertFrom-Json returns one array object in Windows PowerShell 5.1
    Assert-True ($channelCount -ge 5) "Status -AsJson must list the channels (got $channelCount): $($stj.Out)"
    $b = Invoke-Script $bootScript @('-Channel', 'job9', '-As', 'agent', '-Peer', 'orchestrator')
    Assert-True ($b.Out -match "channel 'job9'" -and $b.Out -match 'you are ''agent''' -and $b.Out -match 'every 60 s' -and $b.Out -match 'approval' -and $b.Out -match 'Receive-AgentMail.ps1') "Bootstrap text: $($b.Out)"
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $env:AGENTMAIL_ROOT 'job9'))) 'The bootstrap script must create nothing.'
    $bad = Invoke-Script $bootScript @('-Channel', 'Bad Name', '-As', 'agent', '-Peer', 'orchestrator')
    Assert-True ($bad.Code -ne 0) 'An invalid channel name must fail.'
    Assert-True ($b.Out -match 'within what your person asked') 'The bootstrap must tie instructions to what the person asked.'
    $noParam = Invoke-Script $bootScript @('-Channel', 'job9', '-As', 'agent', '-Peer', 'orchestrator', '-HeartbeatSeconds', '120')
    Assert-True ($noParam.Code -ne 0) 'The bootstrap must not accept a heartbeat setting (the overdue check assumes 60 s).'

    # ---- audit fixes ----
    # Expired messages are deleted by a receive, even when nobody sends in that direction.
    [void](Send-AgentMail -Channel c10 -From orchestrator -To agent -Kind instruction -Text 'stale instruction')
    $d10 = Get-AgentMailDirectionPaths -Channel c10 -From orchestrator -To agent
    $stale = @([IO.Directory]::GetFiles($d10.Inbox, '*.msg'))[0]
    [IO.File]::SetLastWriteTime($stale, (Get-Date).AddMinutes(-11))
    $g10 = Receive-AgentMail -Channel c10 -As agent -Peer orchestrator -WaitSeconds 1
    Assert-True ($g10.ExitReason -eq 'timeout' -and @($g10.Messages).Count -eq 0 -and -not (Test-Path -LiteralPath $stale)) 'A receive must delete a message older than 10 minutes and not deliver it.'

    # An existing folder with an inherited (open) access list is made private on use.
    $open = Get-AgentMailChannelPaths -Channel c11
    [void](New-Item -ItemType Directory -Path $open.Dir -Force)
    $r11 = Send-AgentMail -Channel c11 -From a -To b -Kind status -Text 'x'
    Assert-True ($r11.Sent -and (Test-AgentMailPrivateAcl -Path $open.Dir)) "An existing folder must be made private when it is ours: $($r11.Reason)"

    # Withdraw vs claim: a message taken during the wait is not reported as withdrawn.
    [void](Send-AgentMail -Channel c12 -From orchestrator -To agent -Kind status -Text 'prime')
    $d12 = Get-AgentMailDirectionPaths -Channel c12 -From orchestrator -To agent
    [void](Receive-AgentMail -Channel c12 -As agent -Peer orchestrator -WaitSeconds 2)
    $ps = [powershell]::Create()
    [void]$ps.AddScript({ param($inbox, $claimed) Start-Sleep -Milliseconds 300; foreach ($f in [IO.Directory]::GetFiles($inbox, '*.msg')) { [IO.File]::Move($f, (Join-Path $claimed ([IO.Path]::GetFileName($f)))) } }).AddArgument($d12.Inbox).AddArgument($d12.Claimed)
    $async = $ps.BeginInvoke()
    $race = Send-AgentMail -Channel c12 -From orchestrator -To agent -Kind instruction -Text 'taken meanwhile' -WaitAckMs 1500 -WithdrawIfUnclaimed
    [void]$ps.EndInvoke($async); $ps.Dispose()
    Assert-True ($race.Sent -and $race.Delivered -eq $false -and $race.Reason -match '^NotClaimedYet') "A message claimed during the wait must not be reported as withdrawn: $($race.Reason)"

    # A withdrawn message leaves no open task and no last-message record; an earlier task is kept.
    $first13 = Send-AgentMail -Channel c13 -From orchestrator -To agent -Kind instruction -Text 'first'
    [void](Receive-AgentMail -Channel c13 -As agent -Peer orchestrator -WaitSeconds 2)
    $w13 = Send-AgentMail -Channel c13 -From orchestrator -To agent -Kind instruction -Text 'second' -WaitAckMs 400 -WithdrawIfUnclaimed
    $task13 = Read-AgentMailJson -Path (Get-AgentMailChannelPaths -Channel c13).Task
    $last13 = Read-AgentMailJson -Path (Get-AgentMailDirectionPaths -Channel c13 -From orchestrator -To agent).Last
    Assert-True ((-not $w13.Sent) -and $task13.instructionId -eq $first13.Id -and $last13.id -eq $first13.Id) 'A withdrawn instruction must put back the earlier task and last-message records.'
    $w14 = Send-AgentMail -Channel c14 -From orchestrator -To agent -Kind instruction -Text 'never received' -WaitAckMs 400 -WithdrawIfUnclaimed
    Assert-True ((-not $w14.Sent) -and -not @(Get-AgentMailStatus -Channel c14)[0].OpenTask -and -not (Test-Path -LiteralPath (Get-AgentMailDirectionPaths -Channel c14 -From orchestrator -To agent).Last)) 'A withdrawn first instruction must leave no open task and no last-message record.'

    # stop is never refused for a full inbox (channel 'full' holds 20 messages).
    $stopFull = Send-AgentMail -Channel full -From a -To b -Kind stop
    Assert-True ($stopFull.Sent) "A stop must be accepted even when the inbox is full: $($stopFull.Reason)"

    # Only one receiver per direction; the refused one must not remove the live one's listener file.
    [void](Send-AgentMail -Channel c15 -From orchestrator -To agent -Kind status -Text 'prime')
    [void](Receive-AgentMail -Channel c15 -As agent -Peer orchestrator -WaitSeconds 2)
    $rx15 = Start-Receiver 'c15' 'agent' 'orchestrator' 30 'rx15'
    Assert-True (Wait-Live 'c15' 'orchestrator' 'agent') 'The first receiver must become live.'
    $second = Receive-AgentMail -Channel c15 -As agent -Peer orchestrator -WaitSeconds 2
    Assert-True ($second.ExitReason -eq 'refused' -and $second.Reason -match '^ListenerAlreadyActive') "A second receiver must be refused: $($second.Reason)"
    $secondScript = Invoke-Script $recvScript @('-Channel', 'c15', '-As', 'agent', '-Peer', 'orchestrator', '-WaitSeconds', '1')
    Assert-True ($secondScript.Code -eq 2 -and $secondScript.Out -match 'MAIL NOT LISTENING') "The script must refuse a second receiver with exit 2: $($secondScript.Out)"
    Assert-True ((Get-AgentMailListenerState -Paths (Get-AgentMailDirectionPaths -Channel c15 -From orchestrator -To agent)).Live) 'A refused receiver must not remove the live listener.'
    [void](Send-AgentMail -Channel c15 -From orchestrator -To agent -Kind stop)
    [void]$rx15.Process.WaitForExit(15000)
    Assert-True ((Get-Content -LiteralPath $rx15.OutFile -Raw) -match 'MAIL STOP: orchestrator ended') 'The first receiver must still get the stop.'

    # Timeout window: a second receive that starts too long after the first timeout does not count it.
    $d16 = Initialize-AgentMailDirection -Channel c16 -From orchestrator -To agent
    Write-AgentMailJson -Path $d16.Exit -Value ([ordered]@{ reason = 'timeout'; atMs = ((Get-MailNowMs) - 126000); timeoutsInARow = 1 })
    $late = Receive-AgentMail -Channel c16 -As agent -Peer orchestrator -WaitSeconds 1
    Assert-True ($late.TimeoutsInARow -eq 1 -and -not $late.ShouldStop) 'A timeout older than the wait plus 120 s must not count as the previous one.'
    Write-AgentMailJson -Path $d16.Exit -Value ([ordered]@{ reason = 'timeout'; atMs = ((Get-MailNowMs) - 111000); timeoutsInARow = 1 })
    $soon = Receive-AgentMail -Channel c16 -As agent -Peer orchestrator -WaitSeconds 1
    Assert-True ($soon.TimeoutsInARow -eq 2 -and $soon.ShouldStop) 'A timeout inside the wait plus 120 s must count as the previous one.'

    # Text through the scripts: plain ASCII, an apostrophe and an accented letter arrive exactly (double quotes and characters
    # outside the console code page do not survive a Windows PowerShell 5.1 command line; the docs say so).
    $okText = 'plain ' + "it's" + ' caf' + [char]0x00E9
    [void](Invoke-Script $sendScript @('-Channel', 'c17', '-From', 'orchestrator', '-To', 'agent', '-Kind', 'status', '-Text', $okText))
    $js = Invoke-Script $recvScript @('-Channel', 'c17', '-As', 'agent', '-Peer', 'orchestrator', '-WaitSeconds', '2', '-AsJson')
    $jsObj = $js.Out.Trim() | ConvertFrom-Json
    Assert-True ([string]$jsObj.Messages[0].text -ceq $okText) "Text with an apostrophe and an accented letter must survive the Send and Receive scripts: $($js.Out)"

    # -TextFile: exact text with double quotes and a non-code-page character; refusals; the file is left alone
    $tf = Join-Path $base 'msg.txt'
    $quoted = 'say "hi" ' + [char]0x2192 + ' caf' + [char]0x00E9
    [IO.File]::WriteAllText($tf, $quoted + "`r`n", (New-Object System.Text.UTF8Encoding($false)))
    $t1 = Invoke-Script $sendScript @('-Channel', 'c18', '-From', 'orchestrator', '-To', 'agent', '-Kind', 'status', '-TextFile', $tf)
    Assert-True ($t1.Code -eq 0 -and $t1.Out -match 'MAIL SENT') "TextFile send must succeed: $($t1.Out)"
    Assert-True (Test-Path -LiteralPath $tf) 'The script must not delete the text file.'
    $t1r = Receive-AgentMail -Channel c18 -As agent -Peer orchestrator -WaitSeconds 5
    Assert-True ([string]$t1r.Messages[0].text -ceq $quoted) 'TextFile text must arrive exactly (quotes, arrow, accent; one trailing line break removed).'
    $t2 = Invoke-Script $sendScript @('-Channel', 'c18', '-From', 'orchestrator', '-To', 'agent', '-Kind', 'status', '-TextFile', $tf, '-Text', 'x')
    Assert-True ($t2.Code -eq 2 -and $t2.Out -match 'MAIL NOT SENT: TextAndTextFile') "Both -Text and -TextFile must be refused: $($t2.Out)"
    $t3 = Invoke-Script $sendScript @('-Channel', 'c18', '-From', 'orchestrator', '-To', 'agent', '-Kind', 'status', '-TextFile', (Join-Path $base 'nope.txt'))
    Assert-True ($t3.Code -eq 2 -and $t3.Out -match 'MAIL NOT SENT: TextFileMissing') "A missing file must be refused: $($t3.Out)"
    [IO.File]::WriteAllText($tf, ('x' * 8001), (New-Object System.Text.UTF8Encoding($false)))
    $t4 = Invoke-Script $sendScript @('-Channel', 'c18', '-From', 'orchestrator', '-To', 'agent', '-Kind', 'status', '-TextFile', $tf)
    Assert-True ($t4.Code -eq 2 -and $t4.Out -match 'MAIL NOT SENT: TooLong') "An over-long file text must be refused: $($t4.Out)"
    [IO.File]::Delete($tf)

    # ---- summary timeline: metadata only, marks, JSON, watch, last N, nothing written ----
    $secret = 'MARKER-' + [guid]::NewGuid().ToString('N')
    $i1 = Send-AgentMail -Channel c19 -From orchestrator -To agent -Kind instruction -Text ($secret + ' do it')
    [void](Receive-AgentMail -Channel c19 -As agent -Peer orchestrator -WaitSeconds 5)
    [void](Send-AgentMail -Channel c19 -From agent -To orchestrator -Kind status -Text ($secret + ' started') -ReplyTo $i1.Id)
    [void](Send-AgentMail -Channel c19 -From agent -To orchestrator -Kind question -Text ($secret + ' which?'))
    [void](Send-AgentMail -Channel c19 -From agent -To orchestrator -Kind blocker -Text ($secret + ' stuck'))
    $summaryScript = Join-Path $skill 'Get-AgentMailSummary.ps1'
    $sm = Invoke-Script $summaryScript @('-Channel', 'c19')
    Assert-True ($sm.Code -eq 0 -and $sm.Out -match 'CHANNEL c19 \(orchestrator <-> agent\)') "Summary header: $($sm.Out)"
    Assert-True ($sm.Out -match 'orchestrator -> agent\s+instruction\s+id ' + $i1.Id) "Summary must list the instruction: $($sm.Out)"
    Assert-True ($sm.Out -match 'agent received instruction id ' + $i1.Id) "Summary must show the receiver taking it: $($sm.Out)"
    Assert-True ($sm.Out -match ('status\s+id \w+\s+\d+ chars\s+reply to ' + $i1.Id)) "Summary must show the reply id: $($sm.Out)"
    Assert-True ($sm.Out -match 'asks a question' -and $sm.Out -match 'BLOCKED') "Summary must mark a question and a blocker: $($sm.Out)"
    Assert-True ($sm.Out -match 'NOW: task open') "Summary must end with the open-task state: $($sm.Out)"
    Assert-True ($sm.Out -notmatch 'MARKER-') 'The summary must never show message text.'
    $smJson = Invoke-Script $summaryScript @('-Channel', 'c19', '-AsJson')
    $smObj = $smJson.Out.Trim() | ConvertFrom-Json
    Assert-True ($smJson.Out -notmatch 'MARKER-' -and (@($smObj | ForEach-Object { $_.Channel }) -contains 'c19')) "Summary -AsJson must be valid and text-free: $($smJson.Out)"
    $smLast = Invoke-Script $summaryScript @('-Channel', 'c19', '-Last', '2')
    Assert-True ((@($smLast.Out -split "`r?`n" | Where-Object { $_ -match '^  \d\d:\d\d:\d\d' }).Count) -eq 2) "-Last 2 must show two event lines: $($smLast.Out)"
    $smWatch = Invoke-Script $summaryScript @('-Channel', 'c19', '-Watch', '-MaxSeconds', '2', '-IntervalSeconds', '1')
    Assert-True ($smWatch.Code -eq 0 -and $smWatch.Out -match 'Watching agent-mailbox' -and $smWatch.Out -match 'CHANNEL c19') "Summary -Watch must draw and end by itself: $($smWatch.Out)"
    $smNone = Invoke-Script $summaryScript @('-Channel', 'nochannel')
    Assert-True ($smNone.Out -match 'no channels') "Summary for an unknown channel: $($smNone.Out)"
    $logText = [IO.File]::ReadAllText((Get-AgentMailChannelPaths -Channel c19).Log)
    Assert-True ($logText -match '"replyTo":"' + $i1.Id) 'The log must record the reply id.'
    Assert-True ($logText -notmatch 'MARKER-') 'The log must still never hold message text.'
    Write-AgentMailLog -Channel c19 -Entry ([ordered]@{ event = 'route'; bootstrap = $false; stop = $false; sent = $true; tier = 'Mailbox'; ms = 412; attempts = @('Mailbox: Delivered'); error = '' })
    Write-AgentMailLog -Channel c19 -Entry ([ordered]@{ event = 'route'; bootstrap = $true; stop = $false; sent = $false; tier = 'None'; ms = 90; attempts = @('Ui: ChatBusy'); error = 'ChatBusy: the chat is working' })
    $smRoute = Invoke-Script $summaryScript @('-Channel', 'c19')
    Assert-True ($smRoute.Out -match 'router: sent via Mailbox in 412 ms' -and $smRoute.Out -match 'router: NOT SENT via None in 90 ms \(bootstrap\)\s+\[Ui: ChatBusy\]\s+- ChatBusy') "Summary must show route events: $($smRoute.Out)"
    $boot = Invoke-Script $bootScript @('-Channel', 'c19', '-As', 'agent', '-Peer', 'orchestrator')
    Assert-True ($boot.Out -match 'Keep your person informed' -and $boot.Out -match "'From Orchestrator: <text>'" -and $boot.Out -match "'To Orchestrator: <text>'" -and $boot.Out -match 'BEFORE you run each Send command' -and $boot.Out -match 'never skipped') "The bootstrap must carry the To and From line rule with the peer's label: $($boot.Out)"
    Assert-True ((Get-AgentMailLabel 'agent') -ceq 'Agent' -and (Get-AgentMailLabel 'orchestrator') -ceq 'Orchestrator' -and (Get-AgentMailLabel 'a') -ceq 'A') 'The label must be the name with a capital first letter.'
    $lineSend = Invoke-Script $sendScript @('-Channel', 'c20', '-From', 'orchestrator', '-To', 'agent', '-Kind', 'instruction', '-Text', 'label test')
    Assert-True ($lineSend.Out -match 'In your chat write: To Agent: <the text>') "Send must end with the To line to write: $($lineSend.Out)"
    $lineRecv = Invoke-Script $recvScript @('-Channel', 'c20', '-As', 'agent', '-Peer', 'orchestrator', '-WaitSeconds', '5')
    Assert-True ($lineRecv.Out -match 'In your chat write each as: From Orchestrator: <the text>') "Receive must end with the From line to write: $($lineRecv.Out)"


    # ---- idle channel cleanup (24 h), by a fresh process ----
    $dirIdle = Initialize-AgentMailDirection -Channel idle -From a -To b
    foreach ($f in @(Get-ChildItem -LiteralPath (Get-AgentMailChannelPaths -Channel idle).Dir -Recurse -Force)) { $f.LastWriteTime = (Get-Date).AddHours(-30) }
    $cl = Invoke-Script $recvScript @('-Channel', 'c9', '-As', 'agent', '-Peer', 'orchestrator', '-WaitSeconds', '1')
    Assert-True (-not (Test-Path -LiteralPath (Get-AgentMailChannelPaths -Channel idle).Dir)) 'A channel with no activity for 24 hours must be deleted.'
    Assert-True (Test-Path -LiteralPath (Get-AgentMailChannelPaths -Channel c8).Dir) 'An active channel must not be deleted.'
}
finally {
    $env:AGENTMAIL_ROOT = $savedRoot
    $saved = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    try { if (Test-Path -LiteralPath $base) { Get-ChildItem -LiteralPath $base -Recurse -Force -File | ForEach-Object { $_.IsReadOnly = $false }; [IO.Directory]::Delete($base, $true) } } catch { }
    $ErrorActionPreference = $saved
}
Write-Host "PASS: $script:assertions assertions; agent-mailbox round trips both ways with exact text, orders messages, refuses third parties and over-limit or malformed sends, acks receipt, stops, times out (two in a row stop the listener), tells a live listener from a stale one, tracks open tasks and the overdue flag, keeps message text out of the log, keeps the folder private, expires old messages (also on receive) and idle channels, makes an existing folder private, withdraws atomically, refuses a second receiver, never refuses a stop, counts timeouts inside the stated window, sends text exactly from a file with -TextFile, and shows a text-free timeline of events (also live) with the narration rule in the bootstrap. Scripts print the documented lines. Temp folder removed."
