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
$pickupPath = Join-Path $Folder 'picked-up.jsonl'  # display-only order keyed by a deterministic per-turn id
function Read-Turns {
	try {
		$occurrences = @{}
		return @(Get-Content $turns -ErrorAction Stop | Where-Object { $_ } | ForEach-Object {
			$turn = $_ | ConvertFrom-Json
			$turnUtc = [string]$turn.utc
			$occurrence = [int]$occurrences[$turnUtc] + 1
			$occurrences[$turnUtc] = $occurrence
			$turn | Add-Member -NotePropertyName turnId -NotePropertyValue ("{0}#{1}" -f $turnUtc, $occurrence) -Force -PassThru
		})
	} catch { return @() }
}
function Read-Cancelled {
	try { return @(Get-Content (Join-Path $Folder 'cancelled.txt') -ErrorAction Stop | Where-Object { $_ } | ForEach-Object { $_.Trim() }) } catch { return @() }
}
function Get-ListenerResult {
	try { $status = Get-Content (Join-Path $Folder 'status.json') -Raw -ErrorAction Stop | ConvertFrom-Json } catch { return $null }
	$detail = [string]$status.detail
	if ($status.state -in @('idle-timeout', 'duration-limit', 'stopped')) {
		if (-not $detail) { $detail = 'The live-chat listener stopped.' }
		return "LIVE CHAT STOPPED: $detail"
	}
	if ($status.state -in @('worker-failed', 'listener-failed', 'setup-problem')) {
		if (-not $detail) { $detail = 'The live-chat listener failed without a diagnostic.' }
		return "LIVE CHAT ERROR: $detail"
	}
	if ($status.state -in @('starting', 'loading-model', 'listening', 'no-audio')) {
		try { $updated = [DateTime]::Parse([string]$status.updatedUtc).ToUniversalTime() }
		catch { return 'LIVE CHAT ERROR: listener status has an invalid update time.' }
		if (([DateTime]::UtcNow - $updated).TotalSeconds -gt 10) {
			return "LIVE CHAT ERROR: the listener stopped responding; its last status update was $($status.updatedUtc)."
		}
	}
	return $null
}
function Write-PickupOrder($Turns) {
	if ($Turns.Count -eq 0) { return }
	$known = @{}
	$nextOrder = [long]1
	if (Test-Path -LiteralPath $pickupPath) {
		foreach ($line in [IO.File]::ReadAllLines($pickupPath)) {
			if (-not $line) { continue }
			$entry = $line | ConvertFrom-Json
			if (-not $entry.turnId -or -not $entry.turnUtc -or -not $entry.pickedUpUtc -or $null -eq $entry.order) { throw "Invalid pickup-order record in $pickupPath." }
			$turnId = [string]$entry.turnId
			$turnUtc = [string]$entry.turnUtc
			if ($known.ContainsKey($turnId) -and [string]$known[$turnId] -ne $turnUtc) { throw "Conflicting pickup-order records for turn $turnId in $pickupPath." }
			$known[$turnId] = $turnUtc
			$order = [long]$entry.order
			if ($order -ge $nextOrder) { $nextOrder = $order + 1 }
		}
	}
	$pickedUpUtc = [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ss.fffZ')
	$encoding = New-Object Text.UTF8Encoding($false)
	foreach ($turn in $Turns) {
		$turnUtc = [string]$turn.utc
		$turnId = [string]$turn.turnId
		if (-not $turnUtc -or -not $turnId) { throw 'A delivered sentence is missing its stable pickup ID or UTC timestamp.' }
		if ($known.ContainsKey($turnId)) {
			if ([string]$known[$turnId] -ne $turnUtc) { throw "Pickup ID collision for turn $turnId; handled.txt was not advanced." }
			continue
		}
		$entry = [ordered]@{ turnId = $turnId; turnUtc = $turnUtc; pickedUpUtc = $pickedUpUtc; order = $nextOrder }
		try { [IO.File]::AppendAllText($pickupPath, ($entry | ConvertTo-Json -Compress) + "`n", $encoding) }
		catch { throw "Failed to append pickup order to '$pickupPath'; handled.txt was not advanced. $($_.Exception.Message)" }
		$known[$turnId] = $turnUtc
		$nextOrder++
	}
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
	$listenerResult = Get-ListenerResult
	if ($listenerResult) { Write-Output $listenerResult; return }
	[IO.File]::WriteAllText($listeningFlag, '1')
	$handled = [IO.File]::ReadAllText($marker).Trim()
	$new = @(Read-Turns | Where-Object { $_.utc -gt $handled })
	if ($new.Count -gt 0) {
		$last = ($new | Select-Object -Last 1).utc
		$cancelled = @(Read-Cancelled)  # cancelled sentences are handled but never delivered or entered in the pickup ledger
		$kept = @($new | Where-Object { $cancelled -notcontains $_.utc })
		Write-PickupOrder $kept  # append/deduplicate successfully before advancing either marker
		[IO.File]::WriteAllText($marker, $last)
		[IO.File]::WriteAllText((Join-Path $Folder 'acked.txt'), $last)  # handled sentences need no automatic acknowledgement
		if ($kept.Count -gt 0) {
			$kept | ForEach-Object { $_.text }
			return
		}
	}
	if ($NoWait) { return }
	Start-Sleep -Milliseconds 500
} while (((Get-Date) - $start).TotalSeconds -lt $TimeoutSeconds)
} finally {
	[IO.File]::WriteAllText((Join-Path $Folder 'agent-seen.txt'), [DateTime]::UtcNow.ToString('o'))  # the pill shows how long ago this was
	if (Test-Path -LiteralPath $listeningFlag) { Remove-Item -LiteralPath $listeningFlag }
}
