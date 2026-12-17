param(
	[switch]$Clear,                # start this chat's conversation empty (by default it continues where the last live chat of this chat ended)
	[string]$Chat = '',            # id of the main chat this live chat belongs to (default: the chat whose event log was written last)
	[int]$MaxSeconds = 3600,
	[double]$PauseSeconds = 2.0,
	[string]$Owner = '',           # which chat owns the live chat (default: the git root, else the folder, the agent works in)
	[switch]$CheckOnly             # only report whether it may start; starts nothing and changes nothing
)
# Starts the live microphone listener and the floating chat pill (each only if it is not already running).
# The pill remembers its position and the mic/voice mute states in pill-settings.json.
$d = $PSScriptRoot  # the scripts; conversation files and settings live in the data folder of the repo
if (-not $Owner) { $Owner = (& git rev-parse --show-toplevel 2>$null); if (-not $Owner) { $Owner = (Get-Location).Path } }
$Owner = "$Owner".Trim()
$Chat = "$Chat".Trim()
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
try { $active = Get-Content $pointerFile -Raw -ErrorAction Stop | ConvertFrom-Json } catch { $active = $null }
if ($active -and $active.dataFolder -and ($active.dataFolder -ne $data) -and (Test-Running 'Global\LiveChatListener')) {
	Write-Output "Live chat is already active for $($active.owner). Close it (the X on its window) before starting it here."
	exit 3
}
if ($CheckOnly) { Write-Output "OK: live chat may start for $Owner, chat $Chat (data folder $data)."; exit 0 }
New-Item -ItemType Directory $data, $shared -Force | Out-Null
[IO.File]::WriteAllText($pointerFile, (@{ owner = $Owner; chat = $Chat; dataFolder = $data; startedUtc = [DateTime]::UtcNow.ToString('o') } | ConvertTo-Json))
$gitInfo = Join-Path $Owner '.git\info'
if (Test-Path $gitInfo) {  # keep the live chat files out of git status without touching a tracked file
	$exclude = Join-Path $gitInfo 'exclude'
	$lines = if (Test-Path $exclude) { @(Get-Content $exclude) } else { @() }
	if ($lines -notcontains '.live-chat/') { Add-Content $exclude '.live-chat/' }
}
$listenerAlive = Test-Running 'Global\LiveChatListener'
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
	$stamp = [DateTime]::UtcNow
	$session = [pscustomobject]@{ event = 'started'; id = 'lc-' + $stamp.ToString('yyyyMMdd-HHmmss'); utc = $stamp.ToString('yyyy-MM-ddTHH:mm:ss.fffZ'); owner = $Owner; chat = $Chat }
	[IO.File]::AppendAllText($sessionsFile, ($session | ConvertTo-Json -Compress) + "`n", (New-Object Text.UTF8Encoding($false)))
	Write-Output "LIVE CHAT STARTED id=$($session.id) utc=$($session.utc) repo=$Owner chat=$Chat"
} else {
	$open = Get-OpenSession
	if ($open) { Write-Output "LIVE CHAT RUNNING id=$($open.id) since $($open.utc)" }
}
if (-not $listenerAlive) {
	if ($Clear) {  # nothing is deleted: the current conversation files are copied to archive\<time> before the listener empties them
		$archive = Join-Path $data ('archive\' + [DateTime]::UtcNow.ToString('yyyyMMdd-HHmmss'))
		New-Item -ItemType Directory $archive -Force | Out-Null
		foreach ($name in 'user_turns.jsonl', 'assistant_turns.jsonl', 'transcript.txt') { if (Test-Path (Join-Path $data $name)) { Copy-Item (Join-Path $data $name) $archive } }
	}
	$arguments = "`"$d\live_transcribe.py`" --out `"$data`" --max-seconds $MaxSeconds --pause-seconds $PauseSeconds"
	if (-not $Clear) { $arguments += ' --keep' }
	$listener = Start-Process python -ArgumentList $arguments -WindowStyle Hidden -PassThru -RedirectStandardError (Join-Path $data 'listener.log')
	Write-Output 'Listener started.'
	# Missing model, worker, sound package or microphone: the listener says so in status.json and exits; the chat still starts (replies can be shown and spoken), but the person must hear about it.
	$deadline = (Get-Date).AddSeconds(12)
	do {
		Start-Sleep -Milliseconds 700
		try { $status = Get-Content (Join-Path $data 'status.json') -Raw -ErrorAction Stop | ConvertFrom-Json } catch { $status = $null }
		$settled = $listener.HasExited -or ($status -and $status.pid -eq $listener.Id -and $status.state -in 'setup-problem', 'worker-failed', 'loading-model', 'listening')
	} while (-not $settled -and (Get-Date) -lt $deadline)
	if ($status -and $status.pid -eq $listener.Id -and $status.state -in 'setup-problem', 'worker-failed') {
		Write-Output "LIVE CHAT WARNING: the microphone input does not work: $($status.detail) The pill and spoken replies still work."
	} elseif ($listener.HasExited) {
		Write-Output "LIVE CHAT WARNING: the listener stopped at once (exit code $($listener.ExitCode)); see $(Join-Path $data 'listener.log'). The pill and spoken replies still work."
	}
} else { Write-Output 'Listener already running.' }
$pillRunning = Test-Running 'Global\LiveChatPill'
if (-not $pillRunning) {
	Start-Sleep -Seconds 1
	Start-Process pythonw -ArgumentList "`"$d\live_chat_pill.py`" --dir `"$data`""
	Write-Output 'Pill started.'
} else { Write-Output 'Pill already running.' }
# The acknowledger answers "heard you" by itself when the person speaks while the agent is busy.
$watcherRunning = @(Get-CimInstance Win32_Process | Where-Object { $_.Name -eq 'powershell.exe' -and $_.CommandLine -match 'Watch-Acknowledge' }).Count -gt 0
if (-not $watcherRunning) {
	Start-Process powershell -ArgumentList '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$d\Watch-Acknowledge.ps1`"", '-Folder', "`"$data`"" -WindowStyle Hidden
	Write-Output 'Acknowledger started.'
} else { Write-Output 'Acknowledger already running.' }
