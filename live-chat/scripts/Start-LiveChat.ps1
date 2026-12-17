param(
	[switch]$Keep,                 # keep the existing conversation instead of starting with an empty one
	[int]$MaxSeconds = 3600,
	[double]$PauseSeconds = 2.0
)
# Starts the live microphone listener and the floating chat pill (each only if it is not already running).
# The pill remembers its position and the mic/voice mute states in pill-settings.json.
$d = $PSScriptRoot  # the scripts; conversation files and settings live in the data folder
$data = Join-Path $env:USERPROFILE '.copilot\live-chat'
New-Item -ItemType Directory $data -Force | Out-Null
$status = $null
try { $status = Get-Content (Join-Path $data 'status.json') -Raw | ConvertFrom-Json } catch { }
$listenerAlive = $false
if ($status -and $status.state -ne 'stopped') {
	$age = ([DateTime]::UtcNow - [DateTime]::Parse($status.updatedUtc).ToUniversalTime()).TotalSeconds
	$listenerAlive = $age -lt 10
}
if (-not $listenerAlive) {
	$arguments = "`"$d\live_transcribe.py`" --out `"$data`" --max-seconds $MaxSeconds --pause-seconds $PauseSeconds"
	if ($Keep) { $arguments += ' --keep' }
	Start-Process python -ArgumentList $arguments -WindowStyle Hidden
	Write-Output 'Listener started.'
} else { Write-Output 'Listener already running.' }
$pillRunning = @(Get-CimInstance Win32_Process | Where-Object { $_.Name -eq 'pythonw.exe' -and $_.CommandLine -match 'live_chat_pill' }).Count -gt 0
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
