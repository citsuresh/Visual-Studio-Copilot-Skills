param(
	[string]$Folder = '',  # default: the data folder of the active live chat
	[double]$GraceSeconds = 3.0
)
# Runs beside the live chat. When the person finishes a sentence and the agent is neither listening (Wait-UserTurn.ps1 keeps listening.flag fresh)
# nor already replying, it says a short acknowledgement at once, so the person knows the question was heard while the agent is busy.
if (-not $Folder) {  # the data folder of the active live chat (Start-LiveChat.ps1 writes the pointer)
	$Folder = Join-Path $env:USERPROFILE '.copilot\live-chat'
	try { $pointer = Get-Content (Join-Path $env:USERPROFILE '.copilot\live-chat\active.json') -Raw -ErrorAction Stop | ConvertFrom-Json; if ($pointer.dataFolder -and (Test-Path $pointer.dataFolder)) { $Folder = $pointer.dataFolder } } catch { }
}
$turns = Join-Path $Folder 'user_turns.jsonl'
$assistant = Join-Path $Folder 'assistant_turns.jsonl'
$marker = Join-Path $Folder 'acked.txt'
$listening = Join-Path $Folder 'listening.flag'
$speak = Join-Path $PSScriptRoot 'Speak-InPill.ps1'
function Read-Lines([string]$path) { try { return @(Get-Content $path -ErrorAction Stop | Where-Object { $_ } | ForEach-Object { $_ | ConvertFrom-Json }) } catch { return @() } }
if (-not (Test-Path $marker)) { $last = Read-Lines $turns | Select-Object -Last 1; [IO.File]::WriteAllText($marker, $(if ($last) { $last.utc } else { '' })) }
$phrases = @('Noted. I will answer after this step.', 'Heard you. I will come back to that in a moment.', 'Got it. Answering as soon as this step is done.')
$n = 0
while ($true) {
	if ((Test-Path -LiteralPath (Join-Path $Folder 'closed.flag')) -or (Test-Path -LiteralPath (Join-Path $Folder 'stop.flag'))) { break }
	try {
		$status = Get-Content (Join-Path $Folder 'status.json') -Raw | ConvertFrom-Json
		if ($status.state -eq 'stopped') { break }
		if (([DateTime]::UtcNow - [DateTime]::Parse($status.updatedUtc).ToUniversalTime()).TotalSeconds -gt 60) { break }
	} catch { }
	$acked = [IO.File]::ReadAllText($marker).Trim()
	$cancelled = @(try { Get-Content (Join-Path $Folder 'cancelled.txt') -ErrorAction Stop | ForEach-Object { $_.Trim() } } catch { })  # cancelled with the x on the waiting card: no acknowledgement
	$new = @(Read-Lines $turns | Where-Object { $_.utc -gt $acked -and $cancelled -notcontains $_.utc })
	if ($new.Count -gt 0) {
		$latest = ($new | Select-Object -Last 1).utc
		$age = ([DateTime]::UtcNow - [DateTime]::Parse($latest).ToUniversalTime()).TotalSeconds
		if ($age -ge $GraceSeconds) {
			[IO.File]::WriteAllText($marker, $latest)
			$replied = @(Read-Lines $assistant | Where-Object { $_.utc -gt $latest }).Count -gt 0
			$agentListening = (Test-Path $listening) -and (((Get-Date) - (Get-Item $listening).LastWriteTime).TotalSeconds -lt 4)
			$speaking = Test-Path (Join-Path $Folder 'speaker.pid')
			if (-not $replied -and -not $agentListening -and -not $speaking) {
				$seen = Join-Path $Folder 'agent-seen.txt'
				$away = -not (Test-Path $seen) -or ((Get-Date) - (Get-Item $seen).LastWriteTime).TotalSeconds -gt 30
				$text = if ($away) { 'Saved. If nothing happens, type in the chat to wake the agent.' } else { $phrases[$n % $phrases.Count] }
				if (-not (Test-Path (Join-Path $Folder 'acknowledge-off.flag'))) {
					& $speak -Progress -Auto -Folder $Folder -Text $text
				}
				$n++
			}
		}
	}
	Start-Sleep -Milliseconds 700
}
