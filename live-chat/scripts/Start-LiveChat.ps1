param(
	[switch]$Clear,                # start this chat's conversation empty (by default it continues where the last live chat of this chat ended)
	[string]$Chat = '',            # id of the main chat this live chat belongs to (default: the chat whose event log was written last)
	[ValidateRange(0, 2147483647)][int]$MaxSeconds = 0,
	[double]$PauseSeconds = 2.0,
	[string]$Owner = '',           # which chat owns the live chat (default: the git root, else the folder, the agent works in)
	[switch]$CheckOnly,            # validate setup without starting processes or writing files
	[string]$Worker = '',
	[string]$Model = '',
	[ValidateRange(1, 600)][int]$StartupTimeoutSeconds = 200,
	[ValidateRange(0, 2147483647)][int]$VsProcessId = 0, # explicitly pin the VS instance for optional live usage
	[ValidateRange(1, 2147483647)][int]$IdleTimeoutSeconds = 3600
)
$ErrorActionPreference = 'Stop'
# Starts the live microphone listener and the floating chat pill (each only if it is not already running).
# The pill remembers its position and the mic/voice mute states in pill-settings.json.
$d = $PSScriptRoot  # the scripts; conversation files and settings live in the data folder of the repo
. (Join-Path $d 'LiveChatSession.ps1')
if (-not $Owner) { $Owner = (& git rev-parse --show-toplevel 2>$null); if (-not $Owner) { $Owner = (Get-Location).Path } }
$Owner = [IO.Path]::GetFullPath("$Owner".Trim())
$Chat = "$Chat".Trim()
$usageChatExplicit = -not [string]::IsNullOrWhiteSpace($Chat)
if (-not $Chat) {  # the start command itself was just logged in the event log of its own chat, so that log is the newest
	$logs = Join-Path $env:LOCALAPPDATA 'Microsoft\VisualStudio\CopilotCli\session-state'
	$newest = @(Get-ChildItem $logs -Directory -ErrorAction SilentlyContinue | ForEach-Object { Get-Item (Join-Path $_.FullName 'events.jsonl') -ErrorAction SilentlyContinue } | Sort-Object LastWriteTimeUtc -Descending) | Select-Object -First 1
	$Chat = if ($newest) { $newest.Directory.Name } else { 'no-chat' }
}
$data = Join-Path (Join-Path $Owner '.live-chat') $Chat  # one folder per main chat: every live chat started from that chat continues the same conversation
$shared = Join-Path $env:USERPROFILE '.copilot\live-chat'  # machine wide: only the pointer to the active live chat
function Test-Running([string]$mutexName) {  # the listener and the window each hold a named mutex while they run (the standard single-instance method)
	$m = $null
	if ([Threading.Mutex]::TryOpenExisting($mutexName, [ref]$m)) { $m.Dispose(); return $true }
	return $false
}
# Only one live chat can be active: there is one microphone, so two chats would hear the same words.
$pointerFile = Join-Path $shared 'active.json'
$active = if (Test-Path -LiteralPath $pointerFile) { Get-Content -LiteralPath $pointerFile -Raw | ConvertFrom-Json } else { $null }
if (((Test-Running 'Global\LiveChatListener') -or (Test-Running 'Global\LiveChatPill')) -and (-not $active -or -not $active.dataFolder -or [IO.Path]::GetFullPath($active.dataFolder) -ne [IO.Path]::GetFullPath($data))) {
	Write-Output 'Live chat is already active or its ownership pointer is missing. Close that conversation before starting this one; no recovery bypass was attempted.'
	exit 3
}
function Set-StartupStatus([string]$State, [string]$Detail) {
	[IO.File]::WriteAllText((Join-Path $data 'status.json'), (@{ state = $State; detail = $Detail; pid = $PID; updatedUtc = [DateTime]::UtcNow.ToString('o') } | ConvertTo-Json))
}
function Get-UsageOwner([int]$HostProcessId) {
	$process = [Diagnostics.Process]::GetProcessById($HostProcessId)
	try {
		$null = $process.Handle
		if ($process.HasExited -or $process.ProcessName -ne 'devenv' -or $process.SessionId -ne [Diagnostics.Process]::GetCurrentProcess().SessionId) {
			throw [ArgumentException]::new('The usage owner must be a running devenv in this Windows session.')
		}
		return @{ vsProcessId = $process.Id; vsCreatedFileTime = $process.StartTime.ToUniversalTime().ToFileTimeUtc().ToString(); windowsSessionId = $process.SessionId }
	} finally { $process.Dispose() }
}
function Write-UsageConfig($Config) {
	$path = Join-Path $data 'usage-config.json'
	$temporary = $path + '.' + [Guid]::NewGuid().ToString('N') + '.tmp'
	try {
		[IO.File]::WriteAllText($temporary, ($Config | ConvertTo-Json), (New-Object Text.UTF8Encoding($false)))
		if (Test-Path -LiteralPath $path) { [IO.File]::Replace($temporary, $path, [NullString]::Value) } else { [IO.File]::Move($temporary, $path) }
	} finally { if (Test-Path -LiteralPath $temporary) { Remove-Item -LiteralPath $temporary } }
}
function Test-SpeechOutput {
	$command = @'
try {
 Add-Type -AssemblyName System.Speech
 $voice = New-Object System.Speech.Synthesis.SpeechSynthesizer
 try {
  if (@($voice.GetInstalledVoices() | Where-Object { $_.Enabled }).Count -eq 0) { throw 'No enabled Windows speech voice is installed.' }
  $voice.SetOutputToDefaultAudioDevice()
 } finally { $voice.Dispose() }
} catch { Write-Output $_.Exception.Message; exit 5 }
'@
	$message = & (Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe') -NoProfile -NonInteractive -Command $command | Out-String
	return [pscustomobject]@{ Ready = $LASTEXITCODE -eq 0; Detail = $message.Trim() }
}
$pythonCommand = Get-Command python -ErrorAction SilentlyContinue
if (-not $pythonCommand) { Write-Output 'LIVE CHAT SETUP NEEDED: Install Python 3 with tkinter and add python to PATH.'; exit 5 }
$pythonPath = & $pythonCommand.Source -c 'import sys; print(sys.executable)'
if ($LASTEXITCODE -ne 0 -or -not $pythonPath) { Write-Output 'LIVE CHAT SETUP NEEDED: Python could not start. Install Python 3 and check its PATH or App Execution Alias.'; exit 5 }
$python = "$pythonPath".Trim()
$pythonw = Join-Path (Split-Path $python -Parent) 'pythonw.exe'
if (-not (Test-Path -LiteralPath $pythonw -PathType Leaf)) { Write-Output "LIVE CHAT SETUP NEEDED: pythonw.exe is missing beside $python. Repair that Python installation."; exit 5 }
& $python -c 'import tkinter'
if ($LASTEXITCODE -ne 0) { Write-Output 'LIVE CHAT SETUP NEEDED: Install the tkinter component for this Python installation.'; exit 5 }
$listenerAlive = Test-Running 'Global\LiveChatListener'
$usage = @{ schema = 1; scopeId = [Guid]::NewGuid().ToString('D'); chat = $Chat; vsProcessId = 0; vsCreatedFileTime = ''; windowsSessionId = [Diagnostics.Process]::GetCurrentProcess().SessionId; baselineState = 'unavailable'; baselineDetail = 'Start with -VsProcessId for the intended Visual Studio instance.' }
if ($listenerAlive -and $VsProcessId -gt 0 -and [int]$active.vsProcessId -ne $VsProcessId) {
	Write-Output 'USAGE OWNER CHANGE REFUSED: stop this conversation before pinning a different Visual Studio instance. No files or processes were changed.'
	exit 3
}
$usageChatGuid = [Guid]::Empty
if ($VsProcessId -gt 0 -and (-not $usageChatExplicit -or -not [Guid]::TryParseExact($Chat, 'D', [ref]$usageChatGuid))) {
	$usage.baselineDetail = 'Live usage requires -Chat with the exact main-chat GUID; newest-log discovery is not ownership proof.'
} elseif ($VsProcessId -gt 0) {
	try {
		$usageOwner = Get-UsageOwner $VsProcessId
		if ($listenerAlive -and [string]$active.vsCreatedFileTime -ne $usageOwner.vsCreatedFileTime) {
			Write-Output 'USAGE OWNER CHANGE REFUSED: the recorded VS process ended or its PID was reused. Stop and start explicitly.'
			exit 3
		}
		foreach ($key in $usageOwner.Keys) { $usage[$key] = $usageOwner[$key] }
		$usage.baselineState = 'disabled'
		$usage.baselineDetail = 'Optional current response usage through the displayed Usage Meter UIA control; no starting baseline is used.'
	} catch [ArgumentException] { $usage.baselineDetail = $_.Exception.Message }
	catch [ComponentModel.Win32Exception] { $usage.baselineDetail = $_.Exception.Message }
	catch [InvalidOperationException] { $usage.baselineDetail = $_.Exception.Message }
}
if ((-not $listenerAlive -or $VsProcessId -gt 0) -and $usage.baselineState -eq 'unavailable') { Write-Output "USAGE OPTIONAL: $($usage.baselineDetail) The row stays hidden; audio setup continues and nothing is installed." }
if (-not $CheckOnly) {
	New-Item -ItemType Directory $data, $shared -Force | Out-Null
	if (-not $listenerAlive) {
		Write-UsageConfig $usage
		[IO.File]::WriteAllText($pointerFile, (@{ owner = $Owner; chat = $Chat; dataFolder = $data; startedUtc = [DateTime]::UtcNow.ToString('o'); usageSchema = 1; usageScopeId = $usage.scopeId; vsProcessId = $usage.vsProcessId; vsCreatedFileTime = $usage.vsCreatedFileTime; windowsSessionId = $usage.windowsSessionId } | ConvertTo-Json))
		foreach ($name in @('closed.flag','stop.flag')) { $path = Join-Path $data $name; if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path } }
		Set-StartupStatus 'checking' 'Checking Python packages, the existing speech model and worker, microphone and speech output.'
	}
	if (-not (Test-Running 'Global\LiveChatPill')) {
		$pill = Start-Process $pythonw -ArgumentList "`"$d\live_chat_pill.py`" --dir `"$data`"" -PassThru
		Write-LiveChatProcessRecord -Folder $data -Role 'pill' -Process $pill
		$pillDeadline = (Get-Date).AddSeconds(10)
		while (-not (Test-Running 'Global\LiveChatPill') -and -not $pill.HasExited -and (Get-Date) -lt $pillDeadline) { Start-Sleep -Milliseconds 100; $pill.Refresh() }
		if (-not (Test-Running 'Global\LiveChatPill')) { Write-Output "LIVE CHAT SETUP NEEDED: the conversation window could not open; see $(Join-Path $data 'pill-error.log')."; exit 5 }
		Write-Output 'Pill started.'
	} else { Write-Output 'Pill already running.' }
}
$checkArguments = @((Join-Path $d 'live_transcribe.py'), '--check-only')
if ($Worker) { $checkArguments += @('--worker', $Worker) }
if ($Model) { $checkArguments += @('--model', $Model) }
$checkText = & $python @checkArguments | Out-String
$checkExit = $LASTEXITCODE
try { $setup = $checkText | ConvertFrom-Json } catch {
	$detail = "Live chat preflight returned invalid output: $checkText. $($_.Exception.Message)"
	if (-not $CheckOnly -and -not $listenerAlive) { Set-StartupStatus 'setup-problem' $detail }
	Write-Output "LIVE CHAT SETUP NEEDED: $detail"
	exit 5
}
$problems = @()
if ($checkExit -ne 0 -or $setup.state -ne 'ready') {
	$problems += if ($setup.detail) { $setup.detail } else { "Preflight failed (exit $checkExit): $checkText" }
}
$speech = Test-SpeechOutput
if (-not $speech.Ready) { $problems += "Windows speech output is unavailable: $($speech.Detail). Check the default speaker and installed Windows speech voices." }
if ($problems.Count -gt 0) {
	$detail = $problems -join "`n"
	if (-not $CheckOnly -and -not $listenerAlive) { Set-StartupStatus 'setup-problem' $detail }
	Write-Output "LIVE CHAT SETUP NEEDED: $detail"
	Write-Output 'Nothing was installed. Ask for approval before installing missing requirements, then rerun the check.'
	exit 5
}
Write-Output "SETUP: model=$($setup.model) worker=$($setup.worker) microphone=$($setup.device)"
if ($CheckOnly) { Write-Output "OK: live chat setup checks passed for $Owner, chat $Chat. Audio audibility and model loading are verified separately during startup."; exit 0 }
$gitInfo = Join-Path $Owner '.git\info'
if (Test-Path $gitInfo) {  # keep the live chat files out of git status without touching a tracked file
	$exclude = Join-Path $gitInfo 'exclude'
	$lines = if (Test-Path $exclude) { @(Get-Content $exclude) } else { @() }
	if ($lines -notcontains '.live-chat/') { Add-Content $exclude '.live-chat/' }
}
# Each live chat gets a session id, written here and, by the agent, into the main chat reply, so the two histories can be matched.
$sessionsFile = Join-Path $data 'sessions.jsonl'
function Get-OpenSession {  # the last live chat session that has no end marker yet
	$open = $null
	if (Test-Path $sessionsFile) {
		foreach ($line in Get-Content $sessionsFile) {
			try { $e = $line | ConvertFrom-Json } catch { continue }
			if ($e.event -eq 'started') { $open = $e } elseif ($e.event -eq 'ended' -and $open -and $e.id -eq $open.id) { $open = $null }
		}
	}
	return $open
}
if (-not $listenerAlive) {
	if (-not (Test-Running 'Global\LiveChatPill')) { Write-Output 'LIVE CHAT SETUP CANCELLED: the conversation window was closed.'; exit 5 }
	if ($Clear) {  # nothing is deleted: the current conversation files are copied to archive\<time> before the listener empties them
		$archive = Join-Path $data ('archive\' + [DateTime]::UtcNow.ToString('yyyyMMdd-HHmmss'))
		New-Item -ItemType Directory $archive -Force | Out-Null
		foreach ($name in 'user_turns.jsonl', 'assistant_turns.jsonl', 'transcript.txt', 'picked-up.jsonl') { if (Test-Path (Join-Path $data $name)) { Copy-Item (Join-Path $data $name) $archive } }
	}
	$arguments = "`"$d\live_transcribe.py`" --out `"$data`" --max-seconds $MaxSeconds --idle-timeout-seconds $IdleTimeoutSeconds --pause-seconds $PauseSeconds --worker `"$($setup.worker)`" --model `"$($setup.model)`""
	if (-not $Clear) { $arguments += ' --keep' }
	$listener = Start-Process $python -ArgumentList $arguments -WindowStyle Hidden -PassThru -RedirectStandardError (Join-Path $data 'listener.log')
	Write-LiveChatProcessRecord -Folder $data -Role 'listener' -Process $listener
	Write-Output 'Listener started.'
	$deadline = (Get-Date).AddSeconds($StartupTimeoutSeconds)
	do {
		Start-Sleep -Milliseconds 700
		$listener.Refresh()
		try { $status = Get-Content (Join-Path $data 'status.json') -Raw -ErrorAction Stop | ConvertFrom-Json } catch { $status = $null }
		$windowClosed = (Test-Path -LiteralPath (Join-Path $data 'closed.flag')) -or -not (Test-Running 'Global\LiveChatPill')
		$settled = $windowClosed -or $listener.HasExited -or ($status -and $status.pid -eq $listener.Id -and $status.state -in 'setup-problem', 'worker-failed', 'listening')
	} while (-not $settled -and (Get-Date) -lt $deadline)
	if ($windowClosed -or $listener.HasExited -or -not $status -or $status.pid -ne $listener.Id -or $status.state -ne 'listening') {
		$detail = "Listener startup failed or timed out after $StartupTimeoutSeconds seconds; see $(Join-Path $data 'listener.log')."
		if ($status -and $status.pid -eq $listener.Id -and $status.detail) { $detail = $status.detail }
		if ($windowClosed) { $detail = 'The conversation window was closed before the listener became ready.' }
		Stop-LiveChatOwnedProcess -Folder $data -Role 'worker'
		if (-not $listener.HasExited) { $listener.Kill() }
		Set-StartupStatus 'setup-problem' $detail
		Write-Output "LIVE CHAT SETUP NEEDED: $detail"
		exit 5
	}
	$stamp = [DateTime]::UtcNow
	if ((Test-Path -LiteralPath (Join-Path $data 'closed.flag')) -or (Test-Path -LiteralPath (Join-Path $data 'stop.flag')) -or -not (Test-Running 'Global\LiveChatPill')) {
		Stop-LiveChatOwnedProcess -Folder $data -Role 'worker'
		$listener.Refresh()
		if (-not $listener.HasExited) { $listener.Kill() }
		Write-Output 'LIVE CHAT SETUP CANCELLED: the conversation window closed before startup completed.'
		exit 5
	}
	$session = [pscustomobject]@{ event = 'started'; id = 'lc-' + $stamp.ToString('yyyyMMdd-HHmmss'); utc = $stamp.ToString('yyyy-MM-ddTHH:mm:ss.fffZ'); owner = $Owner; chat = $Chat; usageScopeId = $usage.scopeId }
	[IO.File]::AppendAllText($sessionsFile, ($session | ConvertTo-Json -Compress) + "`n", (New-Object Text.UTF8Encoding($false)))
	Write-Output "LIVE CHAT STARTED id=$($session.id) utc=$($session.utc) repo=$Owner chat=$Chat"
} else { Write-Output 'Listener already running.' }
if ($listenerAlive) {
	$status = Get-Content (Join-Path $data 'status.json') -Raw | ConvertFrom-Json
	if ($status.state -ne 'listening' -or ([DateTime]::UtcNow - [DateTime]::Parse($status.updatedUtc).ToUniversalTime()).TotalSeconds -gt 10) {
		Write-Output "LIVE CHAT NOT READY: existing listener state is $($status.state). No new listener was started."
		exit 5
	}
	$open = Get-OpenSession
	if ($open) { Write-Output "LIVE CHAT RUNNING id=$($open.id) since $($open.utc)" }
}
# The acknowledger answers "heard you" by itself when the person speaks while the agent is busy.
$watcher = Get-LiveChatOwnedProcess -Folder $data -Role 'acknowledger'
if (-not $watcher) {
	$watcher = Start-Process powershell -ArgumentList '-NoProfile', '-File', "`"$d\Watch-Acknowledge.ps1`"", '-Folder', "`"$data`"" -WindowStyle Hidden -PassThru
	Write-LiveChatProcessRecord -Folder $data -Role 'acknowledger' -Process $watcher
	Write-Output 'Acknowledger started.'
} else { $watcher.Dispose(); Write-Output 'Acknowledger already running.' }
