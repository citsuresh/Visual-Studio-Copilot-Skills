param(
	[Parameter(Mandatory)][string]$Text,
	[switch]$Progress,  # a short update while work continues: the pill keeps showing Thinking until a reply without this switch
	[string]$Folder = ''  # default: the data folder of the active live chat
)
# Adds Copilot's reply as a blue card in the live conversation pill (assistant_turns.jsonl), then speaks it with the read-aloud script.
$ErrorActionPreference = 'Stop'
if (-not $Folder) {  # the data folder of the active live chat (Start-LiveChat.ps1 writes the pointer)
	$Folder = Join-Path $env:USERPROFILE '.copilot\live-chat'
	try { $pointer = Get-Content (Join-Path $env:USERPROFILE '.copilot\live-chat\active.json') -Raw | ConvertFrom-Json; if ($pointer.dataFolder -and (Test-Path $pointer.dataFolder)) { $Folder = $pointer.dataFolder } } catch { }
}
$entry = [ordered]@{ utc = [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ss.fffZ'); text = $Text }
if ($Progress) { $entry.progress = $true }
$line = ([pscustomobject]$entry) | ConvertTo-Json -Compress
[IO.File]::AppendAllText((Join-Path $Folder 'assistant_turns.jsonl'), $line + "`n", (New-Object Text.UTF8Encoding($false)))
if (Test-Path (Join-Path $Folder 'voice-muted.flag')) { Write-Output 'Voice muted: shown in the pill only.'; return }
# Speak in a child process so the pill's Voice button can mute it, and so the spoken word can be written to speaking.json (highlighted in the pill).
$speakScript = Join-Path $env:USERPROFILE '.copilot\skills\read-aloud\scripts\Speak-Text.ps1'
$talkSource = (Join-Path $PSScriptRoot 'Talk.cs').Replace("'", "''")
$speakingFile = (Join-Path $Folder 'speaking.json').Replace("'", "''")
$quoted = $Text.Replace("'", "''")
# One voice at a time: the automatic acknowledgement and a reply wait for each other instead of overlapping.
$lock = New-Object Threading.Mutex($false, 'Global\LiveChatSpeech')
$locked = $false
try { $locked = $lock.WaitOne(15000) } catch [Threading.AbandonedMutexException] { $locked = $true }
if (-not $locked) { Write-Output 'Another speech is running: shown in the pill only.'; return }
$command = "try { Add-Type -ReferencedAssemblies System.Speech -TypeDefinition (Get-Content -Raw '$talkSource'); [Talk]::Say('$quoted', '$speakingFile') } catch { & '$($speakScript.Replace("'", "''"))' -Text '$quoted' }"
$encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($command))
$speaker = Start-Process -FilePath (Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe') -ArgumentList @('-NoProfile', '-NonInteractive', '-EncodedCommand', $encoded) -WindowStyle Hidden -PassThru
# The Voice button mutes only this speech process's audio session. Speech keeps running silently while muted and is heard again after unmuting.
if (-not ('ProcessMute' -as [type])) { Add-Type -TypeDefinition (Get-Content (Join-Path $PSScriptRoot 'ProcessMute.cs') -Raw) }
$wasMuted = $false
$pidFile = Join-Path $Folder 'speaker.pid'  # lets the pill's close button stop the speech
[IO.File]::WriteAllText($pidFile, [string]$speaker.Id)
# Barge-in: when the listener recognises new words from the user (live.txt) while this speech runs, stop speaking at once.
$livePath = Join-Path $Folder 'live.txt'
function Read-Live { try { return ([IO.File]::ReadAllText($livePath)).Trim() } catch { return $null } }
$baseline = Read-Live
$speechStart = Get-Date
$interrupted = $false
# Words of this reply: recognised words that are mostly these are the agent's own voice picked up by the microphone, not the person.
function Get-Words([string]$s) { @(($s.ToLower() -replace "[^a-z0-9' ]", ' ') -split '\s+' | Where-Object { $_ }) }
$ownWords = New-Object 'System.Collections.Generic.HashSet[string]'
foreach ($w in (Get-Words $Text)) { [void]$ownWords.Add($w) }
$hits = 0
# The speaker bar of the pill is the volume control: it writes 0 to 100 to voice-volume.txt, applied to this speech's audio session as it changes.
$volumeFile = Join-Path $Folder 'voice-volume.txt'
function Read-Volume { try { return [math]::Min(100, [math]::Max(0, [int]([IO.File]::ReadAllText($volumeFile).Trim()))) } catch { return 100 } }
$appliedVolume = -1
$lastApply = [DateTime]::MinValue
try {
	while (-not $speaker.HasExited) {
		$volume = Read-Volume
		$starting = ((Get-Date) - $speechStart).TotalSeconds -lt 5  # the audio session appears only when speech starts, so keep trying for a few seconds
		if ($volume -ne $appliedVolume -or ($starting -and ((Get-Date) - $lastApply).TotalMilliseconds -gt 400)) {
			[void][ProcessMute]::SetVolume($speaker.Id, [single]($volume / 100.0))
			$appliedVolume = $volume
			$lastApply = Get-Date
		}
		$muted = Test-Path (Join-Path $Folder 'voice-muted.flag')
		if ($muted -or $wasMuted) {
			[void][ProcessMute]::SetMute($speaker.Id, $muted)  # repeated while muted, because the audio session appears only when speech starts
			$wasMuted = $muted
		}
		$live = Read-Live
		$real = $false
		if ($live -and $live -ne $baseline -and ((Get-Date) - $speechStart).TotalSeconds -gt 1.0) {
			$words = Get-Words $live
			$foreign = @($words | Where-Object { -not $ownWords.Contains($_) }).Count
			$real = $words.Count -ge 3 -and $foreign -ge 2  # three words, at least two of them not from this reply: a cough, a lone "uh" or an echo does not interrupt
		}
		$hits = if ($real) { $hits + 1 } else { 0 }
		if ($hits -ge 3) {  # the same condition on three reads in a row (about 0.25 s), so a flicker in the transcript does not interrupt
			[IO.File]::AppendAllText((Join-Path $Folder 'bargein.log'), ("{0} interrupted by: {1}`n" -f [DateTime]::UtcNow.ToString('HH:mm:ss'), $live))
			Stop-Process -Id $speaker.Id -Force -ErrorAction SilentlyContinue
			$interrupted = $true
			break
		}
		if (-not $live) { $baseline = $live }
		Start-Sleep -Milliseconds 80
	}
} finally {
	Remove-Item $pidFile -ErrorAction SilentlyContinue
	try { $lock.ReleaseMutex() } catch { }
}
if ($interrupted) {
	Write-Output 'Interrupted by the user.'
	try {  # the part of the reply that was not spoken yet, so the agent can offer a short summary of it
		$spoken = Get-Content (Join-Path $Folder 'speaking.json') -Raw | ConvertFrom-Json
		if ($spoken.text -eq $Text -and $spoken.pos -lt $Text.Length) { Write-Output ('Unspoken: ' + $Text.Substring([int]$spoken.pos)) }
	} catch { }
}
