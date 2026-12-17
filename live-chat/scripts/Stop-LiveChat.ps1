param(
	[string]$Owner = '',  # which repo's live chat to stop (default: the git root, else the current folder)
	[string]$Data = ''    # the data folder to stop (default: the active live chat of that repo, from the pointer file)
)
# Stops the live chat of this repo (listener, speech model, window, acknowledger), writes the end marker to
# sessions.jsonl and prints the marker line that the agent puts into the main chat reply.
if (-not $Owner) { $Owner = (& git rev-parse --show-toplevel 2>$null); if (-not $Owner) { $Owner = (Get-Location).Path } }
$Owner = "$Owner".Trim()
$data = Join-Path $Owner '.live-chat'  # the layout before one folder per chat
try { $active = Get-Content (Join-Path $env:USERPROFILE '.copilot\live-chat\active.json') -Raw -ErrorAction Stop | ConvertFrom-Json } catch { $active = $null }
if ($Data) { $data = $Data } elseif ($active -and $active.owner -eq $Owner -and $active.dataFolder -and (Test-Path $active.dataFolder)) { $data = $active.dataFolder }
$sessionsFile = Join-Path $data 'sessions.jsonl'
if (-not (Test-Path $data)) { Write-Output "No live chat folder for $Owner."; exit 1 }

$open = $null
if (Test-Path $sessionsFile) {
	foreach ($line in Get-Content $sessionsFile) {
		try { $e = $line | ConvertFrom-Json } catch { continue }
		if ($e.event -eq 'started') { $open = $e } elseif ($e.event -eq 'ended' -and $open -and $e.id -eq $open.id) { $open = $null }
	}
}

# Stop only processes that belong to this data folder or to the live chat scripts.
$dataPattern = [regex]::Escape($data)
$status = $null
try { $status = Get-Content (Join-Path $data 'status.json') -Raw -ErrorAction Stop | ConvertFrom-Json } catch { }
$stopped = New-Object System.Collections.ArrayList
$listener = $null
if ($status -and $status.pid) { $listener = Get-CimInstance Win32_Process -Filter "ProcessId = $($status.pid)" -ErrorAction SilentlyContinue | Where-Object { $_.CommandLine -match 'live_transcribe' } }
$targets = @()
if ($listener) {
	$targets += @(Get-CimInstance Win32_Process -Filter "ParentProcessId = $($listener.ProcessId)" -ErrorAction SilentlyContinue)  # the speech model worker
	$targets += $listener
}
$targets += @(Get-CimInstance Win32_Process | Where-Object { $_.Name -eq 'pythonw.exe' -and $_.CommandLine -match 'live_chat_pill' -and $_.CommandLine -match $dataPattern })
$targets += @(Get-CimInstance Win32_Process | Where-Object { $_.Name -eq 'powershell.exe' -and $_.CommandLine -match 'Watch-Acknowledge' -and $_.CommandLine -match $dataPattern })
foreach ($process in $targets) { Stop-Process -Id $process.ProcessId -ErrorAction SilentlyContinue; [void]$stopped.Add($process.ProcessId) }
if ($status) { $status.state = 'stopped'; [IO.File]::WriteAllText((Join-Path $data 'status.json'), ($status | ConvertTo-Json), (New-Object Text.UTF8Encoding($false))) }
Remove-Item (Join-Path $data 'speaker.pid'), (Join-Path $data 'stop.flag') -ErrorAction SilentlyContinue

if (-not $open) { Write-Output "LIVE CHAT STOPPED (no open session was recorded). Processes stopped: $($stopped.Count)."; exit 0 }
$end = [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ss.fffZ')
function Count-Since([string]$file) {
	$path = Join-Path $data $file
	if (-not (Test-Path $path)) { return 0 }
	return @(Get-Content $path | Where-Object { $_ } | ForEach-Object { try { $_ | ConvertFrom-Json } catch { } } | Where-Object { $_.utc -ge $open.utc -and $_.utc -le $end }).Count
}
$sentences = Count-Since 'user_turns.jsonl'
$cards = Count-Since 'assistant_turns.jsonl'
$closing = [pscustomobject]@{ event = 'ended'; id = $open.id; utc = $end; userSentences = $sentences; agentCards = $cards }
[IO.File]::AppendAllText($sessionsFile, ($closing | ConvertTo-Json -Compress) + "`n", (New-Object Text.UTF8Encoding($false)))
Write-Output "LIVE CHAT ENDED id=$($open.id) from $($open.utc) to $end repo=$Owner chat=$($open.chat) ($sentences spoken sentences, $cards agent cards; files in $data)"
