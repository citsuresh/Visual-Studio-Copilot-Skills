param(
	[int]$TimeoutSeconds = 150,
	[switch]$NoWait,  # return at once with whatever is unhandled
	[string]$Folder = ''  # default: the data folder of the active live chat
)
# Prints the person's finished sentences that the agent has not handled yet, one per line, then marks them handled.
# Waits up to $TimeoutSeconds for a new one. Because the marker is a timestamp (handled.txt), not a count taken before speaking,
# a sentence said while the agent was speaking or working is never missed.
if (-not $Folder) {  # the data folder of the active live chat (Start-LiveChat.ps1 writes the pointer)
	$Folder = Join-Path $env:USERPROFILE '.copilot\live-chat'
	try { $pointer = Get-Content (Join-Path $env:USERPROFILE '.copilot\live-chat\active.json') -Raw -ErrorAction Stop | ConvertFrom-Json; if ($pointer.dataFolder -and (Test-Path $pointer.dataFolder)) { $Folder = $pointer.dataFolder } } catch { }
}
$turns = Join-Path $Folder 'user_turns.jsonl'
$marker = Join-Path $Folder 'handled.txt'
$listeningFlag = Join-Path $Folder 'listening.flag'  # fresh while the agent is listening, so Watch-Acknowledge.ps1 does not answer for it
function Read-Turns {
	try { return @(Get-Content $turns -ErrorAction Stop | Where-Object { $_ } | ForEach-Object { $_ | ConvertFrom-Json }) } catch { return @() }
}
function Read-Cancelled {
	try { return @(Get-Content (Join-Path $Folder 'cancelled.txt') -ErrorAction Stop | Where-Object { $_ } | ForEach-Object { $_.Trim() }) } catch { return @() }
}
if (-not (Test-Path $marker)) {
	$last = Read-Turns | Select-Object -Last 1
	[IO.File]::WriteAllText($marker, $(if ($last) { $last.utc } else { '' }))
}
$start = Get-Date
try {
do {
	if ((Test-Path -LiteralPath (Join-Path $Folder 'closed.flag')) -or (Test-Path -LiteralPath (Join-Path $Folder 'stop.flag'))) {
		Write-Output 'LIVE CHAT STOPPED: the conversation was closed; no speech was delivered.'
		return
	}
	[IO.File]::WriteAllText($listeningFlag, '1')
	$handled = [IO.File]::ReadAllText($marker).Trim()
	$new = @(Read-Turns | Where-Object { $_.utc -gt $handled })
	if ($new.Count -gt 0) {
		$last = ($new | Select-Object -Last 1).utc
		[IO.File]::WriteAllText($marker, $last)
		[IO.File]::WriteAllText((Join-Path $Folder 'acked.txt'), $last)  # handled sentences need no automatic acknowledgement
		$cancelled = @(Read-Cancelled)  # sentences the person cancelled with the x on the waiting card: marked handled, never printed
		$kept = @($new | Where-Object { $cancelled -notcontains $_.utc })
		if ($kept.Count -gt 0) {
			$kept | ForEach-Object { $_.text }
			return
		}
	}
	if ($NoWait) { return }
	Start-Sleep -Milliseconds 500
} while (((Get-Date) - $start).TotalSeconds -lt $TimeoutSeconds)
} finally {
	if (Test-Path -LiteralPath $listeningFlag) { Remove-Item -LiteralPath $listeningFlag }
}
